import XCTest

@testable import GlassCore

final class WorkspaceTests: XCTestCase {
  func testRepeatedSwipesAndSwitchBackSurviveChangingWindowOrder() {
    let windows = (0..<6).map { WorkspaceItem(app: UUID(), name: "Item \($0)", kind: .window) }
    let pairs = [0, 2, 4].map { WindowPair(left: windows[$0].id, right: windows[$0 + 1].id) }
    let ring = windows.map { WorkspaceDestination.window($0.id) } + pairs.map(WorkspaceDestination.pair)
    var history = WorkspaceHistory()
    history.update(windows.confirmingFocus(windows[0].id))
    for pair in pairs {
      history.update(windows.confirmingFocus(pair.left), confirmed: .pair(pair))
    }
    var index = ring.count - 1
    for hz in [60, 90, 120] {
      for n in 0..<1000 {
        // Keep moving in one direction across several wraps of the list.
        let forward = (n / 23).isMultiple(of: 2)
        let next = (index + (forward ? 1 : ring.count - 1)) % ring.count
        let old = ring[index], expected = ring[next]
        XCTAssertEqual(history.current, old)
        XCTAssertEqual(history.neighbor(forward: forward), expected)
        let split = n % windows.count
        let listing = Array(windows[split...]) + Array(windows[..<split])
        let sign: CGFloat = forward ? -1 : 1
        var tracking = WorkspaceSwipe.Tracking()
        var swipe: WorkspaceSwipe?
        for frame in 0...(hz / 5) {
          let fraction = CGFloat(frame) / CGFloat(hz / 5)
          swipe = tracking.update(
            travel: CGPoint(x: sign * 80 * fraction, y: 3 * sin(fraction * 6)),
            velocity: CGPoint(x: sign * 400, y: 0))
        }
        XCTAssertEqual(swipe?.ready, true)
        if n.isMultiple(of: 5) {
          let interrupt = n.isMultiple(of: 10)
            ? CGPoint(x: sign * 54, y: 1) : CGPoint(x: sign * 75, y: 72)
          XCTAssertNil(tracking.update(travel: interrupt))
          XCTAssertNil(tracking.update(travel: CGPoint(x: sign * 92, y: 1)))
        } else {
          XCTAssertEqual(tracking.update(travel: CGPoint(x: sign * 80, y: 1))?.ready, true)
          history.update(listing.confirmingFocus(expected.first), confirmed: expected)
          XCTAssertEqual(history.current, expected)
          XCTAssertEqual(history.previous, old)
          if case let .pair(pair) = expected {
            history.update(listing.confirmingFocus(pair.right))
            XCTAssertEqual(history.current, expected)
            XCTAssertEqual(history.previous, old)
          }
          if n.isMultiple(of: 11) {
            history.update(listing.confirmingFocus(old.first), confirmed: old)
            XCTAssertEqual(history.previous, expected)
          } else {
            index = next
          }
        }
        XCTAssertEqual(history.current, ring[index])
        XCTAssertEqual(history.sidebarPairs, pairs)
        XCTAssertEqual(history.sidebar.map(\.id), windows.map(\.id))
      }
    }
  }

  func testSidebarTargetsStayPutWhileSwitchingAndFollowLiveMembership() {
    let rows = (1...7).map { WorkspaceItem(app: UUID(), name: "Note \($0)", kind: .window) }
    var history = WorkspaceHistory()
    history.update(rows.confirmingFocus(rows[0].id))
    let initial = rows.prefix(6).map(\.id)
    for i in [3, 2, 1, 3, 0] {
      history.update(Array(rows.reversed()).confirmingFocus(rows[i].id))
      XCTAssertEqual(history.sidebar.map(\.id), initial)
      XCTAssertEqual(history.sidebar.first(where: \.active)?.id, rows[i].id)
    }
    let first = WindowPair(left: rows[0].id, right: rows[1].id)
    let second = WindowPair(left: rows[2].id, right: rows[3].id)
    for pair in [first, second, first] {
      history.update(rows.confirmingFocus(pair.left), confirmed: .pair(pair))
    }
    XCTAssertEqual(history.sidebarPairs, [first, second])
    history.update(rows.confirmingFocus(first.right), confirmed: .pair(first.swapped))
    XCTAssertEqual(history.sidebarPairs, [first.swapped, second])
    history.update(rows.confirmingFocus(rows[6].id))
    XCTAssertEqual(history.sidebar.count, 6)
    XCTAssertTrue(history.sidebar.contains { $0.id == rows[6].id && $0.active })
    history.update(Array(rows.dropFirst()))
    XCTAssertEqual(history.sidebarPairs, [second])
    XCTAssertEqual(history.sidebar.map(\.id), rows.dropFirst().map(\.id))
  }

