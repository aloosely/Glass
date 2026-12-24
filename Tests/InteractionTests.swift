import XCTest

@testable import GlassCore

final class InteractionTests: XCTestCase {
  private let desktop = CGRect(x: -1440, y: -250, width: 1440, height: 900)
  private let viewport = CGRect(x: 0, y: 0, width: 1000, height: 800)

  func testRelativePointerMaintainsLocalTravelAndGainsPrecisionAtZoom() throws {
    var map = Mapping(screen: desktop, viewport: viewport)
    let center = map.visibleCenter
    let normal = map.track(center, by: CGPoint(x: 56, y: -13))
    let local = map.cursorLocation(center)
    map.zoom(4, from: local, to: local)
    let precise = map.track(center, by: CGPoint(x: 56, y: -13))
    XCTAssertEqual(normal.x - center.x, (precise.x - center.x) * 4, accuracy: 0.0001)
    XCTAssertEqual(map.cursorLocation(precise).y, local.y - 13, accuracy: 0.0001)
    XCTAssertEqual(map.cursorLocation(precise).x, local.x + 56, accuracy: 0.0001)
  }

  func testPointerFollowsToEveryEdgeWithoutEscapingTheSelectedScreen() throws {
    for x in [-1.0, 1] {
      for y in [-1.0, 1] {
        var map = Mapping(screen: desktop, viewport: viewport)
        map.zoom(3, from: .zero, to: .zero)
        var pointer = map.visibleCenter
        for _ in 0..<110 {
          pointer = map.track(pointer, by: CGPoint(x: x * 40, y: y * 40))
          XCTAssertTrue(desktop.contains(pointer))
          let projected = map.cursorLocation(pointer)
          XCTAssertTrue(viewport.contains(projected))
          let result = try XCTUnwrap(map.remote(projected))
          XCTAssertEqual(result.x, pointer.x, accuracy: 0.001)
          XCTAssertEqual(result.y, pointer.y, accuracy: 0.001)
        }
        XCTAssertEqual(pointer.x, x < 0 ? desktop.minX : desktop.maxX - 0.5, accuracy: 0.01)
        XCTAssertEqual(pointer.y, y < 0 ? desktop.minY : desktop.maxY - 0.5, accuracy: 0.01)
      }
    }
  }

  func testKeyReleaseUsesOriginalMappingAndShortcutsNeverRepeat() {
    var state = KeyboardState()
    XCTAssertEqual(state.press(226, remap: 1), 55)
    XCTAssertEqual(state.press(4, remap: 0), 0)
    XCTAssertNil(state.repeating)
    XCTAssertNil(state.press(4, remap: 0))
    XCTAssertEqual(state.release(226), 55)
    XCTAssertNil(state.repeating)
    XCTAssertEqual(state.release(4), 0)
    XCTAssertNil(state.release(4))
    XCTAssertNil(state.press(9010, remap: 0))
    XCTAssertEqual(state.press(225, remap: 0), 56)
    XCTAssertEqual(state.press(79, remap: 0), 124)
    XCTAssertEqual(state.repeating, 124)
    XCTAssertEqual(state.press(224, remap: 0), 59)
    XCTAssertNil(state.repeating)
    state.reset()
    XCTAssertNil(state.release(79))
    XCTAssertNil(state.release(224))
  }

  func testRepeatEndsOnResetAndOnlyTracksLatestKey() {
    var state = KeyboardState()
    _ = state.press(42, remap: 0)
    XCTAssertEqual(state.repeating, 51)
    _ = state.press(80, remap: 0)
    _ = state.release(42)
    XCTAssertEqual(state.repeating, 123)
    state.reset()
    XCTAssertNil(state.repeating)
    _ = state.press(40, remap: 0)
    XCTAssertNil(state.repeating)
  }

  func testMenuSelectionIsSingleUseAndBoundToCurrentWindowHostAndStream() {
    let window = UUID()
    let stream = UUID()
    let enabled = MenuRow(title: "Zoom", enabled: true)
    let disabled = MenuRow(title: "Zoom", enabled: false)
    func listing() -> MenuListing<String> {
      MenuListing(
        process: 45, window: window, stream: stream, now: 10,
        entries: [(enabled, "active"), (disabled, "disabled")])
    }
    for (pid, win, id, time) in [
      (46, window, stream, 11.0), (45, UUID(), stream, 11),
      (45, window, UUID(), 11), (45, window, stream, 9), (45, window, stream, 71),
    ] {
      var grant = listing()
      XCTAssertNil(grant.take(enabled.id, process: Int32(pid), window: win, stream: id, now: time))
    }
    var grant = listing()
    XCTAssertNil(grant.take(disabled.id, process: 45, window: window, stream: stream, now: 11))
    grant = listing()
    XCTAssertEqual(
      grant.take(enabled.id, process: 45, window: window, stream: stream, now: 11), "active")
    XCTAssertNil(grant.take(enabled.id, process: 45, window: window, stream: stream, now: 11))
  }

