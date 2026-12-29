import Foundation

public struct WindowButton: Codable, Equatable {
  public let action: WindowAction
  public let frame: CGRect
  public let enabled: Bool
  public init(_ action: WindowAction, _ frame: CGRect, enabled: Bool) {
    self.action = action
    self.frame = frame
    self.enabled = enabled
  }
}

public struct MenuHeading: Codable, Equatable {
  public let title: String
  public let frame: CGRect
  public init(_ title: String, _ frame: CGRect) {
    self.title = title
    self.frame = frame
  }
}

public enum FingerTarget: Equatable {
  case button(WindowButton)
  case ambiguous
  case heading(MenuHeading)

  public static func resolve(_ point: CGPoint, context: Context, map: Mapping) -> Self? {
    guard !context.secure, map.remote(point) != nil else { return nil }
    if let bar = context.menuBar, map.local(bar).contains(point) {
      guard let heading = context.headings?.first(where: { map.local($0.frame).contains(point) })
      else { return nil }
      return .heading(heading)
    }
    guard context.window != nil else { return nil }
    let buttons = context.buttons ?? []
    let exact = buttons.filter { map.local($0.frame).contains(point) }
    if exact.count == 1 { return .button(exact[0]) }
    let nearby = buttons.filter {
      let r = map.local($0.frame)
      return r.insetBy(
        dx: -min(9, max(0, (44 - r.width) / 2)),
        dy: -min(12, max(0, (44 - r.height) / 2))
      ).contains(point)
    }
    if nearby.count == 1, nearby[0].action != .close { return .button(nearby[0]) }
    if !nearby.isEmpty { return .ambiguous }
    if context.buttons == nil, let box = context.controls,
      map.local(box).insetBy(dx: -8, dy: -10).contains(point)
    {
      return .ambiguous
    }
    return nil
  }
}

// Neither an item ID nor an app grouping key names a process outside this stream.
public struct WorkspaceItem: Codable, Identifiable, Equatable {
  public enum Kind: String, Codable { case app, window, minimized, launch }
  public let id: UUID
  public let app: UUID
  public let name: String
  public let title: String?
  public let kind: Kind
  public let active: Bool
  public let pairable: Bool?
  public var canPair: Bool { kind == .window && pairable != false }
  public init(
    id: UUID = UUID(), app: UUID, name: String, title: String? = nil,
    kind: Kind = .app, active: Bool = false, pairable: Bool? = nil
  ) {
    self.id = id
    self.app = app
    self.name = String(name.prefix(80))
    self.title = title.map { String($0.prefix(120)) }
    self.kind = kind
    self.active = active
    self.pairable = pairable
  }
  public var label: String { title?.isEmpty == false ? title! : name }
  public var detail: String {
    if active { return "Current" }
    switch kind {
    case .minimized: return "Restore"
    case .launch: return "Launch"
    case .app: return "Open"
    case .window: return name
    }
  }
}

extension Array where Element == WorkspaceItem {
  public func matching(_ query: String) -> [WorkspaceItem] {
    let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
    guard !terms.isEmpty else { return self }
    return filter { item in
      let text = item.name + " " + (item.title ?? "")
      return terms.allSatisfy { text.localizedStandardContains($0) }
    }
  }

  // Keep spatial memory for the common apps. When the Dock overflows, reserve
  // room for the two apps in use without reordering everything on every switch.
  public func dockGroups(order: [UUID], previous: UUID?, width: CGFloat) -> [UUID] {
    guard width.isFinite, width >= 48 else { return [] }
    let counts = Dictionary(grouping: self, by: \.app).mapValues(\.count)
    let current = first(where: \.active)?.app
    let preferred = [current, previous].compactMap { $0 } + order
    var room = width
    var selected = Set<UUID>()
    for app in preferred {
      guard selected.count < 6, room >= 48 else { break }
      guard let count = counts[app], order.contains(app), !selected.contains(app) else { continue }
      let cost: CGFloat = count > 1 ? 94 : 48
      guard room >= cost else { continue }
      selected.insert(app)
      room -= cost
    }
    return order.filter { selected.contains($0) }
  }

  public func preferred(in group: UUID, alwaysAsk: Bool) -> WorkspaceItem? {
    let matches = filter { $0.app == group }
    if matches.count > 1 && (alwaysAsk || matches.contains(where: \.active)
      || matches.allSatisfy({ $0.kind == .minimized })) { return nil }
    return matches.first(where: { $0.kind != .minimized }) ?? matches.first
  }

  // Keep separate instances of the same app and documents with identical titles.
  public var distinctTargets: [WorkspaceItem] {
    var seen = Set<UUID>()
    return filter { seen.insert($0.id).inserted }
  }