  func testSwitchBackKeepsThePairWhenFocusMovesBetweenItsMembers() {
    let left = WorkspaceItem(app: UUID(), name: "Photos", kind: .window, active: true)
    let right = WorkspaceItem(app: UUID(), name: "Notes", kind: .window)
    let trail = WorkspaceItem(app: UUID(), name: "Safari", kind: .window)
    let pair = WindowPair(left: left.id, right: right.id)
    var rows = [left, right, trail]
    var history = WorkspaceHistory()
    history.update(rows)
    history.update(rows, confirmed: .pair(pair))
    XCTAssertEqual(history.activePair, pair)
    XCTAssertEqual(history.previous, .window(left.id))
    rows = rows.confirmingFocus(right.id)
    history.update(rows)
    XCTAssertEqual(history.current, .pair(pair))
    XCTAssertEqual(history.recent.map(\.id), [right.id, left.id])
    rows = rows.confirmingFocus(trail.id)
    history.update(rows, confirmed: .window(trail.id))
    XCTAssertEqual(history.previous, .pair(pair))
    XCTAssertEqual(history.previous?.label(in: rows), "Photos + Notes")
    rows = rows.confirmingFocus(left.id)
    history.update(rows, confirmed: .pair(pair))
    XCTAssertEqual(history.previous, .window(trail.id))
    history.update(rows, confirmed: .window(left.id))
    XCTAssertNil(history.activePair)
    XCTAssertEqual(history.previous, .pair(pair))
    history.update(rows, confirmed: .pair(pair))
    history.forget(pair)
    XCTAssertEqual(history.current, .window(left.id))
    XCTAssertEqual(history.previous, .window(trail.id))
    XCTAssertTrue(history.pairs.isEmpty)
  }

  func testSwipeOrderSurvivesReorderingAndExcludesUnsafeDestinations() {
    let a = WorkspaceItem(app: UUID(), name: "Photos", kind: .window, active: true)
    let b = WorkspaceItem(app: UUID(), name: "Notes", kind: .window)
    let c = WorkspaceItem(app: UUID(), name: "Safari", kind: .window)
    let stopped = WorkspaceItem(app: UUID(), name: "Maps", kind: .launch)
    let hidden = WorkspaceItem(app: UUID(), name: "Mail", kind: .minimized)
    var history = WorkspaceHistory()
    let pair = WindowPair(left: a.id, right: b.id)
    let items = [a, stopped, b, hidden, c]
    history.update(items)
    XCTAssertNil(history.previous)
    history.update(items, confirmed: .pair(pair))
    XCTAssertEqual(history.neighbor(forward: true), .window(a.id))
    XCTAssertEqual(history.neighbor(forward: false), .window(c.id))
    for (item, next) in [(a, b), (b, c)] {
      history.update(items.confirmingFocus(item.id), confirmed: .window(item.id))
      XCTAssertEqual(history.neighbor(forward: true), .window(next.id))
    }
    history.update(items.confirmingFocus(c.id))
    XCTAssertEqual(history.neighbor(forward: true), .pair(pair))
    history.update([c, a].confirmingFocus(c.id))
    XCTAssertEqual(history.neighbor(forward: true), .window(a.id))
    XCTAssertTrue(history.pairs.isEmpty)
    history.update([a])
    XCTAssertNil(history.neighbor(forward: false))
    XCTAssertNil(history.previous)
  }

