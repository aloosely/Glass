import CoreGraphics
import Foundation

// Both the sidebar drag and the three-finger recognizer use point distances.
// A short deliberate flick can finish early. Reversing or moving diagonally
// cancels, even if the gesture previously crossed its threshold.
public struct WorkspaceSwipe: Equatable {
  public enum Direction: Equatable { case left, right, up, down }
  public let direction: Direction
  public let progress: Double
  public private(set) var ready: Bool

  public init?(travel: CGPoint, velocity: CGPoint = .zero) {
    let dx = abs(travel.x), dy = abs(travel.y)
    let distance = max(dx, dy)
    guard travel.x.isFinite, travel.y.isFinite, velocity.x.isFinite, velocity.y.isFinite,
      distance >= 12, distance >= 1.45 * min(dx, dy) else { return nil }
    let forward: CGFloat
    if dx > dy {
      direction = travel.x < 0 ? .left : .right
      forward = velocity.x * (travel.x < 0 ? -1 : 1)
    } else {
      direction = travel.y < 0 ? .up : .down
      forward = velocity.y * (travel.y < 0 ? -1 : 1)
    }
    let projected = distance + min(32, max(0, forward) * 0.055)
    progress = min(1, Double(distance / 66))
    ready = projected >= 66 && forward > -320
  }

  // UIKit may report zero velocity on the final sample of a flick. Keep a
  // deliberate selection through that sample, but never rearm a reversed drag.
  public struct Tracking {
    private var locked: Direction?
    private var peak: CGFloat = 0
    private var armed = false
    private var cancelled = false
    public init() {}

    public mutating func update(travel: CGPoint, velocity: CGPoint = .zero) -> WorkspaceSwipe? {
      guard !cancelled else { return nil }
      guard var sample = WorkspaceSwipe(travel: travel, velocity: velocity) else {
        if locked != nil { cancelled = true }
        return nil
      }
      if let locked, locked != sample.direction {
        cancelled = true
        return nil
      }
      let horizontal = sample.direction == .left || sample.direction == .right
      let distance = abs(horizontal ? travel.x : travel.y)
      let reverse = (horizontal ? velocity.x : velocity.y)
        * (sample.direction == .left || sample.direction == .up ? 1 : -1)
      if distance >= 22 { locked = sample.direction }
      peak = max(peak, distance)
      if peak - distance >= 16 || (reverse >= 320 && peak - distance >= 4) {
        cancelled = true
        return nil
      }
      armed = armed || sample.ready
      sample.ready = armed
      return sample
    }
  }
}

public enum PencilHoverMode: String, CaseIterable, Codable {
  case pointer = "Preview & move Mac pointer"
  case local = "Preview only"
  case off = "Off"
}

// The cursor is local. Never infer a click from altitude, dwell time or leaving hover.
public struct PencilPreview: Equatable {
  public let position: CGPoint
  public let remote: CGPoint
  public let opacity: CGFloat
  public let target: FingerTarget?
  public let sendsMotion: Bool

  public init?(
    point: CGPoint, height: CGFloat, map: Mapping, context: Context,
    mode: PencilHoverMode, control: Bool, drawing: Bool, toolPreviews: Bool
  ) {
    guard mode != .off, height.isFinite, point.x.isFinite, point.y.isFinite,
      let remote = map.remote(point), !context.secure, !drawing || toolPreviews
    else { return nil }
    position = point
    self.remote = remote
    // Keep the aiming point stable near the glass. Only fade at the limit of detection.
    opacity = min(1, max(0, (1 - height) / 0.35))
    sendsMotion = control && mode == .pointer
    target = control && !drawing ? FingerTarget.precise(point, context: context, map: map) : nil
  }
}

extension FingerTarget {
  public static func precise(_ point: CGPoint, context: Context, map: Mapping) -> Self? {
    guard let hit = resolve(point, context: context, map: map) else { return nil }
    switch hit {
    case .button(let b): return map.local(b.frame).contains(point) ? hit : nil
    case .heading: return hit
    case .ambiguous: return nil
    }
  }

  // Recheck both ends against the current metadata. Do not activate a neighboring
  // control when a short motion crosses a tiny scaled window button.
  public func matchesRelease(from start: CGPoint, to end: CGPoint, context: Context, map: Mapping)
    -> Bool
  {
    guard hypot(end.x - start.x, end.y - start.y) < 10,
      Self.resolve(start, context: context, map: map) == self,
      map.remote(end) != nil
    else { return false }
    if Self.resolve(end, context: context, map: map) == self { return true }
    if case .button(let b) = self, b.action != .close,
      Self.precise(end, context: context, map: map) == nil
    {
      return map.local(b.frame).insetBy(dx: -4, dy: -4).contains(end)
    }
    return false
  }

