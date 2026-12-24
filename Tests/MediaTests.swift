import CoreMedia
import CoreVideo
import Network
import XCTest

@testable import GlassCore

final class MediaTests: XCTestCase {
  func testExtendedDesktopAt120EncoderSetting() throws {
    try loopback(.hevc, width: 2420, height: 1668, nv12: true, fps: 120)
  }
  func testMultiFrame120FpsFullRangeHEVC() throws {
    let width = 2420
    let height = 1668
    let encoder = try Encoder(
      width: width, height: height, codec: .hevc, bitrate: 55_000_000, fps: 120, wideColor: true)
    let decoder = Decoder(.hevc, width: width, height: height, nativeVideo: true, fullRange: true, fps: 120)
    var image: CVPixelBuffer?
    XCTAssertEqual(
      CVPixelBufferCreate(
        nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
        [kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]] as CFDictionary, &image), 0)
    let buffer = try XCTUnwrap(image)
    let stream = UUID()
    var decoded = 0
    for i in 1...15 {
      CVPixelBufferLockBaseAddress(buffer, [])
      let y = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!
      let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
      memset(y, Int32((i * 15) & 0xFF), stride * height)
      memset(
        CVPixelBufferGetBaseAddressOfPlane(buffer, 1)!, 128,
        CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) * (height / 2))
      CVPixelBufferUnlockBaseAddress(buffer, [])
      let exp = expectation(description: "frame \(i)")
      let pts = CMTime(value: Int64(i), timescale: 120)
      try encoder.encode(buffer, stream: stream, number: UInt64(i), time: pts) { frame in
        guard let frame, !frame.bytes.isEmpty else {
          XCTFail("Dropped frame \(i)")
          exp.fulfill()
          return
        }
        do {
          try decoder.decode(frame) { out in
            if out != nil { decoded += 1 }
            exp.fulfill()
          }
        } catch {
          XCTFail("Decode failed on frame \(i): \(error)")
          exp.fulfill()
        }
      }
      wait(for: [exp], timeout: 2)
    }
    XCTAssertEqual(decoded, 15)
  }
  func testH264() throws { try loopback(.h264) }
  func testHEVC() throws { try loopback(.hevc) }
  func testDesktopSizeH264() throws {
    try loopback(.h264, width: 2420, height: 1566, nv12: true)
  }
  private func loopback(
    _ codec: Codec, width: Int = 640, height: Int = 480, nv12: Bool = false, fps: Int = 60
  )
    throws
  {
    let key = NetworkPolicy.key()
    let listener = try NWListener(using: NetworkPolicy.parameters(key, nearby: false))
    let encoder = try Encoder(
      width: width, height: height, codec: codec, bitrate: nv12 ? 20_000_000 : 2_000_000, fps: fps)
    let decoder = Decoder(codec, width: width, height: height)
    var image: CVPixelBuffer?
    XCTAssertEqual(
      CVPixelBufferCreate(
        nil, width, height,
        nv12 ? kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange : kCVPixelFormatType_32BGRA,
        [kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]] as CFDictionary, &image), 0)
    let buffer = try XCTUnwrap(image)
    CVPixelBufferLockBaseAddress(buffer, [])
    if nv12 {
      // Match ScreenCaptureKit's video range and non-macroblock-aligned output.
      // Neutral chroma with alternating luminance bands makes both ends testable.
      let y = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!
      let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
      for row in 0..<height {
        memset(y.advanced(by: row * stride), (row / 32).isMultiple(of: 2) ? 188 : 60, stride)
      }
      memset(
        CVPixelBufferGetBaseAddressOfPlane(buffer, 1)!, 128,
        CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) * (height / 2))
    } else {
      memset(
        CVPixelBufferGetBaseAddress(buffer)!, 200, CVPixelBufferGetBytesPerRow(buffer) * height)
    }
    CVPixelBufferUnlockBaseAddress(buffer, [])
    let done = expectation(description: "Decoded over TLS")
    var client: Link?
    var server: Link?
    let id = UUID()
    listener.newConnectionHandler = { c in
      server = Link(c)
      server?.ready = {
        do {
          try encoder.encode(buffer, stream: id, number: 1, time: .zero) { frame in
            guard let frame else { return XCTFail() }
            DispatchQueue.main.async { server?.write(.video(frame)) }
          }
        } catch { XCTFail(String(describing: error)) }
      }
      server?.start()
    }
    listener.stateUpdateHandler = { state in
      guard case .ready = state, let port = listener.port else { return }
      client = Link(
        NWConnection(
          host: "127.0.0.1", port: port, using: NetworkPolicy.parameters(key, nearby: false)))
      client?.received = { packet in
        guard case .video(let frame) = packet, frame.stream == id else { return XCTFail() }
        do {
          try decoder.decode(frame) { output in
            guard let output else { return XCTFail() }
            XCTAssertEqual(CVPixelBufferGetWidth(output), width)
            XCTAssertEqual(CVPixelBufferGetHeight(output), height)
            CVPixelBufferLockBaseAddress(output, .readOnly)
            let pixel = CVPixelBufferGetBaseAddress(output)!.load(as: UInt8.self)
            if nv12 {
              let offset = CVPixelBufferGetBytesPerRow(output) * 48 + (width - 1) * 4
              let dark = CVPixelBufferGetBaseAddress(output)!.load(
                fromByteOffset: offset, as: UInt8.self)
              XCTAssertEqual(Int(dark), 51, accuracy: 6)
            }
            CVPixelBufferUnlockBaseAddress(output, .readOnly)
            XCTAssertEqual(Int(pixel), 200, accuracy: 6)
            done.fulfill()
          }
        } catch { XCTFail(String(describing: error)) }
      }
      client?.start()
    }
    listener.start(queue: .main)
    wait(for: [done], timeout: 10)
    listener.cancel()
    server?.close()
    client?.close()
  }
}

