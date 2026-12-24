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
    private var pending: (CVPixelBuffer, UInt64)?
    private var submitted: UInt64 = 0
    private var refresh: CADisplayLink?
    var drawn: ((UInt64) -> Void)?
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

    func update(_ buffer: CVPixelBuffer, _ n: UInt64) {
      pending = (buffer, n)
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
      if submitted != 0 {
        guard picture.presentation()?.contents != nil else { return }
        drawn?(submitted)
        submitted = 0
      }
      guard let (buffer, n) = pending, let image = makeImage(buffer) else {
        refresh?.invalidate()
        refresh = nil
        return
      }
      pending = nil
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      picture.contents = image
      CATransaction.commit()
      submitted = n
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
  // The view retains one decoded buffer. Core Image scales and letterboxes it in
  // a Metal command buffer only when a frame or the local transform changes.
  final class Renderer: MTKView, MTKViewDelegate {
    private var space = CGColorSpace(name: CGColorSpace.sRGB)!
    func configureColor(wide: Bool) {
      space = CGColorSpace(name: wide ? CGColorSpace.displayP3 : CGColorSpace.sRGB)!
      (layer as? CAMetalLayer)?.colorspace = space
    }
    private let ci: CIContext
    private let commands: MTLCommandQueue
    private let slots = DispatchSemaphore(value: 2)
    private var latest: CVPixelBuffer?
    private var number: UInt64 = 0
    private var scheduled = false
    weak var timing: StageRecorder?
    private var arrived: Double?
    var sharp = false
    var visible: ((UInt64, Double) -> Void)?
    var drawn: ((UInt64) -> Void)?
    var mapping: Mapping? { didSet { setNeedsDisplay() } }
    init() {
      let gpu = MTLCreateSystemDefaultDevice()!
      ci = CIContext(
        mtlDevice: gpu, options: [.cacheIntermediates: false, .workingColorSpace: NSNull()])
      commands = gpu.makeCommandQueue()!
      super.init(frame: .zero, device: gpu)
      delegate = self
      framebufferOnly = false
      (layer as? CAMetalLayer)?.colorspace = space
      isPaused = true
      enableSetNeedsDisplay = true
      isUserInteractionEnabled = false
      backgroundColor = .black
      preferredFramesPerSecond = 120
    }
    required init(coder: NSCoder) { fatalError() }
    func update(_ buffer: CVPixelBuffer, _ n: UInt64) {
      latest = buffer
      number = n
      arrived = CACurrentMediaTime()
      // Flush a burst once on the next turn, without waiting for UIKit's
      // next invalidation pass. Keep layout and GPU backpressure on demand.
      guard !scheduled else { return }
      scheduled = true
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        self.scheduled = false
        guard self.window != nil, self.mapping != nil else {
          self.setNeedsDisplay()
          return
        }
        self.draw()
      }
    }
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { setNeedsDisplay() }
    private func composite(_ size: CGSize) -> CIImage? {
      guard let mapping, let latest, bounds.width > 0, bounds.height > 0 else { return nil }
      let source = CIImage(cvPixelBuffer: latest, options: [.colorSpace: space])
      let src =
        sharp
        ? source.clampedToExtent().applyingFilter(
          "CISharpenLuminance", parameters: [kCIInputSharpnessKey: 0.32]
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
      guard let image = composite(drawableSize) else { return }
      guard slots.wait(timeout: .now()) == .success else {
        timing?.detail.gpuBusy += 1
        setNeedsDisplay()
        return
      }
      let wait = CACurrentMediaTime()
      guard let drawable = currentDrawable, let command = commands.makeCommandBuffer() else {
        timing?.detail.drawableMiss += 1
        slots.signal()
        setNeedsDisplay()
        return
      }
      if let arrived { timing?.record(.drawWait, start - arrived) }
      arrived = nil
      timing?.record(.drawableWait, CACurrentMediaTime() - wait)
      ci.render(
        image, to: drawable.texture, commandBuffer: command, bounds: image.extent,
        colorSpace: space)
      let frame = number
      let commit = CACurrentMediaTime()
      timing?.record(.renderCPU, commit - start)
      drawable.addPresentedHandler { [weak self] shown in
        let time = shown.presentedTime
        guard time > 0 else { return }
        DispatchQueue.main.async {
          self?.timing?.record(.commitToVisible, time - commit)
          self?.visible?(frame, max(0, CACurrentMediaTime() - time))
        }
      }
      command.addCompletedHandler { [weak self, slots] buffer in
        slots.signal()
        let success = buffer.status == .completed
        let began = buffer.gpuStartTime
        let ended = buffer.gpuEndTime
        DispatchQueue.main.async {
          guard let self else { return }
          guard success else {
            self.timing?.detail.gpuErrors += 1
            return
          }
          if began > 0, ended >= began {
            self.timing?.record(.gpuWait, began - commit)
            self.timing?.record(.gpu, ended - began)
          }
          self.drawn?(frame)
        }
      }
      command.present(drawable)
      command.commit()
    }
  }
#endif
