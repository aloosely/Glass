import CoreGraphics
import Foundation

public struct Mapping {
  public var screen: CGRect
  public var viewport: CGRect
  public var image: CGRect
  public init(screen: CGRect, viewport: CGRect, mode: Mode = .fit, focus: CGRect? = nil) {
    self.screen = screen
    self.viewport = viewport
    guard screen.width > 0, screen.height > 0, viewport.width > 0, viewport.height > 0 else {
      image = .zero
      return
    }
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
    guard image.width > 0, image.height > 0, image.contains(p), viewport.contains(p) else {
      return nil
    }
    return CGPoint(
      x: screen.minX + (p.x - image.minX) * screen.width / image.width,
      y: screen.minY + (p.y - image.minY) * screen.height / image.height)
  }
  public func local(_ r: CGRect) -> CGRect {
    guard screen.width > 0, image.width > 0 else { return .zero }
    let s = image.width / screen.width
    return CGRect(
      x: image.minX + (r.minX - screen.minX) * s, y: image.minY + (r.minY - screen.minY) * s,
      width: r.width * s, height: r.height * s)
  }
  public mutating func zoom(_ factor: CGFloat, from a: CGPoint, to b: CGPoint) {
    guard screen.width > 0, screen.height > 0, viewport.width > 0, viewport.height > 0,
      image.width > 0, image.height > 0
    else { return }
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
    guard image.width > 0, screen.width > 0 else { return start }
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

// A click goes down and up at the same point. Only deliberate movement may
// promote a finger to a drag or start scrolling.
public enum FingerMotion: Equatable {
  case pending, drag, scroll
  public static func resolve(
    distance: CGFloat, elapsed: Double, delay: Double,
    handle: Bool, clicks: Int, dragWithOneFinger: Bool = false
  ) -> Self {
    guard distance >= (handle ? 7 : 10) else { return .pending }
    return dragWithOneFinger || handle || elapsed >= delay || clicks > 1 ? .drag : .scroll
  }
}

public struct ScrollMotion {
  private var speed = CGPoint.zero
  private var last = 0.0
  private var axis = 0
  private var travel = CGPoint.zero
  public init() {}
  public mutating func begin(at time: Double) {
    last = time
    axis = 0
    travel = .zero
    speed = .zero
  }
  public mutating func move(by distance: CGPoint, at time: Double) -> CGPoint {
    let dt = min(0.05, max(1.0 / 240, time - last))
    last = time
    var delta = distance
    if axis == 0 {
      travel.x += distance.x
      travel.y += distance.y
      if hypot(travel.x, travel.y) >= 4 {
        if abs(travel.y) > abs(travel.x) * 2 {
          axis = 1
        } else if abs(travel.x) > abs(travel.y) * 2 {
          axis = 2
        } else {
          axis = 3
        }
      }
    }
    if axis == 1 { delta.x = 0 }
    if axis == 2 { delta.y = 0 }
    let weight = 1 - exp(-dt * 45)
    speed.x += (delta.x / dt - speed.x) * weight
    speed.y += (delta.y / dt - speed.y) * weight
    return delta
  }
  public mutating func end(at time: Double) {
    if time - last > 0.08 || hypot(speed.x, speed.y) < 160 { speed = .zero }
    let scale = min(1, 3200 / max(1, hypot(speed.x, speed.y)))
    speed = CGPoint(x: speed.x * scale, y: speed.y * scale)
    last = time
  }
  public mutating func coast(at time: Double) -> CGPoint? {
    guard time > last, time - last < 0.12, hypot(speed.x, speed.y) > 24 else { return nil }
    let decay = exp(-8 * (time - last))
    last = time
    let travel = (1 - decay) / 8
    defer { speed = CGPoint(x: speed.x * decay, y: speed.y * decay) }
    return CGPoint(x: speed.x * travel, y: speed.y * travel)
  }
}

extension Mapping {
  public var canPan: Bool {
    image.width > viewport.width + 1 || image.height > viewport.height + 1
  }
}

// Preserve subpixel motion from a high-rate trackpad or a zoomed viewport.
public struct PixelScroll {
  private var remainder = CGPoint.zero
  private var last: Double?
  public init() {}
  public mutating func consume(_ dx: CGFloat, _ dy: CGFloat, at time: Double) -> CGPoint? {
    guard abs(dx) < 10000, abs(dy) < 10000, time.isFinite else { return nil }
    if let last, time - last > 0.12 { remainder = .zero }
    last = time
    let x = dx + remainder.x
    let y = dy + remainder.y
    let whole = CGPoint(x: x.rounded(), y: y.rounded())
    remainder = CGPoint(x: x - whole.x, y: y - whole.y)
    return whole == .zero ? nil : whole
  }
}

public enum TwoFingerIntent {
  public static func zoom(_ a: CGPoint, _ b: CGPoint) -> Bool {
    let spread = hypot(a.x - b.x, a.y - b.y)
    let travel = hypot(a.x + b.x, a.y + b.y)
    return spread >= 6 && spread > travel * 0.65
  }
}
