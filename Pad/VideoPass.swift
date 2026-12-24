import CoreVideo
import Foundation
import Metal

// Both SDR modes use the 709 YCbCr matrix and sRGB transfer. Conversion is
// straight into nonlinear RGB. The layer labels those bytes sRGB or P3.
final class VideoPass: @unchecked Sendable {
  // Prepare once while the encrypted link is connecting. All rendering
  // still occurs on the main queue with one renderer per active stream.
  static let prepared = MTLCreateSystemDefaultDevice().flatMap { VideoPass(device: $0) }
  private static let lock = NSLock()
  private static var _ready: VideoPass?
  static var ready: VideoPass? {
    lock.lock()
    defer { lock.unlock() }
    return _ready
  }
  static func warmUp() {
    DispatchQueue.global(qos: .userInitiated).async {
      let pass = prepared
      lock.lock()
      _ready = pass
      lock.unlock()
    }
  }
  private let pipeline: MTLRenderPipelineState
  private let cache: CVMetalTextureCache
  private var renders = 0
  private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    vertex float4 glassTriangle(uint index [[vertex_id]]) {
      float2 xy = float2(float((index << 1) & 2), float(index & 2));
      return float4(xy * 2.0 - 1.0, 0.0, 1.0);
    }
    fragment half4 glassDisplay(float4 point [[position]],
      constant float4& rect [[buffer(0)]], constant float2& params [[buffer(1)]],
      texture2d<float> yPlane [[texture(0)]], texture2d<float> uvPlane [[texture(1)]]) {
      float2 uv = (point.xy - rect.xy) / rect.zw;
      if (any(uv < 0.0) || any(uv >= 1.0)) return half4(0,0,0,1);
      constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
      float amount = params.x;
      float fullRange = params.y;
      float y = yPlane.sample(s, uv).r;
      if (amount > 0.0) {
        float2 stepX = float2(1.0 / float(yPlane.get_width()), 0);
        float2 stepY = float2(0, 1.0 / float(yPlane.get_height()));
        float mean = 0.25 * (yPlane.sample(s, uv + stepX).r + yPlane.sample(s, uv - stepX).r
            + yPlane.sample(s, uv + stepY).r + yPlane.sample(s, uv - stepY).r);
        y += clamp((y - mean) * amount, -0.045, 0.045);
      }
      float2 c;
      if (fullRange > 0.5) {
        c = uvPlane.sample(s, uv).rg - 0.5;
      } else {
        y = (255.0*y - 16.0)/219.0;
        c = (255.0*uvPlane.sample(s, uv).rg - 128.0)/224.0;
      }
      float3 rgb = y + float3(1.5748*c.y, -0.187324*c.x - 0.468124*c.y, 1.8556*c.x);
      return half4(half3(saturate(rgb)), 1);
    }
    """
  init?(device: MTLDevice) {
    var cache: CVMetalTextureCache?
    guard CVMetalTextureCacheCreate(nil, nil, device, nil, &cache) == kCVReturnSuccess, let cache
    else { return nil }
    do {
      let library = try device.makeLibrary(source: Self.source, options: nil)
      let pass = MTLRenderPipelineDescriptor()
      pass.vertexFunction = library.makeFunction(name: "glassTriangle")
      pass.fragmentFunction = library.makeFunction(name: "glassDisplay")
      pass.colorAttachments[0].pixelFormat = .bgra8Unorm
      pipeline = try device.makeRenderPipelineState(descriptor: pass)
      self.cache = cache
    } catch { return nil }
  }

  func render(
    _ buffer: CVPixelBuffer, rect: SIMD4<Float>, amount: Float,
    target: MTLTexture, command: MTLCommandBuffer
  ) -> Bool {
    let fmt = CVPixelBufferGetPixelFormatType(buffer)
    let isFull = fmt == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
    guard
      (isFull || fmt == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
      target.pixelFormat == .bgra8Unorm, rect.z > 0, rect.w > 0
    else { return false }
    func plane(_ index: Int, _ format: MTLPixelFormat) -> CVMetalTexture? {
      var plane: CVMetalTexture?
      guard
        CVMetalTextureCacheCreateTextureFromImage(
          nil, cache, buffer, nil, format,
          CVPixelBufferGetWidthOfPlane(buffer, index), CVPixelBufferGetHeightOfPlane(buffer, index),
          index, &plane) == kCVReturnSuccess
      else { return nil }
      return plane
    }
    guard let y = plane(0, .r8Unorm), let uv = plane(1, .rg8Unorm),
      let luma = CVMetalTextureGetTexture(y), let chroma = CVMetalTextureGetTexture(uv)
    else { return false }
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = target
    pass.colorAttachments[0].loadAction = .dontCare
    pass.colorAttachments[0].storeAction = .store
    guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return false }
    var area = rect
    var params = SIMD2<Float>(amount, isFull ? 1.0 : 0.0)
    encoder.setRenderPipelineState(pipeline)
    encoder.setFragmentTexture(luma, index: 0)
    encoder.setFragmentTexture(chroma, index: 1)
    encoder.setFragmentBytes(&area, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
    encoder.setFragmentBytes(&params, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
    encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    encoder.endEncoding()
    renders &+= 1
    if renders.isMultiple(of: 60) { CVMetalTextureCacheFlush(cache, 0) }
    command.addCompletedHandler { _ in withExtendedLifetime((buffer, y, uv)) {} }
    return true
  }
  func flush() { CVMetalTextureCacheFlush(cache, 0) }
}
