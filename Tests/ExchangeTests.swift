import Network
import XCTest

@testable import GlassCore

final class ExchangeTests: XCTestCase {
  func testBoundedRoundTripWaitsForApproval() throws {
    let id = UUID()
    let a = FileExchange()
    let b = FileExchange()
    var outbound: [FileEvent] = []
    var inbound: [FileEvent] = []
    a.attach(id) { outbound.append($0) }
    b.attach(id) { inbound.append($0) }
    let data = Data(repeating: 255, count: FileOffer.chunk * 4 + 17)
    a.start(name: "Notes 1.txt", data: data, session: id)
    XCTAssertEqual(outbound.count, 1)
    func deliver(_ event: FileEvent, to peer: FileExchange) throws {
      let bytes = try Packet.message(.file(id, event)).encoded()
      XCTAssertLessThan(bytes.count, 65540)
      guard case .message(.file(let stream, let decoded)) = try Packet.decode(bytes.dropFirst(4))
      else { return XCTFail() }
      peer.receive(decoded, session: stream)
    }
    try deliver(outbound.removeFirst(), to: b)
    XCTAssertTrue(inbound.isEmpty)
    XCTAssertNil(b.document)
    XCTAssertEqual(b.phase, .offered)
    b.accept()
    for _ in 0..<5 {
      XCTAssertEqual(inbound.count, 1)
      try deliver(inbound.removeFirst(), to: a)
      XCTAssertEqual(outbound.count, 1)
      try deliver(outbound.removeFirst(), to: b)
    }
    XCTAssertEqual(b.document, data)
    XCTAssertEqual(b.progress, 1)
    try deliver(inbound.removeFirst(), to: a)
    XCTAssertEqual(a.phase, .idle)
    b.saved(try XCTUnwrap(b.offer?.id))
    XCTAssertNil(b.document)
  }

  func testOnlySafeLeafNamesAndSizesAreOffered() {
    for name in [
      "/tmp/report.pdf", "../notes.txt", "dir\\photo.png", "x:note.txt", ".secret.pdf",
      "file.app", "notes.txt\n", "notes\u{202e}a.txt", "file.command",
    ] {
      XCTAssertFalse(FileOffer(name: name, size: 32).valid)
    }
    XCTAssertTrue(FileOffer(name: "筆記.PDF", size: FileOffer.limit).valid)
    XCTAssertFalse(FileOffer(name: "image.jpeg", size: FileOffer.limit + 1).valid)
    XCTAssertFalse(FileOffer(name: "file.jpg", size: 0).valid)
  }

  func testCannotPushBeforeAcceptanceOrAcrossSessions() {
    let peer = FileExchange()
    let id = UUID()
    let offer = FileOffer(name: "notes.txt", size: 1)
    peer.attach(id) { _ in }
    peer.receive(.offer(offer), session: id)
    peer.receive(.bytes(offer.id, 0, Data([1])), session: id)
    XCTAssertEqual(peer.phase, .idle)
    XCTAssertNil(peer.document)
    peer.receive(.offer(offer), session: id)
    peer.accept()
    peer.attach(UUID()) { _ in }
    peer.receive(.bytes(offer.id, 0, Data([1])), session: id)
    XCTAssertEqual(peer.phase, .idle)
    XCTAssertNil(peer.document)
  }

  func testInvalidBlockOrCancelledOfferDiscardsPendingData() {
    let peer = FileExchange()
    let id = UUID()
    let offer = FileOffer(name: "notes.txt", size: 4)
    peer.attach(id) { _ in }
    for event in [
      FileEvent.bytes(offer.id, 1, Data(count: 4)), .bytes(offer.id, 0, Data(count: 5)),
      .cancel(offer.id),
    ] {
      peer.receive(.offer(offer), session: id)
      peer.accept()
      peer.receive(event, session: id)
      XCTAssertNil(peer.document)
      XCTAssertNil(peer.offer)
    }
  }
}

extension ExchangeTests {
  func testAcceptedFileOverEncryptedLoopback() throws {
    let key = NetworkPolicy.key()
    let parameters = NetworkPolicy.parameters(key, nearby: false)
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    let listener = try NWListener(using: parameters)
    let stream = UUID()
    let offered = expectation(description: "Offer arrived without file data")
    let delivered = expectation(description: "Receiver acknowledged last chunk")
    let a = FileExchange()
    let b = FileExchange()
    let content = Data((0..<524301).map { UInt8(truncatingIfNeeded: $0) })
    var sender: GlassCore.Link?
    var recipient: GlassCore.Link?
    listener.newConnectionHandler = { incoming in
      let channel = GlassCore.Link(incoming)
      recipient = channel
      b.attach(stream) { [weak channel] event in channel?.send(.file(stream, event)) }
      channel.received = { packet in
        guard case .message(.file(let session, let event)) = packet else { return XCTFail() }
        b.receive(event, session: session)
        if case .offer = event {
          XCTAssertEqual(b.phase, .offered)
          XCTAssertNil(b.document)
          offered.fulfill()
          b.accept()
        }
      }
      channel.start()
    }
    listener.stateUpdateHandler = { state in
      guard case .ready = state, let port = listener.port else { return }
      let channel = GlassCore.Link(
        NWConnection(
          host: "127.0.0.1", port: port, using: NetworkPolicy.parameters(key, nearby: false)))
      sender = channel
      a.attach(stream) { [weak channel] event in channel?.send(.file(stream, event)) }
      channel.received = { packet in
        guard case .message(.file(let session, let event)) = packet else { return XCTFail() }
        a.receive(event, session: session)
        if case .received = event { delivered.fulfill() }
      }
      channel.ready = { a.start(name: "loopback.txt", data: content, session: stream) }
      channel.start()
    }
    listener.start(queue: .main)
    wait(for: [offered, delivered], timeout: 15, enforceOrder: true)
    XCTAssertEqual(b.document, content)
    XCTAssertEqual(a.phase, .idle)
    a.detach()
    b.detach()
    sender?.close()
    recipient?.close()
    listener.cancel()
  }
}
