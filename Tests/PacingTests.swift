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
    XCTAssertEqual(quick.width, 2420)
    XCTAssertLessThan(quick.rate, auto.rate)
    XCTAssertEqual(StreamProfile.text.label, "Retina")
    XCTAssertEqual(StreamProfile.text.rawValue, "Sharp text")
    let wire = try Packet.message(.profile(UUID(), .responsive)).encoded()
    guard case .message(.profile(_, .responsive)) = try Packet.decode(wire.dropFirst(4))
    else { return XCTFail() }
  }
}

extension PacingTests {
  func testMeasuredWindowLimitsBacklogWithoutThrottlingHealthyLinks() throws {
    for transit in [0.024, 0.09] {
      var window = FlightWindow(fps: 60, rate: 20_000_000)
      for i in 0..<8 {
        let t = Double(i)
        let n = try XCTUnwrap(window.submit(at: t))
        window.sent(n)
        window.ack(n, at: t + (i == 0 ? 0.5 : transit))
      }
      let n = try XCTUnwrap(window.submit(at: 10))
      window.sent(n)
      XCTAssertEqual(window.blocked(at: 10.065), transit < 0.06 ? .age : nil)
      XCTAssertEqual(window.blocked(at: 10.111), .age)
      window.ack(n, at: 10.43)
      XCTAssertNil(window.blocked(at: 10.43))
      XCTAssertLessThanOrEqual(window.ageLimit, 0.110)
    }
  }

  func testDelayedMotionKeepsLatestThenResumesOnReceipt() throws {
    var p = MotionPacer()
    XCTAssertNil(p.sent(now: 0))
    let first = try XCTUnwrap(p.sent(now: 0.008))
    XCTAssertNil(p.sent(now: 0.016))
    let last = try XCTUnwrap(p.sent(now: 0.024))
    p.accept(2)
    p.accept(last + 2)
    XCTAssertGreaterThan(p.wait(now: 0.03), 0)
    XCTAssertEqual(p.wait(now: 0.08), 0)
    p.accept(first)
    XCTAssertEqual(p.wait(now: 0.03), 0)
    p.accept(last)
    p.accept(first)
    XCTAssertEqual(p.wait(now: 0.04), 0)
  }

  func testBoundedFrameSpacingSurvivesWireFormat() throws {
    let t = StageRecorder()
    for i in 1...200 {
      t.frame(UInt64(i), gap: 0.1, bytes: 230000, processing: 0.003)
    }
    for stage in Stage.allCases { t.record(stage, 0.005) }
    var sample = PerformanceSample()
    sample.detail = t.drain()
    XCTAssertEqual(sample.detail?.spacing?.count, 144)
    XCTAssertEqual(sample.detail?.spacing?.last?.gapUS, 100000)
    XCTAssertEqual(sample.detail?.samplesCapped, 56)
    XCTAssertNil(t.drain().spacing)
    let encoded = try Packet.message(.performance(UUID(), sample)).encoded()
    XCTAssertLessThan(encoded.count, 24576)
    guard case .message(.performance(_, let copy)) = try Packet.decode(encoded.dropFirst(4))
    else { return XCTFail() }
    XCTAssertEqual(copy, sample)
  }
}

extension PacingTests {
  func testCatchUpSkipsOnlySupersededPictures() {
    var f = PresentationFilter()
    XCTAssertTrue(f.shouldShow(1, newest: 4, now: 0, fps: 60))
    XCTAssertFalse(f.shouldShow(2, newest: 4, now: 0.003, fps: 60))
    XCTAssertFalse(f.shouldShow(3, newest: 4, now: 0.005, fps: 60))
    XCTAssertTrue(f.shouldShow(4, newest: 4, now: 0.006, fps: 60))
    XCTAssertTrue(f.shouldShow(5, newest: 9, now: 0.025, fps: 60))
    XCTAssertTrue(f.shouldShow(9, newest: 9, now: 0.026, fps: 60))
  }
}

