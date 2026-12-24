import CoreGraphics
import Foundation

public struct Mapping {
  public var screen: CGRect
  public var viewport: CGRect
  public var image: CGRect
  public init(screen: CGRect, viewport: CGRect, mode: Mode = .fit, focus: CGRect? = nil) {
    self.screen = screen
    self.viewport = viewport
    let target = mode == .focus ? (focus ?? screen).intersection(screen) : screen
    let rect = target.isEmpty ? screen : target
    let x = viewport.width / rect.width
    let y = viewport.height / rect.height
    let s = mode == .fill ? max(x, y) : min(x, y)
    image = CGRect(
      x: viewport.midX - (rect.midX - screen.minX) * s,
      y: viewport.midY - (rect.midY - screen.minY) * s, width: screen.width * s,
      height: screen.height * s)
    clamp()
  }
  public func remote(_ p: CGPoint) -> CGPoint? {
    guard image.contains(p), viewport.contains(p) else { return nil }
    return CGPoint(
      x: screen.minX + (p.x - image.minX) * screen.width / image.width,
      y: screen.minY + (p.y - image.minY) * screen.height / image.height)
  }
  public func local(_ r: CGRect) -> CGRect {
    let s = image.width / screen.width
    return CGRect(
      x: image.minX + (r.minX - screen.minX) * s, y: image.minY + (r.minY - screen.minY) * s,
      width: r.width * s, height: r.height * s)
  }
  public mutating func zoom(_ factor: CGFloat, from a: CGPoint, to b: CGPoint) {
    let fit = min(viewport.width / screen.width, viewport.height / screen.height) * screen.width
    let k = min(fit * 10, max(fit, image.width * factor)) / image.width
    image = CGRect(
      x: b.x + (image.minX - a.x) * k, y: b.y + (image.minY - a.y) * k, width: image.width * k,
      height: image.height * k)
    clamp()
  }
  private mutating func clamp() {
    image.origin.x =
      image.width <= viewport.width
      ? viewport.midX - image.width / 2
      : min(viewport.minX, max(viewport.maxX - image.width, image.minX))
    image.origin.y =
      image.height <= viewport.height
      ? viewport.midY - image.height / 2
      : min(viewport.minY, max(viewport.maxY - image.height, image.minY))
  }
}

extension Mapping {
  public var visibleCenter: CGPoint {
    remote(CGPoint(x: viewport.midX, y: viewport.midY)) ?? CGPoint(x: screen.midX, y: screen.midY)
  }

  public func cursorLocation(_ point: CGPoint) -> CGPoint {
    local(CGRect(origin: point, size: .zero)).origin
  }

  // A finger travels the same distance on the glass at every zoom level.
  // Pan only when the projected pointer enters a margin at the visible edge.
  public mutating func track(_ current: CGPoint?, by delta: CGPoint) -> CGPoint {
    let start = current ?? visibleCenter
    let scale = screen.width / image.width
    let point = CGPoint(
      x: max(screen.minX, min(screen.maxX - 0.5, start.x + delta.x * scale)),
      y: max(screen.minY, min(screen.maxY - 0.5, start.y + delta.y * scale)))
    let cursor = cursorLocation(point)
    let inset = min(38, min(viewport.width, viewport.height) * 0.15)
    let box = viewport.insetBy(dx: inset, dy: inset)
    let x = max(box.minX, min(box.maxX, cursor.x))
    let y = max(box.minY, min(box.maxY, cursor.y))
    image = image.offsetBy(dx: x - cursor.x, dy: y - cursor.y)
    clamp()
    return point
  }
}
