import AppKit
import Combine
import GlassCore
import Network
import ScreenCaptureKit
import ServiceManagement

final class Host: ObservableObject {
  @Published var status = "Starting"
  @Published private(set) var listenPort: UInt16?
  @Published var code: String?
  @Published var trusted: String?
  @Published var sharing = false
  @Published var paused = false
  @Published var recording = CGPreflightScreenCaptureAccess()
  @Published var accessibility = AXIsProcessTrusted()
  @Published private(set) var filesReady = false
  let exchange = FileExchange()
  @Published var allowSound = false {
    didSet {
      if !allowSound { soundOn = false }
      if sharing, oldValue != allowSound { restart() }
    }
  }
  @Published private(set) var soundOn = false
  @Published var shareFiles = false {
    didSet { if sharing, oldValue != shareFiles { restart() } }
  }
  @Published var shareText = false {
    didSet { if sharing, oldValue != shareText { restart() } }
  }
  @Published var control = UserDefaults.standard.bool(forKey: "control") {
    didSet {
      UserDefaults.standard.set(control, forKey: "control")
      if !control && shareText { shareText = false } else if sharing { restart() }
    }
  }
  private let workspace = MacWorkspace()
  @Published var approvedLaunches: Set<Launchable> = [] {
    didSet { if sharing && oldValue != approvedLaunches { restart() } }
  }
  @Published var sharePreviews = false {
    didSet { if sharing && oldValue != sharePreviews { restart() } }
  }
  @Published var allowWindows = UserDefaults.standard.bool(forKey: "allowWindows") {
    didSet {
      UserDefaults.standard.set(allowWindows, forKey: "allowWindows")
      if !allowWindows && source != nil {
        end("Window sharing stopped")
      } else if sharing {
        restart()
      }
    }
  }
  @Published var allowNearby = UserDefaults.standard.bool(forKey: "allowNearby") {
    didSet {
      UserDefaults.standard.set(allowNearby, forKey: "allowNearby")
      if !sharing && !paused && !locked && code == nil, let key = try? Vault.read("iPad") {
        listen(key)
      }
    }
  }
  @Published var launchAtLogin: Bool = (SMAppService.mainApp.status == .enabled) {
    didSet {
      guard oldValue != launchAtLogin else { return }
      do {
        if launchAtLogin {
          try SMAppService.mainApp.register()
        } else {
          try SMAppService.mainApp.unregister()
        }
      } catch {
        launchAtLogin = (SMAppService.mainApp.status == .enabled)
      }
    }
  }
  @Published var selected = CGMainDisplayID()
  @Published private(set) var space: GlassSpace?
  @Published var experimental120 = false
  private var matchedSpace = false
  func createSpace(
    width: UInt32 = 1210, height: UInt32 = 834, hz: UInt32? = nil, autoRemove: Bool = false
  ) {
    guard !locked, sessionUnlocked else { return }
    let freq = hz ?? (experimental120 ? 120 : 60)
    if space != nil { removeSpace() }
    guard let newSpace = GlassSpace(width: width, height: height, frequency: freq) else {
      status = "Extended display unavailable on this Mac."
      return
    }
    space = newSpace
    matchedSpace = autoRemove
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self, weak newSpace] in
      guard let self, let newSpace, self.space === newSpace else { return }
      self.refreshScreens()
      guard let screen = self.screens.first(where: { $0.id == newSpace.screenID }),
        CGDisplayIsInMirrorSet(screen.id) == 0
      else {
        self.removeSpace()
        self.status = "Couldn’t create a separate desktop."
        return
      }
      self.selected = screen.id
      if self.sharing {
        self.source = nil
        if screen.supportsHighRefresh {
          self.profile = .highRefresh
          self.budget = WriteBudget()
          self.quality = Quality(
            constrained: ProcessInfo.processInfo.physicalMemory <= 8 << 30, profile: .highRefresh)
        }
        self.restart()
      } else {
        self.status = "Extended desktop · " + String(screen.refreshHz ?? 0) + " Hz reported"
      }
    }
  }
  func removeSpace() {
    let removedID = space?.screenID
    matchedSpace = false
    if let removedID, selected == removedID {
      if sharing { end("Extended display closed") }
      selected = CGMainDisplayID()
    }
    space = nil
    refreshScreens()
    if removedID != nil {
      let main = CGDisplayBounds(CGMainDisplayID())
      CGAssociateMouseAndMouseCursorPosition(1)
      CGWarpMouseCursorPosition(CGPoint(x: main.midX, y: main.midY))
    }
  }
  private struct WindowSource {
    let choice: WindowOption
    let windowID: CGWindowID
    let owner: pid_t
    func matches(_ w: SCWindow) -> Bool {
      w.windowID == windowID && w.owningApplication?.processID == owner && w.windowLayer == 0
    }
  }
  private var source: WindowSource?
  private var catalog = WindowCatalog<WindowSource>()
  private var listingWindows = false
  private var capturedWindowSize: CGSize?
  private var pressingControl = false
  private var recovery = VideoRecovery()
  private var stallRecovery = VideoRecovery()
  @Published var screens: [Display] = []
  private var listener: NWListener?
  private var link: Link?
  private var capture: Capture?
  private var gate = StreamGuard()
  private var applications = ApplicationList<NSRunningApplication>()
  private var profile: StreamProfile = .automatic
  private var quality = Quality(constrained: ProcessInfo.processInfo.physicalMemory <= 8 << 30)
  private var codec: Codec = .h264
  private var ticks = [Double]()
  private var lastEcho: Double = 0
  private var lastContext = Context()
  private var expires: Double = 0
  var pairingSeconds: Int { max(0, Int(ceil(expires - now))) }
  private var timer: Timer?
  private let input = InputRouter()
  private let log = SessionLog()
  private var run = UUID()
  private var timing = StageRecorder()
  private var detailed = false
  private var streamingActivity: NSObjectProtocol?
  private var streamSequence = 0
  private var encodeTime = Timings(), ackTime = Timings(), axTime = Timings()
  private var modern = false, negotiating = false, wideColor = false
  private var mediaDelay = 0.0, mediaUpdated = 0.0
  private var inputTime = Timings(), writeTime = Timings()
  private var writing = Set<UInt64>()
  private var sentAt = [UInt64: Double]()
  private var replaced = 0, worstStall = 0
  private var lastBeat = 0.0, lastReport = 0.0, lastPeerReport = 0.0
  private var budget = WriteBudget()
  private var requestedRate: Int { quality.rate }
  private var rate: Int { budget.target(requestedRate) }

  private func observeWrite(_ duration: Double) {
    let prior = rate
    budget.observe(seconds: duration, now: now, requested: requestedRate, fps: profile.frameRate)
    guard rate != prior else { return }
    if rate < prior {
      timing.detail.rateCuts = (timing.detail.rateCuts ?? 0) + 1
    } else {
      timing.detail.rateRecoveries = (timing.detail.rateRecoveries ?? 0) + 1
    }
    capture?.setRate(rate)
  }
  private var focusRequest = 0
  private let appMenus = AppMenus()
  private var locked = false
  private var displaysAsleep = false
  private var cursorTimer: Timer?
  private var keepAliveTimer: Timer?
  private var lastVideoSent = 0.0
  private var lastCursorPoint: CGPoint?
  private var lastCursorStyle: CursorStyle = .arrow
  private var current: Display? { screens.first { $0.id == selected } }
  private var now: Double { ProcessInfo.processInfo.systemUptime }
  private var canControl: Bool { source == nil && control && accessibility && !locked }
  let hostID: String
  var displayName: String { String(HostName.value.prefix(30)) }
  var name: String { displayName + " · " + hostID }
  init() {
    hostID = UserDefaults.standard.string(forKey: "host") ?? String(UUID().uuidString.prefix(8))
    UserDefaults.standard.set(hostID, forKey: "host")
    refreshScreens()
    let center = NSWorkspace.shared.notificationCenter
    for event in [
      NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
    ] {
      center.addObserver(forName: event, object: nil, queue: .main) { [weak self] _ in
        self?.displaysAsleep = true
        self?.lock()
      }
    }
    center.addObserver(
      forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in self?.lock() }
    for event in [
      NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
    ] {
      center.addObserver(forName: event, object: nil, queue: .main) { [weak self] _ in
        self?.displaysAsleep = false
        self?.unlock()
      }
    }
    center.addObserver(
      forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in self?.unlock() }
    DistributedNotificationCenter.default().addObserver(
      forName: NSNotification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
    ) { [weak self] _ in self?.lock() }
    DistributedNotificationCenter.default().addObserver(
      forName: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main
    ) { [weak self] _ in self?.unlock() }
    NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
    ) { [weak self] _ in
      guard let self else { return }
      let prior = self.selected
      self.refreshScreens()
      if self.sharing {
        if prior != self.selected
          || (self.space?.screenID == prior && CGDisplayIsInMirrorSet(prior) != 0)
        {
          self.end("Selected display disconnected or began mirroring.")
        } else {
          self.restart()
        }
      }
    }
    NotificationCenter.default.addObserver(
      forName: NSApplication.willTerminateNotification, object: nil, queue: .main
    ) { [weak self] _ in self?.stop() }
    resume()
    let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.heartbeat() }
    RunLoop.main.add(t, forMode: .common)
    timer = t
  }
  private func refreshScreens() {
    screens = NSScreen.screens.compactMap { s in
      guard let id = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 else {
        return nil
      }
      var info = Display(id, s.localizedName, CGDisplayBounds(id))
      let rate = CGDisplayCopyDisplayMode(id)?.refreshRate ?? 0
      info.refreshHz = rate.isFinite && rate > 0 && rate < 1000 ? Int(rate.rounded()) : 0
      return info
    }
    if current == nil { selected = CGMainDisplayID() }
  }
  private var sessionUnlocked: Bool {
    guard let info = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
    return info["CGSSessionScreenIsLocked"] as? Bool != true
      && info[kCGSessionOnConsoleKey as String] as? Bool == true
  }
  private func lock() {
    locked = true
    cancelListener()
    code = nil
    end("Mac locked or asleep")
  }
  private func unlock() {
    if !displaysAsleep && sessionUnlocked {
      locked = false
      if !paused { resume() }
    }
  }
  func permissions() {
    recording = CGPreflightScreenCaptureAccess()
    accessibility = AXIsProcessTrusted()
  }
  func resume() {
    paused = false
    permissions()
    do {
      guard let key = try Vault.read("iPad") else {
        trusted = nil
        status = "Ready to pair"
        return
      }
      trusted = UserDefaults.standard.string(forKey: "peer") ?? "iPad"
      listen(key)
    } catch { status = "Couldn’t read Keychain" }
  }
  func pair() {
    guard trusted == nil, !sharing, !locked, sessionUnlocked else { return }
    paused = false
    let value = NetworkPolicy.key().prefix(16).map { String(format: "%02x", $0) }.joined()
    expires = now + 120
    code = value
    listen(NetworkPolicy.bootstrap(value)!)
  }
  func forget() {
    stop()
    do {
      try Vault.remove("iPad")
      UserDefaults.standard.removeObject(forKey: "peer")
      trusted = nil
      status = "Ready to pair"
    } catch { status = "Couldn’t remove iPad from Keychain" }
  }
  func stop() {
    paused = true
    cancelListener()
    code = nil
    end("Sharing stopped")
    if space != nil { removeSpace() }
  }
  private func cancelListener() {
    listener?.cancel()
    listener = nil
    listenPort = nil
  }
  private func listen(_ key: Data) {
    cancelListener()
    guard !locked, !paused else { return }
    do {
      // Keep AWDL off by default on infrastructure Wi-Fi to avoid periodic
      // 100 ms off-channel radio stalls.
      let l = try NWListener(using: NetworkPolicy.parameters(key, nearby: allowNearby))
      listener = l
      l.service = .init(name: name, type: NetworkPolicy.service)
      l.stateUpdateHandler = { [weak self, weak l] state in
        guard let self, let l, self.listener === l else { return }
        switch state {
        case .ready:
          self.listenPort = l.port?.rawValue
          if !self.sharing { self.status = self.code == nil ? "Available" : "Scan on iPad" }
        case .waiting:
          self.status = "Check Local Network access"
        case .failed:
          self.status = "Check Local Network access"
          DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self, weak l] in
            guard let self, let l, self.listener === l, !self.locked, !self.paused else { return }
            self.listen(key)
          }
        default: break
        }
      }
      l.newConnectionHandler = { [weak self, weak l] c in
        guard let self, let l, self.listener === l, self.link == nil, self.sessionUnlocked,
          !self.locked, !self.paused
        else {
          c.cancel()
          return
        }
        guard self.bridge == nil else {
          c.cancel()
          return
        }
        self.attach(c)
      }
      l.start(queue: .main)
    } catch { status = "Cannot advertise this Mac" }
  }
  @Published private(set) var bridge: CableBridge?
  func connectUSB() {
    guard trusted != nil, !locked, !paused, sessionUnlocked, link == nil, bridge == nil,
      let key = try? Vault.read("iPad")
    else { return }
    let cable = CableBridge()
    bridge = cable
    status = "Looking for the paired iPad on USB…"
    cable.ready = { [weak self, weak cable] port in
      guard let self, let cable, self.bridge === cable, self.sessionUnlocked, !self.paused,
        !self.locked,
        self.link == nil
      else {
        cable?.stop()
        return
      }
      self.attach(
        NWConnection(
          host: "127.0.0.1", port: port, using: NetworkPolicy.parameters(key, nearby: false)))
    }
    cable.failed = { [weak self, weak cable] reason in
      guard let self, let cable, self.bridge === cable else { return }
      self.link?.close()
      self.bridge = nil
      self.status = reason
    }
    cable.start()
  }
  func cancelUSB() {
    guard bridge != nil else { return }
    end("USB connection cancelled")
  }
  private func attach(_ c: NWConnection) {
    let link = Link(c)
    timing = StageRecorder()
    link.timing = timing
    self.link = link
    self.lastEcho = self.now
    link.closed = { [weak self, weak link] in
      guard let self, self.link === link else { return }
      self.cleanup()
      self.status = self.code == nil ? "Available" : "Scan on iPad"
    }
    link.received = { [weak self, weak link] packet in
      guard let self, self.link === link, case .message(let m) = packet else {
        link?.close()
        return
      }
      self.receive(m)
    }
    link.start()
  }
  private func receive(_ msg: Message) {
    // Frame receipts have no authority to inject input. Keep the session
    // check on heartbeat and every control action, off the per-frame path.
    let arrival = now
    let receipt: Bool
    switch msg {
    case .ack, .performance: receipt = sharing
    default: receipt = false
    }
    guard !locked, !paused, receipt || sessionUnlocked else {
      lock()
      return
    }
    if !sharing {
      guard case .hello(1, let host, let client, let key, let split, let p3, let trace) = msg,
        host == hostID
      else {
        link?.close()
        return
      }
      if code != nil {
        guard now < expires, let key, key.count == 32 else {
          link?.close()
          return
        }
        do { try Vault.save(key, as: "iPad") } catch {
          end("Keychain error")
          return
        }
        trusted = client.uuidString
        UserDefaults.standard.set(client.uuidString, forKey: "peer")
        code = nil
        listen(key)
      } else if key != nil || client.uuidString != trusted {
        link?.close()
        return
      }
      link?.send(.accepted)
      permissions()
      guard recording else {
        end("Allow Screen Recording on the Mac")
        return
      }
      sharing = true
      streamingActivity = ProcessInfo.processInfo.beginActivity(
        options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
        reason: "Send live video and interactive input")
      // Stop advertising while the only trusted seat is in use.
      listener?.service = nil
      status = "Sharing with iPad"
      lastEcho = now
      run = UUID()
      log.note(.connected, run: run)
      lastBeat = now
      lastReport = now
      lastPeerReport = 0
      codec = .hevc
      profile = .automatic
      budget = WriteBudget()
      quality = Quality(constrained: ProcessInfo.processInfo.physicalMemory <= 8 << 30)
      modern = split != nil
      detailed = modern && trace == true
      streamSequence = 0
      wideColor = modern && p3 == true
      if split == true, bridge == nil, let link {
        negotiating = true
        link.offerMedia(nearby: allowNearby) { [weak self, weak link] in
          guard let self, let link, self.link === link, self.sharing else { return }
          self.negotiating = false
          self.restart()
        }
      } else {
        restart()
      }
      startCursorSync()
      startKeepAlive()
      return
    }
    switch msg {
    case .echo(let t):
      guard let index = ticks.firstIndex(of: t) else { return }
      ticks.removeFirst(index + 1)
      lastEcho = t
      // Changing the stream identity tears down the active file exchange.
      // Finish or discard the file before sampling for another quality tier.
      let delay = (now - t) * 1000
      timing.record(.heartbeat, delay / 1000)
      if gate.presented && exchange.phase == .idle {
        let previous = rate
        if quality.sample(milliseconds: delay, mediaMS: now - mediaUpdated < 0.65 ? mediaDelay : 0)
        {
          restart()
        } else if previous != rate {
          capture?.setRate(rate)
        }
      }
      if now - lastReport >= 1 {
        var entry = SessionLog.Entry(run: run)
        link?.sampleTransport()
        var detail = timing.drain()
        detail.intervalMS = Int((now - lastReport) * 1000)
        detail.stream = streamSequence
        detail.profile = profile
        detail.fps = profile.frameRate
        detail.wideColor = wideColor
        detail.thermal = ProcessInfo.processInfo.thermalState.rawValue
        detail.path = bridge == nil ? link?.diagnosticPath : .usb
        entry.detail = detail
        entry.roundTripMS = Int(delay.rounded())
        entry.encodeP95 = encodeTime.p95()
        entry.ackP95 = ackTime.p95()
        entry.writeP95 = writeTime.sampledP95()
        entry.inputWorkP95 = inputTime.sampledP95()
        entry.split = link?.split
        entry.axP95 = axTime.p95()
        entry.targetKbps = rate / 1000
        entry.hostStallMS = worstStall
        entry.replaced = replaced
        log.write(entry)
        replaced = 0
        worstStall = 0
        lastReport = now
      }
    case .performance(let id, let sample):
      guard gate.id == id, now - lastPeerReport >= 0.5 else { return }
      lastPeerReport = now
      var entry = SessionLog.Entry(run: run)
      entry.ipad = sample
      log.write(entry)
    case .ack(let id, let n):
      guard gate.id == id, let start = sentAt[n] else { return }
      if !gate.presented && exchange.session == id { filesReady = true }
      let time = now
      if !gate.presented {
        log.note(.presented, run: run)
        ticks.append(time)
        link?.send(.tick(time))
      } else {
        let ms = (time - start) * 1000
        mediaDelay = time - mediaUpdated > 0.65 ? ms : 0.8 * mediaDelay + 0.2 * ms
        mediaUpdated = time
      }
      timing.record(.videoAck, time - start)
      ackTime.add(seconds: time - start)
      for k in sentAt.keys where k <= n { sentAt[k] = nil }
      gate.confirm(id)
      capture?.ack(n)
    case .audioEnabled(let id, let requested):
      guard gate.id == id, gate.presented, source == nil, allowSound, soundOn != requested else {
        return
      }
      soundOn = requested
      restart()
    case .profile(let id, let next):
      guard gate.id == id, gate.presented, profile != next else { return }
      if next == .highRefresh && (source != nil || current?.supportsHighRefresh != true) {
        restart()
        return
      }
      profile = next
      budget = WriteBudget()
      quality = Quality(
        constrained: ProcessInfo.processInfo.physicalMemory <= 8 << 30, profile: next)
      restart()
    case .listWorkspace(let id, let t, let ticket):
      guard permitted(id, t), let screen = current, !lastContext.secure else { return }
      workspace.list(id, ticket: ticket, screen: screen.bounds, windows: allowWindows,
        allowed: approvedLaunches, valid: { [weak self] in self?.workspaceReady(id) == true },
        send: { [weak self] in self?.link?.send($0) })
    case .previewWorkspace(let id, let t, let ticket, let ids):
      guard permitted(id, t), allowWindows, sharePreviews, !lastContext.secure else { return }
      workspace.thumbnails(id, ticket: ticket, ids: ids, valid: { [weak self] in
        guard let self else { return false }
        return self.sharePreviews && self.allowWindows && self.workspaceReady(id)
      }, send: { [weak self] in self?.link?.send($0) })
    case .focusWorkspace(let id, let t, let ticket, let choice):
      switchWorkspace(id, t, ticket, choice)
    case .pairWorkspace(let id, let t, let ticket, let pair):
      switchWorkspace(id, t, ticket, pair.left, pair: pair)
    case .listApps(let id, let t, let ticket):
      guard permitted(id, t) else { return }
      let entries = NSWorkspace.shared.runningApplications.compactMap {
        app -> (String, NSRunningApplication)? in
        guard app.activationPolicy == .regular, !app.isTerminated, let name = app.localizedName
        else { return nil }
        return (name, app)
      }.sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }
      link?.send(.apps(id, ticket, applications.list(entries, stream: id, now: now)))
    case .activate(let id, let t, let choice):
      guard permitted(id, t), let app = applications.select(choice, stream: id, now: now),
        !app.isTerminated, app.activationPolicy == .regular
      else { return }
      appMenus.invalidate()
      input.release()
      _ = app.activate(options: [])
    case .shortcut(let id, let t, let window, let shortcut):
      guard permitted(id, t), let screen = current else { return }
      let context = input.ax.snapshot(screen.bounds)
      guard context.window == window, !context.secure, permitted(id, t) else { return }
      appMenus.invalidate()
      input.release()
      for key in shortcut.keys { input.apply(.key(key, true), screen: screen.bounds) }
      for key in shortcut.keys.reversed() { input.apply(.key(key, false), screen: screen.bounds) }
    case .file(let stream, let event):
      guard sharing, gate.id == stream, gate.presented, source == nil, shareFiles else { return }
      exchange.receive(event, session: stream)
    case .transfer(let id, let t, let ticket, let incoming):
      let result = transfer(id, t, incoming)
      if gate.id == id { link?.send(.transferred(id, ticket, result.0, result.1)) }
    case .reveal(let id, let t, let choice):
      guard gate.id == id, let target = source, target.choice.id == choice else { return }
      Task { @MainActor [weak self] in
        let content = try? await SCShareableContent.excludingDesktopWindows(
          true, onScreenWindowsOnly: true)
        guard let self, self.gate.id == id else { return }
        func valid() -> Bool {
          self.sharing && self.allowWindows && self.control && self.sessionUnlocked
            && self.gate.allows(id, stamp: t, now: self.now) && AXIsProcessTrusted()
        }
        guard valid(), let item = content?.windows.first(where: target.matches),
          item.isOnScreen, self.current?.bounds.intersects(item.frame) == true,
          let title = item.title, String(title.prefix(140)) == target.choice.title,
          self.input.ax.raise(owner: target.owner, title: title, frame: item.frame, valid: valid)
        else {
          return
        }
        self.source = nil
        self.restart()
      }
    case .requestMenu(let id, let t, let request, let action):
      func respond(_ response: MenuResponse) {
        guard self.sharing, self.gate.id == id else { return }
        self.link?.send(.menuReply(id, request, response))
      }
      guard canControl, gate.allows(id, stamp: t, now: now),
        let display = current, display.bounds == CGDisplayBounds(selected),
        let front = NSWorkspace.shared.frontmostApplication
      else {
        respond(.unavailable)
        return
      }
      input.release()
      let context = input.ax.snapshot(display.bounds)
      guard !context.secure, context.application != nil else {
        respond(.unavailable)
        return
      }
      appMenus.request(
        action, stream: id, app: front, window: context.window,
        valid: { [weak self] executing in
          guard let self, self.sharing, self.sessionUnlocked, self.canControl,
            self.gate.id == id, self.gate.presented, self.now - self.lastEcho < 0.9,
            display.bounds == CGDisplayBounds(self.selected),
            AXIsProcessTrusted()
          else { return false }
          let fresh = self.input.ax.snapshot(display.bounds)
          return (!executing || self.gate.allows(id, stamp: t, now: self.now))
            && !fresh.secure && fresh.window == context.window && fresh.field == context.field
            && fresh.application == context.application
        }, reply: respond)
    case .input(let id, let t, let event), .inputSample(let id, let t, let event, _):
      let began = now
      timing.record(.inputGuard, began - arrival)
      guard canControl, gate.allows(id, stamp: t, now: now), let screen = current,
        screen.bounds == CGDisplayBounds(selected)
      else {
        input.release()
        return
      }
      appMenus.invalidate()
      input.apply(event, screen: screen.bounds)
      let applied = now
      timing.record(.inputWork, applied - began)
      inputTime.add(seconds: applied - began)
      if modern, case .inputSample(_, _, _, let token) = msg {
        if detailed { link?.send(.inputApplied(id, token)) }
        if token >= MotionPacer.marker { return }
        let requested = now
        capture?.fence { [weak self] next in
          let fenced = ProcessInfo.processInfo.systemUptime
          DispatchQueue.main.async {
            guard let self, self.gate.id == id else { return }
            self.timing.record(.captureFence, fenced - requested)
            self.timing.record(.fenceToMain, self.now - fenced)
            self.link?.send(.inputReceipt(id, token, next))
          }
        }
      }
      switch event {
      case .tap, .pointer(_, .up, _, _):
        focusRequest &+= 1
        let ticket = focusRequest
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
          guard let self, self.gate.id == id, self.focusRequest == ticket else { return }
          self.pollFocus()
        }
      default: break
      }
    case .pressControl(let id, let t, let token, let point):
      guard !pressingControl, gate.allows(id, stamp: t, now: now), let source,
        source.choice.id == token,
        let size = capturedWindowSize, CGRect(origin: .zero, size: size).contains(point),
        control, accessibility, allowWindows
      else { return }
      pressingControl = true
      Task { @MainActor [weak self] in
        let content = try? await SCShareableContent.excludingDesktopWindows(
          true, onScreenWindowsOnly: true)
        guard let self, self.gate.id == id else { return }
        var pressed = false
        defer {
          self.pressingControl = false
          self.link?.send(.controlResult(id, pressed))
        }
        func valid() -> Bool {
          self.sharing && self.allowWindows && self.control && self.sessionUnlocked
            && self.gate.allows(id, stamp: t, now: self.now) && self.source?.choice.id == token
        }
        guard valid(), let w = content?.windows.first(where: source.matches), w.isOnScreen,
          w.frame.size == size, let title = w.title,
          String(title.prefix(140)) == source.choice.title
        else { return }
        let position = CGPoint(x: w.frame.minX + point.x, y: w.frame.minY + point.y)
        guard self.current?.bounds.contains(position) == true else { return }
        pressed = self.input.ax.pressControl(
          owner: source.owner, title: title, frame: w.frame, point: position, valid: valid)
      }
    case .refitWindow(let stream, let window):
      guard gate.id == stream, gate.presented, allowWindows, source?.choice.id == window else {
        return
      }
      // Resolve the same process and window again, updating the encoded
      // dimensions from its current geometry without returning to desktop.
      restart()
    case .refreshVideo(let stream):
      guard gate.id == stream else { return }
      log.note(.recovery, run: run)
      guard recovery.request(now: now) else {
        end("Video recovery failed.")
        return
      }
      restart()
    case .listWindows(let stream, let token):
      guard allowWindows, gate.presented, gate.id == stream, !listingWindows else { return }
      listingWindows = true
      Task { @MainActor [weak self] in
        let content = try? await SCShareableContent.excludingDesktopWindows(
          true, onScreenWindowsOnly: true)
        guard let self, self.gate.id == stream else { return }
        defer { self.listingWindows = false }
        guard self.sharing, self.sessionUnlocked, self.allowWindows, let screen = self.current
        else { return }
        let list = (content?.windows ?? []).compactMap { w -> (WindowOption, WindowSource)? in
          guard let owner = w.owningApplication, owner.processID != getpid(), w.windowLayer == 0,
            w.isOnScreen, screen.bounds.intersects(w.frame), !owner.applicationName.isEmpty,
            WindowResolution(size: w.frame.size, limit: self.quality.width) != nil
          else { return nil }
          let option = WindowOption(application: owner.applicationName, title: w.title ?? "")
          return (
            option, WindowSource(choice: option, windowID: w.windowID, owner: owner.processID)
          )
        }
        let result = self.catalog.replace(list, for: stream, now: self.now)
        self.link?.send(.windows(stream, token, result))
      }
    case .watchWindow(let stream, let token):
      guard allowWindows, gate.presented, gate.id == stream,
        let choice = catalog.take(token, for: stream, now: now)
      else {
        return
      }
      soundOn = false
      source = choice
      restart()
    case .requestDisplaySize(let stream, let width, let height, let hz):
      guard gate.id == stream, gate.presented, GlassSpace.isSupported(),
        (640...2048).contains(width), (480...1600).contains(height)
      else { return }
      createSpace(
        width: UInt32(width), height: UInt32(height), hz: hz >= 119 ? 120 : 60, autoRemove: true)
    case .select(let id, let requested):
      guard screens.contains(where: { $0.id == id }) else { return }
      source = nil
      selected = id
      codec = requested
      restart()
    case .end: link?.close()
    default: link?.close()
    }
  }
  private func switchWorkspace(_ id: UUID, _ stamp: Double, _ ticket: UUID, _ choice: UUID,
                               pair: WindowPair? = nil) {
    guard workspaceReady(id), permitted(id, stamp), let screen = current,
      pair == nil || allowWindows, !input.ax.snapshot(screen.bounds).secure
    else {
      if sharing, gate.id == id { link?.send(.workspaceResult(id, ticket, false)) }
      return
    }
    input.release()
    appMenus.invalidate()
    workspace.focus(id, ticket: ticket, id: choice, screen: screen.bounds,
      allowed: approvedLaunches, pair: pair, accessibility: input.ax, valid: { [weak self] in
        guard let self else { return false }
        return self.permitted(id, stamp) && self.workspaceReady(id) && (pair == nil || self.allowWindows)
      }, reply: { [weak self] success in
        guard let self, self.gate.id == id, self.sharing else { return }
        self.link?.send(.workspaceResult(id, ticket, success && self.workspaceReady(id)))
        self.pollFocus()
      })
  }
  private func workspaceReady(_ id: UUID) -> Bool {
    sharing && canControl && sessionUnlocked && gate.id == id && gate.presented &&
      !lastContext.secure && AXIsProcessTrusted() && current?.bounds == CGDisplayBounds(selected)
  }

  private func permitted(_ id: UUID, _ stamp: Double) -> Bool {
    canControl && gate.allows(id, stamp: stamp, now: now) && AXIsProcessTrusted()
      && current?.bounds == CGDisplayBounds(selected)
  }

  private func transfer(_ id: UUID, _ t: Double, _ incoming: String?) -> (Bool, String?) {
    guard shareText, permitted(id, t), let screen = current else { return (false, nil) }
    let context = input.ax.snapshot(screen.bounds)
    guard !context.secure, permitted(id, t) else { return (false, nil) }
    let board = NSPasteboard.general
    if let incoming {
      guard TextTransfer.allowed(incoming) else { return (false, nil) }
      board.clearContents()
      return (board.setString(incoming, forType: .string), nil)
    }
    let revision = board.changeCount
    let excluded = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"]
    guard let types = board.types, types.contains(.string),
      !types.contains(where: { excluded.contains($0.rawValue) }),
      let value = board.string(forType: .string), revision == board.changeCount,
      TextTransfer.allowed(value), permitted(id, t)
    else { return (false, nil) }
    return (true, value)
  }

  private func heartbeat() {
    if !sessionUnlocked {
      if !locked { lock() }
      return
    }
    if locked { unlock() }
    if code != nil && now >= expires {
      stop()
      status = "Pairing expired"
      return
    }
    guard let link else { return }
    if now - lastEcho > 0.9 {
      input.release()
      appMenus.invalidate()
    }
    if now - lastEcho > Watchdog.timeout(authenticated: sharing, presented: gate.presented) {
      link.close()
      return
    }
    guard sharing else { return }
    let t = now
    ticks.append(t)
    link.send(.tick(t))
    if accessibility != AXIsProcessTrusted() {
      permissions()
      restart()
      return
    }
    worstStall = max(worstStall, Int((t - lastBeat - 0.25) * 1000))
    lastBeat = t
    if t - lastEcho < 0.75, exchange.phase == .idle {
      let stream = gate.id
      capture?.checkProgress { [weak self] in
        guard let self, self.gate.id == stream, self.sharing, self.exchange.phase == .idle,
          self.now - self.lastEcho < 0.75 else { return }
        guard self.stallRecovery.request(now: self.now) else {
          self.end("Video stopped responding. Reconnect to try again.")
          return
        }
        self.log.note(.recovery, run: self.run)
        self.codec = .h264
        if self.profile == .highRefresh {
          self.profile = .responsive
          self.quality = Quality(constrained: false, profile: self.profile)
          self.budget = WriteBudget()
        }
        self.restart()
      }
    }
    pollFocus()
  }
  private func pollFocus() {
    guard canControl, gate.presented, let screen = current else { return }
    let id = gate.id
    let start = now
    input.ax.poll(screen.bounds) { [weak self] context in
      guard let self, self.gate.id == id, self.sharing, self.canControl,
        self.current?.bounds == screen.bounds
      else { return }
      self.axTime.add(seconds: self.now - start)
      let previous = self.lastContext
      guard context != previous else { return }
      if context.window != previous.window || context.secure != previous.secure
        || context.application != previous.application
      {
        self.appMenus.invalidate()
        self.input.release()
      } else if context.field != previous.field {
        self.appMenus.invalidate()
        // Clicking into a different field should not end a selection drag.
        self.input.releaseKeys()
      }
      if context.secure { self.workspace.reset() }
      self.lastContext = context
      self.link?.send(.context(context))
    }
  }
  func restart() {
    guard !negotiating, sharing else { return }
    guard let screen = current else {
      end("Display unavailable")
      return
    }
    resetStream()
    let id = gate.id
    status = "Starting capture"
    Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        let content = try await SCShareableContent.excludingDesktopWindows(
          false, onScreenWindowsOnly: true)
        guard self.gate.id == id else { return }
        guard let display = content.displays.first(where: { $0.displayID == screen.id }) else {
          end("Display unavailable")
          return
        }
        var announced = screen
        announced.audioAvailable = source == nil && allowSound
        announced.audioActive = announced.audioAvailable == true && soundOn
        var audio: ((SoundFrame) -> Void)?
        let streamLink = self.link
        if announced.audioActive == true, let streamLink {
          audio = { sound in
            streamLink.sendSound(sound)
          }
        }
        announced.compressedAudio = true
        announced.cursorSync = true
        announced.gestures = true
        announced.workspace = canControl
        if canControl { announced.tilingArea = Accessibility.tilingArea(screen.bounds) }
        announced.windowPairs = canControl && allowWindows && announced.tilingArea != nil
        announced.previews = canControl && allowWindows && sharePreviews
        announced.allowsWindows = allowWindows
        announced.stylus = canControl
        announced.directTyping = canControl
        announced.diagnostics = true
        announced.mediaReports = true
        announced.motionReceipts = detailed
        announced.lowLatency = modern
        announced.pacing = true
        announced.wideColor = wideColor
        if profile == .highRefresh && (source != nil || !screen.supportsHighRefresh) {
          profile = .automatic
        }
        announced.profile = profile
        announced.fileSharing = shareFiles && source == nil
        if announced.fileSharing == true {
          exchange.attach(id) { [weak self] event in
            guard let self, self.sharing, self.shareFiles, self.source == nil,
              self.gate.id == id, self.gate.presented, self.sessionUnlocked
            else { return }
            self.link?.send(.file(id, event))
          }
        }
        announced.textSharing = shareText && canControl
        announced.canReveal =
          source != nil && control && accessibility && source?.choice.title.isEmpty == false
        let w: Int
        let h: Int
        let captureSource: Capture.Source
        if let source {
          guard allowWindows, let target = content.windows.first(where: source.matches),
            target.isOnScreen, target.frame.intersects(screen.bounds),
            let size = WindowResolution(size: target.frame.size, limit: quality.width)
          else {
            end("The selected window is unavailable.")
            return
          }
          captureSource = .window(target)
          capturedWindowSize = target.frame.size
          announced.windowControls = control && accessibility && !source.choice.title.isEmpty
          announced.canRefit = true
          announced.window = source.choice
          announced.bounds = CGRect(origin: .zero, size: target.frame.size)
          w = size.width
          h = size.height
        } else {
          captureSource = .desktop(display)
          let pixelWidth =
            CGDisplayCopyDisplayMode(screen.id)?.pixelWidth ?? Int(screen.bounds.width * 2)
          w = min(quality.width, max(640, pixelWidth))
          h = 2 * Int((Double(w) * screen.bounds.height / screen.bounds.width / 2).rounded())
        }
        weak var activeCapture: Capture?
        let capture = try Capture(
          id: id, source: captureSource, width: w, height: h, codec: codec,
          rate: rate,
          fps: profile.frameRate, wideColor: wideColor, compressedAudio: modern,
          prioritizeSpeed: profile == .economy || profile == .responsive, sound: audio
        ) { [weak self, weak streamLink] frame in
          guard let frame else {
            DispatchQueue.main.async { [weak self] in
              guard let self, self.gate.id == id else { return }
              self.end("Capture interrupted")
            }
            return
          }
          let start = ProcessInfo.processInfo.systemUptime
          let n = frame.number
          // Register before dispatching the write. A local completion or receipt
          // can otherwise beat its registration on a busy main queue.
          DispatchQueue.main.async { [weak self] in
            guard let self, self.gate.id == id else { return }
            self.lastVideoSent = start
            self.sentAt[n] = start
            self.writing.insert(n)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.038) { [weak self] in
              guard let self, self.gate.id == id, self.writing.contains(n) else { return }
              self.observeWrite(self.now - start)
            }
          }
          streamLink?.writeDirect(.video(frame)) { [weak self] in
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            activeCapture?.sent(n)
            DispatchQueue.main.async {
              guard let self, self.gate.id == id else { return }
              self.writing.remove(n)
              self.writeTime.add(seconds: elapsed)
              self.observeWrite(elapsed)
            }
          }
        }
        activeCapture = capture
        capture.measured = { [weak self] m in
          DispatchQueue.main.async {
            guard let self, self.gate.id == id else { return }
            let trace = self.timing
            trace.record(.encodeToMain, self.now - m.completed)
            if let gap = m.gap { trace.record(.captureGap, gap) }
            trace.record(.captureWait, m.wait)
            trace.record(.encode, m.encode)
            trace.detail.lastFrame = m.number
            trace.detail.maxAgeMS = Int(m.ageLimit * 1000)
            trace.detail.maxOutstanding = max(trace.detail.maxOutstanding, m.outstanding)
            trace.detail.maxBytes = max(trace.detail.maxBytes, m.pendingBytes)
            trace.detail.localBlocked += m.local
            trace.detail.remoteBlocked += m.remote
            trace.detail.bytesBlocked += m.bytes
            trace.detail.ageBlocked = (trace.detail.ageBlocked ?? 0) + m.age
            self.encodeTime.add(seconds: m.encode)
            self.replaced += m.skipped
          }
        }
        // A pending diagnostic row must never attribute the previous
        // stream's frame numbers to this one.
        timing.detail.spacing = nil
        streamSequence += 1
        announced.sequence = streamSequence
        log.note(.stream, run: run)
        self.capture = capture
        link?.send(.stream(id, announced, screens, codec, w, h, canControl))
        try await capture.start()
        if gate.id == id {
          status =
            "\(source.map { $0.choice.application + " window · View only" } ?? screen.name) · \(codec.rawValue) · \(w) × \(h)"
        }
      } catch {
        guard self.gate.id == id else { return }
        if wideColor {
          wideColor = false
          restart()
        } else if codec == .hevc {
          codec = .h264
          restart()
        } else {
          self.end("Capture failed. Check Screen Recording and relaunch.")
        }
      }
    }
  }
  private func resetStream() {
    filesReady = false
    mediaUpdated = 0
    writing.removeAll()
    sentAt.removeAll()
    exchange.detach()
    gate = StreamGuard()
    lastCursorPoint = nil
    applications = ApplicationList()
    workspace.reset()
    catalog = WindowCatalog()
    listingWindows = false
    pressingControl = false
    capturedWindowSize = nil
    input.release()
    input.ax.reset()
    appMenus.invalidate()
    lastContext = Context()
    capture?.stop()
    capture = nil
  }
  private func startKeepAlive() {
    keepAliveTimer?.invalidate()
    // Keep the iPad's Wi-Fi radio out of Power Save Mode (100-300 ms doze)
    // when the desktop is static, preventing sawtooth RTT spikes and AP drops.
    let t = Timer(timeInterval: 0.035, repeats: true) { [weak self] _ in
      guard let self, self.sharing, self.gate.presented, self.bridge == nil,
        self.now - self.lastVideoSent >= 0.03, self.source == nil, let point = self.lastCursorPoint
      else { return }
      self.link?.send(.cursor(point, self.lastCursorStyle))
    }
    RunLoop.main.add(t, forMode: .common)
    keepAliveTimer = t
  }
  private func startCursorSync() {
    cursorTimer?.invalidate()
    lastCursorPoint = nil
    let t = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
      self?.pollCursor()
    }
    RunLoop.main.add(t, forMode: .common)
    cursorTimer = t
  }
  private func pollCursor() {
    guard sharing, gate.presented, source == nil, let screen = current,
      let event = CGEvent(source: nil)
    else { return }
    let pos = event.location
    guard screen.bounds.contains(pos) else {
      if let lastCursorPoint { link?.send(.cursor(lastCursorPoint, .hidden)) }
      lastCursorPoint = nil
      return
    }
    let style = Self.classifyCursor(NSCursor.currentSystem)
    if let previous = lastCursorPoint, style == lastCursorStyle,
      hypot(pos.x - previous.x, pos.y - previous.y) < 1 { return }
    lastCursorPoint = pos
    lastCursorStyle = style
    link?.send(.cursor(pos, style))
  }
  private static func classifyCursor(_ cursor: NSCursor?) -> CursorStyle {
    guard let cursor else { return .arrow }
    if cursor == NSCursor.iBeam || cursor == NSCursor.iBeamCursorForVerticalLayout { return .iBeam }
    if cursor == NSCursor.pointingHand { return .pointingHand }
    if cursor == NSCursor.openHand { return .openHand }
    if cursor == NSCursor.closedHand { return .closedHand }
    if cursor == NSCursor.crosshair { return .crosshair }
    if cursor == NSCursor.resizeLeftRight || cursor == NSCursor.resizeLeft
      || cursor == NSCursor.resizeRight
    {
      return .resizeLeftRight
    }
    if cursor == NSCursor.resizeUpDown || cursor == NSCursor.resizeUp
      || cursor == NSCursor.resizeDown
    {
      return .resizeUpDown
    }
    if cursor == NSCursor.operationNotAllowed { return .notAllowed }
    return .arrow
  }
  private func cleanup() {
    cursorTimer?.invalidate()
    cursorTimer = nil
    keepAliveTimer?.invalidate()
    keepAliveTimer = nil
    let shouldRemoveSpace = matchedSpace && space != nil
    if sharing {
      log.note(.disconnected, run: run)
      if !locked && !paused { listener?.service = .init(name: name, type: NetworkPolicy.service) }
    }
    if let activity = streamingActivity {
      ProcessInfo.processInfo.endActivity(activity)
      streamingActivity = nil
    }
    modern = false
    negotiating = false
    inputTime = Timings()
    writeTime = Timings()
    encodeTime = Timings()
    ackTime = Timings()
    axTime = Timings()
    worstStall = 0
    replaced = 0
    bridge?.stop()
    bridge = nil
    link = nil
    sharing = false
    allowSound = false
    shareFiles = false
    shareText = false
    approvedLaunches.removeAll()
    sharePreviews = false
    recovery = VideoRecovery()
    stallRecovery = VideoRecovery()
    source = nil
    ticks.removeAll()
    resetStream()
    if shouldRemoveSpace { removeSpace() }
  }
  private func end(_ reason: String) {
    let old = link
    cleanup()
    status = reason
    old?.write(.message(.end(reason))) { old?.close() }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { old?.close() }
  }
}
private enum HostName {
  static let value = Foundation.Host.current().localizedName ?? "MacBook Air"
}
