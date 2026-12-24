import XCTest

@testable import GlassCore

final class CoreTests: XCTestCase {
  func testMapping() throws {
    let screen = CGRect(x: -1710, y: 20, width: 1710, height: 1107)
    let view = CGRect(x: 0, y: 0, width: 1210, height: 834)
    var m = Mapping(screen: screen, viewport: view)
    XCTAssertNil(m.remote(.zero))
    let point = CGPoint(x: 532, y: 371)
    let before = try XCTUnwrap(m.remote(point))
    m.zoom(2, from: point, to: point)
    XCTAssertEqual(try XCTUnwrap(m.remote(point)).x, before.x, accuracy: 0.00001)
    XCTAssertEqual(m.local(CGRect(origin: before, size: .zero)).minY, point.y, accuracy: 0.00001)
    XCTAssertGreaterThan(Mapping(screen: screen, viewport: view, mode: .fill).image.width, 1210)
  }
  func testFrame() throws {
    let id = UUID()
    let data = try Packet.video(VideoFrame(id, 401, [Data([1, 2]), Data([3])], Data([4, 5])))
      .encoded()
    guard case .video(let f) = try Packet.decode(data.dropFirst(4)) else { return XCTFail() }
    XCTAssertEqual(f.stream, id)
    XCTAssertEqual(f.number, 401)
    XCTAssertEqual(f.bytes, Data([4, 5]))
    for n in 0..<data.count - 5 {
      XCTAssertThrowsError(try Packet.decode(data.dropFirst(4).prefix(n)))
    }
  }
}
extension CoreTests {
  func testStaleInput() {
    var gate = StreamGuard()
    let old = gate.id
    XCTAssertFalse(gate.allows(old, stamp: 1, now: 1.1))
    gate.confirm(old)
    XCTAssertTrue(gate.allows(old, stamp: 1, now: 1.2))
    XCTAssertFalse(gate.allows(old, stamp: 1, now: 2))
    gate = StreamGuard()
    gate.confirm(old)
    XCTAssertFalse(gate.allows(gate.id, stamp: 1, now: 1.1))
    XCTAssertFalse(gate.allows(old, stamp: 1, now: 1.1))
  }
  func testQuality() {
    var q = Quality(constrained: true)
    XCTAssertEqual(q.width, 2420)
    for _ in 0..<6 { _ = q.sample(milliseconds: 100) }
    XCTAssertEqual(q.width, 1920)
    for _ in 0..<300 { _ = q.sample(milliseconds: 15) }
    XCTAssertEqual(q.width, 2420)
  }
}
extension CoreTests {
  func testBluetoothMapping() {
    XCTAssertEqual(KeyMap.mac(4), 0)
    XCTAssertEqual(KeyMap.mac(226, remap: 1), 55)
    XCTAssertEqual(KeyMap.mac(227, remap: 2), 59)
    XCTAssertEqual(KeyMap.mac(79), 124)
    XCTAssertNil(KeyMap.mac(1000))
  }
}

extension CoreTests {
  func testPairingToken() {
    let token = "4321abcd0123abcd4321abcd0123abcd"
    XCTAssertEqual(NetworkPolicy.bootstrap(token)?.count, 32)
    XCTAssertEqual(
      NetworkPolicy.bootstrap(token), NetworkPolicy.bootstrap("4321ABCD 0123ABCD-4321ABCD 0123ABCD")
    )
    XCTAssertNil(NetworkPolicy.bootstrap("123456"))
    XCTAssertNil(NetworkPolicy.bootstrap(String(repeating: "g", count: 32)))
  }

  func testComposedTextAndFocusIdentity() throws {
    let stream = UUID()
    let field = UUID()
    let text = "Cafe\u{301} 👩🏽‍💻 上海"
    let packet = try Packet.message(.input(stream, 21.25, .text(text, field))).encoded()
    guard
      case .message(.input(let id, let stamp, .text(let decoded, let token))) = try Packet.decode(
        packet.dropFirst(4))
    else { return XCTFail() }
    XCTAssertEqual(field, token)
    XCTAssertEqual(id, stream)
    XCTAssertEqual(stamp, 21.25)
    XCTAssertEqual(Array(text.utf16), Array(decoded.utf16))
  }

  func testFocusAtNegativeOriginAndPanLimits() throws {
    let screen = CGRect(x: -1440, y: -900, width: 1440, height: 900)
    let viewport = CGRect(x: 0, y: 0, width: 1000, height: 700)
    let focus = CGRect(x: -1100, y: -600, width: 360, height: 252)
    var m = Mapping(screen: screen, viewport: viewport, mode: .focus, focus: focus)
    let center = try XCTUnwrap(m.remote(CGPoint(x: 500, y: 350)))
    XCTAssertEqual(center.x, focus.midX, accuracy: 0.001)
    XCTAssertEqual(center.y, focus.midY, accuracy: 0.001)
    m.zoom(1, from: .zero, to: CGPoint(x: 5000, y: 5000))
    XCTAssertEqual(m.remote(.zero), screen.origin)
    m.zoom(1, from: .zero, to: CGPoint(x: -5000, y: -5000))
    XCTAssertEqual(m.image.maxX, viewport.maxX, accuracy: 0.001)
    XCTAssertEqual(m.image.maxY, viewport.maxY, accuracy: 0.001)
  }

  func testInvalidTagsAndSize() throws {
    XCTAssertThrowsError(try Packet.decode(Data([7, 1, 2])))
    XCTAssertThrowsError(try Packet.decode(Data(repeating: 0, count: 65537)))
    XCTAssertThrowsError(
      try Packet.video(VideoFrame(UUID(), 1, [], Data(count: Packet.limit))).encoded())
  }
}

extension CoreTests {
  func testColdStartDoesNotExtendRemoteControl() {
    XCTAssertEqual(Watchdog.timeout(authenticated: false, presented: false), 4)
    XCTAssertEqual(Watchdog.timeout(authenticated: true, presented: false), 25)
    XCTAssertEqual(Watchdog.timeout(authenticated: true, presented: true), 4)
    var gate = StreamGuard()
    XCTAssertFalse(gate.allows(gate.id, stamp: 2, now: 2.1))
    gate.confirm(gate.id)
    XCTAssertFalse(gate.allows(gate.id, stamp: 2, now: 3))
  }
}
