import CoreMedia
import CoreVideo
import Network
import XCTest

@testable import GlassCore

final class MediaTests: XCTestCase {
  func testExtendedDesktopAt120EncoderSetting() throws {
    try loopback(.hevc, width: 2420, height: 1668, nv12: true, fps: 120)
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
