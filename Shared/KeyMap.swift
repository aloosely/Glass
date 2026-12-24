public enum KeyMap {
  // USB HID keyboard page -> macOS virtual key codes. Printable HID
  // transitions follow the active Mac layout, never the accessory brand.
  private static let letters = [
    0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6,
  ]
  private static let other: [Int: Int] = [
    40: 36, 41: 53, 42: 51, 43: 48, 44: 49, 45: 27, 46: 24, 47: 33, 48: 30, 49: 42, 50: 10, 51: 41,
    52: 39, 53: 50, 54: 43, 55: 47, 56: 44, 57: 57,
    73: 114, 74: 115, 75: 116, 76: 117, 77: 119, 78: 121, 79: 124, 80: 123, 81: 125, 82: 126,
    83: 71,
    84: 75, 85: 67, 86: 78, 87: 69, 88: 76, 89: 83, 90: 84, 91: 85, 92: 86, 93: 87, 94: 88, 95: 89,
    96: 91, 97: 92, 98: 82, 99: 65, 100: 10,
    104: 105, 105: 107, 106: 113, 107: 106, 108: 64, 109: 79, 110: 80, 111: 90,
    224: 59, 225: 56, 226: 58, 227: 55, 228: 62, 229: 60, 230: 61, 231: 54,
  ]
  public static func mac(_ hid: Int, remap: Int = 0) -> Int? {
    switch hid {
    case 4...29: return letters[hid - 4]
    case 30...39: return [18, 19, 20, 21, 23, 22, 26, 28, 25, 29][hid - 30]
    case 58...69: return [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111][hid - 58]
    case 224...231 where remap != 0:
      let base = hid < 228 ? 224 : 228
      let swap = remap == 1 ? 2 : 0
      if hid - base == swap { return other[base + 3] }
      if hid - base == 3 { return other[base + swap] }
      return other[hid]
    default: return other[hid]
    }
  }
}

// Preserve the key-down mapping through release even if preferences change.
// The app supplies repeat timing for navigation, deletion and typing only.
public struct KeyboardState {
  private var down: [Int: Int] = [:]
  public private(set) var repeating: Int?
  public init() {}

  public static func isModifier(_ hid: Int) -> Bool { (224...231).contains(hid) }

  public mutating func press(_ hid: Int, remap: Int) -> Int? {
    guard down[hid] == nil, let code = KeyMap.mac(hid, remap: remap) else { return nil }
    down[hid] = code
    let shortcut = down.values.contains { [54, 55, 59, 62].contains($0) }
    let optionHeld = down.values.contains { [58, 61].contains($0) }
    if shortcut {
      repeating = nil
    } else if !Self.isModifier(hid) {
      switch hid {
      case 42, 74...82: repeating = code
      case 4...39, 44...56, 89...99: repeating = optionHeld ? nil : code
      default: repeating = nil
      }
    }
    return code
  }

  public mutating func release(_ hid: Int) -> Int? {
    guard let code = down.removeValue(forKey: hid) else { return nil }
    if repeating == code { repeating = nil }
    return code
  }

  public mutating func reset() {
    down.removeAll()
    repeating = nil
  }
}

public enum KeyboardCommit: Equatable {
  case text(String)
  case key(Int)
  case wait, draft
  public static func resolve(_ string: String, marked: Bool) -> Self {
    if marked || string.isEmpty { return .wait }
    if string == "\n" || string == "\r" { return .key(36) }
    if string == "\t" { return .key(48) }
    guard string.utf16.count <= 4096,
      string.allSatisfy({ String($0).utf16.count <= 20 })
    else { return .draft }
    return .text(string)
  }
}

extension KeyboardCommit {
  // macOS limits Unicode event payloads. Preserve extended grapheme clusters
  // and use fewer event pairs when a draft or an IME commits a long string.
  public static func chunks(_ text: String) -> [[UInt16]]? {
    guard !text.isEmpty, text.utf16.count <= 4096 else { return nil }
    var result = [[UInt16]]()
    var segment = [UInt16]()
    for character in text {
      let units = String(character).utf16
      guard units.count <= 20 else { return nil }
      if segment.count + units.count > 20 {
        result.append(segment)
        segment.removeAll(keepingCapacity: true)
      }
      segment.append(contentsOf: units)
    }
    result.append(segment)
    return result
  }
}
