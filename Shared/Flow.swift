import Foundation

// Cold Metal and decoder setup can outlast the normal live watchdog. This
// allowance never extends the input lease or the first-frame gate.
public enum Watchdog {
  public static let startup: Double = 25
  public static let live: Double = 4
  public static func timeout(authenticated: Bool, presented: Bool) -> Double {
    authenticated && !presented ? startup : live
  }
}

public struct StreamGuard {
  public private(set) var id = UUID()
  public private(set) var presented = false
  public init() {}
  public mutating func confirm(_ stream: UUID) { if id == stream { presented = true } }
  public func allows(_ stream: UUID, stamp: Double, now: Double) -> Bool {
    stream == id && presented && (0...0.8).contains(now - stamp)
  }
}
public struct Quality {
  public private(set) var level: Int
  private var slow = 0
  private var fast = 0
  private let baseline: Int
  public init(constrained: Bool, profile: StreamProfile = .automatic) {
    baseline = max(profile.minimumLevel, constrained ? 1 : 0)
    level = baseline
  }
  public var width: Int { [2420, 1920, 1440, 1080][level] }
  // Start conservatively. Use bandwidth headroom for detail before resizing.
  private var budget = 1
  private var good = 0
  public var rate: Int {
    [[16, 24, 34], [10, 15, 21], [6, 8, 11], [3, 5, 6]][level][budget] * 1_000_000
  }
  public mutating func sample(milliseconds: Double) -> Bool {
    good = milliseconds < 35 ? good + 1 : 0
    if good >= 12 { budget = min(2, budget + 1); good = 0 }
    if milliseconds > 65 { budget = max(0, budget - 1) }
    slow = milliseconds > 95 ? slow + 1 : 0
    fast = milliseconds < 40 ? fast + 1 : 0
    if slow >= 6, level < 3 {
      level += 1
    } else if fast >= 100, level > baseline {
      level -= 1
    } else {
      return false
    }
    slow = 0
    fast = 0
    return true
  }
}

// A fresh stream has a fresh decoder and starts with a new sync frame, even
// if the desktop has stopped changing. Never use elapsed time between valid
// live frames as evidence of loss. A static desktop is normal.
public struct VideoRecovery {
  private var lastRequest: Double?
  public init() {}
  public mutating func request(now: Double) -> Bool {
    if let lastRequest, now - lastRequest < 12 { return false }
    lastRequest = now
    return true
  }
  public static func missedStart(elapsed: Double, frames: UInt64, heartbeatAge: Double) -> Bool {
    frames == 0 && elapsed > 7 && (0...0.75).contains(heartbeatAge)
  }
}
