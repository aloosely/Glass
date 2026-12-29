import CoreVideo
import Foundation
import Metal

// A synthetic 709 color chart. No capture permissions or real desktop data.
@main enum Probe {
  static func main() {
    guard let gpu = MTLCreateSystemDefaultDevice(), let queue = gpu.makeCommandQueue(),
      let pass = VideoPass(device: gpu)
    else {
      print("Metal pipeline unavailable")
      exit(1)
    }
    for fullRange in [false, true] {
      checkChart(queue: queue, pass: pass, fullRange: fullRange)
    }
    print(
      "PASS · Metal full and video range black, white, red, blue and letterbox at four sharpening levels"
    )
  }

  static func checkChart(queue: MTLCommandQueue, pass: VideoPass, fullRange: Bool) {
    let gpu = queue.device
    let d = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .bgra8Unorm, width: 192, height: 128, mipmapped: false)
    d.usage = .renderTarget
    d.storageMode = .shared
    let target = gpu.makeTexture(descriptor: d)!
    var image: CVPixelBuffer?
    let attrs =
      [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:]]
      as CFDictionary
    precondition(
      CVPixelBufferCreate(
        nil, 128, 128,
        fullRange
          ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
          : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attrs, &image) == 0)
    let buffer = image!
    CVPixelBufferLockBaseAddress(buffer, [])
    let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!.assumingMemoryBound(to: UInt8.self)
    let uv = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)!.assumingMemoryBound(to: UInt8.self)
    let colors: [[UInt8]] =
      fullRange
      ? [[0, 128, 128], [255, 128, 128], [54, 99, 255], [18, 255, 116]]
      : [[16, 128, 128], [235, 128, 128], [63, 102, 240], [32, 240, 118]]
    for y in 0..<128 {
      for x in 0..<128 {
        let c = colors[(y / 64) * 2 + x / 64]
        luma[y * CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) + x] = c[0]
        if y % 2 == 0 {
          uv[(y / 2) * CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) + x] = c[1 + x % 2]
        }
      }
    }
    CVPixelBufferUnlockBaseAddress(buffer, [])
    for gain: Float in [0, 0.12, 0.18, 0.34] {
      let cmd = queue.makeCommandBuffer()!
      precondition(
        pass.render(
          buffer, rect: SIMD4<Float>(32, 0, 128, 128), amount: gain, target: target, command: cmd))
      cmd.commit()
      cmd.waitUntilCompleted()
      precondition(cmd.status == .completed)
      for (x, y, b, g, r) in [
        (16, 32, 0, 0, 0), (64, 32, 0, 0, 0), (128, 32, 255, 255, 255),
        (64, 96, 0, 0, 255), (128, 96, 255, 0, 0), (176, 96, 0, 0, 0),
      ] {
        var pixel = [UInt8](repeating: 0, count: 4)
        pixel.withUnsafeMutableBytes {
          target.getBytes(
            $0.baseAddress!, bytesPerRow: 4, from: MTLRegionMake2D(x, y, 1, 1), mipmapLevel: 0)
        }
        guard zip(pixel, [b, g, r, 255]).allSatisfy({ abs(Int($0.0) - $0.1) <= 3 }) else {
          print("Color mismatch", x, y, pixel)
          exit(2)
        }
      }
    }
  }
}
