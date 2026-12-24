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
  let exchange = FileExchange()
  @Published var macs: [Mac] = []
  @Published var remembered =
    UserDefaults.standard.dictionary(forKey: "names") as? [String: String] ?? [:]
  @Published var target: Mac?
  @Published var pairing: Mac?
  @Published var status = ""
  @Published var route =
    Route(rawValue: UserDefaults.standard.string(forKey: "route") ?? "")
    ?? (UserDefaults.standard.bool(forKey: "lan") ? .lan : .automatic)
  {
    didSet {
      UserDefaults.standard.set(route.rawValue, forKey: "route")
      macs.removeAll()
      browse()
    }
  }
  @Published var applications: [MacAppChoice]?
  @Published var transferStatus = ""
  @Published private(set) var transferring = false
  private var appRequest: UUID?
  private var transferRequest: UUID?
  private var reading = false
  private var rendered = FrameCounter()
  let log = SessionLog()
  private var run = UUID()
  private var sample = PerformanceSample()
  private var decodeTime = Timings(), drawTime = Timings(), readyTime = Timings()
  private(set) var timing = StageRecorder()
  private var lastReceipt: Double?, lastVisible: Double?
  private var probe = InteractionProbe()
  private var visibleTime = Timings()
  private var receivedAt = [UInt64: Double]()
  private var arrived = [UInt64: Double]()
  private var checkTimer: Timer?
  private var lastPulse = 0.0
  private func beginMonitoring() {
    lastPulse = now
    let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
      guard let self else { return }
      let t = self.now
      self.sample.mainStallMS = max(self.sample.mainStallMS, Int((t - self.lastPulse - 0.1) * 1000))
      self.lastPulse = t
      if t - self.lastReport >= 1 { self.report(t) }
    }
    checkTimer = timer
    RunLoop.main.add(timer, forMode: .common)
  }
  private func report(_ time: Double) {
    let span = time - lastReport
    guard span > 0, let stream else { return }
    sample.elapsedMS = Int(span * 1000)
    sample.decoded = count
    sample.rendered = rendered.total
    sample.kbps = Int(Double(receivedBytes) * 8 / span / 1000)
    sample.decodeP95 = decodeTime.p95()
    sample.drawP95 = drawTime.p95()
    sample.readyP95 = readyTime.p95()
    sample.split = link?.split
    sample.visibleP95 = visibleTime.sampledP95()
    probe.expire(now: time)
    probe.report(to: &sample)
    link?.sampleTransport()
    var detail = timing.drain()
    detail.intervalMS = sample.elapsedMS
    detail.stream = display?.sequence
    detail.profile = display?.profile
    detail.fps = display?.profile?.frameRate
    detail.wideColor = display?.wideColor
    detail.path = usb ? .usb : link?.diagnosticPath
    detail.panelOpen = menu
    detail.lastFrame = lastFrame
    sample.detail = detail
    sample.thermal = ProcessInfo.processInfo.thermalState.rawValue
    var entry = SessionLog.Entry(run: run)
    entry.ipad = sample
    log.write(entry)
    if display?.diagnostics == true, controls.sendDiagnostics != false {
      link?.sendReport(stream, sample, viaMedia: display?.mediaReports == true)
    }
    let fps = rendered.report(seconds: span)
    let next =
      "\(usb ? "USB" : (link?.path ?? "")) · \(codec.rawValue) · \(dimensions) · \(fps) fps · "
      + String(format: "%.1f Mbps", Double(sample.kbps) / 1000)
    stats =
      next + (display?.wideColor == true ? " · P3" : "") + (link?.split == true ? " · Split" : "")
    receivedBytes = 0
    count = 0
    lastReport = time
    let prior = sample
    sample = PerformanceSample()
    sample.width = prior.width
    sample.height = prior.height
    sample.codec = prior.codec
  }
  private let audio = DesktopAudio()
  @Published var soundProblem = false
  func setSound(_ enabled: Bool) {
    guard let stream, presented, display?.audioAvailable == true,
      enabled != (display?.audioActive == true)
    else { return }
    if enabled { soundProblem = false }
    if !enabled { audio.stop() }
    link?.send(.audioEnabled(stream, enabled))
  }
  @Published var display: Display?
  @Published var displays: [Display] = []
  @Published var windows: [WindowOption]?
  private var windowRequest: UUID?
  private var expectedWindow: UUID?
  @Published var codec: Codec = .h264
  @Published var control = false
  @Published var pressControls = false
  @Published var controlHint = false
  func pressWindowControl(_ point: CGPoint) {
    guard let stream, let window = display?.window, display?.windowControls == true, pressControls,
      presented,
      stamp > 0, now - heartbeat < 0.75
    else { return }
    link?.send(.pressControl(stream, stamp, window.id, point))
  }
  @Published var context = GlassCore.Context()
  enum PanelPage { case settings, commands, windows, apps }
  @Published private(set) var panel: PanelPage?
  var menu: Bool { panel != nil }
  var browsingCommands: Bool { panel == .commands }

  func showPage(_ next: PanelPage) {
    guard let previous = panel, previous != next else { return }
    if previous == .commands { clearCommands() }
    if previous == .windows { clearWindows() }
    if previous == .apps { clearSessionActions() }
    panel = next
  }
  func closeMenu() {
    guard menu else { return }
    panel = nil
    log.note(.settingsClosed, run: run)
    clearCommands()
    clearWindows()
    clearSessionActions()
  }
  @Published var commandResult: MenuResponse?
  private var commandRequest: UUID?
  @Published var controls = ControlPreferences() {
    didSet {
      if accepted, let id = target?.id { controls.save(for: id) }
    }
  }
  var trackpad: Bool { controls.trackpad }
  var invertScroll: Bool { controls.invertScroll }
  @Published var mode: Mode = .fit
  private(set) var stats = ""
  @Published var stream: UUID?
  @Published var viewID = UUID()
  // Do not put UIKit, text services or Metal startup on the critical path
  // between receiving the stream description and decoding the first image.
  @Published var hasImage = false
  @Published var presented = false
  @Published var markup: UIImage?
  @Published var keyboardRequest = 0
  var requestDraft = false
  var paint: ((CVPixelBuffer, UInt64) -> Void)?
  var snapshot: (() -> UIImage?)?
  var resetInput: (() -> Void)?
  var cursorMoved: ((CGPoint, CursorStyle) -> Void)?
  private var controlHintTask: DispatchWorkItem?
  private var backgroundMac: Mac?
  private var backgroundedAt: Date?
  var waitingUSB: Bool { usbListener != nil }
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
  private var catchUp = PresentationFilter()
  private var now: Double { ProcessInfo.processInfo.systemUptime }
  private let identity: UUID
  init() {
    identity = UUID(uuidString: UserDefaults.standard.string(forKey: "identity") ?? "") ?? UUID()
    UserDefaults.standard.set(identity.uuidString, forKey: "identity")
    #if DEBUG && targetEnvironment(simulator)
      if ProcessInfo.processInfo.arguments.contains("-GlassSettingsProbe") {
        // UI fixture only. Never connect to or capture a desktop.
        target = Mac(name: "Test Mac", endpoint: .hostPort(host: "127.0.0.1", port: 1))
        var source = Display(1, "Test screen", CGRect(x: 0, y: 0, width: 1210, height: 834))
        source.profile = .automatic
        source.allowsWindows = true
        source.diagnostics = true
        display = source
        displays = [source]
        control = true
        stream = UUID()
        hasImage = true
        presented = true
        return
      }
    #endif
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
  private var widenedSearch = false
  private var sessionWide = false
  private func pauseDiscovery() {
    browser?.cancel()
    browser = nil
  }
  func browse(widen: Bool = false) {
    guard target == nil || !accepted else { return }
    widenedSearch = widen
    browser?.cancel()
    macs = []
    let params = NWParameters.tcp
    route.apply(to: params, widen: widen)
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
      self.macs = found.values.sorted { a, b in
        let trustedA = self.remembered[a.id] != nil
        let trustedB = self.remembered[b.id] != nil
        if trustedA != trustedB { return trustedA }
        return a.name.localizedStandardCompare(b.name) == .orderedAscending
      }
    }
    b.stateUpdateHandler = { [weak self, weak b] state in
      guard let self, self.browser === b, self.target == nil else { return }
      switch state {
      case .waiting, .failed: self.status = "Check Local Network access in Settings."
      case .ready: break
      default: break
      }
    }
    b.start(queue: .main)
    if route == .automatic && !widen {
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self, weak b] in
        guard let self, let b, self.browser === b, self.macs.isEmpty, self.target == nil else {
          return
        }
        self.browse(widen: true)
      }
    }
  }
  func forget(_ id: String) {
    if target?.id == id { disconnect() }
    do {
      try Vault.remove(id)
      remembered[id] = nil
      ControlPreferences.remove(for: id)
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
  private var usbListener: NWListener?
  private var usb = false
  func connectManual(host: String, port: UInt16, id: String, code: String? = nil) {
    let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
    let cleanID = id.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleanHost.isEmpty, port > 0, let nwPort = NWEndpoint.Port(rawValue: port),
      cleanID.count == 8, cleanID.allSatisfy({ $0.isHexDigit })
    else {
      status = "Enter a valid host/IP, port, and 8-character Mac ID."
      return
    }
    let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(cleanHost), port: nwPort)
    let mac = Mac(name: "\(cleanHost) · \(cleanID)", endpoint: endpoint)
    disconnect()
    if let code, !code.isEmpty {
      pair(mac, code: code)
    } else if let secret = try? Vault.read(mac.id) {
      key = secret
      connect(mac, secret: secret, pair: false)
    } else {
      pairing = mac
    }
  }
  func enterBackground() {
    guard let mac = target, accepted, !usb else {
      if target != nil { disconnect() }
      return
    }
    backgroundMac = mac
    backgroundedAt = Date()
    disconnect()
  }
  func enterForeground() {
    if let mac = backgroundMac, let at = backgroundedAt, Date().timeIntervalSince(at) < 120,
      target == nil, let secret = try? Vault.read(mac.id)
    {
      backgroundMac = nil
      backgroundedAt = nil
      key = secret
      connect(mac, secret: secret, pair: false)
      return
    }
    backgroundMac = nil
    backgroundedAt = nil
    if target == nil { browse() }
  }
  func matchIPadDisplay(size: CGSize, highRefresh: Bool) {
    guard let stream, presented else { return }
    let w = max(640, min(2048, Int(size.width.rounded())))
    let h = max(480, min(1600, Int(size.height.rounded())))
    link?.send(.requestDisplaySize(stream, w, h, highRefresh ? 120 : 60))
  }
  func waitForUSB(_ id: String) {
    guard let name = remembered[id], let key = try? Vault.read(id) else {
      status = "Pair on the local network before using USB."
      return
    }
    let mac = Mac(
      name: name,
      endpoint: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Cable.port)!))
    guard mac.id == id else { return }
    disconnect()
    do {
      let l = try Cable.listener(key: key)
      usbListener = l
      usb = true
      target = mac
      status = "Choose Connect over USB in Glass Host on the Mac."
      l.newConnectionHandler = { [weak self, weak l] c in
        guard let self, let l, self.usbListener === l, self.link == nil else {
          c.cancel()
          return
        }
        self.usbListener = nil
        l.cancel()
        self.connect(mac, secret: key, pair: false, connection: c)
      }
      l.stateUpdateHandler = { [weak self, weak l] state in
        guard let self, let l, self.usbListener === l else { return }
        if case .failed = state { self.disconnect("USB listener unavailable.") }
      }
      l.start(queue: .main)
      DispatchQueue.main.asyncAfter(deadline: .now() + 90) { [weak self, weak l] in
        guard let self, let l, self.usbListener === l else { return }
        self.disconnect("USB connection timed out.")
      }
    } catch { disconnect("USB setup failed.") }
  }
  private func connect(_ mac: Mac, secret: Data, pair: Bool, connection: NWConnection? = nil) {
    target = mac
    status = attempts == 0 ? "Connecting…" : "Reconnecting…"
    heartbeat = now
    #if !targetEnvironment(simulator)
      VideoPass.warmUp()
    #endif
    let replacement = pair ? NetworkPolicy.key() : nil
    let params = NetworkPolicy.parameters(secret)
    if attempts == 0 {
      sessionWide = widenedSearch
    }
    route.apply(to: params, widen: sessionWide)
    let l = GlassCore.Link(connection ?? NWConnection(to: mac.endpoint, using: params))
    link = l
    timing = StageRecorder()
    l.timing = timing
    l.receivedSound = { [weak self] sound in
      self?.audio.enqueue(sound) { [weak self] in
        guard let self, self.stream == sound.stream else { return }
        self.soundProblem = true
        self.setSound(false)
      }
    }
    l.ready = { [weak self, weak l] in
      guard let self, self.link === l else { return }
      #if targetEnvironment(simulator)
        let wideColor = false
      #else
        let wideColor = UIApplication.shared.connectedScenes.contains {
          ($0 as? UIWindowScene)?.traitCollection.displayGamut == .P3
        }
      #endif
      l?.send(
        .hello(
          version: 1, host: mac.id, client: self.identity, replacement: replacement,
          split: !self.usb, wideColor: wideColor, detailed: true))
    }
    l.received = { [weak self, weak l] packet in
      guard let self, self.link === l else { return }
      if case .message(.accepted) = packet, !self.accepted {
        do {
          if let replacement { try Vault.save(replacement, as: mac.id) }
          self.remembered[mac.id] = mac.name
          UserDefaults.standard.set(self.remembered, forKey: "names")
          self.started = self.now
          self.controls = ControlPreferences.load(for: mac.id)
          self.run = UUID()
          self.log.note(.connected, run: self.run)
          self.accepted = true
          self.pauseDiscovery()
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
      if self.usb {
        self.disconnect("USB connection ended.")
        return
      }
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
      self.browse(widen: self.sessionWide)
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
    case .message(.mediaOffer(let ticket, let port, let key)):
      guard !usb, stream == nil else { return }
      link?.joinMedia(ticket, port: port, key: key, route: route, widen: sessionWide)
    case .message(.inputApplied(let id, let token)):
      guard id == stream else { return }
      if token >= MotionPacer.marker {
        pacer.accept(token)
        if pacer.wait(now: now) == 0 {
          motionTask?.cancel()
          motionTask = nil
          scheduleMotion()
        }
      } else {
        probe.didApply(token, now: now)
      }
    case .message(.inputReceipt(let id, let token, let next)):
      guard id == stream else { return }
      probe.receipt(token, fence: next, now: now)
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
      let sameView =
        display.continuesView(of: self.display) && self.control == enabled && self.hasImage
      reset(preservingView: sameView)
      if !sameView { viewID = UUID() }
      started = now
      stream = id
      self.display = display
      if display.audioActive == true && display.window == nil { audio.start(id) }
      if display.fileSharing == true && display.window == nil {
        exchange.attach(id) { [weak self] event in
          guard let self, self.presented, self.stream == id else { return }
          self.link?.send(.file(id, event))
        }
      }
      displays = all
      self.codec = codec
      control = enabled
      dimensions = "\(w) × \(h)"
      stats = dimensions
      let fps = display.profile?.frameRate ?? 60
      #if targetEnvironment(simulator)
        decoder = Decoder(codec, width: w, height: h, fps: fps)
      #else
        decoder = Decoder(codec, width: w, height: h, nativeVideo: true, fullRange: true, fps: fps)
      #endif
      sample.width = w
      sample.height = h
      sample.codec = codec
      log.note(.stream, run: run)
      beginMonitoring()
      status = "Receiving desktop…"
      lastReport = now
    case .message(.controlResult(let id, let success)):
      guard stream == id, pressControls else { return }
      controlHintTask?.cancel()
      controlHint = !success
      let task = DispatchWorkItem { [weak self] in self?.controlHint = false }
      controlHintTask = task
      DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: task)
    case .message(.apps(let id, let ticket, let choices)):
      guard stream == id, menu, appRequest == ticket, control else { return }
      applications = choices
    case .message(.file(let id, let event)):
      guard presented, id == stream, display?.fileSharing == true, display?.window == nil else {
        return
      }
      exchange.receive(event, session: id)
    case .message(.transferred(let id, let ticket, let ok, let value)):
      guard stream == id, transferRequest == ticket, menu, control, display?.textSharing == true
      else { return }
      transferring = false
      transferRequest = nil
      transferStatus = "Transfer unavailable. Check the Mac window and copied text."
      guard ok, !context.secure else { return }
      if reading {
        guard let value, TextTransfer.allowed(value) else { return }
        UIPasteboard.general.setItems(
          [["public.utf8-plain-text": value]],
          options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
        transferStatus = "Copied to this iPad for two minutes."
      } else if value == nil {
        transferStatus = "Copied to the Mac."
      }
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
    case .message(.cursor(let pos, let style)):
      cursorMoved?(pos, style)
    case .message(.menuReply(let id, let ticket, let response)):
      guard id == stream, commandRequest == ticket, menu, browsingCommands else { return }
      commandRequest = nil
      if response == .performed { closeMenu() } else { commandResult = response }
    case .message(.tick(let t)):
      sample.tickGapMS = max(sample.tickGapMS, Int((now - heartbeat) * 1000))
      stamp = t
      heartbeat = now
      link?.send(.echo(t))
    case .sound(let sound):
      guard sound.stream == stream, presented, display?.audioActive == true, display?.window == nil
      else { return }
      audio.enqueue(sound) { [weak self] in
        guard let self, self.stream == sound.stream else { return }
        self.soundProblem = true
        self.setSound(false)
      }
    case .video(let frame):
      guard stream == frame.stream, let decoder else { return }
      guard frame.number == lastFrame + 1 else {
        refreshVideo()
        return
      }
      receivedBytes += frame.bytes.count
      lastFrame = frame.number
      let receipt = now
      if let lastReceipt { timing.record(.receiveGap, receipt - lastReceipt) }
      lastReceipt = receipt
      sample.received += 1
      if frame.number > 16 { arrived[frame.number - 16] = nil }
      arrived[frame.number] = receipt
      #if !targetEnvironment(simulator)
        receivedAt[frame.number] = receipt
        if frame.number > 32 { receivedAt[frame.number - 32] = nil }
      #endif
      queue.async { [weak self] in
        do {
          let start = ProcessInfo.processInfo.systemUptime
          try decoder.decode(frame) { image in
            let done = ProcessInfo.processInfo.systemUptime
            DispatchQueue.main.async {
              guard let self, self.stream == frame.stream else { return }
              guard let image else {
                self.refreshVideo()
                return
              }
              self.timing.record(.decodeWait, start - receipt)
              self.timing.record(.decode, done - start)
              self.timing.record(.decodeToMain, self.now - done)
              self.decodeTime.add(seconds: done - start)
              self.readyTime.add(seconds: self.now - receipt)
              self.count += 1
              // Keep every decoder reference and receipt, but avoid
              // filling the display queue with old frames after a pause.
              if self.presented { self.link?.send(.ack(frame.stream, frame.number)) }
              guard
                self.catchUp.shouldShow(
                  frame.number, newest: self.lastFrame,
                  now: self.now, fps: self.display?.profile?.frameRate ?? 60)
              else {
                self.arrived[frame.number] = nil
                self.receivedAt[frame.number] = nil
                self.timing.detail.staleDraws = (self.timing.detail.staleDraws ?? 0) + 1
                return
              }
              if let paint = self.paint {
                paint(image, frame.number)
              } else {
                self.first = (image, frame.number)
                if !self.hasImage { self.hasImage = true }
              }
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
    log.note(.recovery, run: run)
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
  func didPresent(_ id: UUID, _ n: UInt64, lag: Double) {
    guard stream == id, let start = receivedAt.removeValue(forKey: n) else { return }
    let time = now - lag
    if let lastVisible { timing.record(.visibleGap, time - lastVisible) }
    lastVisible = time
    timing.detail.presented += 1
    timing.record(.receiveToVisible, time - start)
    visibleTime.add(seconds: time - start)
    probe.visible(n, now: time)
  }
  func didDraw(_ id: UUID, _ n: UInt64) {
    guard stream == id else { return }
    if let start = arrived.removeValue(forKey: n) { drawTime.add(seconds: now - start) }
    rendered.rendered(n)
    guard !presented else { return }
    presented = true
    sample.startMS = Int((now - started) * 1000)
    log.note(.presented, run: run)
    attempts = 0
    link?.send(.ack(id, n))
  }
  private var motion = MotionBuffer()
  private var pacer = MotionPacer()
  private var motionTask: DispatchWorkItem?
  private func scheduleMotion() {
    guard motion.pending != nil, let stream else { return }
    let time = now
    let credit = pacer.wait(now: time)
    let delay = max(credit, 1.0 / 120 - (time - lastMotion))
    if delay <= 0 {
      flushMotion()
    } else if motionTask == nil {
      if credit > 0 { timing.detail.motionThrottled = (timing.detail.motionThrottled ?? 0) + 1 }
      let task = DispatchWorkItem { [weak self] in
        guard let self, self.stream == stream else { return }
        self.motionTask = nil
        self.scheduleMotion()
      }
      motionTask = task
      DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: task)
    }
  }
  private var lastMotion = -Double.infinity
  private func flushMotion() {
    motionTask?.cancel()
    motionTask = nil
    if let event = motion.take() {
      lastMotion = now
      _ = transmit(event)
    }
  }
  @discardableResult
  func send(_ event: GlassCore.Input) -> Bool {
    guard presented, control, stream != nil, stamp > 0, now - heartbeat < 0.75 else {
      _ = motion.take()
      return false
    }
    if MotionBuffer.isMotion(event) {
      let hadPending = motion.pending != nil
      if let prior = motion.push(event) {
        _ = transmit(prior)
      } else if hadPending {
        timing.detail.motionMerged = (timing.detail.motionMerged ?? 0) + 1
      }
      scheduleMotion()
      return true
    }
    // Never defer keyboard, pen or button transitions behind a motion timer.
    if case .release = event {
      motionTask?.cancel()
      motionTask = nil
      _ = motion.take()
    } else {
      flushMotion()
    }
    return transmit(event)
  }
  private func transmit(_ event: GlassCore.Input) -> Bool {
    guard let link, let stream, presented, control, stamp > 0, now - heartbeat < 0.75 else {
      return false
    }
    if case .release = event {
      link.send(.input(stream, stamp, event))
    } else if display?.lowLatency == true, let tag = probe.begin(now: now) {
      link.send(.inputSample(stream, stamp, event, tag))
    } else if display?.motionReceipts == true, MotionBuffer.isMotion(event),
      let tag = pacer.sent(now: now)
    {
      link.send(.inputSample(stream, stamp, event, tag))
    } else {
      link.send(.input(stream, stamp, event))
    }
    return true
  }
  func release() {
    send(.release)
    resetInput?()
  }
  func showMenu(commands: Bool = false) {
    guard presented, stream != nil, !menu, markup == nil else { return }
    release()
    panel = commands ? .commands : .settings
    log.note(.settingsOpened, run: run)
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
  private var canAct: Bool {
    menu && control && presented && !context.secure && stamp > 0 && now - heartbeat < 0.75
  }
  func clearSessionActions() {
    applications = nil
    appRequest = nil
    transferRequest = nil
    transferStatus = ""
    transferring = false
  }
  func loadApps() {
    guard let stream, canAct else {
      applications = []
      return
    }
    let ticket = UUID()
    applications = nil
    appRequest = ticket
    link?.send(.listApps(stream, stamp, ticket))
    DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
      guard let self, self.appRequest == ticket, self.applications == nil else { return }
      self.appRequest = nil
      self.applications = []
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 26) { [weak self] in
      guard let self, self.appRequest == ticket else { return }
      self.appRequest = nil
      self.applications = []
    }
  }
  func activate(_ app: MacAppChoice) {
    guard let stream, canAct, applications?.contains(app) == true else { return }
    link?.send(.activate(stream, stamp, app.id))
    closeMenu()
  }
  func shortcut(_ action: MacShortcut, window: UUID) {
    guard let stream, canAct, context.window == window else { return }
    link?.send(.shortcut(stream, stamp, window, action))
    closeMenu()
  }
  func transfer(_ text: String?, session: UUID) {
    guard let stream, stream == session, canAct, display?.textSharing == true, !transferring
    else { return }
    if let text, !TextTransfer.allowed(text) {
      transferStatus = "Use plain text up to 8 KB."
      return
    }
    let request = UUID()
    transferRequest = request
    reading = text == nil
    transferring = true
    transferStatus = "Transferring…"
    link?.send(.transfer(stream, stamp, request, text))
    DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
      guard let self, self.transferRequest == request else { return }
      self.transferRequest = nil
      self.transferring = false
      self.transferStatus = "No confirmation. Check the destination."
    }
  }
  func profile(_ profile: StreamProfile) {
    guard let stream, presented, let current = display?.profile, profile != current else { return }
    release()
    reset()
    started = now
    status = "Changing quality…"
    link?.send(.profile(stream, profile))
  }
  func refitWindow() {
    guard let stream, let window = display?.window, window.id == expectedWindow,
      display?.canRefit == true, presented
    else { return }
    reset()
    started = now
    status = "Fitting resized window…"
    link?.send(.refitWindow(stream, window.id))
  }
  func reveal() {
    guard let stream, presented, let window = display?.window, display?.canReveal == true,
      stamp > 0, now - heartbeat < 0.75
    else { return }
    let t = stamp
    expectedWindow = nil
    reset()
    started = now
    status = "Returning to the desktop…"
    link?.send(.reveal(stream, t, window.id))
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
  private func reset(preservingView: Bool = false) {
    checkTimer?.invalidate()
    checkTimer = nil
    if stream != nil && now - lastReport > 0.2 { report(now) }
    sample = PerformanceSample()
    decodeTime = Timings()
    drawTime = Timings()
    readyTime = Timings()
    arrived.removeAll()
    receivedAt.removeAll()
    visibleTime = Timings()
    motion = MotionBuffer()
    motionTask?.cancel()
    motionTask = nil
    pacer = MotionPacer()
    lastMotion = -Double.infinity
    catchUp = PresentationFilter()
    lastReceipt = nil
    lastVisible = nil
    _ = timing.drain()
    probe = InteractionProbe(diagnostics: timing)
    audio.stop()
    exchange.detach()
    if !preservingView {
      resetInput?()
      paint = nil
      snapshot = nil
      resetInput = nil
      cursorMoved = nil
      closeMenu()
      clearWindows()
      markup = nil
      hasImage = false
      mode = .fit
    }
    stream = nil
    display = nil
    pressControls = false
    controlHint = false
    context = .init()
    decoder = nil
    presented = false
    stamp = 0
    first = nil
    lastFrame = 0
    rendered = FrameCounter()
    receivedBytes = 0
    count = 0
  }
  func disconnect(_ reason: String = "") {
    if accepted { log.note(.disconnected, run: run) }
    usbListener?.cancel()
    usbListener = nil
    usb = false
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
    soundProblem = false
    accepted = false
    if browser == nil { browse() }
    status = reason
    old?.write(.message(.end("Disconnected"))) { old?.close() }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { old?.close() }
  }
}
