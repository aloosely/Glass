import AVFoundation
import CoreMedia
import Foundation

// Fixed stereo PCM for a local link. Preserve capture timing across packet
// boundaries and never accept a remotely specified channel count or format.
public struct SoundFrame {
  public static let rate = 48_000.0
  public let stream: UUID
  public let index: UInt64
  public let payload: Data
  public var count: Int { payload.count / 4 }
  public init?(stream: UUID, index: UInt64, payload: Data) {
    guard (4...16384).contains(payload.count), payload.count % 4 == 0,
      index <= UInt64.max - 4096
    else { return nil }
    self.stream = stream
    self.index = index
    self.payload = payload
  }
  #if os(macOS)
    public init?(stream: UUID, sample: CMSampleBuffer) {
      guard sample.isValid, let description = sample.formatDescription,
        description.mediaType == .audio
      else { return nil }
      let fmt = AVAudioFormat(cmAudioFormatDescription: description)
      guard fmt.commonFormat == .pcmFormatFloat32, fmt.sampleRate == Self.rate,
        fmt.channelCount == 2,
        (1...4096).contains(sample.numSamples),
        let buffer = AVAudioPCMBuffer(
          pcmFormat: fmt, frameCapacity: AVAudioFrameCount(sample.numSamples))
      else { return nil }
      buffer.frameLength = buffer.frameCapacity
      guard
        CMSampleBufferCopyPCMDataIntoAudioBufferList(
          sample, at: 0, frameCount: Int32(sample.numSamples),
          into: buffer.mutableAudioBufferList) == noErr, let planes = buffer.floatChannelData
      else { return nil }
      let timestamp = sample.presentationTimeStamp.convertScale(48000, method: .default)
      guard timestamp.isNumeric, timestamp.value >= 0 else { return nil }
      var data = Data(count: sample.numSamples * 4)
      data.withUnsafeMutableBytes { raw in
        let out = raw.bindMemory(to: Int16.self)
        for i in 0..<sample.numSamples {
          for c in 0..<2 {
            let value = fmt.isInterleaved ? planes[0][i * 2 + c] : planes[c][i]
            out[2 * i + c] = value.isFinite ? Int16(min(1, max(-1, value)) * 32767).littleEndian : 0
          }
        }
      }
      self.init(stream: stream, index: UInt64(timestamp.value), payload: data)
    }
  #endif
  public func unpack() -> AVAudioPCMBuffer? {
    guard let format = AVAudioFormat(standardFormatWithSampleRate: Self.rate, channels: 2),
      let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
      let planes = output.floatChannelData
    else { return nil }
    output.frameLength = output.frameCapacity
    payload.withUnsafeBytes { raw in
      for i in 0..<count {
        for c in 0..<2 {
          let bits = raw.loadUnaligned(fromByteOffset: 4 * i + 2 * c, as: Int16.self)
          planes[c][i] = Float(Int16(littleEndian: bits)) / 32768
        }
      }
    }
    return output
  }
}
