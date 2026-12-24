import AVFoundation
import GlassCore

// Schedule only a short run of contiguous frames. Drop stale audio after
// transport stalls instead of increasing delay for the rest of a session.
final class DesktopAudio {
  private let queue = DispatchQueue(label: "glass.audio", qos: .userInitiated)
  private var engine: AVAudioEngine?
  private var player: AVAudioPlayerNode?
  private var generation = UUID()
  private var pending = 0
  private var expected: UInt64?
  private var active: UUID?
  private var arrival: TimeInterval = 0
  func start(_ id: UUID) {
    queue.async { [self] in
      self.clear()
      self.active = id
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
    player?.stop()
    engine?.stop()
    engine = nil
    player = nil
  }
  func enqueue(_ frame: SoundFrame, failed: @escaping () -> Void) {
    let received = ProcessInfo.processInfo.systemUptime
    queue.async { [self] in
      guard self.active == frame.stream, ProcessInfo.processInfo.systemUptime - received < 0.14,
        let buffer = frame.unpack()
      else { return }
      if self.engine == nil || self.engine?.isRunning == false {
        self.clear()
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
        self.active = frame.stream
      }
      guard let player = self.player else { return }
      if let expected = self.expected,
        abs(Double(expected) - Double(frame.index)) > 96 || received - self.arrival > 0.16
          || self.pending + frame.count > 7680
      {
        self.generation = UUID()
        player.stop()
        self.pending = 0
      }
      self.arrival = received
      self.expected = frame.index + UInt64(frame.count)
      self.pending += frame.count
      let token = self.generation
      player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
        guard let self else { return }
        self.queue.async {
          if self.generation == token { self.pending -= frame.count }
        }
      }
      if !player.isPlaying, self.pending >= 960 { player.play() }
    }
  }
}