  public var label: String {
    switch self {
    case .button(let button): return button.action.label + (button.enabled ? "" : " unavailable")
    case .heading(let heading): return heading.title
    case .ambiguous: return "Window controls"
    }
  }
}

extension WindowAction {
  public var label: String {
    switch self {
    case .left: return "Left half"
    case .right: return "Right half"
    case .topLeft: return "Top left"
    case .topRight: return "Top right"
    case .bottomLeft: return "Bottom left"
    case .bottomRight: return "Bottom right"
    case .restore: return "Restore size"
    default: return rawValue.capitalized
    }
  }

  // A Mac app can impose a minimum size or aspect ratio. Keep the selected
  // corner on screen even if the AX resize succeeded with different dimensions.
  public func alignedOrigin(in area: CGRect, requested: CGRect, actual: CGSize) -> CGPoint {
    guard actual.width.isFinite, actual.height.isFinite, actual.width > 0, actual.height > 0,
      actual != requested.size, !area.isEmpty
    else { return requested.origin }
    var p = requested.origin
    switch self {
    case .right, .topRight, .bottomRight: p.x = area.maxX - actual.width
    case .center:
      p.x = area.midX - actual.width / 2
      p.y = area.midY - actual.height / 2
    case .left, .topLeft, .bottomLeft, .fill: break
    default: return p
    }
    if self == .bottomRight || self == .bottomLeft { p.y = area.maxY - actual.height }
    return CGPoint(x: max(area.minX, p.x), y: max(area.minY, p.y))
  }

  // Window coordinates are in the host's top-left coordinate system.
  public func target(in area: CGRect, current: CGRect) -> CGRect? {
    guard !area.isEmpty, !area.isInfinite, area.width >= 2, area.height >= 2 else { return nil }
    let middleX = area.minX + floor(area.width / 2)
    let middleY = area.minY + floor(area.height / 2)
    switch self {
    case .close, .minimize, .zoom, .restore: return nil
    case .fill: return area
    case .center:
      let w = min(area.width, current.width)
      let h = min(area.height, current.height)
      return CGRect(x: area.midX - w / 2, y: area.midY - h / 2, width: w, height: h)
    case .left, .right, .topLeft, .topRight, .bottomLeft, .bottomRight:
      let right = self == .right || self == .topRight || self == .bottomRight
      let bottom = self == .bottomLeft || self == .bottomRight
      let top = self == .topLeft || self == .topRight
      return CGRect(
        x: right ? middleX : area.minX, y: bottom ? middleY : area.minY,
        width: right ? area.maxX - middleX : middleX - area.minX,
        height: bottom ? area.maxY - middleY : (top ? middleY - area.minY : area.height))
    }
  }
}

// Test against the actual image edges. Cropped edges in a zoomed viewport are not destinations.
public enum EdgeTile {
  public static func candidate(
    start: CGPoint, point: CGPoint, map: Mapping,
    previous: WindowAction? = nil
  ) -> WindowAction? {
    let image = map.image
    guard image.width >= 160, image.height >= 160, map.viewport.contains(point),
      image.insetBy(dx: -28, dy: -28).contains(point),
      hypot(point.x - start.x, point.y - start.y) >= 42
    else { return nil }
    let margin: CGFloat = previous == nil ? 22 : 34
    let corner = min(80, min(image.height, image.width) * 0.16)
    let left = image.minX < map.viewport.minX - 0.5 ? CGFloat.infinity : point.x - image.minX
    let right = image.maxX > map.viewport.maxX + 0.5 ? CGFloat.infinity : image.maxX - point.x
    let top = image.minY < map.viewport.minY - 0.5 ? CGFloat.infinity : point.y - image.minY
    let bottom = image.maxY > map.viewport.maxY + 0.5 ? CGFloat.infinity : image.maxY - point.y
    if left <= margin || right <= margin {
      if top <= corner { return left < right ? .topLeft : .topRight }
      if bottom <= corner { return left < right ? .bottomLeft : .bottomRight }
      return left < right ? .left : .right
    }
    if top <= margin || bottom <= margin {
      if left <= corner { return top < bottom ? .topLeft : .bottomLeft }
      if right <= corner { return top < bottom ? .topRight : .bottomRight }
      if top <= margin { return .fill }
    }
    return nil
  }
}
