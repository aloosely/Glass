import Foundation
import XCTest

@testable import GlassCore

final class PacingTests: XCTestCase {
  func testPresentationBackpressureCoalescesAndSleeps() throws {
    var q = DrawSchedule()
    XCTAssertTrue(q.invalidate())
    let a = try XCTUnwrap(q.begin())
    XCTAssertTrue(q.invalidate())
    let b = try XCTUnwrap(q.begin())
    for _ in 0..<5000 { XCTAssertFalse(q.invalidate()) }
    XCTAssertEqual(q.inFlight, 2)
    XCTAssertTrue(q.hasPending)
    XCTAssertNil(q.begin())
    XCTAssertTrue(q.finish(b))
    XCTAssertFalse(q.finish(b))
    XCTAssertFalse(q.finish(a))
    let latest = try XCTUnwrap(q.begin())
    XCTAssertFalse(q.finish(latest))
    XCTAssertFalse(q.hasPending)
    XCTAssertEqual(q.inFlight, 0)
    XCTAssertNil(q.begin())
  }
  func testOneDrawPerBurstAndNoIdleLoop() throws {
    var q = DrawSchedule()
    for _ in 0..<30 {
      XCTAssertTrue(q.invalidate())
      XCTAssertFalse(q.invalidate())
      let tag = try XCTUnwrap(q.begin())
      XCTAssertFalse(q.finish(tag))
      XCTAssertNil(q.begin())
    }
  }
  func testStalledWriteCutsBeforeACKAndRecoversOnlyWithProgress() {
    var budget = WriteBudget()
    let request = 34_000_000
    budget.observe(seconds: 0.038, now: 1, requested: request, fps: 60)
    let first = budget.target(request)
    XCTAssertLessThan(first, request)
    budget.observe(seconds: 0.18, now: 1.15, requested: request, fps: 60)
    XCTAssertEqual(budget.target(request), first)
    budget.observe(seconds: 0.09, now: 1.6, requested: request, fps: 60)
    let second = budget.target(request)
    XCTAssertLessThan(second, first)
    budget.observe(seconds: 0.001, now: 30, requested: request, fps: 60)
    XCTAssertEqual(budget.target(request), second)
    for i in 1...900 {
      budget.observe(seconds: 0.001, now: 30 + Double(i) / 60, requested: request, fps: 60)
    }
    XCTAssertEqual(budget.target(request), request)
    for i in 1...100 {
      budget.observe(seconds: 0.15, now: 50 + Double(i), requested: request, fps: 60)
    }
    XCTAssertEqual(budget.target(request), request / 4)
    XCTAssertEqual(budget.target(3_000_000), 3_000_000)
  }
  func testAgeBoundWorksWithTinyFramesAndCumulativeACK() {
    var w = FlightWindow(fps: 60, rate: 20_000_000)
    XCTAssertEqual(w.submit(at: 0), 1)
    w.encoded(1, bytes: 50)
    w.sent(1)
    XCTAssertEqual(w.submit(at: 0.09), 2)
    w.sent(2)
    XCTAssertEqual(w.blocked(at: 0.111), .age)
    XCTAssertNil(w.submit(at: 0.111))
    w.ack(1)
    XCTAssertEqual(w.submit(at: 0.112), 3)
    w.ack(3)
    XCTAssertEqual(w.submit(at: 5), 4)
  }
  func testInputOrderingAndScrollDistance() {
    var buffer = MotionBuffer()
    for x in 1...200 {
      XCTAssertNil(buffer.push(.pointer(CGPoint(x: x, y: 0), .move, right: false, count: 1)))
    }
    guard case .pointer(let p, .move, false, 1) = buffer.push(.scroll(.zero, 1, -3))
    else { return XCTFail() }
    XCTAssertEqual(p.x, 200)
    XCTAssertNil(buffer.push(.scroll(.zero, 0.25, -2)))
    guard case .scroll(_, 1.25, -5) = buffer.take() else { return XCTFail() }
    XCTAssertNil(buffer.take())
    for e: GlassCore.Input in [
      .key(1, true), .pointer(.zero, .down, right: true, count: 1),
      .pointer(.zero, .up, right: true, count: 1), .release, .tap(.zero, right: false, count: 2),
    ] {
      XCTAssertFalse(MotionBuffer.isMotion(e))
    }
  }
  func testResponsiveResolutionAndTierCompatibility() throws {
    let quick = Quality(constrained: false, profile: .responsive)
    let auto = Quality(constrained: false, profile: .automatic)
    XCTAssertEqual(quick.width, 1920)
    XCTAssertLessThan(quick.rate, auto.rate)
    XCTAssertEqual(StreamProfile.text.label, "Retina")
    XCTAssertEqual(StreamProfile.text.rawValue, "Sharp text")
    let wire = try Packet.message(.profile(UUID(), .responsive)).encoded()
    guard case .message(.profile(_, .responsive)) = try Packet.decode(wire.dropFirst(4))
    else { return XCTFail() }
  }
}
