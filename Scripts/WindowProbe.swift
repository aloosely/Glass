import AppKit
import GlassCore
import ScreenCaptureKit

// This process creates one nonactivating panel. Only its own panel is
// eligible for capture. No mouse events, keystrokes or files are produced.
@main
final class WindowProbe: NSObject, NSApplicationDelegate {
  private var panel: NSPanel!
  private var stream: Capture?
  private var decoder: Decoder?
  private var colors = Set<Int>()
  private var count = 0
  private var updates: Timer?
  private var done = false
  static func main() {
    let app = NSApplication.shared
    let delegate = WindowProbe()
    app.setActivationPolicy(.accessory)
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    panel = NSPanel(
      contentRect: CGRect(x: 38, y: 100, width: 240, height: 150),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.title = "Glass window test"
    panel.ignoresMouseEvents = true
    panel.hidesOnDeactivate = false
    panel.isOpaque = true
    panel.backgroundColor = .systemBlue
    panel.orderFrontRegardless()
    var index = 0
    updates = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
      index += 1
      self?.panel.backgroundColor = index.isMultiple(of: 2) ? .systemBlue : .systemRed
      self?.panel.display()
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 14) { self.finish("Timed out") }
    Task { @MainActor [self] in
      do {
        try await Task.sleep(nanoseconds: 250_000_000)
        let content = try await SCShareableContent.currentProcess
        guard
          let window = content.windows.first(where: {
            $0.windowID == CGWindowID(panel.windowNumber)
              && $0.owningApplication?.processID == getpid()
          }), let size = WindowResolution(size: window.frame.size, limit: 1920)
        else {
          finish("Own window not available")
          return
        }
        decoder = Decoder(.h264, width: size.width, height: size.height)
        let capture = try Capture(
          id: UUID(), source: .window(window), width: size.width, height: size.height,
          codec: .h264, rate: 2_000_000
        ) { [weak self] frame in
          DispatchQueue.main.async { self?.consume(frame) }
        }
        stream = capture
        try await capture.start()
      } catch { finish("Capture failed: \(error)") }
    }
  }

  private func consume(_ frame: VideoFrame?) {
    guard !done, let frame, let decoder else {
      finish("Missing frame")
      return
    }
    do {
      try decoder.decode(frame) { [weak self] buffer in
        DispatchQueue.main.async { self?.check(buffer, number: frame.number) }
      }
    } catch { finish("Decode failed") }
  }

  private func check(_ buffer: CVPixelBuffer?, number: UInt64) {
    guard !done else { return }
    guard let buffer else {
      finish("No decoded pixels")
      return
    }
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let offset =
      CVPixelBufferGetHeight(buffer) / 2 * CVPixelBufferGetBytesPerRow(buffer)
      + CVPixelBufferGetWidth(buffer) / 2 * 4
    let bytes = CVPixelBufferGetBaseAddress(buffer)!.advanced(by: offset).assumingMemoryBound(
      to: UInt8.self)
    if Int(bytes[0]) - Int(bytes[2]) > 50 { colors.insert(1) }
    if Int(bytes[2]) - Int(bytes[0]) > 50 { colors.insert(2) }
    count += 1
    stream?.ack(number)
    if count >= 8 && colors.count == 2 { finish(nil) }
  }

  private func finish(_ failure: String?) {
    guard !done else { return }
    done = true
    updates?.invalidate()
    stream?.stop()
    panel?.orderOut(nil)
    print(failure ?? "PASS · Window capture · \(count) decoded frames · both colors observed")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { exit(failure == nil ? 0 : 1) }
  }
}
