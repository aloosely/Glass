import Foundation

// No user strings, keystrokes, URLs, window names, coordinates or peer identifiers.
public struct PerformanceSample: Codable, Equatable {
  public var detail: Detail?
  public var elapsedMS = 0
  public var width = 0, height = 0
  public var codec: Codec = .h264
  public var kbps = 0
  public var received = 0, decoded = 0, rendered = 0
  public var decodeP95 = 0, drawP95 = 0, readyP95 = 0
  public var mainStallMS = 0, tickGapMS = 0
  public var thermal = 0
  public var startMS: Int?
  public var split: Bool?
  public var receiptP95: Int?, nextFrameP95: Int?, visibleP95: Int?
  public init() {}
}

public struct Timings {
  private var samples: [Int] = []
  public init() {}
  public mutating func add(seconds: Double) {
    guard seconds.isFinite, seconds >= 0, samples.count < 512 else { return }
    samples.append(Int((min(seconds, 60) * 1000).rounded()))
  }
  public mutating func sampledP95() -> Int? { samples.isEmpty ? nil : p95() }
  public mutating func p95() -> Int {
    defer { samples.removeAll(keepingCapacity: true) }
    guard !samples.isEmpty else { return 0 }
    return samples.sorted()[(samples.count * 95 - 1) / 100]
  }
}

public final class SessionLog {
  public struct Entry: Codable {
    public var detail: Detail?
    public let time: Date
    public var epochMS: Int64?
    public let run: UUID
    public var ipad: PerformanceSample?
    public var roundTripMS: Int?
    public var encodeP95: Int?
    public var ackP95: Int?
    public var split: Bool?
    public var writeP95: Int?, inputWorkP95: Int?
    public var hostStallMS: Int?
    public var axP95: Int?
    public var targetKbps: Int?
    public var replaced: Int?
    public var event: Event?
    public init(run: UUID) {
      self.run = run
      time = Date()
      epochMS = Int64(time.timeIntervalSince1970 * 1000)
    }
  }
  public enum Event: String, Codable {
    case connected, stream, presented, recovery, disconnected, settingsOpened, settingsClosed
  }
  public static var directory: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Glass/Diagnostics", isDirectory: true)
  }
  private let queue = DispatchQueue(label: "glass.diagnostics", qos: .utility)
  private let folder: URL
  private let cap: Int
  public var current: URL { folder.appendingPathComponent("sessions.jsonl") }
  public init(folder: URL = SessionLog.directory, cap: Int = 4 * 1024 * 1024) {
    self.folder = folder
    self.cap = cap
  }
  public func write(_ entry: Entry) {
    queue.async { [self] in
      let fm = FileManager.default
      do {
        try fm.createDirectory(
          at: folder, withIntermediateDirectories: true,
          attributes: [.posixPermissions: 0o700])
        var folderURL = folder
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try? folderURL.setResourceValues(flags)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var line = try encoder.encode(entry)
        line.append(10)
        guard line.count <= cap else { return }
        let size = (try? current.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if size + line.count > cap {
          let prior = folder.appendingPathComponent("previous.jsonl")
          if fm.fileExists(atPath: prior.path) { try fm.removeItem(at: prior) }
          try fm.moveItem(at: current, to: prior)
        }
        if !fm.fileExists(atPath: current.path) {
          guard
            fm.createFile(
              atPath: current.path, contents: nil,
              attributes: [.posixPermissions: 0o600])
          else { return }
        }
        let handle = try FileHandle(forWritingTo: current)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: line)
      } catch { return }  // Streaming must continue if local storage is unavailable.
    }
  }
  public func note(_ event: Event, run: UUID) {
    var entry = Entry(run: run)
    entry.event = event
    write(entry)
  }
  func drain() { queue.sync {} }
}

// Sample at most one interaction at a time. A fence means the Mac processed
// the event before this capture. The screen change may still be unrelated.
public struct InteractionProbe {
  private var diagnostics: StageRecorder?
  private var applied = false
  private var token: UInt64 = 0
  private var last = -Double.infinity
  private var waiting = false
  private var fence: UInt64?
  private var recent = [(UInt64, Double)]()
  private var receipts = Timings(), frames = Timings()
  public init(diagnostics: StageRecorder? = nil) { self.diagnostics = diagnostics }
  public mutating func expire(now: Double) {
    guard waiting, now - last >= 1 else { return }
    if fence == nil { diagnostics?.detail.noReceipt += 1 } else { diagnostics?.detail.noFrame += 1 }
    waiting = false
  }
  public mutating func didApply(_ id: UInt64, now: Double) {
    guard id == token, !applied, waiting, (0...1).contains(now - last) else { return }
    applied = true
    diagnostics?.record(.appliedRTT, now - last)
  }
  public mutating func begin(now: Double) -> UInt64? {
    expire(now: now)
    guard !waiting, now - last >= 0.2 else { return nil }
    applied = false
    diagnostics?.detail.probes += 1
    token &+= 1
    last = now
    waiting = true
    fence = nil
    recent.removeAll(keepingCapacity: true)
    return token
  }
  public mutating func receipt(_ id: UInt64, fence n: UInt64, now: Double) {
    guard waiting, token == id, fence == nil, now - last <= 1 else { return }
    diagnostics?.record(.fenceRTT, now - last)
    receipts.add(seconds: now - last)
    fence = n
    if let match = recent.first(where: { $0.0 >= n }) {
      visible(match.0, now: match.1)
    }
  }
  public mutating func visible(_ n: UInt64, now: Double) {
    guard waiting, (0...1).contains(now - last) else { return }
    if let fence {
      guard n >= fence else { return }
      diagnostics?.record(.nextFrame, now - last)
      frames.add(seconds: now - last)
      waiting = false
    } else if recent.count < 128 {
      recent.append((n, now))
    }
  }
  public mutating func report(to sample: inout PerformanceSample) {
    sample.receiptP95 = receipts.sampledP95()
    sample.nextFrameP95 = frames.sampledP95()
  }
}