extension MediaTests {
  func testRedPatchThroughNativeVideo() throws { try checkPatch(wide: false) }
  func testP3ThroughNativeVideo() throws { try checkPatch(wide: true) }

  private func checkPatch(wide: Bool) throws {
    for codec in [Codec.hevc, .h264] {
      let encoder = try Encoder(
        width: 640, height: 480, codec: codec, bitrate: 4_000_000, wideColor: wide)
      let decoder = Decoder(codec, width: 640, height: 480, nativeVideo: true)
      var input: CVPixelBuffer?
      XCTAssertEqual(
        CVPixelBufferCreate(
          nil, 640, 480, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
          [kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]] as CFDictionary, &input), 0)
      let buffer = try XCTUnwrap(input)
      CVPixelBufferLockBaseAddress(buffer, [])
      // 709 video-range red, Y/Cb/Cr = 63/102/240.
      memset(
        CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!, 63,
        CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) * 480)
      let uv = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)!.assumingMemoryBound(to: UInt8.self)
      for i in stride(from: 0, to: CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) * 240, by: 2) {
        uv[i] = 102
        uv[i + 1] = 240
      }
      CVPixelBufferUnlockBaseAddress(buffer, [])
      let done = expectation(description: "Native video color")
      try encoder.encode(buffer, stream: UUID(), number: 1, time: .zero) { frame in
        defer { done.fulfill() }
        guard let frame else { return XCTFail("Encoder returned no sample") }
        do {
          let format =
            try codec == .h264
            ? CMVideoFormatDescription(h264ParameterSets: frame.sets)
            : CMVideoFormatDescription(hevcParameterSets: frame.sets)
          let primaries =
            CMFormatDescriptionGetExtension(
              format, extensionKey: kCMFormatDescriptionExtension_ColorPrimaries) as? String
          XCTAssertEqual(
            primaries,
            (wide ? kCVImageBufferColorPrimaries_P3_D65 : kCVImageBufferColorPrimaries_ITU_R_709_2)
              as String)
          let transfer =
            CMFormatDescriptionGetExtension(
              format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
          XCTAssertEqual(transfer, kCVImageBufferTransferFunction_sRGB as String)
          let matrix =
            CMFormatDescriptionGetExtension(
              format, extensionKey: kCMFormatDescriptionExtension_YCbCrMatrix) as? String
          XCTAssertEqual(matrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String)
          try decoder.decode(frame) { output in
            guard let output else { return XCTFail("Decoder returned no sample") }
            XCTAssertEqual(
              CVPixelBufferGetPixelFormatType(output),
              kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
            CVPixelBufferLockBaseAddress(output, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(output, .readOnly) }
            let y = CVPixelBufferGetBaseAddressOfPlane(output, 0)!.assumingMemoryBound(
              to: UInt8.self)
            let uv = CVPixelBufferGetBaseAddressOfPlane(output, 1)!.assumingMemoryBound(
              to: UInt8.self)
            XCTAssertEqual(Int(y[0]), 63, accuracy: 4)
            XCTAssertEqual(Int(uv[0]), 102, accuracy: 4)
            XCTAssertEqual(Int(uv[1]), 240, accuracy: 4)
          }
        } catch { XCTFail(String(describing: error)) }
      }
      wait(for: [done], timeout: 5)
    }
  }
}
