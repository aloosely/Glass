import CoreMedia
import Foundation
import GlassCore
import ScreenCaptureKit

final class Capture: NSObject, SCStreamOutput, SCStreamDelegate {
  private let sound: ((SoundFrame) -> Void)?
  private let soundEncoder: SoundCodec.Encoder?
  private let encoder: Encoder
  private let id: UUID
  private let queue = DispatchQueue(label: "glass.capture", qos: .userInteractive)
  private let audioQueue = DispatchQueue(label: "glass.audio", qos: .userInteractive)
  private var stream: SCStream?
  private var latest: CMSampleBuffer?
  private var flight: VideoDelivery
  struct Measurement {
    let number: UInt64
    let skipped: Int, local: Int, remote: Int, bytes: Int, age: Int, outstanding: Int,
      pendingBytes: Int
    let gap: Double?, wait: Double, encode: Double, completed: Double, ageLimit: Double
  }
  private var latestAt = 0.0
  private var gap: Double?
  private var ageBlocks = 0
  private var localBlocks = 0, remoteBlocks = 0, byteBlocks = 0
  private var skipped = 0
  private var active = true
  private let output: (VideoFrame?) -> Void

  enum Source {
    case desktop(SCDisplay)
    case window(SCWindow)
  }
  init(
    id: UUID, source: Source, width: Int, height: Int, codec: Codec, rate: Int, fps: Int = 60,
    wideColor: Bool = false, compressedAudio: Bool = false, prioritizeSpeed: Bool = false,
    sound: ((SoundFrame) -> Void)? = nil,
    output: @escaping (VideoFrame?) -> Void
  ) throws {
    flight = VideoDelivery(fps: fps, rate: rate)
    self.sound = sound
    self.soundEncoder = (sound != nil && compressedAudio) ? SoundCodec.Encoder() : nil
    self.id = id
    self.output = output
    encoder = try Encoder(
      width: width, height: height, codec: codec, bitrate: rate, fps: fps, wideColor: wideColor,
      prioritizeSpeed: prioritizeSpeed)
    super.init()
    let c = SCStreamConfiguration()
    c.width = width
    c.height = height
    c.queueDepth = fps >= 120 ? 8 : 5
    // Give ScreenCaptureKit ~15% interval headroom so 120 Hz doesn't drop to ~107 fps.
    c.minimumFrameInterval = CMTime(
      value: Int64((1_000_000.0 / (Double(fps) * 1.15)).rounded()), timescale: 1_000_000)
    c.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
    c.colorSpaceName = wideColor ? CGColorSpace.displayP3 : CGColorSpace.sRGB
    c.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
    c.showsCursor = false
    c.capturesAudio = sound != nil
    c.excludesCurrentProcessAudio = true
    c.sampleRate = 48000
    c.channelCount = 2
    let filter: SCContentFilter
    switch source {
    case .window(let window):
      c.ignoreShadowsSingleWindow = true
      c.includeChildWindows = false
      c.preservesAspectRatio = true
      c.scalesToFit = true
      filter = SCContentFilter(desktopIndependentWindow: window)
    case .desktop(let display):
      filter = SCContentFilter(display: display, excludingWindows: [])
    }
    let stream = SCStream(filter: filter, configuration: c, delegate: self)
    try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
    if sound != nil { try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue) }
    self.stream = stream
  }
  @MainActor func start() async throws {
    guard let starting = stream else { throw CancellationError() }
    try await starting.startCapture()
    // The stop delegate can run before startCapture's continuation resumes.
    // Read the flag behind any stop already queued by the delegate.
    guard starting === stream, queue.sync(execute: { active }) else { throw CancellationError() }
  }
  func stop() {
    queue.async {
      self.active = false
      self.latest = nil
    }
    stream?.stopCapture(completionHandler: { _ in })
    stream = nil
  }
  func stream(_ stream: SCStream, didStopWithError error: Error) {
    queue.async {
      guard self.active else { return }
      self.active = false
      self.latest = nil
      self.output(nil)
    }
  }
  func stream(
    _ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
    of type: SCStreamOutputType
  ) {
    if type == .audio {
      guard let sound else { return }
      if let soundEncoder {
        for frame in soundEncoder.encode(stream: id, sample: sampleBuffer) { sound(frame) }
      } else if let frame = SoundFrame(stream: id, sample: sampleBuffer) {
        sound(frame)
      }
      return
    }
    guard active, type == .screen, sampleBuffer.isValid,
      let info = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
        as? [[SCStreamFrameInfo: Any]],
      let status = info.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue
    else { return }
    if latest != nil {
      skipped += 1
      if flight.starting {
        remoteBlocks += 1
      } else {
        switch flight.blocked {
        case .local: localBlocks += 1
        case .remote: remoteBlocks += 1
        case .bytes: byteBlocks += 1
        case .age: ageBlocks += 1
        case nil: break
        }
      }
    }
    let time = ProcessInfo.processInfo.systemUptime
    gap = latestAt > 0 ? time - latestAt : nil
    latestAt = time
    latest = sampleBuffer
    pump()
  }
  func setRate(_ rate: Int) {
    queue.async {
      if self.active {
        self.flight.rate = rate
        self.encoder.setRate(rate)
        self.pump()
      }
    }
  }
  var measured: ((Measurement) -> Void)?
  func ack(_ n: UInt64) {
    queue.async {
      self.flight.ack(n)
      self.pump()
    }
  }
  func checkProgress(onStall: @escaping () -> Void) {
    queue.async {
      guard self.active, self.flight.stalled(at: ProcessInfo.processInfo.systemUptime) else { return }
      DispatchQueue.main.async(execute: onStall)
    }
  }
  func fence(_ reply: @escaping (UInt64) -> Void) {
    queue.async {
      guard self.active else { return }
      // A waiting capture predates this input. Skip it conservatively.
      reply(self.flight.nextFrame + (self.latest == nil ? 0 : 1))
    }
  }
  func sent(_ n: UInt64) {
    queue.async {
      self.flight.sent(n)
      self.pump()
    }
  }
  private func pump() {
    // Keep just the freshest unencoded image while the first sync frame
    // is being displayed. Never discard a compressed reference frame.
    guard active, let sample = latest, let image = sample.imageBuffer, let number = flight.submit()
    else { return }
    latest = nil
    do {
      let start = ProcessInfo.processInfo.systemUptime
      let dropped = skipped
      let local = localBlocks
      let remote = remoteBlocks
      let bytes = byteBlocks
      let age = ageBlocks
      ageBlocks = 0
      let gap = self.gap
      let wait = start - latestAt
      let outstanding = flight.count
      skipped = 0
      localBlocks = 0
      remoteBlocks = 0
      byteBlocks = 0
      try encoder.encode(image, stream: id, number: number, time: sample.presentationTimeStamp) {
        [weak self] frame in
        let completed = ProcessInfo.processInfo.systemUptime
        self?.queue.async { [weak self] in
          guard let self, self.active else { return }
          if let frame {
            let frame = self.flight.encoded(frame)
            self.measured?(
              Measurement(
                number: frame.number, skipped: dropped, local: local, remote: remote, bytes: bytes,
                age: age,
                outstanding: outstanding, pendingBytes: self.flight.bytes, gap: gap, wait: wait,
                encode: completed - start, completed: completed, ageLimit: self.flight.ageLimit))
            self.output(frame)
          } else {
            // A single dropped/empty frame from VideoToolbox must never kill the stream.
            self.flight.dropped(number)
            self.pump()
          }
        }
      }
    } catch { output(nil) }
  }
}
