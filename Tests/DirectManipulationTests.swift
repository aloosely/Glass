import XCTest

@testable import GlassCore

final class DirectManipulationTests: XCTestCase {
  func testSwipesRemainPredictableAtDifferentRefreshRates() {
    for hz in [60, 90, 120] {
      for (unit, direction) in [(CGPoint(x: -1, y: 0), WorkspaceSwipe.Direction.left),
                                (CGPoint(x: 1, y: 0), .right),
                                (CGPoint(x: 0, y: -1), .up),
                                (CGPoint(x: 0, y: 1), .down)] {
        var gesture = WorkspaceSwipe.Tracking()
        var crossings = 0
        var last: WorkspaceSwipe?
        for i in 1...hz {
          let distance = 80 * CGFloat(i) / CGFloat(hz)
          let jitter: CGFloat = i.isMultiple(of: 2) ? 1 : -1
          let travel = CGPoint(x: unit.x * distance + unit.y * jitter,
                               y: unit.y * distance + unit.x * jitter)
          let sample = gesture.update(travel: travel,
            velocity: CGPoint(x: unit.x * 80, y: unit.y * 80))
          if sample?.ready == true && last?.ready != true { crossings += 1 }
          if let sample { XCTAssertEqual(sample.direction, direction) }
          last = sample
        }
        XCTAssertEqual(crossings, 1)
        let lift = gesture.update(travel: CGPoint(x: 78 * unit.x, y: 78 * unit.y))
        XCTAssertEqual(lift?.ready, true)
      }
    }
  }

  func testAReversedOrRedirectedGestureCannotSwitchOnLift() {
    for path in [[110, 82, 82], [92, 0, -89], [95, 48, 101]] {
      var gesture = WorkspaceSwipe.Tracking()
      let states = path.map { gesture.update(travel: CGPoint(x: $0, y: 3))?.ready ?? false }
      XCTAssertEqual(states, [true, false, false])
    }
    var diagonal = WorkspaceSwipe.Tracking()
    XCTAssertTrue(diagonal.update(travel: CGPoint(x: 83, y: 1))?.ready == true)
    XCTAssertNil(diagonal.update(travel: CGPoint(x: 83, y: 82)))
    XCTAssertNil(diagonal.update(travel: CGPoint(x: 1, y: 100)))
  }

  func testFlickDoesNotLoseItsSelectionWhenVelocityDropsAtLift() {
    var gesture = WorkspaceSwipe.Tracking()
    let flick = gesture.update(travel: CGPoint(x: -40, y: 0), velocity: CGPoint(x: -700, y: 0))
    XCTAssertEqual(flick?.ready, true)
    XCTAssertEqual(gesture.update(travel: CGPoint(x: -39, y: 1))?.ready, true)
    XCTAssertNotEqual(gesture.update(travel: CGPoint(x: -17, y: 0))?.ready, true)
    var short = WorkspaceSwipe.Tracking()
    XCTAssertEqual(short.update(travel: CGPoint(x: -39, y: 1))?.ready, false)
  }

  func testWorkspaceSwipeRequiresDirectionAndDeliberateRelease() {
    XCTAssertNil(WorkspaceSwipe(travel: CGPoint(x: 5, y: -10)))
    XCTAssertNil(WorkspaceSwipe(travel: CGPoint(x: -70, y: 60)))
    XCTAssertNil(WorkspaceSwipe(travel: CGPoint(x: CGFloat.nan, y: 120)))
    let up = WorkspaceSwipe(travel: CGPoint(x: -5, y: -90))
    XCTAssertEqual(up?.direction, .up)
    XCTAssertEqual(up?.ready, true)
    XCTAssertEqual(up?.progress, 1)
    XCTAssertEqual(WorkspaceSwipe(travel: CGPoint(x: 6, y: 82))?.direction, .down)
    let left = WorkspaceSwipe(travel: CGPoint(x: -38, y: 2), velocity: CGPoint(x: -570, y: 10))
    XCTAssertEqual(left?.direction, .left)
    XCTAssertEqual(left?.ready, true)
    let short = WorkspaceSwipe(travel: CGPoint(x: 22, y: 3), velocity: CGPoint(x: 900, y: 0))
    XCTAssertEqual(short?.direction, .right)
    XCTAssertEqual(short?.ready, false)
    XCTAssertEqual(WorkspaceSwipe(travel: CGPoint(x: 76, y: 1), velocity: CGPoint(x: -500, y: 0))?.ready, false)
    XCTAssertEqual(WorkspaceSwipe(travel: CGPoint(x: -26, y: 0))?.ready, false)
  }

