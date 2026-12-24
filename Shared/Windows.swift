import CoreGraphics
import Foundation

// Advertised window handles have no meaning outside the active stream.
public struct WindowOption: Codable, Identifiable, Equatable {
  public let id: UUID
  public let application: String
  public let title: String

  public init(application: String, title: String) {
    id = UUID()
    self.application = String(application.prefix(80))
    self.title = String(title.prefix(140))
  }
}

public struct WindowCatalog<T> {
  private var stream: UUID?
  private var items = [UUID: T]()
  private var expires: Double = 0
  public init() {}

  public mutating func replace(_ entries: [(WindowOption, T)], for stream: UUID, now: Double)
    -> [WindowOption]
  {
    items.removeAll()
    self.stream = stream
    self.expires = now + 30
    var result = [WindowOption]()
    var budget = 48000
    for (choice, item) in entries.prefix(120) {
      guard let cost = try? JSONEncoder().encode(choice).count, cost <= budget else { continue }
      budget -= cost
      items[choice.id] = item
      result.append(choice)
    }
    return result
  }

  public mutating func take(_ id: UUID, for stream: UUID, now: Double) -> T? {
    defer { self = Self() }
    guard self.stream == stream, now < expires else { return nil }
    return items[id]
  }
}

public struct WindowResolution: Equatable {
  public let width: Int
  public let height: Int
  public init?(size: CGSize, limit: Int) {
    guard size.width.isFinite, size.height.isFinite, min(size.width, size.height) >= 32,
      (64...3840).contains(limit)
    else { return nil }
    let scale = min(2, CGFloat(limit) / max(size.width, size.height))
    width = Int((size.width * scale / 2).rounded()) * 2
    height = Int((size.height * scale / 2).rounded()) * 2
    guard min(width, height) >= 32 else { return nil }
  }
}