  // The focus reply arrives before the next list. Make Switch Back immediately
  // reflect the confirmed window. A launch may produce a new app and window ID.
  public func confirmingFocus(_ id: UUID) -> [WorkspaceItem] {
    guard let chosen = first(where: { $0.id == id }), chosen.kind != .launch else { return self }
    return ([chosen] + filter { $0.id != id }).map { item in
      let focused = item.id == id
      guard focused || item.active else { return item }
      return WorkspaceItem(id: item.id, app: item.app, name: item.name, title: item.title,
        kind: focused && item.kind == .minimized ? .window : item.kind,
        active: focused, pairable: item.pairable)
    }
  }
}

// A tap that coincides with a refresh can use that refresh's new listing.
// Never extend the original input lease, infer a target by title, or delay a
// request that would launch, restore, or rearrange a window.
public struct WorkspaceTap {
  public static let lifetime = 0.5
  public let stamp: Double
  private let item: WorkspaceItem
  private let stream, ticket: UUID
  private let time: Double

  public init?(_ item: WorkspaceItem, stream: UUID, ticket: UUID, stamp: Double, now: Double) {
    guard item.kind == .window || item.kind == .app else { return nil }
    self.item = item
    self.stream = stream
    self.ticket = ticket
    self.stamp = stamp
    time = now
  }

  public func resolve(in items: [WorkspaceItem], stream: UUID, ticket: UUID, now: Double)
    -> WorkspaceItem?
  {
    guard self.stream == stream, self.ticket == ticket, (0..<Self.lifetime).contains(now - time),
      let refreshed = items.first(where: { $0.id == item.id }),
      refreshed.kind == item.kind, refreshed.app == item.app,
      refreshed.name == item.name, refreshed.title == item.title
    else { return nil }
    return refreshed
  }
}

// A pair contains only the two opaque IDs from this stream. No names, frames or paths
// cross from the iPad to the Mac. The left member receives keyboard focus.
public struct WindowPair: Hashable, Codable {
  public let left, right: UUID
  public init(left: UUID, right: UUID) {
    self.left = left
    self.right = right
  }
  public var swapped: Self { Self(left: right, right: left) }
  // Allow pixel rounding and apps that snap to a text grid. A window too large
  // for its half must never count as a successful side-by-side placement.
  public static func fits(_ frame: CGRect, target: CGRect) -> Bool {
    !frame.isEmpty && !target.isEmpty && abs(frame.minX - target.minX) <= 2
      && abs(frame.minY - target.minY) <= 2 && frame.maxX <= target.maxX + 2
      && frame.maxY <= target.maxY + 2 && frame.width >= target.width - 18
      && frame.height >= target.height - 24
  }
  public func members(in items: [WorkspaceItem]) -> (WorkspaceItem, WorkspaceItem)? {
    guard left != right,
      let a = items.first(where: { $0.id == left }), a.canPair,
      let b = items.first(where: { $0.id == right }), b.canPair
    else { return nil }
    return (a, b)
  }
}

public enum WorkspaceDestination: Hashable {
  case window(UUID)
  case pair(WindowPair)

  public var first: UUID {
    switch self {
    case .window(let id): return id
    case .pair(let pair): return pair.left
    }
  }

  public func label(in items: [WorkspaceItem]) -> String? {
    switch self {
    case .window(let id): return items.first { $0.id == id }?.label
    case .pair(let pair):
      guard let (a, b) = pair.members(in: items) else { return nil }
      return a.app == b.app ? "\(a.label) + \(b.label)" : "\(a.name) + \(b.name)"
    }
  }
}

// Switch Back follows confirmed visits. Swipes use a separate, stable order so
// the last two windows don't keep jumping ahead of the next one in the cycle.
public struct WorkspaceHistory {
  private var order = [UUID]()
  private var visits = [WorkspaceDestination]()
  private var cycle = [WorkspaceDestination]()
  public private(set) var current: WorkspaceDestination?
  public var previous: WorkspaceDestination? { visits.first { $0 != current } }
  public var activePair: WindowPair? {
    if case .pair(let pair) = current { return pair }
    return nil
  }
  public private(set) var pairs = [WindowPair]()
  public private(set) var recent = [WorkspaceItem]()
  public private(set) var sidebar = [WorkspaceItem]()
  public init() {}

  // Keep pair buttons in the same order as a horizontal swipe. The recency
  // list still decides which three pairs survive when the shelf is full.
  public var sidebarPairs: [WindowPair] {
    cycle.compactMap { destination in
      if case .pair(let pair) = destination { return pair }
      return nil
    }
  }

  public func neighbor(forward: Bool) -> WorkspaceDestination? {
    guard let current, let index = cycle.firstIndex(of: current), cycle.count > 1 else { return nil }
    return cycle[(index + (forward ? 1 : cycle.count - 1)) % cycle.count]
  }