  func testRefreshAcceptsOnlyTheOriginalTapOnAnUnchangedRunningTarget() throws {
    let app = UUID(), id = UUID(), stream = UUID(), ticket = UUID()
    func document(_ kind: WorkspaceItem.Kind = .window, title: String = "Work") -> WorkspaceItem {
      WorkspaceItem(id: id, app: app, name: "Notes", title: title, kind: kind)
    }
    let tap = try XCTUnwrap(WorkspaceTap(document(), stream: stream, ticket: ticket, stamp: 42, now: 3))
    XCTAssertEqual(tap.stamp, 42)
    XCTAssertEqual(tap.resolve(in: [document()], stream: stream, ticket: ticket, now: 3.2), document())
    XCTAssertNil(tap.resolve(in: [document()], stream: UUID(), ticket: ticket, now: 3.1))
    XCTAssertNil(tap.resolve(in: [document()], stream: stream, ticket: UUID(), now: 3.1))
    XCTAssertNil(tap.resolve(in: [document()], stream: stream, ticket: ticket, now: 3.5))
    let duplicate = WorkspaceItem(app: app, name: "Notes", title: "Work", kind: .window)
    for changed in [duplicate, document(title: "Changed"), document(.minimized), document(.app)] {
      XCTAssertNil(tap.resolve(in: [changed], stream: stream, ticket: ticket, now: 3.1))
    }
    for kind in [WorkspaceItem.Kind.minimized, .launch] {
      XCTAssertNil(WorkspaceTap(document(kind), stream: stream, ticket: ticket, stamp: 42, now: 3))
    }
  }

  func testConfirmedSwitchBackCanAlternateBeforeTheNextListingArrives() {
    let app = UUID()
    let first = WorkspaceItem(app: app, name: "Notes", title: "Work", kind: .window, active: true)
    let second = WorkspaceItem(app: app, name: "Notes", title: "Work", kind: .minimized)
    let launch = WorkspaceItem(app: UUID(), name: "Photos", kind: .launch)
    var history = WorkspaceHistory()
    var rows = [first, second, launch]
    XCTAssertNil(history.update(rows))
    for (next, back) in [(second.id, first.id), (first.id, second.id), (second.id, first.id)] {
      rows = rows.confirmingFocus(next)
      XCTAssertEqual(rows.filter(\.active).map(\.id), [next])
      XCTAssertEqual(rows.first?.kind, .window)
      XCTAssertEqual(history.update(rows)?.id, back)
    }
    XCTAssertEqual(rows.confirmingFocus(launch.id), rows)
    XCTAssertEqual(rows.confirmingFocus(UUID()), rows)
  }

  func testPairTicketRequiresBothDistinctTargetsAndIsConsumedTogether() throws {
    let group = UUID()
    let left = WorkspaceItem(app: group, name: "Notes", title: "Ideas", kind: .window)
    let right = WorkspaceItem(app: group, name: "Notes", title: "Ideas", kind: .window)
    let pair = WindowPair(left: left.id, right: right.id)
    let stream = UUID(), ticket = UUID()
    var catalog = WorkspaceCatalog<Int>()
    func issue() {
      _ = catalog.replace([(left, 1), (right, 2)], stream: stream, ticket: ticket, now: 7)
    }
    issue()
    XCTAssertNil(catalog.takePair(pair, stream: UUID(), ticket: ticket, now: 8))
    XCTAssertNil(catalog.takePair(pair, stream: stream, ticket: UUID(), now: 8))
    let taken = try XCTUnwrap(catalog.takePair(pair.swapped, stream: stream, ticket: ticket, now: 8))
    XCTAssertEqual(taken.0, 2)
    XCTAssertEqual(taken.1, 1)
    XCTAssertNil(catalog.take(left.id, stream: stream, ticket: ticket, now: 9))
    issue()
    XCTAssertNil(catalog.takePair(pair, stream: stream, ticket: ticket, now: 37))
    for other in [left.id, UUID()] {
      issue()
      let bad = WindowPair(left: left.id, right: other)
      XCTAssertNil(catalog.takePair(bad, stream: stream, ticket: ticket, now: 8))
      XCTAssertNil(catalog.take(right.id, stream: stream, ticket: ticket, now: 8))
    }
    let packet = try Packet.message(.pairWorkspace(stream, 8, ticket, pair)).encoded()
    guard case .message(.pairWorkspace(stream, 8, ticket, let decoded)) =
      try Packet.decode(packet.dropFirst(4)) else { return XCTFail("Invalid pair request") }
    XCTAssertEqual(decoded, pair)
    XCTAssertNil(Display(1, "Legacy", .zero).windowPairs)
  }