  func testWorkspaceSwipePreferencesHonorExistingChoiceAndCapabilities() throws {
    var prefs = ControlPreferences()
    XCTAssertEqual(prefs.swipes(workspace: true, spaces: true), .windows)
    XCTAssertEqual(prefs.swipes(workspace: false, spaces: true), .spaces)
    prefs.threeFingerSwipes = false
    XCTAssertEqual(prefs.swipes(workspace: true, spaces: true), .off)
    prefs.threeFingerSwipes = true
    XCTAssertEqual(prefs.swipes(workspace: true, spaces: true), .spaces)
    prefs.swipeMode = .windows
    let saved = try JSONDecoder().decode(ControlPreferences.self, from: JSONEncoder().encode(prefs))
    XCTAssertEqual(saved.swipes(workspace: true, spaces: false), .windows)
    XCTAssertEqual(saved.swipes(workspace: false, spaces: true), .off)
  }

  let screen = CGRect(x: -800, y: -40, width: 800, height: 600)
  let viewport = CGRect(x: 0, y: 0, width: 800, height: 800)
  var map: Mapping { Mapping(screen: screen, viewport: viewport) }
  let center = CGPoint(x: 400, y: 400)
  let zoom = WindowButton(.zoom, CGRect(x: -760, y: 20, width: 10, height: 10), enabled: true)
  var context: Context {
    var c = Context()
    c.window = UUID()
    c.buttons = [zoom]
    return c
  }
  func testHoverUsesExactTargetsAndNeverExpandsForStylus() {
    let near = CGPoint(x: 54, y: 165)
    XCTAssertEqual(FingerTarget.resolve(near, context: context, map: map), .button(zoom))
    XCTAssertNil(FingerTarget.precise(near, context: context, map: map))
    let tip = CGPoint(x: 41, y: 166)
    let p = PencilPreview(
      point: tip, height: 0.3, map: map, context: context, mode: .pointer,
      control: true, drawing: false, toolPreviews: false)
    XCTAssertEqual(p?.position, tip)
    XCTAssertEqual(p?.remote, CGPoint(x: -759, y: 26))
    XCTAssertEqual(p?.target, .button(zoom))
    XCTAssertEqual(p?.sendsMotion, true)
    var c = context
    let heading = MenuHeading("File", CGRect(x: -745, y: -40, width: 32, height: 20))
    c.menuBar = CGRect(x: -800, y: -40, width: 800, height: 20)
    c.headings = [heading]
    XCTAssertEqual(
      FingerTarget.precise(CGPoint(x: 61, y: 106), context: c, map: map), .heading(heading))
  }

  func testPreviewPrivacyAndDrawingPreference() {
    func preview(
      _ mode: PencilHoverMode, control: Bool = true, secure: Bool = false,
      drawing: Bool = false, tools: Bool = true
    ) -> PencilPreview? {
      var c = context
      c.secure = secure
      return PencilPreview(
        point: CGPoint(x: 45, y: 166), height: 0.5, map: map, context: c, mode: mode,
        control: control, drawing: drawing, toolPreviews: tools)
    }
    XCTAssertNil(preview(.off))
    XCTAssertNil(preview(.pointer, secure: true))
    XCTAssertNil(preview(.pointer, drawing: true, tools: false))
    XCTAssertNil(preview(.pointer, drawing: true)?.target)
    XCTAssertNil(preview(.pointer, control: false)?.target)
    XCTAssertEqual(preview(.pointer, control: false)?.sendsMotion, false)
    XCTAssertEqual(preview(.local)?.sendsMotion, false)
    XCTAssertEqual(preview(.local)?.target, .button(zoom))
  }

