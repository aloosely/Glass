import Foundation

// Reservation is on the UI thread. A new decoded image replaces the pending
// image without creating another UIKit invalidation or another GPU command.
public struct DrawSchedule {
  private var dirty = false
  private var scheduled = false
  private var active = Set<UInt64>()
  private var serial: UInt64 = 0
  public var limit: Int
  public var inFlight: Int { active.count }
  public var hasPending: Bool { dirty }
  public init(limit: Int = 2) { self.limit = max(1, limit) }

  public mutating func invalidate() -> Bool {
    dirty = true
    return schedule()
  }
  private mutating func schedule() -> Bool {
    guard dirty, !scheduled, active.count < limit else { return false }
    scheduled = true
    return true
  }
  public mutating func begin() -> UInt64? {
    guard scheduled, active.count < limit else { return nil }
    scheduled = false
    dirty = false
    serial &+= 1
    active.insert(serial)
    return serial
  }
  public mutating func finish(_ ticket: UInt64) -> Bool {
    guard active.remove(ticket) != nil else { return false }
    return schedule()
  }
}

// Tighten the budget even when control RTT looks excellent. One write can
// trigger both the watchdog and its completion, so throttle cuts by time.
// Only actual healthy writes can earn back bandwidth after pressure.
public struct WriteBudget {
  private var ceiling: Int?
  private var lastCut = -Double.infinity
  private var lastRecovery = -Double.infinity
  private var lastSlow = -Double.infinity
  private var healthy = 0
  public init() {}
  public func target(_ requested: Int) -> Int { min(ceiling ?? requested, requested) }

  public mutating func observe(seconds: Double, now: Double, requested: Int, fps: Int) {
    guard seconds.isFinite, seconds >= 0, now.isFinite, requested > 0 else { return }
    let interval = 1 / Double(max(30, fps))
    if seconds >= max(0.022, 1.5 * interval) {
      healthy = 0
      lastSlow = now
      guard now - lastCut >= 0.35 else { return }
      let current = target(requested)
      let factor = seconds >= 0.065 ? 0.56 : 0.74
      let floor = min(requested, max(3_000_000, requested / 4))
      ceiling = max(floor, Int(Double(current) * factor) / 100_000 * 100_000)
      lastCut = now
    } else if let current = ceiling {
      guard seconds <= interval * 0.6 else {
        healthy = 0
        return
      }
      healthy += 1
      guard healthy >= 12, now - lastSlow >= 1.25, now - lastRecovery >= 0.6 else { return }
      let next = current + max(500_000, current / 8)
      ceiling = next >= requested ? nil : next
      healthy = 0
      lastRecovery = now
    }
  }
}

// Preserve button edges and pen data. Collapse only back-to-back replaceable
// motion. The caller flushes before every non-motion event.
public struct MotionBuffer {
  public private(set) var pending: Input?
  public init() {}
  public static func isMotion(_ event: Input) -> Bool {
    switch event {
    case .pointer(_, .move, _, _), .scroll: return true
    default: return false
    }
  }
  public mutating func push(_ event: Input) -> Input? {
    let old = pending
    switch (old, event) {
    case (.scroll(_, let dx, let dy)?, .scroll(let p, let x, let y))
    where abs(dx + x) < 10000 && abs(dy + y) < 10000:
      pending = .scroll(p, dx + x, dy + y)
      return nil
    case (.pointer(_, .move, let r, let c)?, .pointer(_, .move, let right, let count))
    where r == right && c == count:
      pending = event
      return nil
    default:
      pending = event
      return old
    }
  }
  public mutating func take() -> Input? {
    defer { pending = nil }
    return pending
  }
}

// Request an input-applied receipt on alternate motion packets. Only motion
// waits for credit. Button transitions, key events and pen samples bypass it.
public struct MotionPacer {
  public static let marker = UInt64(1) << 63
  private var issued: UInt64 = 0
  private var delivered: UInt64 = 0
  private var last = -Double.infinity
  public init() {}
  public mutating func sent(now: Double) -> UInt64? {
    issued += 1
    last = now
    return issued.isMultiple(of: 2) ? (Self.marker | issued) : nil
  }
  public mutating func accept(_ token: UInt64) {
    let n = token & ~Self.marker
    guard token >= Self.marker, n <= issued, n.isMultiple(of: 2) else { return }
    delivered = max(delivered, n)
  }
  public func wait(now: Double) -> Double {
    guard issued - delivered >= 4 else { return 0 }
    return max(0, 0.05 - (now - last))
  }
}

// During a burst permit at most one intermediate picture per refresh.
// The first image and the newest decoded image are never withheld.
public struct PresentationFilter {
  private var last = -Double.infinity
  public init() {}
  public mutating func shouldShow(_ frame: UInt64, newest: UInt64, now: Double, fps: Int) -> Bool {
    guard frame == 1 || frame >= newest || now - last >= 1 / Double(max(30, fps)) else {
      return false
    }
    last = now
    return true
  }
}