  func testAppMenuTransportAndShortcutLabels() throws {
    let stream = UUID()
    let ticket = UUID()
    let row = MenuRow(
      title: "Édition", shortcut: "⇧⌘E", enabled: true, checked: true, submenu: true)
    let page = MenuResponse.list("Finder", [row], canGoBack: false)
    let response = try Packet.message(.menuReply(stream, ticket, page)).encoded()
    guard
      case .message(.menuReply(let id, let token, let result)) = try Packet.decode(
        response.dropFirst(4))
    else { return XCTFail() }
    XCTAssertEqual(stream, id)
    XCTAssertEqual(ticket, token)
    XCTAssertEqual(page, result)
    let selection = try Packet.message(.requestMenu(stream, 1, ticket, .choose(row.id))).encoded()
    guard
      case .message(.requestMenu(_, _, _, .choose(let selected))) = try Packet.decode(
        selection.dropFirst(4))
    else { return XCTFail() }
    XCTAssertEqual(row.id, selected)
    XCTAssertEqual(MenuRow.shortcut(character: "s", modifiers: 1), "⇧⌘S")
    XCTAssertEqual(MenuRow.shortcut(character: "z", modifiers: 14), "⌃⌥Z")
    XCTAssertEqual(MenuRow.shortcut(character: "", modifiers: 0), "")
    XCTAssertEqual(MenuRow.shortcut(character: "x", modifiers: 48), "")
  }
}

extension InteractionTests {
  func testWindowOptionsAreBoundToOneStreamAndExpire() {
    var catalog = WindowCatalog<Int>()
    let stream = UUID()
    let choice = WindowOption(application: "Glass Probe", title: "Two colors")
    _ = catalog.replace([(choice, 42)], for: stream, now: 20)
    XCTAssertNil(catalog.take(choice.id, for: UUID(), now: 21))
    _ = catalog.replace([(choice, 42)], for: stream, now: 20)
    XCTAssertNil(catalog.take(choice.id, for: stream, now: 50))
    _ = catalog.replace([(choice, 42)], for: stream, now: 20)
    XCTAssertEqual(catalog.take(choice.id, for: stream, now: 30), 42)
    XCTAssertNil(catalog.take(choice.id, for: stream, now: 30))
    _ = catalog.replace([(choice, 42)], for: stream, now: 20)
    _ = catalog.replace([], for: stream, now: 22)
    XCTAssertNil(catalog.take(choice.id, for: stream, now: 23))
  }

  func testLargeWindowPickerFitsControlPacket() throws {
    var catalog = WindowCatalog<Int>()
    let stream = UUID()
    let entries = (0..<250).map {
      (
        WindowOption(
          application: "Calendar",
          title: String(repeating: "👩🏽‍💻", count: 200)), $0
      )
    }
    let list = catalog.replace(entries, for: stream, now: 1)
    XCTAssertFalse(list.isEmpty)
    XCTAssertLessThan(list.count, entries.count)
    let data = try Packet.message(.windows(stream, UUID(), list)).encoded()
    XCTAssertLessThan(data.count, 65536)
    guard case .message(.windows(let id, _, let decoded)) = try Packet.decode(data.dropFirst(4))
    else { return XCTFail() }
    XCTAssertEqual(id, stream)
    XCTAssertEqual(list, decoded)
  }

  func testPortraitAndLandscapeWindowResolution() throws {
    let portrait = try XCTUnwrap(
      WindowResolution(size: CGSize(width: 541, height: 1602), limit: 1920))
    XCTAssertEqual(portrait.height, 1920)
    XCTAssertEqual(portrait.width % 2, 0)
    let wide = try XCTUnwrap(WindowResolution(size: CGSize(width: 700, height: 425), limit: 1920))
    XCTAssertEqual(wide.width, 1400)
    XCTAssertEqual(wide.height, 850)
    XCTAssertNil(WindowResolution(size: .zero, limit: 1920))
    XCTAssertNil(WindowResolution(size: CGSize(width: CGFloat.infinity, height: 500), limit: 1920))
  }
}

extension InteractionTests {
  func testRecoveryRetriesAnInterruptedStreamWithoutRestartingAnIdleDesktop() {
    XCTAssertTrue(VideoRecovery.missedStart(elapsed: 8, frames: 0, heartbeatAge: 0.1))
    XCTAssertFalse(VideoRecovery.missedStart(elapsed: 80, frames: 1, heartbeatAge: 0.1))
    XCTAssertFalse(VideoRecovery.missedStart(elapsed: 8, frames: 0, heartbeatAge: 3))
    XCTAssertFalse(VideoRecovery.missedStart(elapsed: 1, frames: 0, heartbeatAge: 0.1))
    var retry = VideoRecovery()
    XCTAssertTrue(retry.request(now: 1))
    XCTAssertFalse(retry.request(now: 8))
    XCTAssertTrue(retry.request(now: 14))
  }
}