  func testFadeOnlyFarFromGlassAndIgnoreLetterbox() {
    func alpha(_ z: CGFloat, point: CGPoint? = nil) -> CGFloat? {
      PencilPreview(
        point: point ?? center, height: z, map: map, context: context, mode: .local,
        control: true, drawing: false, toolPreviews: true)?.opacity
    }
    XCTAssertEqual(alpha(0), 1)
    XCTAssertEqual(alpha(0.6), 1)
    XCTAssertEqual(alpha(0.825) ?? -1, 0.5, accuracy: 0.001)
    XCTAssertEqual(alpha(1), 0)
    XCTAssertNil(alpha(.nan))
    XCTAssertNil(alpha(0, point: CGPoint(x: 10, y: 90)))
    XCTAssertNil(alpha(0, point: CGPoint(x: CGFloat.infinity, y: 165)))
  }

  func testTouchDriftNeverClicksAdjacentOrStaleControl() {
    var c = context
    let close = WindowButton(.close, CGRect(x: -771, y: 20, width: 8, height: 10), enabled: true)
    c.buttons = [close, zoom]
    let start = CGPoint(x: 36, y: 165)
    let target = FingerTarget.button(close)
    XCTAssertTrue(
      target.matchesRelease(from: start, to: CGPoint(x: 34, y: 164), context: c, map: map))
    XCTAssertFalse(
      target.matchesRelease(from: start, to: CGPoint(x: 41, y: 165), context: c, map: map))
    XCTAssertFalse(
      target.matchesRelease(from: start, to: CGPoint(x: 38, y: 165), context: c, map: map))
    c.buttons = [zoom]
    XCTAssertFalse(target.matchesRelease(from: start, to: start, context: c, map: map))
  }

  func testEdgesAndCornersUseDesktopRatherThanLetterbox() {
    func zone(_ x: CGFloat, _ y: CGFloat, _ previous: WindowAction? = nil) -> WindowAction? {
      EdgeTile.candidate(start: center, point: CGPoint(x: x, y: y), map: map, previous: previous)
    }
    XCTAssertEqual(zone(6, 116), .topLeft)
    XCTAssertEqual(zone(730, 105), .topRight)
    XCTAssertEqual(zone(20, 690), .bottomLeft)
    XCTAssertEqual(zone(793, 642), .bottomRight)
    XCTAssertEqual(zone(15, 300), .left)
    XCTAssertEqual(zone(792, 400), .right)
    XCTAssertEqual(zone(400, 98), .fill)
    XCTAssertNil(zone(400, 45))
    XCTAssertNil(zone(400, 696))
    XCTAssertNil(zone(28, 400))
    XCTAssertEqual(zone(28, 400, .left), .left)
    XCTAssertNil(zone(40, 400, .left))
    XCTAssertNil(
      EdgeTile.candidate(start: CGPoint(x: 22, y: 355), point: CGPoint(x: 4, y: 355), map: map))
    var zoomed = map
    zoomed.zoom(1.04, from: center, to: center)
    XCTAssertNil(EdgeTile.candidate(start: center, point: CGPoint(x: 1, y: 355), map: zoomed))
  }