// All durations are differences on one device. Never subtract wall clocks
// across devices. Closed enums keep addresses and user data out of the log.
public enum Stage: String, Codable, CaseIterable {
  case controlDispatch, controlWrite, controlDelivery, controlCompletion
  case mediaDispatch, mediaWrite, mediaDelivery, mediaCompletion
  case captureGap, captureWait, encode, encodeToMain, videoAck, heartbeat
  case inputGuard, inputWork, captureFence, fenceToMain
  case receiveGap, decodeWait, decode, decodeToMain, drawWait, drawableWait
  case renderCPU, gpuWait, gpu, commitToVisible, receiveToVisible, visibleGap
  case appliedRTT, fenceRTT, nextFrame
}
public enum DiagnosticPath: String, Codable { case usb, ethernet, wifi, local }
public struct StageSummary: Codable, Equatable {
  public let stage: Stage
  public let n, medianUS, p95US, maxUS: Int
}
// Independent samples on each socket. No addresses or interface identifiers.
public struct TransportSample: Codable, Equatable {
  public let sentPackets, receivedPackets, sentBytes, resentBytes, duplicateBytes,
    reorderedBytes: UInt64
  public let elapsedMS, minimumUS, smoothedUS, varianceUS: Int
  public let endMS: Int64
}

// Pair these local measurements by stream and frame number. Subtracting the
// two spacings removes clock offset, even when host and tablet clocks differ.
public struct FrameSpacing: Codable, Equatable {
  public let frame: UInt64
  public let gapUS, bytes, processingUS: Int
}

public struct Detail: Codable, Equatable {
  public var controlTCP: TransportSample?
  public var mediaTCP: TransportSample?
  public var spacing: [FrameSpacing]?
  public var staleDraws: Int?
  public var maxAgeMS: Int?
  public var motionThrottled: Int?
  public var build: Int?
  public var intervalMS: Int?
  public var stream: Int?
  public var profile: StreamProfile?
  public var wideColor: Bool?
  public var path: DiagnosticPath?
  public var fps: Int?
  public var lastFrame: UInt64?
  public var thermal: Int?
  public var ageBlocked: Int?, rateCuts: Int?, rateRecoveries: Int?
  public var motionMerged: Int?, framesMerged: Int?, metalFrames: Int?, fallbackFrames: Int?
  public var maxOutstanding = 0, maxBytes = 0, maxPending = 0
  public var localBlocked = 0, remoteBlocked = 0, bytesBlocked = 0
  public var samplesCapped = 0, presented = 0, gpuBusy = 0, drawableMiss = 0, gpuErrors = 0
  public var probes = 0, noReceipt = 0, noFrame = 0
  public var panelOpen: Bool?
  public var stages: [StageSummary] = []
  public init() {}
}

// Main queue only. Approximately one summary per second, never one log
// write per packet. Microseconds preserve sub-millisecond input costs.
public final class StageRecorder {
  private var samples: [Stage: [Int]] = [:]
  public var detail = Detail()
  public init() {}
  public func frame(_ number: UInt64, gap: Double, bytes: Int, processing: Double) {
    guard gap.isFinite, gap >= 0, processing.isFinite, processing >= 0, bytes > 0 else { return }
    guard (detail.spacing?.count ?? 0) < 144 else {
      detail.samplesCapped += 1
      return
    }
    if detail.spacing == nil { detail.spacing = [] }
    detail.spacing?.append(
      FrameSpacing(
        frame: number, gapUS: Int(min(gap, 60) * 1e6),
        bytes: bytes, processingUS: Int(min(processing, 60) * 1e6)))
  }
  public func record(_ stage: Stage, _ seconds: Double) {
    guard seconds.isFinite, seconds >= 0 else { return }
    if (samples[stage]?.count ?? 0) >= 512 {
      detail.samplesCapped += 1
      return
    }
    samples[stage, default: []].append(Int((min(seconds, 60) * 1_000_000).rounded()))
  }
  public func drain() -> Detail {
    defer {
      samples.removeAll(keepingCapacity: true)
      detail = Detail()
    }
    detail.build = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String).flatMap(
      Int.init)
    for stage in Stage.allCases {
      guard let values = samples[stage]?.sorted(), let last = values.last else { continue }
      let n = values.count
      let median = (values[(n - 1) / 2] + values[n / 2]) / 2
      detail.stages.append(
        StageSummary(
          stage: stage, n: n, medianUS: median, p95US: values[(n * 95 - 1) / 100], maxUS: last))
    }
    return detail
  }
}
