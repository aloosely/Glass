import CoreMedia
import Foundation
import GlassCore
import ScreenCaptureKit

final class Capture: NSObject, SCStreamOutput, SCStreamDelegate {
  private let sound: ((SoundFrame) -> Void)?
  private let encoder: Encoder
  private let id: UUID
  private let queue = DispatchQueue(label: "glass.capture", qos: .userInteractive)
  private var stream: SCStream?
  private var latest: CMSampleBuffer?
  private var flight: FlightWindow
  private var skipped = 0
  private var active = true
  private let output: (VideoFrame?) -> Void

  enum Source {
    case desktop(SCDisplay)
    case window(SCWindow)
  }
  init(
    id: UUID, source: Source, width: Int, height: Int, codec: Codec, rate: Int, fps: Int = 60,
    wideColor: Bool = false,
    sound: ((SoundFrame) -> Void)? = nil,
    output: @escaping (VideoFrame?) -> Void
  ) throws {
    flight = FlightWindow(fps: fps, rate: rate)
    self.sound = sound
    self.id = id
    self.output = output
    encoder = try Encoder(
      width: width, height: height, codec: codec, bitrate: rate, fps: fps, wideColor: wideColor)
    super.init()
    let c = SCStreamConfiguration()
    c.width = width
    c.height = height
    c.queueDepth = 3
    c.minimumFrameInterval = CMTime(value: 1, timescale: Int32(fps))
    c.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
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
    if sound != nil { try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue) }
    self.stream = stream
  }
  func start() async throws { try await stream?.startCapture() }
  func stop() {
    queue.async {
      self.active = false
      self.latest = nil
    }
    stream?.stopCapture(completionHandler: { _ in })
    stream = nil
  }
  func stream(_ stream: SCStream, didStopWithError error: Error) { output(nil) }
  func stream(
    _ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
    of type: SCStreamOutputType
  ) {
    if active, type == .audio, let sound, let frame = SoundFrame(stream: id, sample: sampleBuffer) {
      sound(frame)
      return
    }
    guard active, type == .screen, sampleBuffer.isValid,
      let info = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
        as? [[SCStreamFrameInfo: Any]],
      let status = info.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue
    else { return }
    if latest != nil { skipped += 1 }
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
  var measured: ((Double, Int) -> Void)?
  func ack(_ n: UInt64) {
    queue.async {
      self.flight.ack(n)
      self.pump()
    }
  }
  func fence(_ reply: @escaping (UInt64) -> Void) {
    queue.async {
      guard self.active else { return }
      // A waiting capture predates this input. Skip it conservatively.
      reply(self.flight.submitted + (self.latest == nil ? 1 : 2))
    }
  }
  func sent(_ n: UInt64) {
    queue.async {
      self.flight.sent(n)
      self.pump()
    }
  }
  private func pump() {
    guard active, let sample = latest, let image = sample.imageBuffer, let number = flight.submit()
    else { return }
    latest = nil
    do {
      let start = ProcessInfo.processInfo.systemUptime
      let dropped = skipped
      skipped = 0
      try encoder.encode(image, stream: id, number: number, time: sample.presentationTimeStamp) {
        [weak self] frame in
        let duration = ProcessInfo.processInfo.systemUptime - start
        self?.queue.async { [weak self] in
          guard let self, self.active else { return }
          if let frame { self.flight.encoded(number, bytes: frame.bytes.count) }
          self.measured?(duration, dropped)
          self.output(frame)
        }
      }
    } catch { output(nil) }
  }
}
