import CoreGraphics
import Foundation

public enum Codec: String, Codable, CaseIterable {
  case h264 = "H.264"
  case hevc = "HEVC"
}
public enum Mode: String, CaseIterable {
  case fit = "Fit"
  case fill = "Fill"
  case focus = "Focus"
}
public enum WindowAction: String, Codable, CaseIterable {
  case close, minimize, zoom, left, right, center
  case fill, topLeft, topRight, bottomLeft, bottomRight, restore
}
public enum CursorStyle: String, Codable, Equatable {
  case arrow, iBeam, pointingHand, openHand, closedHand, crosshair, resizeLeftRight, resizeUpDown,
    notAllowed, hidden
}
public enum GestureAction: String, Codable, Equatable {
  case missionControl, appExpose, spaceLeft, spaceRight, showDesktop
}
public enum ButtonPhase: String, Codable { case move, down, up }
public enum Input: Codable {
  case pen(CGPoint, ButtonPhase, PenSample)
  case tap(CGPoint, right: Bool, count: Int)
  case pointer(CGPoint, ButtonPhase, right: Bool, count: Int)
  case scroll(CGPoint, Double, Double)
  case key(Int, Bool)
  case repeatKey(Int)
  case text(String, UUID)
  case fieldKey(Int, UUID)
  case window(WindowAction, UUID)
  case gesture(GestureAction)
  case release
}

public struct Display: Codable, Identifiable, Equatable {
  public var id: UInt32
  public var name: String
  public var bounds: CGRect
  public var allowsWindows: Bool?
  public var window: WindowOption?
  public var profile: StreamProfile?
  public var refreshHz: Int?
  public var audioAvailable: Bool?
  public var audioActive: Bool?
  public var stylus: Bool?
  public var directTyping: Bool?
  public var diagnostics: Bool?
  public var mediaReports: Bool?
  public var motionReceipts: Bool?
  public var pacing: Bool?
  public var lowLatency: Bool?
  public var wideColor: Bool?
  public var sequence: Int?
  public var supportsHighRefresh: Bool { window == nil && (refreshHz ?? 0) >= 119 }
  public var canReveal: Bool?
  public var canRefit: Bool?
  public var windowControls: Bool?
  public var textSharing: Bool?
  public var fileSharing: Bool?
  public var compressedAudio: Bool?
  public var cursorSync: Bool?
  public var gestures: Bool?
  public var workspace: Bool?
  public var windowPairs: Bool?
  public var tilingArea: CGRect?
  public var previews: Bool?
  // Preserve local work across a quality-only stream replacement. A
  // different display, window or geometry must start with a clean canvas.
  public func continuesView(of previous: Display?) -> Bool {
    guard let previous else { return false }
    return id == previous.id && bounds == previous.bounds && window?.id == previous.window?.id
  }
  public init(_ id: UInt32, _ name: String, _ bounds: CGRect) {
    self.id = id
    self.name = name
    self.bounds = bounds
  }
}

public struct Context: Codable, Equatable {
  public var window: UUID?
  public var frame: CGRect?
  public var controls: CGRect?
  public var canRestore: Bool?
  public var buttons: [WindowButton]?
  public var headings: [MenuHeading]?
  public var field: UUID?
  public var editable: CGRect?
  public var caret: CGRect?
  public var secure = false
  public var menuBar: CGRect?
  public var application: String?
  public init() {}
}

public enum Message: Codable {
  case hello(
    version: Int, host: String, client: UUID, replacement: Data?, split: Bool? = nil,
    wideColor: Bool? = nil, detailed: Bool? = nil)
  case mediaOffer(UUID, UInt16, Data)
  case mediaBind(UUID)
  case inputSample(UUID, Double, Input, UInt64)
  case inputApplied(UUID, UInt64)
  case inputReceipt(UUID, UInt64, UInt64)
  case accepted
  case stream(UUID, Display, [Display], Codec, Int, Int, Bool)
  case select(UInt32, Codec)
  case refreshVideo(UUID)
  case pressControl(UUID, Double, UUID, CGPoint)
  case controlResult(UUID, Bool)
  case refitWindow(UUID, UUID)
  case listWindows(UUID, UUID)
  case windows(UUID, UUID, [WindowOption])
  case watchWindow(UUID, UUID)
  case audioEnabled(UUID, Bool)
  case profile(UUID, StreamProfile)
  case listWorkspace(UUID, Double, UUID)
  case workspace(UUID, UUID, [WorkspaceItem])
  case workspaceIcon(UUID, UUID, Data)
  case previewWorkspace(UUID, Double, UUID, [UUID])
  case workspacePreview(UUID, UUID, UUID, Data)
  case focusWorkspace(UUID, Double, UUID, UUID)
  case pairWorkspace(UUID, Double, UUID, WindowPair)
  case workspaceResult(UUID, UUID, Bool)
  case listApps(UUID, Double, UUID)
  case apps(UUID, UUID, [MacAppChoice])
  case activate(UUID, Double, UUID)
  case reveal(UUID, Double, UUID)
  case shortcut(UUID, Double, UUID, MacShortcut)
  case transfer(UUID, Double, UUID, String?)
  case file(UUID, FileEvent)
  case transferred(UUID, UUID, Bool, String?)
  case context(Context)
  case cursor(CGPoint, CursorStyle)
  case requestDisplaySize(UUID, Int, Int, Int)
  case input(UUID, Double, Input)
  case requestMenu(UUID, Double, UUID, MenuRequest)
  case menuReply(UUID, UUID, MenuResponse)
  case performance(UUID, PerformanceSample)
  case tick(Double)
  case echo(Double)
  case ack(UUID, UInt64)
  case end(String)
}

