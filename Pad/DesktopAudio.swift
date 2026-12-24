import AVFoundation
import GlassCore

// Schedule only a short run of contiguous frames. Supports both compressed
// 128 kbps AAC-LC and legacy PCM frames, with AVAudioSession tuning and
// interruption/route-change recovery.
final class DesktopAudio {
  private let queue = DispatchQueue(label: "glass.audio", qos: .userInitiated)
  private var engine: AVAudioEngine?
  private var player: AVAudioPlayerNode?
  private var decoder: SoundCodec.Decoder?
  private var generation = UUID()
  private var pending = 0
  private var expected: UInt64?
  private var active: UUID?
  private var arrival: TimeInterval = 0
  private var sessionConfigured = false

  init() {
    NotificationCenter.default.addObserver(
      self, selector: #selector(sessionInterrupted),
      name: AVAudioSession.interruptionNotification, object: nil)
    NotificationCenter.default.addObserver(
      self, selector: #selector(routeChanged),
      name: AVAudioSession.routeChangeNotification, object: nil)
  }
  deinit { NotificationCenter.default.removeObserver(self) }

  @objc private func sessionInterrupted(_ note: Notification) {
    queue.async { [weak self] in
      guard let self else { return }
      self.player?.stop()
      self.engine?.stop()
      self.engine = nil
      self.player = nil
      self.pending = 0
      self.expected = nil
    }
  }
  @objc private func routeChanged(_ note: Notification) {
    queue.async { [weak self] in
      guard let self, self.engine != nil else { return }
      self.player?.stop()
      self.engine?.stop()
      self.engine = nil
      self.player = nil
      self.pending = 0
      self.expected = nil
    }
  }

  private func configureSession() {
    guard !sessionConfigured else { return }
    let session = AVAudioSession.sharedInstance()
    try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
    try? session.setPreferredIOBufferDuration(0.005)
    try? session.setActive(true)
    sessionConfigured = true
  }

  func start(_ id: UUID) {
    queue.async { [self] in
      self.clear()
      self.active = id
      self.decoder = SoundCodec.Decoder()
      self.configureSession()
    }
  }
  func stop() {
    queue.async { self.clear() }
  }
  private func clear() {
    active = nil
    generation = UUID()
    pending = 0
    expected = nil
    decoder = nil
    player?.stop()
    engine?.stop()
    engine = nil
    player = nil
  }
  func enqueue(_ frame: SoundFrame, failed: @escaping () -> Void) {
    let received = ProcessInfo.processInfo.systemUptime
    queue.async { [self] in
      guard self.active == frame.stream, ProcessInfo.processInfo.systemUptime - received < 0.20,
        let buffer = frame.compressed ? self.decoder?.decode(frame) : frame.unpack()
      else { return }
      if self.engine == nil || self.engine?.isRunning == false {
        let current = self.active
        self.clear()
        self.active = current
        self.decoder = SoundCodec.Decoder()
        self.configureSession()
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: buffer.format)
        do { try engine.start() } catch {
          DispatchQueue.main.async { failed() }
          return
        }
        self.engine = engine
        self.player = player
      }
      guard let player = self.player else { return }
      let count = Int(buffer.frameLength)
      if let expected = self.expected,
        abs(Double(expected) - Double(frame.index)) > 960 || received - self.arrival > 0.25
          || self.pending + count > 9600
      {
        self.generation = UUID()
        player.stop()
        self.pending = 0
      }
      self.arrival = received
      self.expected = frame.index + UInt64(count)
      self.pending += count
      let token = self.generation
      player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
        guard let self else { return }
        self.queue.async {
          if self.generation == token { self.pending = max(0, self.pending - count) }
        }
      }
      if !player.isPlaying, self.pending >= 960 { player.play() }
    }
  }
}
