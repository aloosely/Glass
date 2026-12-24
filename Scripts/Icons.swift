// Regenerate the app icon family from the two overlapping panes in the prototype.
// Run with xcrun swift Scripts/Icons.swift from the repository root.
import AppKit

func pane(_ box: NSRect, _ radius: CGFloat, _ colors: [NSColor]) {
  let mask = NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius)
  NSGradient(colors: colors)!.draw(in: mask, angle: -63)
  mask.lineWidth = 9
  NSColor.white.withAlphaComponent(0.65).setStroke()
  mask.stroke()
}
for mac in [true, false] {
  let path = (mac ? "Host" : "Pad") + "/Assets.xcassets"
  let icons = path + "/AppIcon.appiconset"
  try FileManager.default.createDirectory(atPath: icons, withIntermediateDirectories: true)
  let info: [String: Any] = ["version": 1, "author": "xcode"]
  try JSONSerialization.data(withJSONObject: ["info": info]).write(
    to: URL(fileURLWithPath: path + "/Contents.json"))
  var images = [[String: String]]()
  for size in mac ? [16, 32, 128, 256, 512] : [1024] {
    for scale in mac ? [1, 2] : [1] {
      let pixels = size * scale
      let context = CGContext(
        data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
      NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
      context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
      let rect = CGRect(x: 0, y: 0, width: 1024, height: 1024)
      if mac {
        context.translateBy(x: 100, y: 100)
        context.scaleBy(x: 0.805, y: 0.805)
      }
      let bg = NSBezierPath(roundedRect: rect, xRadius: mac ? 222 : 0, yRadius: mac ? 222 : 0)
      func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor {
        NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
      }
      NSGradient(colors: [rgb(0.11, 0.18, 0.39), rgb(0.025, 0.039, 0.12)])!.draw(in: bg, angle: -60)
      pane(
        CGRect(x: 116, y: 362, width: 636, height: 496), 126,
        [rgb(0.72, 0.99, 1), rgb(0.24, 0.46, 0.93)])
      pane(
        CGRect(x: 272, y: 168, width: 636, height: 496), 126,
        [rgb(0.6, 0.94, 1), rgb(0.34, 0.55, 1), rgb(0.32, 0.19, 0.88)])
      context.saveGState()
      NSBezierPath(
        roundedRect: CGRect(x: 272, y: 168, width: 636, height: 496), xRadius: 126, yRadius: 126
      ).addClip()
      NSBezierPath(
        roundedRect: CGRect(x: 116, y: 362, width: 636, height: 496), xRadius: 126, yRadius: 126
      ).addClip()
      let glint = NSBezierPath()
      glint.move(to: CGPoint(x: 260, y: 380))
      glint.curve(
        to: CGPoint(x: 810, y: 664), controlPoint1: CGPoint(x: 460, y: 535),
        controlPoint2: CGPoint(x: 650, y: 640))
      glint.line(to: CGPoint(x: 810, y: 280))
      glint.line(to: CGPoint(x: 260, y: 280))
      glint.close()
      NSColor.white.withAlphaComponent(0.38).setFill()
      glint.fill()
      context.restoreGState()
      let file = "Glass-\(size)@\(scale)x.png"
      let bitmap = NSBitmapImageRep(cgImage: context.makeImage()!)
      try bitmap.representation(using: .png, properties: [:])!.write(
        to: URL(fileURLWithPath: icons + "/" + file))
      var item = ["idiom": mac ? "mac" : "universal", "size": "\(size)x\(size)", "filename": file]
      if mac { item["scale"] = "\(scale)x" } else { item["platform"] = "ios" }
      images.append(item)
    }
  }
  try JSONSerialization.data(
    withJSONObject: ["images": images, "info": info], options: [.prettyPrinted, .sortedKeys]
  ).write(to: URL(fileURLWithPath: icons + "/Contents.json"))
}
