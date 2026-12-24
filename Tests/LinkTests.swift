import Network
import XCTest

@testable import GlassCore

final class LinkTests: XCTestCase {
  func testPSKRoundTrip() throws { try exchange(match: true) }
  func testDifferentKeysDenied() throws { try exchange(match: false) }
  func testLargeAccessUnitFollowedByControl() throws { try exchange(match: true, large: true) }
  func testBurstAcrossReadAheadLimit() throws {
    let key = NetworkPolicy.key()
    let listener = try NWListener(using: NetworkPolicy.parameters(key, nearby: false))
    var server: Link?
    var client: Link?
    let received = expectation(description: "Ordered control and video burst")
    let id = UUID()
    let payload = Data(repeating: 42, count: 64 * 1024)
    var next = 1
    listener.newConnectionHandler = { connection in
      server = Link(connection)
      server?.ready = {
        for n in 1...32 {
          server?.write(.video(VideoFrame(id, UInt64(n), [], payload)))
          server?.send(.tick(Double(n)))
        }
      }
      server?.start()
    }
    var awaitingTick = false
    listener.stateUpdateHandler = { state in
      guard case .ready = state, let port = listener.port else { return }
      client = Link(
        NWConnection(
          host: "127.0.0.1", port: port,
          using: NetworkPolicy.parameters(key, nearby: false)))
      client?.received = { packet in
        XCTAssertTrue(Thread.isMainThread)
        switch packet {
        case .video(let frame):
          XCTAssertFalse(awaitingTick)
          XCTAssertEqual(frame.stream, id)
          XCTAssertEqual(frame.number, UInt64(next))
          XCTAssertEqual(frame.bytes, payload)
          awaitingTick = true
        case .message(.tick(let t)):
          XCTAssertTrue(awaitingTick)
          XCTAssertEqual(t, Double(next))
          awaitingTick = false
          if next == 32 { received.fulfill() }
          next += 1
        default: XCTFail("Unexpected packet")
        }
      }
      client?.start()
    }
    listener.start(queue: .main)
    wait(for: [received], timeout: 15)
    listener.cancel()
    server?.close()
    client?.close()
  }
  private func exchange(match: Bool, large: Bool = false) throws {
    let payload = Data(repeating: 0x5a, count: 2 * 1024 * 1024 + 137)
    let id = UUID()
    var receivedFrame = false
    let done = expectation(description: "TLS handshake")
    let key = NetworkPolicy.key()
    let listener = try NWListener(using: NetworkPolicy.parameters(key, nearby: false))
    var server: Link?
    var client: Link?
    listener.newConnectionHandler = { c in
      server = Link(c)
      server?.received = { packet in
        guard match, case .message(.tick(27)) = packet else { return XCTFail() }
        if large { server?.write(.video(VideoFrame(id, 1, [], payload))) }
        server?.send(.echo(27))
      }
      server?.start()
    }
    listener.stateUpdateHandler = { state in
      guard case .ready = state, let port = listener.port else { return }
      client = Link(
        NWConnection(
          host: "127.0.0.1", port: port,
          using: NetworkPolicy.parameters(match ? key : NetworkPolicy.key(), nearby: false)))
      client?.ready = {
        XCTAssertTrue(match)
        client?.send(.tick(27))
      }
      client?.received = { packet in
        if case .video(let frame) = packet {
          XCTAssertEqual(frame.stream, id)
          XCTAssertEqual(frame.bytes, payload)
          receivedFrame = true
          return
        }
        XCTAssertEqual(large, receivedFrame)
        guard case .message(.echo(27)) = packet else { return XCTFail() }
        done.fulfill()
      }
      client?.closed = { if !match { done.fulfill() } }
      client?.start()
    }
    listener.start(queue: .main)
    wait(for: [done], timeout: large ? 12 : 6)
    listener.cancel()
    server?.close()
    client?.close()
  }
}
