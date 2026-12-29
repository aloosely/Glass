import Foundation

// Identifiers are generated for a single listing. A client cannot name an
// arbitrary AX element, key equivalent, application or menu index.
public enum MenuRequest: Codable, Equatable {
  case root, parent
  case heading(MenuHeading, UUID?)
  case choose(UUID)
}

public struct MenuRow: Codable, Identifiable, Equatable {
  public let id: UUID
  public let title: String
  public let shortcut: String
  public let enabled: Bool
  public let checked: Bool
  public let submenu: Bool
  public let startsGroup: Bool

  public init(
    title: String, shortcut: String = "", enabled: Bool, checked: Bool = false,
    submenu: Bool = false, startsGroup: Bool = false
  ) {
    self.id = UUID()
    self.title = title
    self.shortcut = shortcut
    self.enabled = enabled
    self.checked = checked
    self.submenu = submenu
    self.startsGroup = startsGroup
  }

  public static func shortcut(character: String, modifiers: Int) -> String {
    guard !character.isEmpty, character.utf8.count <= 12, (0...15).contains(modifiers)
    else { return "" }
    var value = ""
    if modifiers & 4 != 0 { value += "⌃" }
    if modifiers & 2 != 0 { value += "⌥" }
    if modifiers & 1 != 0 { value += "⇧" }
    if modifiers & 8 == 0 { value += "⌘" }
    return value + character.uppercased()
  }
}

public enum MenuResponse: Codable, Equatable {
  case list(String, [MenuRow], canGoBack: Bool)
  case performed
  case unavailable
}

// The host consumes a listing before attempting to act on it. Refreshes,
// navigation, app changes and reconnects all invalidate the previous IDs.
public struct MenuListing<Element> {
  private var choices: [UUID: Element] = [:]
  private let process: Int32
  private let window: UUID?
  private let stream: UUID
  private let created: Double

  public init(
    process: Int32, window: UUID?, stream: UUID, now: Double,
    entries: [(MenuRow, Element)]
  ) {
    self.process = process
    self.window = window
    self.stream = stream
    self.created = now
    for (row, element) in entries where row.enabled { choices[row.id] = element }
  }

  public mutating func take(_ id: UUID, process: Int32, window: UUID?, stream: UUID, now: Double)
    -> Element?
  {
    defer { choices.removeAll() }
    guard process == self.process, window == self.window, stream == self.stream,
      (0...60).contains(now - created)
    else { return nil }
    return choices[id]
  }
}
