import Network
import XCTest

@testable import GlassCore

final class LatencyTests: XCTestCase {
  func testDelayedRepliesDoNotGateEveryPairOfFrames() throws {
    var window = FlightWindow(fps: 60, rate: 26_000_000)
    // Simulate ten seconds at 60 Hz. A 10 ms write finishes before the
    // next frame, and a 90 ms receipt arrives between ticks five and six.
    // Use the simulated clock for both sides, even if XCTest is descheduled.
    for tick in 0..<600 {
      if tick >= 6 { window.ack(UInt64(tick - 5), at: Double(tick - 6) / 60 + 0.090) }
      let n = try XCTUnwrap(window.submit(at: Double(tick) / 60))
      window.encoded(n, bytes: 54_000)
      window.sent(n)
    }
    XCTAssertEqual(window.submitted, 600)
  }
  func testBackpressureAndCumulativeRecovery() throws {
    var w = FlightWindow(fps: 60, rate: 26_000_000)
    XCTAssertEqual(w.submit(), 1)
    XCTAssertEqual(w.submit(), 2)
    XCTAssertNil(w.submit())
    w.sent(1)
    w.encoded(2, bytes: 512 * 1024)
    XCTAssertNil(w.submit())
    w.ack(3)
    XCTAssertNil(w.submit())
    w.ack(2)
    for i in 3...12 {
      XCTAssertEqual(w.submit(), UInt64(i))
      w.sent(UInt64(i))
    }
    XCTAssertNil(w.submit())
    w.ack(12)
    XCTAssertEqual(w.submit(), 13)
  }
  func testMediaPressureAndRecovery() {
    var adaptive = Quality(constrained: false)
    let original = adaptive.rate
    let text = Quality(constrained: false, profile: .text)
    XCTAssertGreaterThan(text.rate, original)
    for _ in 0..<3 { _ = adaptive.sample(milliseconds: 12, mediaMS: 125) }
    XCTAssertLessThan(adaptive.rate, original)
    for _ in 0..<6 { _ = adaptive.sample(milliseconds: 48, mediaMS: 80) }
    XCTAssertEqual(adaptive.rate, original)
  }
  func testPresentationCanBeatReceiptAndIdleCanExpire() throws {
    var p = InteractionProbe()
    var sample = PerformanceSample()
    let t = try XCTUnwrap(p.begin(now: 1))
    p.visible(7, now: 1.012)
    p.visible(8, now: 1.037)
    p.receipt(t, fence: 8, now: 1.048)
    p.report(to: &sample)
    XCTAssertEqual(sample.receiptP95, 48)
    XCTAssertEqual(sample.nextFrameP95, 37)
    XCTAssertNil(p.begin(now: 1.1))
    let next = try XCTUnwrap(p.begin(now: 1.24))
    p.receipt(next, fence: 9, now: 1.29)
    p.visible(9, now: 3)
    p.report(to: &sample)
    XCTAssertNil(sample.nextFrameP95)
    XCTAssertEqual(sample.receiptP95, 50)
    XCTAssertNotNil(p.begin(now: 3))
  }
  func testSmallScrollPinchAndUnicode() throws {
    var residual = PixelScroll()
    var total: CGFloat = 0
    for tick in 1...100 {
      total += residual.consume(0, 0.13, at: Double(tick) / 120)?.y ?? 0
    }
    XCTAssertEqual(total, 13)
    XCTAssertNil(residual.consume(.nan, 1, at: 2))
    XCTAssertTrue(TwoFingerIntent.zoom(CGPoint(x: -8, y: 0), CGPoint(x: 6, y: 1)))
    XCTAssertFalse(TwoFingerIntent.zoom(CGPoint(x: 1, y: 14), CGPoint(x: 0, y: 12)))
    let value = String(repeating: "abcdefghijk日本語👩🏽‍💻é", count: 50)
    let groups = try XCTUnwrap(KeyboardCommit.chunks(value))
    XCTAssertTrue(groups.allSatisfy { $0.count <= 20 })
    XCTAssertEqual(groups.map { String(decoding: $0, as: UTF16.self) }.joined(), value)
    XCTAssertNil(KeyboardCommit.chunks(String(repeating: "z", count: 4097)))
  }
  func testMediaFallbackAndSplit() throws {
    for join in [false, true] {
      let key = NetworkPolicy.key()
      let server = try NWListener(using: NetworkPolicy.parameters(key, nearby: false))
      var peer: Link?
      var client: Link?
      let id = UUID()
      let frame = expectation(description: "stream before frame")
      let reply = expectation(description: "input reply through primary")
      let report = expectation(description: "diagnostics on negotiated lane")
      let metrics = StageRecorder()
      let payload = Data(repeating: 17, count: 750_000)
      let display = Display(1, "Test", CGRect(x: 0, y: 0, width: 480, height: 320))
      var announced = false
      server.newConnectionHandler = { c in
        let channel = Link(c)
        peer = channel
        channel.timing = metrics
        channel.received = { packet in
          switch packet {
          case .message(.hello(_, _, _, _, true, _, _)):
            channel.offerMedia(timeout: join ? 4 : 0.3) {
              XCTAssertEqual(channel.split, join)
              channel.send(.stream(id, display, [display], .hevc, 480, 320, true))
              channel.write(.video(VideoFrame(id, 1, [], payload)))
            }
          case .message(.performance(let stream, let sample)):
            XCTAssertEqual(stream, id)
            XCTAssertEqual(sample.received, 1)
            XCTAssertEqual(metrics.detail.spacing?.first?.bytes, payload.count)
            channel.sampleTransport()
            report.fulfill()
          case .message(.inputSample(let stream, _, .tap(_, false, 1), 23)):
            XCTAssertEqual(stream, id)
            channel.send(.inputReceipt(id, 23, 2))
          default: XCTFail()
          }
        }
        channel.start()
      }
      server.stateUpdateHandler = { state in
        guard case .ready = state, let port = server.port else { return }
        let channel = Link(
          NWConnection(
            host: "127.0.0.1", port: port, using: NetworkPolicy.parameters(key, nearby: false)))
        client = channel
        channel.ready = {
          channel.send(
            .hello(version: 1, host: "test", client: UUID(), replacement: nil, split: true))
        }
        channel.received = { packet in
          switch packet {
          case .message(.mediaOffer(let ticket, let port, let key)):
            if join { channel.joinMedia(ticket, port: port, key: key, route: .lan) }
          case .message(.stream):
            announced = true
            XCTAssertEqual(channel.split, join)
            channel.send(.inputSample(id, 1, .tap(.zero, right: false, count: 1), 23))
          case .video(let f):
            XCTAssertTrue(announced)
            XCTAssertEqual(f.bytes, payload)
            var sample = PerformanceSample()
            sample.received = 1
            channel.sendReport(id, sample, viaMedia: join)
            frame.fulfill()
          case .message(.inputReceipt(_, 23, 2)): reply.fulfill()
          default: XCTFail()
          }
        }
        channel.start()
      }
      server.start(queue: .main)
      wait(for: [frame, reply, report], timeout: 8)
      let tcp = expectation(description: "asynchronous TCP sample")
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
        XCTAssertNotNil(metrics.detail.controlTCP)
        XCTAssertEqual(metrics.detail.mediaTCP != nil, join)
        tcp.fulfill()
      }
      wait(for: [tcp], timeout: 3)
      client?.close()
      peer?.close()
      server.cancel()
    }
  }
}

