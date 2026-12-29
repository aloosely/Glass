import Foundation
import XCTest

@testable import GlassCore

final class ResponsivenessTests: XCTestCase {
  func testTapJitterAndDragIntent() {
    func motion(_ d: CGFloat, _ t: Double, _ handle: Bool = false, _ clicks: Int = 1)
      -> FingerMotion
    {
      .resolve(distance: d, elapsed: t, delay: 0.23, handle: handle, clicks: clicks)
    }
    XCTAssertEqual(motion(8, 0.12), .pending)
    XCTAssertEqual(motion(6, 0.37), .pending)
    XCTAssertEqual(motion(11, 0.06), .scroll)
    for (distance, expected) in [(8.0, FingerMotion.pending), (11.0, .drag)] {
      XCTAssertEqual(
        FingerMotion.resolve(
          distance: distance, elapsed: 0.05, delay: 0.23,
          handle: false, clicks: 1, dragWithOneFinger: true), expected)
    }
    XCTAssertEqual(motion(11, 0.28), .drag)
    XCTAssertEqual(motion(8, 0.03, true), .drag)
    XCTAssertEqual(motion(11, 0.05, false, 2), .drag)
    var m = Mapping(
      screen: CGRect(x: -1200, y: 0, width: 1200, height: 800),
      viewport: CGRect(x: 0, y: 0, width: 800, height: 600))
    XCTAssertFalse(m.canPan)
    m.zoom(2, from: .zero, to: .zero)
    XCTAssertTrue(m.canPan)
  }
  func testScrollingIndependentOfRefresh() {
    func travel(_ fps: Int, pause: Double) -> CGFloat {
      var motion = ScrollMotion()
      motion.begin(at: 0)
      for i in 1...fps {
        let delta = motion.move(
          by: CGPoint(x: 1, y: 600 / Double(fps)), at: Double(i) / Double(fps))
        XCTAssertEqual(delta.x, 0)
      }
      motion.end(at: 1 + pause)
      var distance = CGFloat.zero
      for i in 1...fps {
        distance += motion.coast(at: 1 + pause + Double(i) / Double(fps))?.y ?? 0
      }
      return distance
    }
    XCTAssertGreaterThan(travel(60, pause: 0), 60)
    XCTAssertEqual(travel(60, pause: 0), travel(120, pause: 0), accuracy: 1)
    XCTAssertEqual(travel(120, pause: 0.12), 0)
  }
  func testIMEAndFieldKeys() throws {
    XCTAssertEqual(KeyboardCommit.resolve("に", marked: true), .wait)
    XCTAssertEqual(KeyboardCommit.resolve("日本語 👩🏽‍💻 é", marked: false), .text("日本語 👩🏽‍💻 é"))
    XCTAssertEqual(KeyboardCommit.resolve("\n", marked: false), .key(36))
    XCTAssertEqual(
      KeyboardCommit.resolve(String(repeating: "x", count: 4097), marked: false), .draft)
    let id = UUID()
    let wire = try Packet.message(.input(UUID(), 1, .fieldKey(51, id))).encoded()
    guard
      case .message(.input(_, _, .fieldKey(51, let target))) = try Packet.decode(wire.dropFirst(4))
    else { return XCTFail() }
    XCTAssertEqual(target, id)
  }
  func testLogRotationAndSampleFraming() throws {
    var metric = Timings()
    for i in 1...100 { metric.add(seconds: Double(i) / 1000) }
    XCTAssertEqual(metric.p95(), 95)
    XCTAssertEqual(metric.p95(), 0)
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let log = SessionLog(folder: dir, cap: 1024)
    let id = UUID()
    var sample = PerformanceSample()
    sample.mainStallMS = 91
    let wire = try Packet.message(.performance(id, sample)).encoded()
    guard case .message(.performance(_, let body)) = try Packet.decode(wire.dropFirst(4)) else {
      return XCTFail()
    }
    XCTAssertEqual(body, sample)
    for _ in 0..<20 {
      var e = SessionLog.Entry(run: id)
      e.ipad = sample
      log.write(e)
    }
    log.drain()
    let files = try FileManager.default.contentsOfDirectory(
      at: dir, includingPropertiesForKeys: nil)
    XCTAssertEqual(files.count, 2)
    for file in files {
      let data = try Data(contentsOf: file)
      XCTAssertLessThanOrEqual(data.count, 1024)
      for line in data.split(separator: 10) {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try decoder.decode(SessionLog.Entry.self, from: Data(line)).ipad, sample)
      }
    }
  }
  func testBitrateChangesWithoutResizing() {
    var quality = Quality(constrained: false)
    let base = quality.rate
    for _ in 0..<12 { XCTAssertFalse(quality.sample(milliseconds: 18)) }
    XCTAssertGreaterThan(quality.rate, base)
    XCTAssertFalse(quality.sample(milliseconds: 90))
    XCTAssertGreaterThan(quality.rate, base)
    for _ in 0..<5 { XCTAssertFalse(quality.sample(milliseconds: 90)) }
    XCTAssertLessThan(quality.rate, base)
    XCTAssertEqual(quality.width, 3024)
  }
}
