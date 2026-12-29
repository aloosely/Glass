import Network
import XCTest

@testable import GlassCore

final class SessionTests: XCTestCase {
  func testRouteAppliedToDiscoveryAndTransport() {
    for route in Route.allCases {
      for params in [NWParameters.tcp, NetworkPolicy.parameters(NetworkPolicy.key())] {
        route.apply(to: params)
        XCTAssertEqual(params.includePeerToPeer, route == .wifi)
        route.apply(to: params, widen: true)
        XCTAssertEqual(params.includePeerToPeer, route == .automatic || route == .wifi)
        XCTAssertTrue(params.prohibitedInterfaceTypes?.contains(.cellular) == true)
        if route == .wired { XCTAssertEqual(params.requiredInterfaceType, .wiredEthernet) }
        if route == .wifi { XCTAssertEqual(params.requiredInterfaceType, .wifi) }
      }
    }
  }

  func testProfileCapsSurviveRecovery() {
    for (profile, fps, width) in [
      (StreamProfile.economy, 30, 1920), (.automatic, 60, 3024), (.balanced, 60, 2420),
    ] {
      var quality = Quality(constrained: false, profile: profile)
      XCTAssertEqual(profile.frameRate, fps)
      XCTAssertEqual(quality.width, width)
      for _ in 0..<30 { _ = quality.sample(milliseconds: 180) }
      XCTAssertEqual(quality.width, 1440)
      for _ in 0..<500 { _ = quality.sample(milliseconds: 10) }
      XCTAssertEqual(quality.width, width)
    }
    XCTAssertEqual(Quality(constrained: true).width, 2420)
  }

  func testRendererExcludesDuplicateAndOutOfOrderCompletions() {
    var count = FrameCounter()
    for n in [1, 1, 4, 2, 5, 8, 8] { count.rendered(UInt64(n)) }
    XCTAssertEqual(count.report(seconds: 2), 2)
    count.rendered(8)
    XCTAssertEqual(count.report(seconds: 1), 0)
    count.rendered(9)
    XCTAssertEqual(count.report(seconds: 1), 1)
  }

  func testAppListDoesNotRetainStaleHandles() throws {
    var list = ApplicationList<Int>()
    let stream = UUID()
    func issue() throws -> UUID {
      let entries = list.list(
        [("TextEdit", 19), ("", 29), (String(repeating: "a", count: 181), 30)], stream: stream,
        now: 20)
      XCTAssertEqual(entries.count, 1)
      return try XCTUnwrap(entries.first?.id)
    }
    var id = try issue()
    XCTAssertNil(list.select(id, stream: UUID(), now: 21))
    id = try issue()
    XCTAssertNil(list.select(id, stream: stream, now: 51))
    id = try issue()
    XCTAssertEqual(list.select(id, stream: stream, now: 21), 19)
    XCTAssertNil(list.select(id, stream: stream, now: 21))
    id = try issue()
    _ = try issue()
    XCTAssertNil(list.select(id, stream: stream, now: 21))
  }

  func testTextHandoffLimitIsBytesAndFitsEscapedPacket() throws {
    XCTAssertFalse(TextTransfer.allowed(""))
    XCTAssertFalse(TextTransfer.allowed("bad\u{00}"))
    XCTAssertTrue(TextTransfer.allowed(String(repeating: "✨", count: 2730)))
    XCTAssertFalse(TextTransfer.allowed(String(repeating: "✨", count: 2731)))
    let escaped = String(repeating: "\u{01}", count: 8192)
    let packet = try Packet.message(.transfer(UUID(), 1, UUID(), escaped)).encoded()
    guard case .message(.transfer(_, _, _, let body)) = try Packet.decode(packet.dropFirst(4))
    else {
      return XCTFail("Unexpected message")
    }
    XCTAssertEqual(body, escaped)
  }

  func testAllWorkspaceMessagesRoundTrip() throws {
    let id = UUID()
    let key = UUID()
    let app = try XCTUnwrap(MacAppChoice("Example"))
    var display = Display(1, "Test", CGRect(x: 0, y: 0, width: 800, height: 600))
    display.profile = .economy
    display.canReveal = true
    display.textSharing = true
    let messages: [Message] =
      [
        .stream(id, display, [display], .h264, 800, 600, false), .profile(id, .balanced),
        .activate(id, 2, app.id), .listApps(id, 3, key), .apps(id, key, [app]), .reveal(id, 4, key),
        .transfer(id, 2, key, nil), .transferred(id, key, true, "example"),
      ] + MacShortcut.allCases.map { .shortcut(id, 2, key, $0) }
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    for message in messages {
      let bytes = try Packet.message(message).encoded()
      guard case .message(let decoded) = try Packet.decode(bytes.dropFirst(4)) else {
        return XCTFail()
      }
      XCTAssertEqual(try encoder.encode(message), try encoder.encode(decoded))
    }
  }
}