extension PacingTests {
  func testDroppedFirstPictureCanRetryAndStillStartsAtOne() throws {
    var stream = VideoDelivery(fps: 60, rate: 20_000_000)
    stream.dropped(try XCTUnwrap(stream.submit(at: 0)))
    XCTAssertEqual(stream.nextFrame, 1)
    let retry = try XCTUnwrap(stream.submit(at: 0.1))
    let first = stream.encoded(VideoFrame(UUID(), retry, [], Data([1])))
    XCTAssertEqual(first.number, 1)
    stream.sent(first.number)
    stream.ack(retry, at: 0.11)
    XCTAssertTrue(stream.starting)
    XCTAssertNil(stream.submit(at: 0.12))
    XCTAssertFalse(stream.stalled(at: 6))
    stream.ack(first.number, at: 6)
    XCTAssertFalse(stream.starting)
    XCTAssertEqual(stream.count, 0)
    XCTAssertNotNil(stream.submit(at: 6.01))
  }

  func testDropsUnderLoadPreserveWireOrderAndCredit() throws {
    var stream = VideoDelivery(fps: 120, rate: 50_000_000)
    let id = UUID()
    func frame(_ ticket: UInt64) -> VideoFrame {
      VideoFrame(id, ticket, [], Data([1, 2, 3]))
    }
    let first = try XCTUnwrap(stream.submit(at: 0))
    _ = stream.encoded(frame(first))
    stream.ack(1, at: 0.01)
    let second = try XCTUnwrap(stream.submit(at: 0.02))
    let third = try XCTUnwrap(stream.submit(at: 0.03))
    stream.dropped(second)
    XCTAssertEqual(stream.encoded(frame(third)).number, 2)
    XCTAssertEqual(stream.nextFrame, 3)
    let fourth = try XCTUnwrap(stream.submit(at: 0.04))
    XCTAssertEqual(stream.encoded(frame(fourth)).number, 3)
    XCTAssertNil(stream.submit(at: 0.05))
    stream.sent(2)
    XCTAssertNotNil(stream.submit(at: 0.05))
    XCTAssertEqual(stream.bytes, 6)
    stream.ack(3, at: 0.06)
    stream.sent(3)
    XCTAssertEqual(stream.count, 1)
    XCTAssertEqual(stream.bytes, 0)
    XCTAssertFalse(stream.stalled(at: 1))
    XCTAssertTrue(stream.stalled(at: 4))
  }

  func testRecoveryRequiresActualPendingWorkOrRepeatedDrops() throws {
    var stream = VideoDelivery(fps: 60, rate: 20_000_000)
    let first = try XCTUnwrap(stream.submit(at: 0))
    _ = stream.encoded(VideoFrame(UUID(), first, [], Data([1])))
    stream.ack(1, at: 0.1)
    XCTAssertFalse(stream.stalled(at: 3600))
    let edit = try XCTUnwrap(stream.submit(at: 3601))
    stream.dropped(edit, at: 3601.1)
    XCTAssertTrue(stream.stalled(at: 3605))
    let recovered = try XCTUnwrap(stream.submit(at: 3606))
    _ = stream.encoded(VideoFrame(UUID(), recovered, [], Data([1])))
    stream.ack(2, at: 3606.01)
    XCTAssertFalse(stream.stalled(at: 7200))
    for attempt in 1...8 {
      let time = 7200 + Double(attempt)
      let ticket = try XCTUnwrap(stream.submit(at: time))
      stream.dropped(ticket, at: time)
      XCTAssertEqual(stream.stalled(at: time), attempt == 8)
    }
    let next = try XCTUnwrap(stream.submit(at: 7209))
    XCTAssertEqual(stream.encoded(VideoFrame(UUID(), next, [], Data([1]))).number, 3)
    XCTAssertFalse(stream.stalled(at: 7209.01))
  }
}
