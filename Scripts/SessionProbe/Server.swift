import AppKit
import GlassCore
import Network
import ScreenCaptureKit

// Loopback test host. Its only possible capture source is a panel it owns.
// There is no pairing, Keychain access, input router or clipboard code here.
@main
final class SessionProbe: NSObject, NSApplicationDelegate, @unchecked Sendable {
  private var panel: NSPanel!
  private var server: NWListener?
  private var connection: GlassCore.Link?
  private var capture: Capture?
  private var window: SCWindow!
  private let choice = WindowOption(application: "Glass Probe", title: "Colors")
  private var stream = UUID()
  private var stage = 0
  private var listing: UUID?
  private let notes = WorkspaceItem(app: UUID(), name: "Notes", title: "Test document", kind: .minimized)
  private let companion = WorkspaceItem(app: UUID(), name: "Photos", title: "Test image", kind: .window)
  private let menu = MenuRow(title: "Test action", enabled: true)
  private var switched = false
  private var paired = false
  private var commandExecuted = false
  private var tick: Timer?
  private var done = false
  private var acknowledged: UInt64 = 0
  private var stamp: Double { ProcessInfo.processInfo.systemUptime }

  static func main() {
    let app = NSApplication.shared
    let delegate = SessionProbe()
    app.setActivationPolicy(.accessory)
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    panel = NSPanel(
      contentRect: CGRect(x: 38, y: 100, width: 240, height: 150),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.ignoresMouseEvents = true
    panel.hidesOnDeactivate = false
    panel.backgroundColor = .systemBlue
    panel.orderFrontRegardless()
    DispatchQueue.main.asyncAfter(deadline: .now() + 160) {
      self.finish("Session deadline exceeded")
    }
    Task { @MainActor [self] in
      do {
        try await Task.sleep(nanoseconds: 250_000_000)
        let content = try await SCShareableContent.currentProcess
        guard
          let own = content.windows.first(where: {
            $0.windowID == CGWindowID(panel.windowNumber)
              && $0.owningApplication?.processID == getpid()
          })
        else {
          finish("Missing test panel")
          return
        }
        window = own
        let secret = NetworkPolicy.key()
        let parameters = NetworkPolicy.parameters(secret, nearby: false)
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        server = listener
        listener.stateUpdateHandler = { state in
          if case .ready = state, let port = listener.port {
            do {
              let config = "\(port.rawValue) \(secret.base64EncodedString())\n"
              try config.write(toFile: CommandLine.arguments[1], atomically: true, encoding: .utf8)
            } catch { self.finish("Can’t write test configuration") }
          } else if case .failed = state {
            self.finish("Listener failed")
          }
        }
        listener.newConnectionHandler = { self.accept($0) }
        listener.start(queue: .main)
      } catch { finish("Test setup failed: \(error)") }
    }
  }

  private func accept(_ connection: NWConnection) {
    guard self.connection == nil else {
      connection.cancel()
      return
    }
    let link = GlassCore.Link(connection)
    self.connection = link
    link.ready = { [self] in
      var blue = true
      tick = Timer.scheduledTimer(withTimeInterval: 0.16, repeats: true) { _ in
        blue.toggle()
        self.panel.backgroundColor = blue ? .systemBlue : .systemRed
        self.panel.display()
        link.send(.tick(self.stamp))
      }
      if CommandLine.arguments.contains("--split") {
        link.offerMedia { [self] in
          guard link.split else {
            finish("Secondary connection unavailable")
            return
          }
          start()
        }
      } else {
        start()
      }
    }
    link.received = { [self] packet in
      guard case .message(let message) = packet else {
        finish("Unexpected packet")
        return
      }
      switch message {
      case .echo: break
      case .ack(let id, let n) where id == stream:
        acknowledged = max(acknowledged, n)
        capture?.ack(n)
      case .listWindows(let id, let request) where stage == 0 && id == stream:
        link.send(.windows(id, request, [choice]))
      case .watchWindow(let id, let token) where stage == 0 && id == stream && token == choice.id:
        advance()
      case .profile(let id, .economy) where stage == 1 && id == stream:
        advance()
      case .select(1, .h264) where stage == 2:
        advance()
      case .refreshVideo(let id) where stage == 3 && id == stream:
        advance()
      // Synthetic stage only. Never forward a received event to macOS.
      case .input(let id, _, .release) where stage == 4 && id == stream: break
      case .listWorkspace(let id, _, let ticket) where stage == 4 && id == stream:
        listing = ticket
        if !switched {
          var context = Context()
          context.application = "Probe"
          context.headings = [MenuHeading("File", CGRect(x: 50, y: 0, width: 36, height: 20))]
          link.send(.context(context))
        }
        let restored = WorkspaceItem(id: notes.id, app: notes.app, name: notes.name,
                                     title: notes.title, kind: .window, active: true)
        link.send(.workspace(id, ticket, switched ? [restored, companion] : [notes]))
      case .focusWorkspace(let id, _, let ticket, let target)
        where stage == 4 && id == stream && listing == ticket && target == notes.id && !switched:
        listing = nil
        switched = true
        link.send(.workspaceResult(id, ticket, true))
      case .pairWorkspace(let id, _, let ticket, let pair)
        where stage == 4 && id == stream && switched && !paired && listing == ticket
          && pair.left == notes.id && pair.right == companion.id:
        listing = nil
        paired = true
        link.send(.workspaceResult(id, ticket, true))
      case .requestMenu(let id, _, let ticket, .heading(let heading, nil))
        where id == stream && paired && heading.title == "File":
        link.send(.menuReply(id, ticket, .list("File", [menu], canGoBack: true)))
      case .requestMenu(let id, _, let ticket, .choose(let action))
        where id == stream && switched && action == menu.id:
        commandExecuted = true
        link.send(.menuReply(id, ticket, .performed))
      case .end(let result) where stage == 4 && result == "verified" && acknowledged >= 4
        && switched && paired && commandExecuted:
        finish(nil)
      default: finish("Unexpected event during stage \(stage)")
      }
    }
    link.closed = { self.finish("Connection ended too soon") }
    link.start()
  }

  private func advance() {
    guard acknowledged >= 4 else {
      finish("Insufficient acknowledgements")
      return
    }
    print("Stage \(stage) confirmed through frame \(acknowledged)")
    fflush(stdout)
    stage += 1
    start()
  }

  private func start() {
    capture?.stop()
    stream = UUID()
    acknowledged = 0
    let id = stream
    let codec: Codec = stage < 3 ? .hevc : .h264
    let desktop = Display(1, "Probe", CGRect(origin: .zero, size: window.frame.size))
    var source = desktop
    source.profile = stage >= 2 ? .economy : .automatic
    source.allowsWindows = true
    source.workspace = stage == 4
    if stage == 4 {
      source.windowPairs = true
      source.tilingArea = source.bounds
    }
    if stage == 1 || stage == 2 { source.window = choice }
    Task { @MainActor in
      do {
        let capture = try Capture(
          id: id, source: .window(window), width: 480, height: 300, codec: codec,
          rate: 2_000_000, fps: source.profile!.frameRate,
          wideColor: CommandLine.arguments.contains("--split") && stage < 2
        ) { frame in
          DispatchQueue.main.async {
            guard self.stream == id else { return }
            guard let frame else {
              self.finish("Encoding failed")
              return
            }
            self.connection?.write(.video(frame)) {
              if self.stream == id { self.capture?.sent(frame.number) }
            }
          }
        }
        self.capture = capture
        connection?.send(.stream(id, source, [desktop], codec, 480, 300, stage == 4))
        try await capture.start()
      } catch { finish("Capture failed: \(error)") }
    }
  }

  private func finish(_ error: String?) {
    guard !done else { return }
    done = true
    tick?.invalidate()
    capture?.stop()
    panel?.orderOut(nil)
    print(
      error
        ?? "PASS · five streams, window, power saving, desktop return, refresh, workspace selection, pair and menu reply"
    )
    fflush(stdout)
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { exit(error == nil ? 0 : 1) }
  }
}
