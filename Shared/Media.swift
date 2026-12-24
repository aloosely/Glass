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
  private let rewriteLevel: (idc: UInt8, highTier: Bool)?

  private static func hevcLevel(width: Int, height: Int, fps: Int, bitrate: Int) -> (
    idc: UInt8, highTier: Bool
  ) {
    let table: [(idc: UInt8, pic: Int, rate: Int, main: Int, high: Int)] = [
      (153, 8_912_896, 534_773_760, 40_000_000, 160_000_000),  // 5.1
      (156, 8_912_896, 1_069_547_520, 60_000_000, 240_000_000),  // 5.2
      (180, 35_651_584, 1_069_547_520, 60_000_000, 240_000_000),  // 6.0
      (183, 35_651_584, 2_139_095_040, 120_000_000, 480_000_000),  // 6.1
      (186, 35_651_584, 4_278_190_080, 240_000_000, 800_000_000),  // 6.2
    ]
    let pic = width * height
    let sampleRate = pic * fps
    let row = table.first { pic <= $0.pic && sampleRate <= $0.rate && bitrate <= $0.high }
      ?? table[table.count - 1]
    return (row.idc, row.idc > table[0].idc || bitrate > table[0].main)
  }

  private static func patchParameterSet(_ set: Data, idc: UInt8, highTier: Bool) -> Data {
    let bytes = [UInt8](set)
    guard bytes.count >= 2 else { return set }
    let offset: Int
    switch (bytes[0] >> 1) & 0x3F {
    case 32: offset = 4  // VPS
    case 33: offset = 1  // SPS
    default: return set
    }
    var pos: [Int] = []
    var payload = 0
    var zeros = 0
    for i in 2..<bytes.count {
      if zeros >= 2, bytes[i] == 3 {
        zeros = 0
        continue
      }
      if payload == offset || payload == offset + 11 { pos.append(i) }
      if payload == offset + 11 { break }
      payload += 1
      zeros = bytes[i] == 0 ? zeros + 1 : 0
    }
    guard pos.count == 2, idc > 3, bytes[pos[0]] & ~0x20 != 0 else { return set }
    var out = bytes
    out[pos[0]] = highTier ? (out[pos[0]] | 0x20) : (out[pos[0]] & ~0x20)
    out[pos[1]] = idc
    return Data(out)
  }

  public init(
    width: Int, height: Int, codec: Codec, bitrate: Int, fps: Int = 60, wideColor: Bool = false,
    prioritizeSpeed: Bool = false
  ) throws {
    guard fps == 30 || fps == 60 || fps == 120 else { throw Packet.Failure.invalid }
    frameRate = Int32(fps)
    rewriteLevel = codec == .hevc ? Self.hevcLevel(width: width, height: height, fps: fps, bitrate: bitrate) : nil
    let spec: [CFString: Any] = [
      kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true,
      kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true,
    ]
    var value: VTCompressionSession?
    try check(
      VTCompressionSessionCreate(
        allocator: nil, width: Int32(width), height: Int32(height),
        codecType: codec == .h264 ? kCMVideoCodecType_H264 : kCMVideoCodecType_HEVC,
        encoderSpecification: spec as CFDictionary, imageBufferAttributes: nil,
        compressedDataAllocator: nil,
        outputCallback: nil, refcon: nil, compressionSessionOut: &value))
    guard let value else { throw Packet.Failure.invalid }
    session = value
    // Apple Silicon's hardware HEVC encoder enters a slow power-saving mode after
    // 3 * ExpectedFrameRate frames (~3s at 60/120). Setting ExpectedFrameRate to
    // 60_000 keeps full hardware clock speed (~6-8 ms/frame at 120 fps), while
    // patching VPS/SPS general_level_idc preserves standard decoder compatibility.
    let expectedRate = codec == .hevc ? 60_000 : fps
    var properties: [CFString: Any] = [
      kVTCompressionPropertyKey_RealTime: true,
      kVTCompressionPropertyKey_ColorPrimaries: wideColor
        ? kCVImageBufferColorPrimaries_P3_D65 : kCVImageBufferColorPrimaries_ITU_R_709_2,
      kVTCompressionPropertyKey_TransferFunction: kCVImageBufferTransferFunction_sRGB,
      kVTCompressionPropertyKey_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
      kVTCompressionPropertyKey_AllowFrameReordering: false,
      kVTCompressionPropertyKey_ExpectedFrameRate: expectedRate,
      // Each new stream already starts with a sync frame and TCP is reliable.
      // Use a long safety interval so periodic IDR bursts don't stall pacing.
      kVTCompressionPropertyKey_MaxKeyFrameInterval: fps * 30,
      kVTCompressionPropertyKey_AverageBitRate: bitrate,
      kVTCompressionPropertyKey_DataRateLimits: [max(bitrate / 8 * 135 / 100, 250_000), 1] as CFArray,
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
    VTSessionSetProperty(
      session, key: kVTCompressionPropertyKey_DataRateLimits,
      value: [max(rate / 8 * 135 / 100, 250_000), 1] as CFArray)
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
        let rawSets = Array(format.parameterSets)
        let sets: [Data]
        if let level = self.rewriteLevel {
          sets = rawSets.map { Self.patchParameterSet($0, idc: level.idc, highTier: level.highTier) }
        } else {
          sets = rawSets
        }
        output(VideoFrame(stream, number, sets, bytes))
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
