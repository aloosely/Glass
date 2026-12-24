import Network
import XCTest

@testable import GlassCore

final class SessionTests: XCTestCase {
  func testRouteAppliedToDiscoveryAndTransport() {
    for route in Route.allCases {
      for params in [NWParameters.tcp, NetworkPolicy.parameters(NetworkPolicy.key())] {
        route.apply(to: params)
        XCTAssertEqual(params.includePeerToPeer, route == .automatic || route == .wifi)
        XCTAssertTrue(params.prohibitedInterfaceTypes?.contains(.cellular) == true)
        if route == .wired { XCTAssertEqual(params.requiredInterfaceType, .wiredEthernet) }
        if route == .wifi { XCTAssertEqual(params.requiredInterfaceType, .wifi) }
      }
    }
  }

  func testProfileCapsSurviveRecovery() {
    for (profile, fps, width) in [
      (StreamProfile.economy, 30, 1440), (.automatic, 60, 2420), (.balanced, 60, 1920),
    ] {
      var quality = Quality(constrained: false, profile: profile)
      XCTAssertEqual(profile.frameRate, fps)
      XCTAssertEqual(quality.width, width)
      for _ in 0..<30 { _ = quality.sample(milliseconds: 180) }
      XCTAssertEqual(quality.width, 1080)
      for _ in 0..<500 { _ = quality.sample(milliseconds: 10) }
      XCTAssertEqual(quality.width, width)
    }
    XCTAssertEqual(Quality(constrained: true).width, 1920)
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
