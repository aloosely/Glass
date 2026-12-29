import Foundation
import Network

public enum Route: String, CaseIterable {
  case automatic = "Automatic"
  case lan = "Local network"
  case wifi = "Wi-Fi only"
  case wired = "Ethernet only"

  public func apply(to parameters: NWParameters, widen: Bool = false) {
    // Automatic first searches infrastructure. Client widens the search
    // only if Bonjour finds no Macs. Wi-Fi only also allows direct links.
    parameters.includePeerToPeer = self == .wifi || (self == .automatic && widen)
    parameters.prohibitedInterfaceTypes = [.cellular]
    switch self {
    case .wifi: parameters.requiredInterfaceType = .wifi
    case .wired: parameters.requiredInterfaceType = .wiredEthernet
    default: break
    }
  }
}

public enum StreamProfile: String, CaseIterable, Codable {
  case responsive = "Responsive"
  case automatic = "Adaptive"
  case text = "Sharp text"
  case balanced = "Balanced"
  case economy = "Save power"
  case highRefresh = "Up to 120 fps"

  public var label: String { self == .text ? "Retina" : rawValue }
  public var frameRate: Int { self == .economy ? 30 : (self == .highRefresh ? 120 : 60) }
  public var minimumLevel: Int {
    switch self {
    case .automatic, .text, .highRefresh: return 0
    case .balanced, .responsive: return 1
    case .economy: return 2
    }
  }
}

public enum MacShortcut: String, Codable, CaseIterable {
  case undo = "Undo"
  case redo = "Redo"
  case selectAll = "Select All"
  case copy = "Copy"
  case paste = "Paste"
  case find = "Find"
  case save = "Save"
  case escape = "Escape"
  public var keys: [Int] {
    switch self {
    case .undo: return [55, 6]
    case .redo: return [55, 56, 6]
    case .selectAll: return [55, 0]
    case .copy: return [55, 8]
    case .paste: return [55, 9]
    case .find: return [55, 3]
    case .save: return [55, 1]
    case .escape: return [53]
    }
  }
}

public enum PencilAction: String, CaseIterable {
  case system = "Follow iPad settings"
  case menu = "Session controls"
  case markup = "Mark up screen"
  case search = "Quick search"
  case overview = "Window overview"
  case arrange = "Arrange window"
  case back = "Switch back"
  case zoom = "Zoom at pointer"
  case fit = "Fit desktop"
  case none = "Off"
}

public struct MacAppChoice: Codable, Identifiable, Equatable {
  public let id: UUID
  public let name: String
  public init?(_ title: String) {
    guard !title.isEmpty, title.utf8.count <= 180 else { return nil }
    name = title
    id = UUID()
  }
}

public struct ApplicationList<T> {
  private var options = [UUID: T]()
  private var stream: UUID?
  private var created: Double = 0
  public init() {}
  public mutating func list(_ entries: [(String, T)], stream: UUID, now: Double) -> [MacAppChoice] {
    self.stream = stream
    created = now
    options.removeAll()
    return entries.prefix(48).compactMap { name, value in
      guard let option = MacAppChoice(name) else { return nil }
      options[option.id] = value
      return option
    }
  }
  public mutating func select(_ token: UUID, stream: UUID, now: Double) -> T? {
    defer { self = Self() }
    guard self.stream == stream, (0...30).contains(now - created) else { return nil }
    return options[token]
  }
}

public enum TextTransfer {
  public static func allowed(_ text: String) -> Bool {
    !text.isEmpty && text.utf8.count <= 8192 && !text.utf8.contains(0)
  }
}

public struct FrameCounter {
  private var last: UInt64 = 0
  public private(set) var total = 0
  public init() {}
  public mutating func rendered(_ number: UInt64) {
    guard number > last else { return }
    last = number
    total += 1
  }
  public mutating func report(seconds: Double) -> Int {
    defer { total = 0 }
    guard seconds >= 0.25 else { return 0 }
    return Int((Double(total) / seconds).rounded())
  }
}

public enum ThreeFingerTap: String, Codable, CaseIterable {
  case overview = "Window overview"
  case search = "Quick search"
  case back = "Switch back"
  case zoom = "Zoom or reset"
  case keyboard = "Keyboard"
  case settings = "Session settings"
  case off = "Off"
}

public enum ThreeFingerSwipes: String, Codable, CaseIterable {
  case windows = "Glass windows"
  case spaces = "Mac Spaces"
  case off = "Off"
}

public struct ManualAddress: Equatable {
  public let host: String
  public let port: UInt16
  public let id: String
  public init?(host: String, port: String, id: String) {
    let host = host.trimmingCharacters(in: .whitespacesAndNewlines)
    let id = id.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !host.isEmpty, !host.contains(where: { $0.isWhitespace || $0 == "/" }),
      let port = UInt16(port.trimmingCharacters(in: .whitespacesAndNewlines)), port != 0,
      id.count == 8, id.allSatisfy({ $0.isASCII && $0.isHexDigit })
    else { return nil }
    self.host = host
    self.port = port
    self.id = id.uppercased()
  }
}

public struct ControlPreferences: Codable, Equatable {
  public var trackpad = false
  public var invertScroll = false
  public var remap = 0
  public var macStrip = true
  public var pencilPressure: Bool?
  public var hoverMode: PencilHoverMode?
  public var edgeTiling: Bool?
  public var pointerSpeed: Double?
  public var autoKeyboard: Bool?
  public var sendDiagnostics: Bool?
  public var dragDelay: Double?
  public var dragWithOneFinger: Bool?
  public var threeFingerTap: ThreeFingerTap?
  public var threeFingerSwipes: Bool?
  public var swipeMode: ThreeFingerSwipes?
  public func swipes(workspace: Bool, spaces: Bool) -> ThreeFingerSwipes {
    let preference = swipeMode ?? threeFingerSwipes.map { $0 ? .spaces : .off }
    switch preference {
    case .windows: return workspace ? .windows : .off
    case .spaces: return spaces ? .spaces : .off
    case .off: return .off
    case nil: return workspace ? .windows : (spaces ? .spaces : .off)
    }
  }
  public var gain: Double { min(2, max(0.4, pointerSpeed ?? 1)) }
  public var delay: Double { min(0.4, max(0.12, dragDelay ?? 0.23)) }
  public init() {}
  private static func key(_ host: String) -> String { "glass.controls." + host }

  public static func load(for host: String, store: UserDefaults = .standard) -> Self {
    if let data = store.data(forKey: key(host)),
      let controls = try? JSONDecoder().decode(Self.self, from: data),
      (0...2).contains(controls.remap)
    {
      return controls
    }
    var initial = Self()
    initial.trackpad = store.bool(forKey: "trackpad")
    initial.invertScroll = store.bool(forKey: "invertScroll")
    initial.macStrip = store.object(forKey: "macStrip") as? Bool ?? true
    let remap = store.integer(forKey: "remap")
    initial.remap = (0...2).contains(remap) ? remap : 0
    return initial
  }
  public func save(for host: String, store: UserDefaults = .standard) {
    if let data = try? JSONEncoder().encode(self) { store.set(data, forKey: Self.key(host)) }
  }
  public static func remove(for host: String, store: UserDefaults = .standard) {
    store.removeObject(forKey: key(host))
  }
}
