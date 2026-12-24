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
  private let detail: Bool
  private var pressure = 0
  private var slow = 0
  private var fast = 0
  private let baseline: Int
  public init(constrained: Bool, profile: StreamProfile = .automatic) {
    detail = profile == .text
    baseline = max(profile.minimumLevel, constrained ? 1 : 0)
    level = baseline
  }
  public var width: Int { [2420, 1920, 1440, 1080][level] }
  // Start conservatively. Use bandwidth headroom for detail before resizing.
  private var budget = 1
  private var good = 0
  public var rate: Int {
    let tiers =
      detail
      ? [[24, 34, 44], [15, 21, 28], [8, 12, 16], [4, 6, 8]]
      : [[18, 26, 36], [10, 16, 23], [6, 9, 12], [3, 5, 6]]
    return tiers[level][budget] * 1_000_000
  }
  public mutating func sample(milliseconds: Double, mediaMS: Double = 0) -> Bool {
    // A separate control path can stay healthy while video backs up.
    // Require repeated pressure before lowering detail. One hiccup should
    // neither resize the desktop nor pin the encoder to its lowest rate.
    let delay = max(milliseconds, mediaMS - 35)
    good = delay < 60 ? good + 1 : max(0, good - 2)
    pressure = delay > 80 ? pressure + 1 : max(0, pressure - 1)
    if good >= 6 {
      budget = min(2, budget + 1)
      good = 0
    }
    if pressure >= 3 {
      budget = max(0, budget - 1)
      pressure = 0
      good = 0
    }
    slow = delay > 95 ? slow + 1 : 0
    fast = delay < 60 ? fast + 1 : 0
    if slow >= (detail ? 12 : 6), level < 3 {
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

// Mutated only on the capture queue. Local credit covers encode + socket write.
// Remote credit covers the longer trip through decode and cumulative ACK.
// When either runs out, Capture only replaces its single unencoded sample.
public struct FlightWindow {
  private let limit: Int
  public var rate: Int
  public private(set) var submitted: UInt64 = 0
  private var outstanding = [UInt64: Int]()
  private var local = Set<UInt64>()

  public init(fps: Int, rate: Int) {
    self.rate = rate
    limit = min(16, max(4, Int(ceil(Double(fps) * 0.16))))
  }
  public enum Block { case local, remote, bytes }
  public var count: Int { outstanding.count }
  public var bytes: Int { outstanding.values.reduce(0, +) }
  public var blocked: Block? {
    if local.count >= 2 { return .local }
    if count >= limit { return .remote }
    if bytes >= max(192 * 1024, rate / 8 * 14 / 100) { return .bytes }
    return nil
  }
  public mutating func submit() -> UInt64? {
    guard blocked == nil else { return nil }
    submitted += 1
    local.insert(submitted)
    outstanding[submitted] = 0
    return submitted
  }
  public mutating func encoded(_ n: UInt64, bytes: Int) {
    if outstanding[n] != nil { outstanding[n] = bytes }
  }
  public mutating func sent(_ n: UInt64) { local.remove(n) }
  public mutating func ack(_ n: UInt64) {
    guard outstanding[n] != nil else { return }
    outstanding = outstanding.filter { $0.key > n }
    local = local.filter { $0 > n }
  }
}