  public mutating func remember(_ pair: WindowPair, in items: [WorkspaceItem]) {
    guard pair.members(in: items) != nil else { return }
    if let index = cycle.firstIndex(of: .pair(pair.swapped)) {
      cycle[index] = .pair(pair)
    } else if !cycle.contains(.pair(pair)) {
      cycle.append(.pair(pair))
    }
    pairs.removeAll { $0 == pair || $0 == pair.swapped }
    pairs.insert(pair, at: 0)
    if pairs.count > 3 {
      let expired = pairs.removeLast()
      cycle.removeAll { $0 == .pair(expired) }
    }
  }

  public mutating func forget(_ pair: WindowPair) {
    pairs.removeAll { $0 == pair }
    visits.removeAll { $0 == .pair(pair) }
    cycle.removeAll { $0 == .pair(pair) }
    if activePair == pair {
      current = recent.first(where: \.active).map { .window($0.id) }
      if let current { visit(current) }
    }
  }

  private mutating func visit(_ destination: WorkspaceDestination) {
    visits.removeAll { $0 == destination }
    visits.insert(destination, at: 0)
    current = destination
  }

  @discardableResult
  public mutating func update(_ items: [WorkspaceItem], confirmed: WorkspaceDestination? = nil)
    -> WorkspaceItem?
  {
    if case .pair(let pair) = confirmed, items.contains(where: { $0.active && $0.id == pair.left }) {
      remember(pair, in: items)
    }
    pairs.removeAll { $0.members(in: items) == nil }
    let visible = items.filter { $0.kind == .window || $0.kind == .app }
    let live = Dictionary(visible.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let choices = visible.map { WorkspaceDestination.window($0.id) } + pairs.map(WorkspaceDestination.pair)
    let available = Set(choices)
    visits.removeAll { !available.contains($0) }
    cycle.removeAll { !available.contains($0) }
    var seen = Set(cycle)
    for choice in choices where seen.insert(choice).inserted { cycle.append(choice) }
    order.removeAll { live[$0] == nil }
    if let front = visible.first(where: \.active) {
      let retained: WindowPair? = {
        if case .pair(let pair) = confirmed, front.id == pair.left { return pair }
        if confirmed == nil, let pair = activePair,
          front.id == pair.left || front.id == pair.right { return pair }
        return nil
      }()
      if let retained, pairs.contains(retained) {
        visit(.pair(retained))
        let companion = front.id == retained.left ? retained.right : retained.left
        order.removeAll { $0 == companion }
        order.insert(companion, at: 0)
      } else {
        visit(.window(front.id))
      }
      order.removeAll { $0 == front.id }
      order.insert(front.id, at: 0)
    } else { current = nil }
    recent = order.compactMap { live[$0] }
    // Recency chooses which windows get space, never their tap positions.
    // A reordered Mac listing must not move buttons under a resting finger.
    var ids = Set(order.prefix(6))
    for destination in cycle where ids.count < 6 {
      if case .window(let id) = destination { ids.insert(id) }
    }
    sidebar = cycle.compactMap { destination in
      guard case .window(let id) = destination, ids.contains(id) else { return nil }
      return live[id]
    }
    return previous.flatMap { live[$0.first] }
  }
}

public struct WorkspaceCatalog<T> {
  private var entries: [UUID: T] = [:]
  private var issued = 0.0
  public private(set) var ticket: UUID?
  private var stream: UUID?
  public init() {}

  public mutating func replace(
    _ values: [(WorkspaceItem, T)], stream: UUID, ticket: UUID,
    now: Double
  ) -> [WorkspaceItem] {
    self = Self()
    self.stream = stream
    self.ticket = ticket
    issued = now
    var budget = 48000
    var items = [WorkspaceItem]()
    for (item, target) in values.prefix(120) {
      guard entries[item.id] == nil, let size = try? JSONEncoder().encode(item).count,
        size + 1 <= budget
      else { continue }
      entries[item.id] = target
      budget -= size + 1
      items.append(item)
    }
    return items
  }
  public func lookup(_ id: UUID, stream: UUID, ticket: UUID, now: Double) -> T? {
    guard self.stream == stream, self.ticket == ticket, (0..<30).contains(now - issued) else {
      return nil
    }
    return entries[id]
  }
  public mutating func take(_ id: UUID, stream: UUID, ticket: UUID, now: Double) -> T? {
    guard self.stream == stream, self.ticket == ticket else { return nil }
    defer { self = Self() }
    return lookup(id, stream: stream, ticket: ticket, now: now)
  }
  public mutating func takePair(_ pair: WindowPair, stream: UUID, ticket: UUID, now: Double)
    -> (T, T)?
  {
    guard self.stream == stream, self.ticket == ticket else { return nil }
    defer { self = Self() }
    guard pair.left != pair.right,
      let a = lookup(pair.left, stream: stream, ticket: ticket, now: now),
      let b = lookup(pair.right, stream: stream, ticket: ticket, now: now)
    else { return nil }
    return (a, b)
  }
}