extension LatencyTests {
  func testDiagnosticsBoundedPreciseAndReset() throws {
    let recorder = StageRecorder()
    recorder.record(.inputWork, .nan)
    recorder.record(.inputWork, -1)
    for i in 1...514 { recorder.record(.inputWork, Double(i) / 1_000_000) }
    let detail = recorder.drain()
    XCTAssertEqual(detail.samplesCapped, 2)
    let row = try XCTUnwrap(detail.stages.first)
    XCTAssertEqual(row.stage, .inputWork)
    XCTAssertEqual([row.n, row.medianUS, row.p95US, row.maxUS], [512, 256, 487, 512])
    XCTAssertEqual(recorder.drain().stages, [])
    for stage in Stage.allCases { recorder.record(stage, 0.012345) }
    var sample = PerformanceSample()
    sample.detail = recorder.drain()
    let encoded = try Packet.message(.performance(UUID(), sample)).encoded()
    XCTAssertLessThan(encoded.count, 8192)
    guard case .message(.performance(_, let copy)) = try Packet.decode(encoded.dropFirst(4))
    else { return XCTFail() }
    XCTAssertEqual(copy, sample)
  }

  func testAppliedFenceAndFrameMeasurementsAreIndependent() throws {
    let recorder = StageRecorder()
    var p = InteractionProbe(diagnostics: recorder)
    let token = try XCTUnwrap(p.begin(now: 1))
    p.didApply(token + 1, now: 1.001)
    p.didApply(token, now: 1.009)
    p.didApply(token, now: 1.011)
    p.receipt(token, fence: 11, now: 1.080)
    p.visible(10, now: 1.12)
    p.visible(11, now: 1.16)
    let b = try XCTUnwrap(p.begin(now: 1.3))
    p.receipt(b, fence: 12, now: 1.4)
    p.expire(now: 2.5)
    XCTAssertNotNil(p.begin(now: 3))
    p.expire(now: 4.1)
    let detail = recorder.drain()
    XCTAssertEqual(detail.probes, 3)
    XCTAssertEqual(detail.noFrame, 1)
    XCTAssertEqual(detail.noReceipt, 1)
    XCTAssertEqual(detail.stages.filter { $0.stage == .appliedRTT }.map(\.maxUS), [9000])
    XCTAssertEqual(detail.stages.first { $0.stage == .fenceRTT }?.maxUS, 100000)
    XCTAssertEqual(detail.stages.first { $0.stage == .nextFrame }?.maxUS, 160000)
  }

  func testPressureReasons() throws {
    var window = FlightWindow(fps: 30, rate: 18_000_000)
    _ = window.submit()
    _ = window.submit()
    XCTAssertEqual(window.blocked, .local)
    window.sent(1)
    window.encoded(1, bytes: 500000)
    XCTAssertEqual(window.blocked, .bytes)
    window.ack(2)
    for _ in 1...5 {
      let n = try XCTUnwrap(window.submit())
      window.sent(n)
    }
    XCTAssertEqual(window.blocked, .remote)
    window.ack(7)
    XCTAssertNil(window.blocked)
  }
}
