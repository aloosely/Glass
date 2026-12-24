import Foundation

// No user strings, keystrokes, URLs, window names, coordinates or peer identifiers.
public struct PerformanceSample: Codable, Equatable {
  public var elapsedMS = 0
  public var width = 0, height = 0
  public var codec: Codec = .h264
  public var kbps = 0
  public var received = 0, decoded = 0, rendered = 0
  public var decodeP95 = 0, drawP95 = 0, readyP95 = 0
  public var mainStallMS = 0, tickGapMS = 0
  public var thermal = 0
  public var startMS: Int?
  public init() {}
}

public struct Timings {
  private var samples: [Int] = []
  public init() {}
  public mutating func add(seconds: Double) {
    guard seconds.isFinite, seconds >= 0, samples.count < 512 else { return }
    samples.append(Int((min(seconds, 60) * 1000).rounded()))
  }
  public mutating func p95() -> Int {
    defer { samples.removeAll(keepingCapacity: true) }
    guard !samples.isEmpty else { return 0 }
    return samples.sorted()[(samples.count * 95 - 1) / 100]
  }
}

public final class SessionLog {
  public struct Entry: Codable {
    public let time: Date
    public let run: UUID
    public var ipad: PerformanceSample?
    public var roundTripMS: Int?
    public var encodeP95: Int?
    public var ackP95: Int?
    public var hostStallMS: Int?
    public var axP95: Int?
    public var targetKbps: Int?
    public var replaced: Int?
    public var event: Event?
    public init(run: UUID) { self.run = run; time = Date() }
  }
  public enum Event: String, Codable { case connected, stream, presented, recovery, disconnected, settingsOpened, settingsClosed }
  public static var directory: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Glass/Diagnostics", isDirectory: true)
  }
  private let queue = DispatchQueue(label: "glass.diagnostics", qos: .utility)
  private let folder: URL
  private let cap: Int
  public var current: URL { folder.appendingPathComponent("sessions.jsonl") }
  public init(folder: URL = SessionLog.directory, cap: Int = 1024 * 1024) {
    self.folder = folder
    self.cap = cap
  }
  public func write(_ entry: Entry) {
    queue.async { [self] in
      let fm = FileManager.default
      do {
        try fm.createDirectory(at: folder, withIntermediateDirectories: true,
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
          guard fm.createFile(atPath: current.path, contents: nil,
                              attributes: [.posixPermissions: 0o600]) else { return }
        }
        let handle = try FileHandle(forWritingTo: current)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: line)
      } catch { return } // Streaming must continue if local storage is unavailable.
    }
  }
  public func note(_ event: Event, run: UUID) {
    var entry = Entry(run: run)
    entry.event = event
    write(entry)
  }
  func drain() { queue.sync {} }
}