public struct VideoFrame {
  public let stream: UUID
  public let number: UInt64
  public let sets: [Data]
  public let bytes: Data
  public init(_ stream: UUID, _ number: UInt64, _ sets: [Data], _ bytes: Data) {
    self.stream = stream
    self.number = number
    self.sets = sets
    self.bytes = bytes
  }
}

// Big endian length prefix includes the tag. Video payload stays binary.
public enum Packet {
  case message(Message)
  case video(VideoFrame)
  case sound(SoundFrame)
  public enum Failure: Error { case invalid }
  public static let limit = 8 * 1024 * 1024
  public func encoded() throws -> Data {
    var data: Data
    switch self {
    case .message(let msg):
      let payload = try JSONEncoder().encode(msg)
      guard payload.count + 1 <= 65536 else { throw Failure.invalid }
      data = Data(capacity: 5 + payload.count)
      data.append(contentsOf: [0, 0, 0, 0, 0])
      data.append(payload)
    case .sound(let frame):
      data = Data(capacity: 29 + frame.payload.count)
      data.append(contentsOf: [0, 0, 0, 0, frame.compressed ? 3 : 2])
      var stream = frame.stream.uuid
      var index = frame.index.bigEndian
      withUnsafeBytes(of: &stream) { data.append(contentsOf: $0) }
      withUnsafeBytes(of: &index) { data.append(contentsOf: $0) }
      data.append(frame.payload)
    case .video(let frame):
      guard frame.sets.count <= 3 else { throw Failure.invalid }
      let setsSize = frame.sets.reduce(0) { $0 + 2 + $1.count }
      data = Data(capacity: 30 + setsSize + frame.bytes.count)
      data.append(contentsOf: [0, 0, 0, 0, 1])
      var id = frame.stream.uuid
      withUnsafeBytes(of: &id) { data.append(contentsOf: $0) }
      var n = frame.number.bigEndian
      withUnsafeBytes(of: &n) { data.append(contentsOf: $0) }
      data.append(UInt8(frame.sets.count))
      for set in frame.sets {
        guard let size = UInt16(exactly: set.count), size > 0 else { throw Failure.invalid }
        var length = size.bigEndian
        withUnsafeBytes(of: &length) { data.append(contentsOf: $0) }
        data.append(set)
      }
      data.append(frame.bytes)
    }
    guard data.count - 4 <= Packet.limit else { throw Failure.invalid }
    var length = UInt32(data.count - 4).bigEndian
    withUnsafeBytes(of: &length) { data.replaceSubrange(0..<4, with: $0) }
    return data
  }
  public static func decode(_ body: Data) throws -> Packet {
    guard body.count <= limit, !body.isEmpty else { throw Failure.invalid }
    var offset = 0
    func take(_ n: Int) throws -> Data {
      guard n > 0, n <= body.count - offset else { throw Failure.invalid }
      defer { offset += n }
      return body.subdata(in: (body.startIndex + offset)..<(body.startIndex + offset + n))
    }
    func read<T>(_ type: T.Type) throws -> T {
      let size = MemoryLayout<T>.size
      guard size <= body.count - offset else { throw Failure.invalid }
      defer { offset += size }
      return body.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: T.self) }
    }
    switch try read(UInt8.self) {
    case 0 where body.count <= 65536:
      return .message(try JSONDecoder().decode(Message.self, from: body.dropFirst()))
    case 2 where body.count <= 16409:
      let id = UUID(uuid: try read(uuid_t.self))
      let time = try read(UInt64.self).bigEndian
      guard
        let sound = SoundFrame(
          stream: id, index: time, payload: try take(body.count - offset), compressed: false)
      else { throw Failure.invalid }
      return .sound(sound)
    case 3 where body.count <= 4096:
      let id = UUID(uuid: try read(uuid_t.self))
      let time = try read(UInt64.self).bigEndian
      guard
        let sound = SoundFrame(
          stream: id, index: time, payload: try take(body.count - offset), compressed: true)
      else { throw Failure.invalid }
      return .sound(sound)
    case 1:
      let id = UUID(uuid: try read(uuid_t.self))
      let n = try read(UInt64.self).bigEndian
      let count = try read(UInt8.self)
      guard count <= 3 else { throw Failure.invalid }
      var sets = [Data]()
      for _ in 0..<count { sets.append(try take(Int(try read(UInt16.self).bigEndian))) }
      return .video(VideoFrame(id, n, sets, try take(body.count - offset)))
    default: throw Failure.invalid
    }
  }
}
