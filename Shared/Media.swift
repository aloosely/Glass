import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

private func check(_ status: OSStatus) throws {
  if status != noErr { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
}

public final class Encoder {
  private let session: VTCompressionSession
  private let frameRate: Int32

  public init(
    width: Int, height: Int, codec: Codec, bitrate: Int, fps: Int = 60, wideColor: Bool = false,
    prioritizeSpeed: Bool = false
  ) throws {
    guard fps == 30 || fps == 60 || fps == 120 else { throw Packet.Failure.invalid }
    frameRate = Int32(fps)
    // Low-latency rate control budgets frames using the actual stream cadence.
    // Leave HEVC parameter sets intact, including the hardware-selected level.
    func create(lowLatency: Bool) throws -> VTCompressionSession {
      var spec: [CFString: Any] = [
        kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true
      ]
      if lowLatency { spec[kVTVideoEncoderSpecification_EnableLowLatencyRateControl] = true }
      var result: VTCompressionSession?
      try check(
        VTCompressionSessionCreate(
          allocator: nil, width: Int32(width), height: Int32(height),
          codecType: codec == .h264 ? kCMVideoCodecType_H264 : kCMVideoCodecType_HEVC,
          encoderSpecification: spec as CFDictionary, imageBufferAttributes: nil,
          compressedDataAllocator: nil,
          outputCallback: nil, refcon: nil, compressionSessionOut: &result))
      guard let result else { throw Packet.Failure.invalid }
      return result
    }
    let value = try (try? create(lowLatency: true)) ?? create(lowLatency: false)
    session = value
    var properties: [CFString: Any] = [
      kVTCompressionPropertyKey_RealTime: true,
      kVTCompressionPropertyKey_ColorPrimaries: wideColor
        ? kCVImageBufferColorPrimaries_P3_D65 : kCVImageBufferColorPrimaries_ITU_R_709_2,
      kVTCompressionPropertyKey_TransferFunction: kCVImageBufferTransferFunction_sRGB,
      kVTCompressionPropertyKey_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
      kVTCompressionPropertyKey_AllowFrameReordering: false,
      kVTCompressionPropertyKey_ExpectedFrameRate: fps,
      // Each new stream already starts with a sync frame and TCP is reliable.
      // Use a long safety interval so periodic IDR bursts don't stall pacing.
      kVTCompressionPropertyKey_MaxKeyFrameInterval: fps * 30,
      kVTCompressionPropertyKey_AverageBitRate: bitrate,
    ]
    if codec == .hevc {
      properties[kVTCompressionPropertyKey_ProfileLevel] = kVTProfileLevel_HEVC_Main_AutoLevel
    }
    try check(VTSessionSetProperties(value, propertyDictionary: properties as CFDictionary))
    if prioritizeSpeed {
      VTSessionSetProperty(
        value, key: kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality,
        value: kCFBooleanTrue)
    }
    // Leave one asynchronous hardware slot so capture does not wait on
    // encoding. Unsupported optional hints leave the real-time defaults.
    VTSessionSetProperty(
      value, key: kVTCompressionPropertyKey_MaxFrameDelayCount,
      value: NSNumber(value: 1))
    #if os(macOS)
      VTSessionSetProperty(
        value, key: kVTCompressionPropertyKey_SuggestedLookAheadFrameCount,
        value: NSNumber(value: 0))
    #endif
    try check(VTCompressionSessionPrepareToEncodeFrames(value))
  }
  deinit { VTCompressionSessionInvalidate(session) }
  public func setRate(_ rate: Int) {
    guard rate > 0 else { return }
    VTSessionSetProperty(
      session, key: kVTCompressionPropertyKey_AverageBitRate,
      value: NSNumber(value: rate))
  }
  public func encode(
    _ image: CVPixelBuffer, stream: UUID, number: UInt64, time: CMTime,
    output: @escaping (VideoFrame?) -> Void
  ) throws {
    try check(
      VTCompressionSessionEncodeFrame(
        session, imageBuffer: image, presentationTimeStamp: time,
        duration: CMTime(value: 1, timescale: frameRate), frameProperties: nil, infoFlagsOut: nil
      ) { status, _, sample in
        guard status == noErr, let sample, let format = sample.formatDescription,
          let buffer = sample.dataBuffer, buffer.dataLength > 0
        else {
          output(nil)
          return
        }
        var bytes = Data(count: buffer.dataLength)
        let result = bytes.withUnsafeMutableBytes { ptr -> OSStatus in
          guard let base = ptr.baseAddress else { return -1 }
          return CMBlockBufferCopyDataBytes(
            buffer, atOffset: 0, dataLength: ptr.count, destination: base)
        }
        guard result == 0 else {
          output(nil)
          return
        }
        output(VideoFrame(stream, number, Array(format.parameterSets), bytes))
      })
  }
}

public final class Decoder {
  private var session: VTDecompressionSession?
  private var description: CMVideoFormatDescription?
  private var sets: [Data] = []
  private let codec: Codec
  private let size: CGSize
  private let nativeVideo: Bool
  private let fullRange: Bool
  private let frameRate: Int32
  public init(
    _ codec: Codec, width: Int, height: Int, nativeVideo: Bool = false, fullRange: Bool = false,
    fps: Int = 60
  ) {
    self.nativeVideo = nativeVideo
    self.fullRange = fullRange
    self.codec = codec
    self.frameRate = Int32(max(30, fps))
    size = CGSize(width: width, height: height)
  }
  deinit { if let session { VTDecompressionSessionInvalidate(session) } }
  // Decode in dependency order on a serial worker. FlightWindow bounds the
  // number of unacknowledged access units at the sender.
  public func decode(_ frame: VideoFrame, output: @escaping (CVPixelBuffer?) -> Void) throws {
    if frame.sets != sets {
      guard frame.sets.count == (codec == .h264 ? 2 : 3) else { throw Packet.Failure.invalid }
      let d =
        try codec == .h264
        ? CMVideoFormatDescription(h264ParameterSets: frame.sets)
        : CMVideoFormatDescription(hevcParameterSets: frame.sets)
      guard Int(d.dimensions.width) == Int(size.width), Int(d.dimensions.height) == Int(size.height)
      else { throw Packet.Failure.invalid }
      var next: VTDecompressionSession?
      let pixelFormat: OSType =
        nativeVideo
        ? (fullRange
          ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
          : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        : kCVPixelFormatType_32BGRA
      let attrs: [CFString: Any] = [
        kCVPixelBufferPixelFormatTypeKey: pixelFormat,
        kCVPixelBufferMetalCompatibilityKey: true,
        kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any],
      ]
      var spec: [CFString: Any] = [:]
      #if os(macOS)
        spec[kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder] = true
      #endif
      try check(
        VTDecompressionSessionCreate(
          allocator: nil, formatDescription: d, decoderSpecification: spec as CFDictionary,
          imageBufferAttributes: attrs as CFDictionary, outputCallback: nil,
          decompressionSessionOut: &next))
      if let session { VTDecompressionSessionInvalidate(session) }
      if let next {
        VTSessionSetProperty(next, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
      }
      session = next
      description = d
      sets = frame.sets
    }
    guard let description, let session, !frame.bytes.isEmpty else { throw Packet.Failure.invalid }
    let n = frame.bytes.count
    var block: CMBlockBuffer?
    try check(
      CMBlockBufferCreateWithMemoryBlock(
        allocator: nil, memoryBlock: nil, blockLength: n, blockAllocator: nil,
        customBlockSource: nil, offsetToData: 0, dataLength: n, flags: 0, blockBufferOut: &block))
    guard let block else { throw Packet.Failure.invalid }
    try frame.bytes.withUnsafeBytes { ptr in
      guard let base = ptr.baseAddress else { throw Packet.Failure.invalid }
      try check(
        CMBlockBufferReplaceDataBytes(
          with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: n))
    }
    var timing = CMSampleTimingInfo(
      duration: CMTime(value: 1, timescale: frameRate),
      presentationTimeStamp: CMTime(
        value: Int64(truncatingIfNeeded: frame.number), timescale: frameRate),
      decodeTimeStamp: .invalid)
    var sample: CMSampleBuffer?
    var length = n
    try check(
      CMSampleBufferCreateReady(
        allocator: nil, dataBuffer: block, formatDescription: description, sampleCount: 1,
        sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1,
        sampleSizeArray: &length, sampleBufferOut: &sample))
    guard let sample else { throw Packet.Failure.invalid }
    try check(
      VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil)
      { status, _, image, _, _ in
        output(status == noErr ? image : nil)
      })
  }
}
