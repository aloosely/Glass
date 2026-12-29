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
  private let responsive: Bool
  private let highRefresh: Bool
  private var pressure = 0
  private var slow = 0
  private var fast = 0
  private let baseline: Int
  public init(constrained: Bool, profile: StreamProfile = .automatic) {
    detail = profile == .text
    responsive = profile == .responsive
    highRefresh = profile == .highRefresh
    baseline = max(profile.minimumLevel, constrained ? 1 : 0)
    level = baseline
  }
  public var width: Int { [3024, 2420, 1920, 1440][level] }
  // Start conservatively. Use bandwidth headroom for detail before resizing.
  private var budget = 1
  private var good = 0
  public var rate: Int {
    let tiers =
      highRefresh
      ? [[35, 55, 80], [26, 40, 56], [16, 24, 34], [10, 14, 20]]
      : detail
        ? [[30, 45, 65], [22, 32, 44], [14, 20, 28], [8, 11, 16]]
        : responsive
          ? [[16, 22, 30], [12, 16, 22], [8, 11, 15], [5, 7, 10]]
          : [[24, 36, 50], [18, 26, 36], [12, 17, 24], [6, 9, 13]]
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
    fast = delay < 60 ? fast + 1 : max(0, fast - 5)
    if slow >= (detail ? 12 : 6), level < 3 {
      level += 1
    } else if fast >= 30, level > baseline {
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
  public func remaining(now: Double) -> Int {
    guard let lastRequest else { return 0 }
    return Int(ceil(max(0, 12 - (now - lastRequest))))
  }
  public mutating func request(now: Double) -> Bool {
    guard remaining(now: now) == 0 else { return false }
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
  private let interval: Double
  private var transitFloor: Double?
  private var observations = 0
  private var acknowledgedOnce = false
  // A measured round trip includes hardware encode and decode. Allow two
  // more display intervals of jitter, retaining the old ceiling on slow links.
  public var ageLimit: Double {
    guard observations >= 4, let transitFloor else { return 0.110 }
    return min(0.110, max(0.045, transitFloor + 2 * interval))
  }
  public var rate: Int
  public private(set) var submitted: UInt64 = 0
  private var outstanding = [UInt64: Int]()
  private var local = Set<UInt64>()
  private var issued = [UInt64: Double]()

  public init(fps: Int, rate: Int) {
    self.rate = rate
    interval = 1 / Double(max(30, fps))
    limit = min(16, max(4, Int(ceil(Double(fps) * 0.16))))
  }
  public enum Block { case local, remote, bytes, age }
  fileprivate var oldest: Double? { issued.values.min() }
  public var count: Int { outstanding.count }
  public var bytes: Int { outstanding.values.reduce(0, +) }
  public var blocked: Block? { blocked(at: ProcessInfo.processInfo.systemUptime) }
  public func blocked(at time: Double) -> Block? {
    if local.count >= 2 { return .local }
    if count >= limit { return .remote }
    if bytes >= max(256 * 1024, rate / 8 / 8) { return .bytes }
    // Saturated paths can carry many very small frames. A time limit catches
    // this even when the byte limit is not reached. Issued frames stay ordered.
    if let oldest, time - oldest >= ageLimit { return .age }
    return nil
  }
  public mutating func submit(at time: Double = ProcessInfo.processInfo.systemUptime) -> UInt64? {
    guard blocked(at: time) == nil else { return nil }
    submitted += 1
    issued[submitted] = time
    local.insert(submitted)
    outstanding[submitted] = 0
    return submitted
  }
  public mutating func encoded(_ n: UInt64, bytes: Int) {
    if outstanding[n] != nil { outstanding[n] = bytes }
  }
  public mutating func cancel(_ n: UInt64) {
    outstanding.removeValue(forKey: n)
    issued.removeValue(forKey: n)
    local.remove(n)
  }
  public mutating func sent(_ n: UInt64) { local.remove(n) }
  public mutating func ack(_ n: UInt64, at time: Double = ProcessInfo.processInfo.systemUptime) {
    guard let start = issued[n] else { return }
    // The first acknowledgement includes the UI and decoder cold start.
    if acknowledgedOnce, time.isFinite, time >= start {
      let transit = time - start
      transitFloor = min(transit, (transitFloor ?? transit) + 0.00025)
      observations += 1
    }
    acknowledgedOnce = true
    outstanding = outstanding.filter { $0.key > n }
    issued = issued.filter { $0.key > n }
    local = local.filter { $0 > n }
  }
}

// VideoToolbox completes in decode order. A submission consumes credit, but only
// an actual access unit gets a wire number. Keep the mapping until cumulative
// acknowledgement so a late write completion can't free a different ticket.
public struct VideoDelivery {
  private var flight: FlightWindow
  private var tickets = [UInt64: UInt64]()
  private var delivered: UInt64 = 0
  private var drops = 0
  private var lostUpdateAt: Double?
  public private(set) var starting = true
  public init(fps: Int, rate: Int) { flight = FlightWindow(fps: fps, rate: rate) }
  public var rate: Int {
    get { flight.rate }
    set { flight.rate = newValue }
  }
  public var count: Int { flight.count }
  public var bytes: Int { flight.bytes }
  public var blocked: FlightWindow.Block? { flight.blocked }
  public var ageLimit: Double { flight.ageLimit }
  public var nextFrame: UInt64 { delivered + UInt64(count - tickets.count) + 1 }

  public mutating func submit(at time: Double = ProcessInfo.processInfo.systemUptime) -> UInt64? {
    guard !starting || count == 0 else { return nil }
    guard let ticket = flight.submit(at: time) else { return nil }
    lostUpdateAt = nil
    return ticket
  }
  public mutating func dropped(
    _ ticket: UInt64, at time: Double = ProcessInfo.processInfo.systemUptime
  ) {
    flight.cancel(ticket)
    // If this was the final edit, ScreenCaptureKit may stay idle indefinitely.
    if ticket == flight.submitted { lostUpdateAt = time }
    drops += 1
  }
  public mutating func encoded(_ frame: VideoFrame) -> VideoFrame {
    delivered += 1
    drops = 0
    tickets[delivered] = frame.number
    flight.encoded(frame.number, bytes: frame.bytes.count)
    return VideoFrame(frame.stream, delivered, frame.sets, frame.bytes)
  }
  public mutating func sent(_ number: UInt64) {
    if let ticket = tickets[number] { flight.sent(ticket) }
  }
  public mutating func ack(_ number: UInt64, at time: Double = ProcessInfo.processInfo.systemUptime)
  {
    guard let ticket = tickets[number] else { return }
    starting = false
    flight.ack(ticket, at: time)
    tickets = tickets.filter { $0.key > number }
  }
  public func stalled(at time: Double) -> Bool {
    // An unchanged desktop has no work in flight. Let the client handle cold
    // startup separately, since preparing its renderer can take several seconds.
    if drops >= 8 { return true }
    guard !starting, let pending = flight.oldest ?? lostUpdateAt else { return false }
    return time - pending > 3
  }
}