  func testMinimumWindowSizeStaysAgainstSelectedEdges() throws {
    let action = WindowAction.bottomRight
    let tile = try XCTUnwrap(action.target(in: screen, current: screen))
    let wide = CGSize(width: 510, height: 360)
    let p = action.alignedOrigin(in: screen, requested: tile, actual: wide)
    XCTAssertEqual(p.x + wide.width, screen.maxX)
    XCTAssertEqual(p.y + wide.height, screen.maxY)
    XCTAssertEqual(
      action.alignedOrigin(
        in: screen, requested: tile,
        actual: CGSize(width: 1200, height: 810)), screen.origin)
    XCTAssertEqual(
      WindowAction.restore.alignedOrigin(in: screen, requested: tile, actual: wide), tile.origin)
  }

  func testOddSizeQuarterTilesCoverVisibleAreaExactly() throws {
    let area = CGRect(x: -1437, y: -55, width: 1413, height: 877)
    let actions: [WindowAction] = [.topLeft, .topRight, .bottomLeft, .bottomRight]
    let tiles = try actions.map { try XCTUnwrap($0.target(in: area, current: screen)) }
    for (i, tile) in tiles.enumerated() {
      XCTAssertTrue(area.contains(tile))
      XCTAssertTrue(
        tiles.dropFirst(i + 1).allSatisfy { !$0.intersects(tile) || tile.intersection($0).isEmpty })
    }
    XCTAssertEqual(tiles.reduce(0) { $0 + $1.width * $1.height }, area.width * area.height)
    XCTAssertEqual(tiles[0].union(tiles[2]), WindowAction.left.target(in: area, current: screen))
    XCTAssertEqual(tiles[1].union(tiles[3]), WindowAction.right.target(in: area, current: screen))
    XCTAssertEqual(WindowAction.fill.target(in: area, current: screen), area)
    XCTAssertEqual(WindowAction.center.target(in: area, current: screen)?.midX, area.midX)
    XCTAssertNil(WindowAction.restore.target(in: area, current: screen))
    XCTAssertNil(WindowAction.left.target(in: .zero, current: screen))
  }

  func testCrowdedDockRetainsCurrentAndPreviousWithoutShufflingOtherIcons() {
    let ids = (0..<9).map { _ in UUID() }
    let apps =
      ids.map { WorkspaceItem(app: $0, name: "App", active: $0 == ids[7]) }
      + [WorkspaceItem(app: ids[7], name: "Extra")]
    XCTAssertEqual(
      apps.dockGroups(order: ids, previous: ids[8], width: 190), [ids[0], ids[7], ids[8]])
    XCTAssertEqual(apps.dockGroups(order: ids, previous: ids[8], width: 142), [ids[7], ids[8]])
    XCTAssertEqual(apps.dockGroups(order: ids, previous: ids[7], width: 142), [ids[0], ids[7]])
    XCTAssertEqual(apps.dockGroups(order: ids, previous: nil, width: 900).count, 6)
    XCTAssertTrue(apps.dockGroups(order: ids, previous: nil, width: 30).isEmpty)
  }

  func testOldPreferencesAndWindowWireFormat() throws {
    let json = Data(#"{"trackpad":false,"invertScroll":true,"remap":0,"macStrip":true}"#.utf8)
    var prefs = try JSONDecoder().decode(ControlPreferences.self, from: json)
    XCTAssertNil(prefs.hoverMode)
    XCTAssertNil(prefs.edgeTiling)
    prefs.hoverMode = .local
    prefs.edgeTiling = false
    prefs.threeFingerTap = .back
    XCTAssertEqual(
      try JSONDecoder().decode(ControlPreferences.self, from: JSONEncoder().encode(prefs)), prefs)
    let token = UUID()
    for action in WindowAction.allCases {
      let wire = try Packet.message(.input(UUID(), 1, .window(action, token))).encoded()
      guard
        case .message(.input(_, _, .window(let received, let window))) =
          try Packet.decode(Data(wire.dropFirst(4)))
      else { return XCTFail("Expected a window action") }
      XCTAssertEqual(received, action)
      XCTAssertEqual(window, token)
    }
  }
}