  func testSidebarUsesConfirmedFocusAndDropsUnavailablePairsWithoutMatchingNames() {
    let notes = UUID()
    func item(_ id: UUID = UUID(), active: Bool = false, minimized: Bool = false) -> WorkspaceItem {
      WorkspaceItem(id: id, app: notes, name: "Notes", title: "Weekend",
                    kind: minimized ? .minimized : .window, active: active)
    }
    let a = item(), b = item(), c = item()
    var history = WorkspaceHistory()
    XCTAssertEqual([a, a, b, c, b].distinctTargets, [a, b, c])
    XCTAssertNil(history.update([a, b, c]))
    XCTAssertTrue(history.recent.isEmpty)
    XCTAssertNil(history.update([a, item(b.id, active: true), c]))
    XCTAssertEqual(history.update([item(a.id, active: true), b, c]), b)
    XCTAssertEqual(history.update([a, item(b.id, active: true), c]), a)
    XCTAssertEqual(history.recent.map(\.id), [b.id, a.id])
    let pair = WindowPair(left: a.id, right: b.id)
    let fullScreen = WorkspaceItem(id: a.id, app: notes, name: "Notes", kind: .window, pairable: false)
    XCTAssertNil(pair.members(in: [fullScreen, b]))
    XCTAssertEqual([fullScreen].preferred(in: notes, alwaysAsk: false), fullScreen)
    history.remember(pair, in: [a, b])
    history.remember(pair.swapped, in: [a, b])
    XCTAssertEqual(history.pairs, [pair.swapped])
    let minimized = item(a.id, minimized: true)
    XCTAssertNil(history.update([minimized, item(b.id, active: true), c]))
    XCTAssertTrue(history.pairs.isEmpty)
    history.remember(pair, in: [minimized, b])
    history.remember(pair, in: [c, b])
    XCTAssertTrue(history.pairs.isEmpty)
    XCTAssertNil([minimized, item(minimized: true)].preferred(in: notes, alwaysAsk: false))
  }

  func testPairShelfIsBoundedAndUnpinningDoesNotCloseWindows() {
    let left = WorkspaceItem(app: UUID(), name: "Photos", kind: .window, active: true)
    let others = (0..<4).map { _ in WorkspaceItem(app: UUID(), name: "Notes", kind: .window) }
    var history = WorkspaceHistory()
    _ = history.update([left] + others)
    for item in others { history.remember(.init(left: left.id, right: item.id), in: [left, item]) }
    XCTAssertEqual(history.pairs.map(\.right), others.dropFirst().reversed().map(\.id))
    history.forget(history.pairs[1])
    XCTAssertEqual(history.pairs.count, 2)
    XCTAssertEqual(history.recent, [left])
    let target = CGRect(x: -750, y: 32, width: 750, height: 923)
    XCTAssertTrue(WindowPair.fits(target, target: target))
    XCTAssertFalse(WindowPair.fits(target.insetBy(dx: -100, dy: 0), target: target))
    XCTAssertFalse(WindowPair.fits(target.offsetBy(dx: 750, dy: 0), target: target))
    XCTAssertFalse(WindowPair.fits(.zero, target: target))
  }

  func testOnlyDistinctTargetsCanActAndDisabledButtonsStayDisabled() {
    var context = Context()
    context.window = UUID()
    let red = WindowButton(.close, CGRect(x: 20, y: 40, width: 12, height: 12), enabled: true)
    let yellow = WindowButton(
      .minimize, CGRect(x: 40, y: 40, width: 12, height: 12), enabled: false)
    let green = WindowButton(.zoom, CGRect(x: 60, y: 40, width: 12, height: 12), enabled: true)
    context.buttons = [red, yellow, green]
    var map = Mapping(
      screen: CGRect(x: 0, y: 0, width: 1000, height: 600),
      viewport: CGRect(x: 0, y: 0, width: 500, height: 400))
    func hit(_ x: CGFloat, _ y: CGFloat) -> FingerTarget? {
      FingerTarget.resolve(CGPoint(x: x, y: y), context: context, map: map)
    }
    XCTAssertEqual(hit(13, 73), .button(red))
    XCTAssertEqual(hit(23, 73), .button(yellow))
    XCTAssertEqual(hit(33, 73), .button(green))
    XCTAssertEqual(hit(18, 73), .ambiguous)
    XCTAssertEqual(hit(7, 73), .ambiguous)
    XCTAssertNil(hit(13, 23))
    XCTAssertNil(hit(150, 73))
    map.zoom(2, from: CGPoint(x: 10, y: 50), to: CGPoint(x: 10, y: 50))
    let frame = map.local(green.frame)
    XCTAssertEqual(hit(frame.midX, frame.midY), .button(green))
    context.secure = true
    XCTAssertNil(hit(frame.midX, frame.midY))
  }

