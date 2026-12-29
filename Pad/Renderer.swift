import CoreImage
import GlassCore
import MetalKit
import SwiftUI

struct Desktop: UIViewRepresentable {
  @ObservedObject var client: Client
  let id: UUID
  let screen: CGRect
  func makeUIView(context: UIViewRepresentableContext<Desktop>) -> Surface {
    Surface(client, id, screen)
  }
  func updateUIView(_ view: Surface, context: UIViewRepresentableContext<Desktop>) { view.sync() }
}

#if targetEnvironment(simulator)
  // The simulator can spend longer than an entire connection watchdog starting
  // Metal and compiling the Core Image pipeline. The decoder already produces
  // BGRA. Let Core Animation composite it directly and keep at most one pending
  // buffer, including while the view is waiting for layout.
  final class Renderer: UIView {
    private let picture = CALayer()
    private var pending: (CVPixelBuffer, UUID, UInt64)?
    private var submitted: (UUID, UInt64)?
    private var refresh: CADisplayLink?
    var drawn: ((UUID, UInt64) -> Void)?
    var mapping: Mapping? {
      didSet { setNeedsLayout() }
    }

    init() {
      super.init(frame: .zero)
      backgroundColor = .black
      isUserInteractionEnabled = false
      clipsToBounds = true
      layer.addSublayer(picture)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window == nil {
        refresh?.invalidate()
        refresh = nil
      } else {
        schedule()
      }
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      guard let mapping else { return }
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      picture.frame = mapping.image
      CATransaction.commit()
      schedule()
    }

    func update(_ buffer: CVPixelBuffer, _ stream: UUID, _ n: UInt64) {
      pending = (buffer, stream, n)
      schedule()
    }

    private func schedule() {
      guard refresh == nil, window != nil, pending != nil, !picture.bounds.isEmpty else { return }
      let link = CADisplayLink(target: self, selector: #selector(displayTick))
      link.add(to: .main, forMode: .common)
      refresh = link
    }

    @objc private func displayTick() {
      // Wait for the transaction to reach the presentation tree before
      // acknowledging startup. Never let a newer buffer displace the first
      // submitted frame before it has appeared.
      if let submitted {
        guard picture.presentation()?.contents != nil else { return }
        drawn?(submitted.0, submitted.1)
        self.submitted = nil
      }
      guard let (buffer, stream, n) = pending, let image = makeImage(buffer) else {
        refresh?.invalidate()
        refresh = nil
        return
      }
      pending = nil
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      picture.contents = image
      CATransaction.commit()
      submitted = (stream, n)
    }

    // The provider retains the decoded surface until Core Animation releases
    // its last reference. No full-resolution CPU copy or saved image is needed.
    private func makeImage(_ buffer: CVPixelBuffer) -> CGImage? {
      guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
        CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess
      else { return nil }
      let retained = Unmanaged.passRetained(buffer)
      guard let base = CVPixelBufferGetBaseAddress(buffer),
        let provider = CGDataProvider(
          dataInfo: retained.toOpaque(), data: base,
          size: CVPixelBufferGetDataSize(buffer),
          releaseData: { info, _, _ in
            guard let info else { return }
            let source = Unmanaged<CVPixelBuffer>.fromOpaque(info).takeRetainedValue()
            CVPixelBufferUnlockBaseAddress(source, .readOnly)
          })
      else {
        CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
        retained.release()
        return nil
      }
      let format = CGBitmapInfo.byteOrder32Little.union(
        CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue))
      return CGImage(
        width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer),
        bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: format, provider: provider,
        decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    func freeze() -> UIImage? {
      guard !bounds.isEmpty, picture.contents != nil else { return nil }
      return UIGraphicsImageRenderer(bounds: bounds).image { context in
        layer.render(in: context.cgContext)
      }
    }
  }
#else
  // A single latest image survives backpressure. Only explicit updates,
  // layout changes and GPU completion can schedule another draw.
  final class Renderer: MTKView, MTKViewDelegate {
    private var space = CGColorSpace(name: CGColorSpace.sRGB)!
    func configureColor(wide: Bool) {
      space = CGColorSpace(name: wide ? CGColorSpace.displayP3 : CGColorSpace.sRGB)!
      (layer as? CAMetalLayer)?.colorspace = space
    }
    private lazy var ci: CIContext = {
      let gpu = device ?? MTLCreateSystemDefaultDevice()
      if let gpu {
        return CIContext(
          mtlDevice: gpu, options: [.cacheIntermediates: false, .workingColorSpace: NSNull()])
      }
      return CIContext(options: [.cacheIntermediates: false, .workingColorSpace: NSNull()])
    }()
    private let commands: MTLCommandQueue?
    private var schedule = DrawSchedule()
    private var videoPass: VideoPass?
    private var consecutiveGPUErrors = 0
    private var retrying = false
    private var lastUpdate = 0.0
    private var settling = false
    private var restoreScheduled = false
    var profile: StreamProfile = .automatic {
      didSet {
        let fast = profile == .highRefresh
        let count = fast ? 3 : 2
        schedule.limit = count
        if let metal = layer as? CAMetalLayer, metal.maximumDrawableCount != count {
          metal.maximumDrawableCount = count
        }
      }
    }
    private var latest: CVPixelBuffer?
    private var streamID = UUID()
    private var number: UInt64 = 0
    weak var timing: StageRecorder?
    private var arrived: Double?
    private var sharpness: Float {
      switch profile {
      case .text: return settling ? 0.12 : 0.34
      case .automatic: return settling ? 0 : 0.18
      default: return 0
      }
    }
    var visible: ((UUID, UInt64, Double) -> Void)?
    var drawn: ((UUID, UInt64) -> Void)?
    var mapping: Mapping? {
      didSet {
        if mapping?.image != oldValue?.image || mapping?.viewport != oldValue?.viewport {
          invalidateImage()
        }
      }
    }
    init() {
      let gpu = MTLCreateSystemDefaultDevice()
      commands = gpu?.makeCommandQueue()
      videoPass = VideoPass.ready
      super.init(frame: .zero, device: gpu)
      delegate = self
      // Enable GPU lossless framebuffer compression (AFBC/TBDR) when Metal
      // VideoPass is active; fall back to false only if Core Image is needed.
      framebufferOnly = videoPass != nil
      (layer as? CAMetalLayer)?.colorspace = space
      isPaused = true
      enableSetNeedsDisplay = false
      if videoPass == nil {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
          let pass = VideoPass.prepared
          DispatchQueue.main.async {
            guard let self else { return }
            self.videoPass = pass
            if pass != nil {
              self.framebufferOnly = true
              self.invalidateImage()
            }
          }
        }
      }
      isUserInteractionEnabled = false
      backgroundColor = .black
      preferredFramesPerSecond = 120
    }
    deinit { videoPass?.flush() }
    required init(coder: NSCoder) { fatalError() }
    func update(_ buffer: CVPixelBuffer, _ stream: UUID, _ n: UInt64) {
      let time = CACurrentMediaTime()
      if arrived != nil, let timing {
        timing.detail.framesMerged = (timing.detail.framesMerged ?? 0) + 1
      }
      latest = buffer
      streamID = stream
      number = n
      arrived = time
      if time - lastUpdate < 0.075 && (profile == .text || profile == .automatic) {
        settling = true
        restoreDetail()
      }
      lastUpdate = time
      invalidateImage()
    }
    private func restoreDetail() {
      guard !restoreScheduled else { return }
      restoreScheduled = true
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
        guard let self else { return }
        self.restoreScheduled = false
        if CACurrentMediaTime() - self.lastUpdate < 0.15 {
          self.restoreDetail()
          return
        }
        self.settling = false
        self.invalidateImage()
      }
    }
    override func didMoveToWindow() {
      super.didMoveToWindow()
      invalidateImage()
    }
    private func invalidateImage() {
      guard window != nil, latest != nil, mapping != nil, !bounds.isEmpty, !retrying else { return }
      if schedule.inFlight == schedule.limit && !schedule.hasPending { timing?.detail.gpuBusy += 1 }
      if schedule.invalidate() { enqueueDraw() }
    }
    private func enqueueDraw() {
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        if self.window != nil, self.mapping != nil, !self.bounds.isEmpty {
          self.draw()
        } else if let ticket = self.schedule.begin() {
          _ = self.schedule.finish(ticket)
        }
      }
    }
    private func retry(_ ticket: UInt64) {
      _ = schedule.finish(ticket)
      guard !retrying else { return }
      retrying = true
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
        self?.retrying = false
        self?.invalidateImage()
      }
    }
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { invalidateImage() }
    private func composite(_ size: CGSize) -> CIImage? {
      guard let mapping, let latest, bounds.width > 0, bounds.height > 0 else { return nil }
      let source = CIImage(cvPixelBuffer: latest, options: [.colorSpace: space])
      let src =
        sharpness > 0
        ? source.clampedToExtent().applyingFilter(
          "CISharpenLuminance", parameters: [kCIInputSharpnessKey: sharpness]
        ).cropped(to: source.extent) : source
      let r = mapping.image
      let x = size.width / bounds.width
      let y = size.height / bounds.height
      let transform = CGAffineTransform(
        a: r.width * x / src.extent.width, b: 0, c: 0, d: r.height * y / src.extent.height,
        tx: r.minX * x, ty: size.height - r.maxY * y)
      return src.transformed(by: transform).composited(over: CIImage(color: .black)).cropped(
        to: CGRect(origin: .zero, size: size))
    }
    func freeze() -> UIImage? {
      guard let image = composite(drawableSize),
        let result = ci.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: space)
      else { return nil }
      return UIImage(cgImage: result, scale: contentScaleFactor, orientation: .up)
    }
    func draw(in view: MTKView) {
      let start = CACurrentMediaTime()
      guard let ticket = schedule.begin() else { return }
      guard let latest, let mapping, !bounds.isEmpty else {
        _ = schedule.finish(ticket)
        return
      }
      let wait = CACurrentMediaTime()
      guard let drawable = currentDrawable, let command = commands?.makeCommandBuffer() else {
        timing?.detail.drawableMiss += 1
        retry(ticket)
        return
      }
      if let arrived { timing?.record(.drawWait, start - arrived) }
      arrived = nil
      timing?.record(.drawableWait, CACurrentMediaTime() - wait)
      let sx = CGFloat(drawable.texture.width) / bounds.width
      let sy = CGFloat(drawable.texture.height) / bounds.height
      let r = mapping.image
      let rect = SIMD4<Float>(
        Float(r.minX * sx), Float(r.minY * sy), Float(r.width * sx), Float(r.height * sy))
      if videoPass?.render(
        latest, rect: rect, amount: sharpness, target: drawable.texture, command: command) == true
      {
        if let timing { timing.detail.metalFrames = (timing.detail.metalFrames ?? 0) + 1 }
      } else {
        if framebufferOnly {
          framebufferOnly = false
          retry(ticket)
          return
        }
        guard let image = composite(drawableSize) else {
          retry(ticket)
          return
        }
        if let timing { timing.detail.fallbackFrames = (timing.detail.fallbackFrames ?? 0) + 1 }
        ci.render(
          image, to: drawable.texture, commandBuffer: command, bounds: image.extent,
          colorSpace: space)
      }
      let stream = streamID
      let frame = number
      let commit = CACurrentMediaTime()
      timing?.record(.renderCPU, commit - start)
      drawable.addPresentedHandler { [weak self] shown in
        let time = shown.presentedTime
        guard time > 0 else { return }
        DispatchQueue.main.async {
          self?.timing?.record(.commitToVisible, time - commit)
          self?.visible?(stream, frame, max(0, CACurrentMediaTime() - time))
        }
      }
      command.addCompletedHandler { [weak self] buffer in
        let success = buffer.status == .completed
        let began = buffer.gpuStartTime
        let ended = buffer.gpuEndTime
        DispatchQueue.main.async {
          guard let self else { return }
          guard success else {
            self.timing?.detail.gpuErrors += 1
            self.consecutiveGPUErrors += 1
            let canFallBack = self.videoPass != nil && self.consecutiveGPUErrors >= 3
            if canFallBack {
              self.videoPass = nil
              self.framebufferOnly = false
            }
            if self.schedule.finish(ticket) {
              self.enqueueDraw()
            } else if self.consecutiveGPUErrors <= 3 {
              self.invalidateImage()
            }
            return
          }
          self.consecutiveGPUErrors = 0
          if self.schedule.finish(ticket) { self.enqueueDraw() }
          if began > 0, ended >= began {
            self.timing?.record(.gpuWait, began - commit)
            self.timing?.record(.gpu, ended - began)
          }
          self.drawn?(stream, frame)
        }
      }
      command.present(drawable)
      command.commit()
    }
  }
#endif
