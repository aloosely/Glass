// Glass. Standalone macOS encoder timing probe. See README.md for interpretation.
// Uses synthetic NV12 frames only. Never opens the display, input devices, or network.

import CoreMedia
import CoreVideo
import Foundation
import QuartzCore
import VideoToolbox

// VideoToolbox may deliver callbacks off the submitting thread. All result access is locked.
final class Stats: @unchecked Sendable {
  var times = [Double]()
  var bytes = 0
  var bad = 0
  let lock = NSLock()
  func record(_ start: Double, _ status: OSStatus, _ sample: CMSampleBuffer?) {
    let t = CACurrentMediaTime()
    lock.lock()
    defer { lock.unlock() }
    guard status == 0, let sample else {
      bad += 1
      return
    }
    times.append((t - start) * 1000)
    bytes += sample.totalSampleSize
  }
}
func test(_ w: Int, _ h: Int, _ codec: CMVideoCodecType) {
  let spec: [CFString: Any] = [
    kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true,
    kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true,
  ]
  let attrs: [CFString: Any] = [
    kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
    kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any],
  ]
  var session: VTCompressionSession?
  let s = VTCompressionSessionCreate(
    allocator: nil, width: Int32(w), height: Int32(h), codecType: codec,
    encoderSpecification: spec as CFDictionary, imageBufferAttributes: attrs as CFDictionary,
    compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &session)
  print(w, h, codec == kCMVideoCodecType_H264 ? "H264" : "HEVC", "create", s)
  guard let session else { return }
  defer { VTCompressionSessionInvalidate(session) }
  let props: [CFString: Any] = [
    kVTCompressionPropertyKey_RealTime: true, kVTCompressionPropertyKey_AllowFrameReordering: false,
    kVTCompressionPropertyKey_ExpectedFrameRate: 60,
    kVTCompressionPropertyKey_AverageBitRate: 20_000_000,
    kVTCompressionPropertyKey_MaxKeyFrameInterval: 60,
  ]
  for (k, v) in props {
    let status = VTSessionSetProperty(session, key: k, value: v as CFTypeRef)
    if status != 0 { print(k, status) }
  }
  let code = VTCompressionSessionPrepareToEncodeFrames(session)
  guard code == 0, let pool = VTCompressionSessionGetPixelBufferPool(session) else {
    print("prepare", code)
    return
  }
  var hw: Unmanaged<CFTypeRef>?
  let query = VTSessionCopyProperty(
    session, key: kVTCompressionPropertyKey_UsingHardwareAcceleratedVideoEncoder, allocator: nil,
    valueOut: &hw)
  if query == noErr, let hw {
    print("Hardware acceleration reported:", hw.takeRetainedValue())
  } else {
    print("Hardware acceleration required. Optional status query unavailable:", query)
  }
  // Prebuild a short scrolling glyph-like pattern. Keep setup out of measured callbacks.
  var frames = [CVPixelBuffer]()
  for i in 0..<12 {
    var f: CVPixelBuffer?
    guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &f) == 0, let f else { return }
    CVPixelBufferLockBaseAddress(f, [])
    let stride = CVPixelBufferGetBytesPerRowOfPlane(f, 0)
    let ptr = CVPixelBufferGetBaseAddressOfPlane(f, 0)!.assumingMemoryBound(to: UInt8.self)
    for y in 0..<h {
      let row = ptr + y * stride
      let j = y + 4 * i
      for x in 0..<w {
        let dark =
          (j % 24 < 13 && (x % 10 < 3 || j % 6 == 0) && x % 220 < 176
            && (x / 220 + j / 24) % 5 != 0)
        row[x] = dark ? 52 : UInt8(226 - (x / 400) * 4)
      }
    }
    memset(
      CVPixelBufferGetBaseAddressOfPlane(f, 1)!, 128,
      CVPixelBufferGetBytesPerRowOfPlane(f, 1) * h / 2)
    CVPixelBufferUnlockBaseAddress(f, [])
    frames.append(f)
  }
  let stats = Stats()
  // Pace input at 60 Hz. Discard the first 30 submissions and time the next 180.
  let base = CACurrentMediaTime()
  for i in 0..<210 {
    let delay = base + Double(i) / 60 - CACurrentMediaTime()
    if delay > 0 { Thread.sleep(forTimeInterval: delay) }
    let t = CACurrentMediaTime()
    let status = VTCompressionSessionEncodeFrame(
      session, imageBuffer: frames[i % 12],
      presentationTimeStamp: CMTime(value: Int64(i), timescale: 60),
      duration: CMTime(value: 1, timescale: 60), frameProperties: nil, infoFlagsOut: nil
    ) { status, _, sample in
      if i >= 30 { stats.record(t, status, sample) }
    }
    if status != 0 {
      print("submit error", status)
      return
    }
  }
  let flush = VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
  guard flush == noErr else {
    print("flush error", flush)
    return
  }
  stats.lock.lock()
  defer { stats.lock.unlock() }
  let a = stats.times.sorted()
  print("n", a.count, "bad", stats.bad, "total wall", CACurrentMediaTime() - base)
  guard a.count == 180, stats.bad == 0 else {
    print("Incomplete run. Discard timings.")
    return
  }
  let median = (a[89] + a[90]) / 2
  print(
    String(
      format: "median %.2f ms, p95 %.2f ms, synthetic output %.2f Mbps", median, a[170],
      Double(stats.bytes) * 8 / 3_000_000))
}
// Scale the source to a specified width, rounding the height to an even number for NV12.
let source = CommandLine.arguments.dropFirst().first ?? "m4"
guard ["m4", "m3"].contains(source) else {
  print("Usage: GlassProbe [m4|m3]")
  exit(2)
}
let aspect = source == "m4" ? 1864.0 / 2880 : 1664.0 / 2560
for width in [1920, 2420] {
  let height = 2 * Int((Double(width) * aspect / 2).rounded())
  for codec in [kCMVideoCodecType_H264, kCMVideoCodecType_HEVC] { test(width, height, codec) }
}