extension SessionTests {
  func testControlSettingsFollowMacAndForgetClearsOnlyOne() throws {
    let suite = "GlassTest." + UUID().uuidString
    let store = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { store.removePersistentDomain(forName: suite) }
    var first = ControlPreferences()
    first.trackpad = true
    first.autoKeyboard = true
    first.pointerSpeed = 1.3
    first.dragDelay = 0.36
    first.remap = 1
    first.dragWithOneFinger = true
    first.threeFingerTap = .keyboard
    first.threeFingerSwipes = false
    first.save(for: "A", store: store)
    var second = ControlPreferences.load(for: "B", store: store)
    XCTAssertFalse(second.trackpad)
    second.macStrip = false
    second.save(for: "B", store: store)
    XCTAssertEqual(ControlPreferences.load(for: "A", store: store), first)
    ControlPreferences.remove(for: "A", store: store)
    XCTAssertEqual(ControlPreferences.load(for: "A", store: store), ControlPreferences())
    XCTAssertEqual(ControlPreferences.load(for: "B", store: store), second)
  }
}

extension SessionTests {
  func testInteractionSettingsMigrateWithoutLosingPreferences() throws {
    let data = Data(#"{"trackpad":true,"invertScroll":false,"remap":2,"macStrip":false}"#.utf8)
    var prefs = try JSONDecoder().decode(ControlPreferences.self, from: data)
    XCTAssertTrue(prefs.trackpad)
    XCTAssertEqual(prefs.gain, 1)
    XCTAssertEqual(prefs.delay, 0.23)
    XCTAssertNil(prefs.autoKeyboard)
    XCTAssertNil(prefs.dragWithOneFinger)
    XCTAssertNil(prefs.threeFingerTap)
    XCTAssertNil(prefs.threeFingerSwipes)
    prefs.pointerSpeed = 10
    prefs.dragDelay = -1
    XCTAssertEqual(prefs.gain, 2)
    XCTAssertEqual(prefs.delay, 0.12)
  }

  func testLocalMarkupContinuityRequiresSameSource() throws {
    let rect = CGRect(x: 0, y: 0, width: 1200, height: 800)
    let screen = Display(8, "Example", rect)
    var next = screen
    next.profile = .balanced
    XCTAssertTrue(next.continuesView(of: screen))
    XCTAssertFalse(next.continuesView(of: nil))
    XCTAssertFalse(next.continuesView(of: Display(9, "Example", rect)))
    next.window = WindowOption(application: "Preview", title: "File")
    XCTAssertFalse(next.continuesView(of: screen))
    var resized = next
    resized.bounds.size.width = 600
    XCTAssertFalse(next.continuesView(of: resized))
    var other = next
    other.window = WindowOption(application: "Preview", title: "File")
    XCTAssertFalse(other.continuesView(of: next))
  }
}

extension SessionTests {
  func testManualAddressMatchesBonjourIdentity() throws {
    let address = try XCTUnwrap(
      ManualAddress(host: " Mac.local ", port: " 50304 ", id: " a123beef\n"))
    XCTAssertEqual(address.host, "Mac.local")
    XCTAssertEqual(address.port, 50304)
    XCTAssertEqual(address.id, "A123BEEF")
    for host in ["  ", "http://localhost", "mac.local/path", "bad name"] {
      XCTAssertNil(ManualAddress(host: host, port: "8080", id: "ABCDEF01"))
    }
    for port in ["0", "-1", "65536", "12a"] {
      XCTAssertNil(ManualAddress(host: "host", port: port, id: "ABCDEF01"))
    }
    for id in ["123", "1234567Z", "１２３４５６７８", "123456789"] {
      XCTAssertNil(ManualAddress(host: "host", port: "123", id: id))
    }
  }

  func testRefreshCountdownAndRequestUseSameClock() {
    var recovery = VideoRecovery()
    XCTAssertEqual(recovery.remaining(now: 3), 0)
    XCTAssertTrue(recovery.request(now: 3))
    XCTAssertEqual(recovery.remaining(now: 3.5), 12)
    XCTAssertFalse(recovery.request(now: 14.99))
    XCTAssertEqual(recovery.remaining(now: 15), 0)
    XCTAssertTrue(recovery.request(now: 15))
  }
}
