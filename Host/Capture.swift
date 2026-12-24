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
  private var submitted: UInt64 = 0
  private var acknowledged: UInt64 = 0
  private var active = true
  private let output: (VideoFrame?) -> Void

  enum Source {
    case desktop(SCDisplay)
    case window(SCWindow)
  }
  init(
    id: UUID, source: Source, width: Int, height: Int, codec: Codec, rate: Int, fps: Int = 60,
    sound: ((SoundFrame) -> Void)? = nil,
    output: @escaping (VideoFrame?) -> Void
  ) throws {
    self.sound = sound
    self.id = id
    self.output = output
    encoder = try Encoder(width: width, height: height, codec: codec, bitrate: rate, fps: fps)
    super.init()
    let c = SCStreamConfiguration()
    c.width = width
    c.height = height
    c.queueDepth = 3
    c.minimumFrameInterval = CMTime(value: 1, timescale: Int32(fps))
    c.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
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
    latest = sampleBuffer
    pump()
  }
  func ack(_ n: UInt64) {
    queue.async {
      guard n > self.acknowledged, n <= self.submitted else { return }
      self.acknowledged = n
      self.pump()
    }
  }
  private func pump() {
    guard active, submitted - acknowledged < 3, let sample = latest, let image = sample.imageBuffer
    else { return }
    latest = nil
    submitted += 1
    do {
      try encoder.encode(
        image, stream: id, number: submitted, time: sample.presentationTimeStamp, output: output)
    } catch { output(nil) }
  }
}