  func testMenuBarClockIsNotACommandAndLegacyButtonsUsePalette() throws {
    var context = Context()
    context.menuBar = CGRect(x: -600, y: 0, width: 600, height: 24)
    let file = MenuHeading("File", CGRect(x: -500, y: 0, width: 42, height: 24))
    context.headings = [file]
    context.window = UUID()
    context.controls = CGRect(x: -520, y: 60, width: 50, height: 12)
    let screen = CGRect(x: -600, y: 0, width: 600, height: 400)
    let map = Mapping(screen: screen, viewport: CGRect(x: 0, y: 0, width: 600, height: 400))
    XCTAssertEqual(
      FingerTarget.resolve(CGPoint(x: 110, y: 10), context: context, map: map), .heading(file))
    XCTAssertNil(FingerTarget.resolve(CGPoint(x: 570, y: 10), context: context, map: map))
    XCTAssertEqual(
      FingerTarget.resolve(CGPoint(x: 110, y: 62), context: context, map: map), .ambiguous)
    let encoded = try Packet.message(.context(context)).encoded()
    guard case .message(.context(let decoded)) = try Packet.decode(Data(encoded.dropFirst(4)))
    else {
      return XCTFail("Unexpected packet")
    }
    XCTAssertEqual(decoded, context)
    let old = try JSONDecoder().decode(Context.self, from: Data(#"{"secure":false}"#.utf8))
    XCTAssertNil(old.buttons)
    XCTAssertNil(old.headings)
  }

  func testCatalogRejectsReplaysAndOtherStreams() throws {
    var list = WorkspaceCatalog<Int>()
    let stream = UUID()
    let ticket = UUID()
    let choice = WorkspaceItem(app: UUID(), name: "Notes")
    let rows = list.replace([(choice, 5)], stream: stream, ticket: ticket, now: 22)
    XCTAssertEqual(rows, [choice])
    XCTAssertNil(list.take(choice.id, stream: UUID(), ticket: ticket, now: 23))
    XCTAssertNil(list.take(choice.id, stream: stream, ticket: UUID(), now: 23))
    XCTAssertNil(list.lookup(choice.id, stream: stream, ticket: ticket, now: 52))
    XCTAssertEqual(list.take(choice.id, stream: stream, ticket: ticket, now: 25), 5)
    XCTAssertNil(list.take(choice.id, stream: stream, ticket: ticket, now: 26))
    let text = String(repeating: "🗂️", count: 150)
    let many = (0..<500).map { (WorkspaceItem(app: UUID(), name: text, title: text), $0) }
    let limited = list.replace(many, stream: stream, ticket: ticket, now: 25)
    XCTAssertGreaterThan(limited.count, 0)
    XCTAssertLessThanOrEqual(limited.count, 120)
    XCTAssertNoThrow(try Packet.message(.workspace(stream, ticket, limited)).encoded())
  }

  func testChoosingWindowsSkipsMinimizedAndStoppedAppsUnlessExplicit() {
    let notes = UUID()
    let current = WorkspaceItem(app: UUID(), name: "Safari", active: true)
    let closed = WorkspaceItem(app: UUID(), name: "Photos", kind: .launch)
    let packed = WorkspaceItem(app: notes, name: "Notes", title: "Packing list", kind: .minimized)
    let road = WorkspaceItem(app: notes, name: "Notes", title: "Road trip", kind: .window)
    let all = [current, closed, packed, road]
    var history = WorkspaceHistory()
    XCTAssertNil(history.update(all))
    let activeRoad = WorkspaceItem(id: road.id, app: notes, name: "Notes", kind: .window, active: true)
    let previous = WorkspaceItem(id: current.id, app: current.app, name: "Safari")
    XCTAssertEqual(history.update([activeRoad, previous, packed]), previous)
    XCTAssertEqual(history.update(all), road)
    XCTAssertEqual(all.preferred(in: notes, alwaysAsk: false), road)
    XCTAssertNil(all.preferred(in: notes, alwaysAsk: true))
    XCTAssertEqual([packed].preferred(in: notes, alwaysAsk: false), packed)
    XCTAssertEqual(all.matching("PACK  notes"), [packed])
    XCTAssertEqual(all.matching(" trip "), [road])
    XCTAssertEqual(all.matching(""), all)
    XCTAssertEqual(all.matching("missing"), [])
    XCTAssertNil(history.update([current, closed, packed]))
  }
}
