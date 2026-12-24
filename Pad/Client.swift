import Combine
import CoreVideo
import GlassCore
import Network
import SwiftUI

struct Mac: Identifiable, Equatable {
  let name: String
  let endpoint: NWEndpoint
  var id: String { String(name.suffix(8)) }
}

final class Client: ObservableObject {
  @Published var macs: [Mac] = []
  @Published var remembered =
    UserDefaults.standard.dictionary(forKey: "names") as? [String: String] ?? [:]
  @Published var target: Mac?
  @Published var pairing: Mac?
  @Published var status = ""
  @Published var nearby = !UserDefaults.standard.bool(forKey: "lan") {
    didSet {
      UserDefaults.standard.set(!nearby, forKey: "lan")
      browse()
    }
  }
  @Published var display: Display?
  @Published var displays: [Display] = []
  @Published var windows: [WindowOption]?
  private var windowRequest: UUID?
  private var expectedWindow: UUID?
  @Published var codec: Codec = .h264
  @Published var control = false
  @Published var context = GlassCore.Context()
  @Published var menu = false {
    didSet {
      if !menu {
        browsingCommands = false
        clearCommands()
      }
    }
  }
  @Published var browsingCommands = false
  @Published var commandResult: MenuResponse?
  private var commandRequest: UUID?
  @Published var trackpad = UserDefaults.standard.bool(forKey: "trackpad") {
    didSet { UserDefaults.standard.set(trackpad, forKey: "trackpad") }
  }
  @Published var invertScroll = UserDefaults.standard.bool(forKey: "invertScroll") {
    didSet { UserDefaults.standard.set(invertScroll, forKey: "invertScroll") }
  }
  @Published var mode: Mode = .fit
  @Published var stats = ""
  @Published var stream: UUID?
  // Do not put UIKit, text services or Metal startup on the critical path
  // between receiving the stream description and decoding the first image.
  @Published var hasImage = false
  @Published var presented = false
  @Published var markup: UIImage?
  @Published var keyboardRequest = 0
  var paint: ((CVPixelBuffer, UInt64) -> Void)?
  var snapshot: (() -> UIImage?)?
  var resetInput: (() -> Void)?
  private var browser: NWBrowser?
  private var link: GlassCore.Link?
  private var stamp: Double = 0
  private var heartbeat: Double = 0
  private var decoder: Decoder?
  private let queue = DispatchQueue(label: "glass.decode", qos: .userInteractive)
  private var timer: Timer?
  private var key: Data?
  private var accepted = false
  private var attempts = 0
  private var generation = UUID()
  private var lastFrame: UInt64 = 0
  private var recovery = VideoRecovery()
  private var receivedBytes = 0
  private var count = 0
  private var lastReport: Double = 0
  private var started: Double = 0
  private var dimensions = ""
  private var first: (CVPixelBuffer, UInt64)?
  private var now: Double { ProcessInfo.processInfo.systemUptime }
  private let identity: UUID
  init() {
    identity = UUID(uuidString: UserDefaults.standard.string(forKey: "identity") ?? "") ?? UUID()
    UserDefaults.standard.set(identity.uuidString, forKey: "identity")
    browse()
    let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
      guard let self, self.link != nil else { return }
      if self.accepted, self.stream != nil, !self.presented,
        VideoRecovery.missedStart(
          elapsed: self.now - self.started, frames: self.lastFrame,
          heartbeatAge: self.now - self.heartbeat)
      {
        self.refreshVideo()
        return
      }
      if self.accepted && !self.presented && self.now - self.started > Watchdog.startup {
        self.disconnect("Timed out waiting for a desktop frame.")
        return
      }
      let limit =
        self.accepted ? Watchdog.timeout(authenticated: true, presented: self.presented) : 10
      if self.now - self.heartbeat > limit { self.link?.close() }
    }
    self.timer = timer
    RunLoop.main.add(timer, forMode: .common)
  }
  func browse() {
    browser?.cancel()
    macs = []
    let params = NWParameters.tcp
    params.includePeerToPeer = nearby
    params.prohibitedInterfaceTypes = [.cellular]
    let b = NWBrowser(for: .bonjour(type: NetworkPolicy.service, domain: "local."), using: params)
    browser = b
    b.browseResultsChangedHandler = { [weak self, weak b] results, _ in
      guard let self, self.browser === b else { return }
      var found = [String: Mac]()
      for result in results {
        guard case .service(let name, _, _, _) = result.endpoint, name.contains(" · "),
          name.suffix(8).allSatisfy({ $0.isHexDigit })
        else { continue }
        let mac = Mac(name: name, endpoint: result.endpoint)
        found[mac.id] = mac
      }
      self.macs = found.values.sorted { $0.name < $1.name }
    }
    b.stateUpdateHandler = { [weak self, weak b] state in
      guard let self, self.browser === b, self.target == nil else { return }
      switch state {
      case .waiting, .failed: self.status = "Check Local Network access in Settings."
      case .ready: self.status = ""
      default: break
      }
    }
    b.start(queue: .main)
  }
  func forget(_ id: String) {
    if target?.id == id { disconnect() }
    do {
      try Vault.remove(id)
      remembered[id] = nil
      UserDefaults.standard.set(remembered, forKey: "names")
    } catch { status = "Couldn’t remove this Mac from Keychain." }
  }
  func choose(_ mac: Mac) {
    disconnect()
    do {
      if let secret = try Vault.read(mac.id) {
        key = secret
        connect(mac, secret: secret, pair: false)
      } else {
        pairing = mac
      }
    } catch { status = "Unlock iPad to access Keychain." }
  }
  func pair(_ mac: Mac, code: String) {
    guard let secret = NetworkPolicy.bootstrap(code) else { return }
    pairing = nil
    connect(mac, secret: secret, pair: true)
  }
  private func connect(_ mac: Mac, secret: Data, pair: Bool) {
    target = mac
    status = attempts == 0 ? "Connecting…" : "Reconnecting…"
    heartbeat = now
    let replacement = pair ? NetworkPolicy.key() : nil
    let l = GlassCore.Link(
      NWConnection(to: mac.endpoint, using: NetworkPolicy.parameters(secret, nearby: nearby)))
    link = l
    l.ready = { [weak self, weak l] in
      guard let self, self.link === l else { return }
      l?.send(.hello(version: 1, host: mac.id, client: self.identity, replacement: replacement))
    }
    l.received = { [weak self, weak l] packet in
      guard let self, self.link === l else { return }
      if case .message(.accepted) = packet, !self.accepted {
        do {
          if let replacement { try Vault.save(replacement, as: mac.id) }
          self.remembered[mac.id] = mac.name
          UserDefaults.standard.set(self.remembered, forKey: "names")
          self.started = self.now
          self.accepted = true
          self.key = replacement ?? secret
          self.status = "Waiting for the desktop…"
        } catch { self.disconnect("Couldn’t save pairing. Forget iPad on the Mac and pair again.") }
        return
      }
      if case .message(.end(let message)) = packet {
        self.disconnect(message)
        return
      }
      guard self.accepted else {
        self.disconnect("Unexpected response.")
        return
      }
      self.receive(packet)
    }
    l.closed = { [weak self, weak l] in
      guard let self, self.link === l else { return }
      self.link = nil
      if self.expectedWindow != nil {
        self.disconnect("Window sharing ended. Select the Mac to return to the desktop.")
        return
      }
      self.reset()
      self.accepted = false
      guard let key = self.key, self.attempts < 5 else {
        self.disconnect("Couldn’t connect. Check Glass Host and pairing on both devices.")
        return
      }
      self.attempts += 1
      self.status = "Reconnecting…"
      let token = self.generation
      DispatchQueue.main.asyncAfter(deadline: .now() + Double(min(self.attempts, 3))) {
        guard self.generation == token else { return }
        let next = self.macs.first { $0.id == mac.id } ?? mac
        self.connect(next, secret: key, pair: false)
      }
    }
    l.start()
  }
  private func receive(_ packet: Packet) {
    switch packet {
    case .message(.stream(let id, let display, let all, let codec, let w, let h, let enabled)):
      guard (1...8192).contains(w), (1...8192).contains(h), w * h <= 16_000_000,
        !display.bounds.isEmpty
      else {
        disconnect("Unsupported display.")
        return
      }
      guard display.window?.id == expectedWindow, display.window == nil || !enabled else {
        disconnect("The sharing source changed. Reconnect to select a desktop.")
        return
      }
      reset()
      started = now
      stream = id
      self.display = display
      displays = all
      self.codec = codec
      control = enabled
      dimensions = "\(w) × \(h)"
      stats = dimensions
      decoder = Decoder(codec, width: w, height: h)
      status = "Receiving desktop…"
      lastReport = now
    case .message(.windows(let id, let request, let options)):
      guard stream == id, request == windowRequest, menu else { return }
      windows = options
      DispatchQueue.main.asyncAfter(deadline: .now() + 25) { [weak self] in
        guard let self, self.windowRequest == request else { return }
        self.windows = []
        self.windowRequest = nil
      }
    case .message(.context(let c)):
      if browsingCommands
        && (c.application != context.application || c.window != context.window || c.secure)
      {
        clearCommands()
        commandResult = .unavailable
      }
      context = c
    case .message(.menuReply(let id, let ticket, let response)):
      guard id == stream, commandRequest == ticket, menu, browsingCommands else { return }
      commandRequest = nil
      if response == .performed { menu = false } else { commandResult = response }
    case .message(.tick(let t)):
      stamp = t
      heartbeat = now
      link?.send(.echo(t))
      if now - lastReport >= 1 {
        let mbps = String(
          format: "%.1f", Double(receivedBytes) * 8 / (now - lastReport) / 1_000_000)
        receivedBytes = 0
        stats =
          "\(link?.path ?? "")  ·  \(dimensions)  ·  \(Int((Double(count)/(now-lastReport)).rounded())) decoded fps  ·  \(mbps) Mbps"
        count = 0
        lastReport = now
      }
    case .video(let frame):
      guard stream == frame.stream, let decoder else { return }
      guard frame.number == lastFrame + 1 else {
        refreshVideo()
        return
      }
      receivedBytes += frame.bytes.count
      lastFrame = frame.number
      queue.async { [weak self] in
        do {
          try decoder.decode(frame) { image in
            DispatchQueue.main.async {
              guard let self, self.stream == frame.stream else { return }
              guard let image else {
                self.refreshVideo()
                return
              }
              self.count += 1
              if let paint = self.paint {
                paint(image, frame.number)
              } else {
                self.first = (image, frame.number)
                if !self.hasImage { self.hasImage = true }
              }
              if self.presented { self.link?.send(.ack(frame.stream, frame.number)) }
            }
          }
        } catch {
          DispatchQueue.main.async {
            if self?.stream == frame.stream { self?.refreshVideo() }
          }
        }
      }
    default: break
    }
  }
  private func refreshVideo() {
    guard let stream, display?.allowsWindows != nil, recovery.request(now: now) else {
      disconnect("Video interrupted. Select the Mac to reconnect.")
      return
    }
    release()
    reset()
    started = now
    status = "Refreshing video…"
    link?.send(.refreshVideo(stream))
  }
  func flush() {
    if let first {
      paint?(first.0, first.1)
      self.first = nil
    }
  }
  func didDraw(_ id: UUID, _ n: UInt64) {
    guard stream == id, !presented else { return }
    presented = true
    attempts = 0
    link?.send(.ack(id, n))
  }
  func send(_ event: GlassCore.Input) {
    guard let stream, presented, control, stamp > 0, now - heartbeat < 0.75 else { return }
    link?.send(.input(stream, stamp, event))
  }
  func release() {
    send(.release)
    resetInput?()
  }
  func showMenu(commands: Bool = false) {
    release()
    browsingCommands = commands
    menu = true
  }
  func clearCommands() {
    if commandRequest != nil { send(.release) }
    commandRequest = nil
    commandResult = nil
  }
  func requestCommands(_ request: MenuRequest) {
    guard commandRequest == nil else { return }
    guard let stream, control, presented, menu, browsingCommands, !context.secure,
      context.application != nil, stamp > 0, now - heartbeat < 0.75
    else {
      commandResult = .unavailable
      return
    }
    let ticket = UUID()
    commandRequest = ticket
    commandResult = nil
    link?.send(.requestMenu(stream, stamp, ticket, request))
    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
      guard let self, self.commandRequest == ticket else { return }
      self.commandRequest = nil
      self.commandResult = .unavailable
    }
  }
  func clearWindows() {
    windowRequest = nil
    windows = nil
  }
  func loadWindows() {
    guard let stream, menu, presented, display?.allowsWindows == true else { return }
    clearWindows()
    let request = UUID()
    windowRequest = request
    link?.send(.listWindows(stream, request))
    DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
      guard let self, self.windowRequest == request, self.windows == nil else { return }
      self.windowRequest = nil
      self.windows = []
    }
  }
  func watch(_ option: WindowOption) {
    guard let stream, menu, presented, windows?.contains(option) == true else { return }
    release()
    expectedWindow = option.id
    reset()
    started = now
    link?.send(.watchWindow(stream, option.id))
    status = "Opening window…"
  }
  func select(_ screen: UInt32, _ format: Codec) {
    expectedWindow = nil
    release()
    reset()
    started = now
    link?.send(.select(screen, format))
    status = "Changing display…"
  }
  private func reset() {
    resetInput?()
    paint = nil
    snapshot = nil
    resetInput = nil
    menu = false
    clearWindows()
    markup = nil
    stream = nil
    display = nil
    context = .init()
    decoder = nil
    hasImage = false
    presented = false
    stamp = 0
    first = nil
    lastFrame = 0
    receivedBytes = 0
    count = 0
    mode = .fit
  }
  func disconnect(_ reason: String = "") {
    generation = UUID()
    recovery = VideoRecovery()
    expectedWindow = nil
    release()
    let old = link
    link = nil
    reset()
    target = nil
    pairing = nil
    key = nil
    attempts = 0
    accepted = false
    status = reason
    old?.write(.message(.end("Disconnected"))) { old?.close() }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { old?.close() }
  }
}
