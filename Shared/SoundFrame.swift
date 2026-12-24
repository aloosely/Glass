import AVFoundation
import CoreMedia
import Foundation

// Stereo audio frame for a local link: raw 48 kHz PCM (legacy) or 128 kbps AAC-LC.
public struct SoundFrame {
  public static let rate = 48_000.0
  public static let pcmFormat = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
  public let stream: UUID
  public let index: UInt64
  public let payload: Data
  public let compressed: Bool
  public var count: Int { compressed ? 1024 : payload.count / 4 }
  public init?(stream: UUID, index: UInt64, payload: Data, compressed: Bool = false) {
    if compressed {
      guard (2...4096).contains(payload.count), index <= UInt64.max - 4096 else { return nil }
    } else {
      guard (4...16384).contains(payload.count), payload.count % 4 == 0,
        index <= UInt64.max - 4096
      else { return nil }
    }
    self.stream = stream
    self.index = index
    self.payload = payload
    self.compressed = compressed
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
    guard !compressed,
      let output = AVAudioPCMBuffer(
        pcmFormat: Self.pcmFormat, frameCapacity: AVAudioFrameCount(count)),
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

public final class SoundCodec {
  private static func aacFormat() -> AVAudioFormat? {
    var desc = AudioStreamBasicDescription(
      mSampleRate: SoundFrame.rate, mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0,
      mBytesPerPacket: 0, mFramesPerPacket: 1024, mBytesPerFrame: 0, mChannelsPerFrame: 2,
      mBitsPerChannel: 0, mReserved: 0)
    return AVAudioFormat(streamDescription: &desc)
  }

  public final class Encoder {
    private let converter: AVAudioConverter
    private let outFormat: AVAudioFormat
    private var left = [Float]()
    private var right = [Float]()
    private var nextIndex: UInt64?
    public init?() {
      guard let out = SoundCodec.aacFormat(),
        let conv = AVAudioConverter(from: SoundFrame.pcmFormat, to: out)
      else { return nil }
      conv.bitRate = 128_000
      converter = conv
      outFormat = out
      left.reserveCapacity(2048)
      right.reserveCapacity(2048)
    }
    #if os(macOS)
      public func encode(stream: UUID, sample: CMSampleBuffer) -> [SoundFrame] {
        guard sample.isValid, let description = sample.formatDescription,
          description.mediaType == .audio
        else { return [] }
        let fmt = AVAudioFormat(cmAudioFormatDescription: description)
        guard fmt.commonFormat == .pcmFormatFloat32, fmt.sampleRate == SoundFrame.rate,
          fmt.channelCount == 2, (1...4096).contains(sample.numSamples),
          let buffer = AVAudioPCMBuffer(
            pcmFormat: fmt, frameCapacity: AVAudioFrameCount(sample.numSamples))
        else { return [] }
        buffer.frameLength = buffer.frameCapacity
        guard
          CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sample, at: 0, frameCount: Int32(sample.numSamples),
            into: buffer.mutableAudioBufferList) == noErr, let planes = buffer.floatChannelData
        else { return [] }
        let timestamp = sample.presentationTimeStamp.convertScale(48000, method: .default)
        guard timestamp.isNumeric, timestamp.value >= 0 else { return [] }
        if nextIndex == nil { nextIndex = UInt64(timestamp.value) }
        if fmt.isInterleaved {
          for i in 0..<sample.numSamples {
            left.append(planes[0][i * 2])
            right.append(planes[0][i * 2 + 1])
          }
        } else {
          left.append(contentsOf: UnsafeBufferPointer(start: planes[0], count: sample.numSamples))
          right.append(contentsOf: UnsafeBufferPointer(start: planes[1], count: sample.numSamples))
        }
        var frames = [SoundFrame]()
        while left.count >= 1024 {
          guard
            let pcm = AVAudioPCMBuffer(pcmFormat: SoundFrame.pcmFormat, frameCapacity: 1024),
            let outPlanes = pcm.floatChannelData
          else { break }
          pcm.frameLength = 1024
          for i in 0..<1024 {
            outPlanes[0][i] = left[i]
            outPlanes[1][i] = right[i]
          }
          left.removeFirst(1024)
          right.removeFirst(1024)
          let idx = nextIndex ?? UInt64(timestamp.value)
          nextIndex = idx &+ 1024
          let packet = AVAudioCompressedBuffer(
            format: outFormat, packetCapacity: 1, maximumPacketSize: 2048)
          var supplied = false
          var err: NSError?
          converter.convert(to: packet, error: &err) { _, status in
            if supplied {
              status.pointee = .noDataNow
              return nil
            }
            supplied = true
            status.pointee = .haveData
            return pcm
          }
          if err == nil, packet.byteLength > 0 {
            let data = Data(bytes: packet.data, count: Int(packet.byteLength))
            if let frame = SoundFrame(stream: stream, index: idx, payload: data, compressed: true) {
              frames.append(frame)
            }
          }
        }
        return frames
      }
    #endif
  }

  public final class Decoder {
    private let converter: AVAudioConverter
    private let inFormat: AVAudioFormat
    public init?() {
      guard let inFmt = SoundCodec.aacFormat(),
        let conv = AVAudioConverter(from: inFmt, to: SoundFrame.pcmFormat)
      else { return nil }
      converter = conv
      inFormat = inFmt
    }
    public func decode(_ frame: SoundFrame) -> AVAudioPCMBuffer? {
      if !frame.compressed { return frame.unpack() }
      let packet = AVAudioCompressedBuffer(
        format: inFormat, packetCapacity: 1, maximumPacketSize: max(2048, frame.payload.count))
      packet.byteLength = UInt32(frame.payload.count)
      packet.packetCount = 1
      packet.packetDescriptions?[0] = AudioStreamPacketDescription(
        mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(frame.payload.count))
      frame.payload.withUnsafeBytes { raw in
        if let base = raw.baseAddress {
          memcpy(packet.data, base, frame.payload.count)
        }
      }
      guard let pcm = AVAudioPCMBuffer(pcmFormat: SoundFrame.pcmFormat, frameCapacity: 1024) else {
        return nil
      }
      var supplied = false
      var err: NSError?
      converter.convert(to: pcm, error: &err) { _, status in
        if supplied {
          status.pointee = .noDataNow
          return nil
        }
        supplied = true
        status.pointee = .haveData
        return packet
      }
      return err == nil && pcm.frameLength > 0 ? pcm : nil
    }
  }
}
