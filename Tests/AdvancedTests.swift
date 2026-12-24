import AVFoundation
import CoreGraphics
import Network
import XCTest

@testable import GlassCore

final class AdvancedTests: XCTestCase {
  func testPenAxesAndRotation() throws {
    let pen = try XCTUnwrap(
      PenSample(force: 1, maximum: 4, altitude: .pi / 4, azimuth: .pi / 2, roll: -.pi / 2))
    XCTAssertTrue(pen.valid)
    XCTAssertEqual(pen.pressure, 0.25)
    XCTAssertEqual(pen.tiltX, 0, accuracy: 0.00001)
    XCTAssertEqual(pen.tiltY, 0.5, accuracy: 0.00001)
    XCTAssertEqual(pen.rotation, 270, accuracy: 0.00001)
    XCTAssertNil(PenSample(force: .nan, maximum: 1, altitude: 0, azimuth: 0, roll: 0))
    XCTAssertNil(PenSample(force: 1, maximum: 0, altitude: 0, azimuth: 0, roll: 0))
    let payload = try Packet.message(.input(UUID(), 1, .pen(.zero, .down, pen))).encoded()
    guard
      case .message(.input(_, _, .pen(_, _, let decoded))) = try Packet.decode(payload.dropFirst(4))
    else { return XCTFail() }
    XCTAssertEqual(pen, decoded)
  }
  func testTabletFieldsOnUnpostedEvent() throws {
    let pen = try XCTUnwrap(PenSample(force: 2, maximum: 4, altitude: 0, azimuth: 0, roll: 0))
    let event = try XCTUnwrap(
      CGEvent(
        mouseEventSource: nil, mouseType: .leftMouseDragged,
        mouseCursorPosition: .init(x: 42, y: 10), mouseButton: .left))
    let screen = CGRect(x: -100, y: 0, width: 200, height: 100)
    pen.decorate(event, phase: .move, screen: screen)
    XCTAssertEqual(event.getIntegerValueField(.mouseEventSubtype), 1)
    XCTAssertEqual(event.getDoubleValueField(.tabletEventPointPressure), 0.5, accuracy: 0.01)
    XCTAssertEqual(event.getDoubleValueField(.tabletEventTiltX), 1, accuracy: 0.01)
    pen.decorate(event, phase: .up, screen: screen)
    XCTAssertEqual(event.getDoubleValueField(.tabletEventPointPressure), 0)
  }
  func testSilentPacketAndBounds() throws {
    let id = UUID()
    let sound = try XCTUnwrap(SoundFrame(stream: id, index: 480, payload: Data(count: 1920)))
    let packet = try Packet.sound(sound).encoded()
    guard case .sound(let received) = try Packet.decode(packet.dropFirst(4)) else {
      return XCTFail()
    }
    XCTAssertEqual(received.stream, id)
    XCTAssertEqual(received.index, 480)
    let buffer = try XCTUnwrap(received.unpack())
    XCTAssertEqual(buffer.frameLength, 480)
    XCTAssertEqual(buffer.format.channelCount, 2)
    XCTAssertEqual(buffer.format.sampleRate, 48000)
    XCTAssertEqual(buffer.floatChannelData?[1][479], 0)
    XCTAssertThrowsError(try Packet.decode(packet.dropFirst(4).dropLast()))
    for bytes in [0, 1, 4095, 16388] {
      XCTAssertNil(SoundFrame(stream: id, index: 0, payload: Data(count: bytes)))
    }
    XCTAssertNil(SoundFrame(stream: id, index: .max, payload: Data(count: 4)))
  }
  func testUSBSelectionExcludesWirelessAndAmbiguousDevices() throws {
    func item(_ id: Int, _ kind: String) -> [String: Any] {
      ["DeviceID": id, "Properties": ["ConnectionType": kind]]
    }
    let wired = item(11, "USB")
    let wireless = item(20, "Network")
    XCTAssertEqual(MuxRecord.singleDevice(["DeviceList": [wired, wireless]]), 11)
    XCTAssertNil(MuxRecord.singleDevice(["DeviceList": [wireless]]))
    XCTAssertNil(MuxRecord.singleDevice(["DeviceList": [wired, item(12, "USB")]]))
    let data = try MuxRecord.request(device: 11)
    XCTAssertEqual(MuxRecord.payloadSize(data.prefix(16)), data.count - 16)
    XCTAssertNil(MuxRecord.payloadSize(data.prefix(15)))
    XCTAssertNil(MuxRecord.payloadSize(Data(repeating: 255, count: 16)))
    let plist =
      try PropertyListSerialization.propertyList(from: data.dropFirst(16), format: nil)
      as? [String: Any]
    XCTAssertEqual(plist?["PortNumber"] as? Int, Int(Cable.port.bigEndian))
    XCTAssertEqual(plist?["DeviceID"] as? Int, 11)
  }
  func testHighRefreshRequiresQualifiedDisplay() {
    var display = Display(4, "Test", .init(x: 0, y: 0, width: 1210, height: 834))
    XCTAssertFalse(display.supportsHighRefresh)
    display.refreshHz = 60
    XCTAssertFalse(display.supportsHighRefresh)
    display.refreshHz = 120
    XCTAssertTrue(display.supportsHighRefresh)
    display.window = WindowOption(application: "Test", title: "Window")
    XCTAssertFalse(display.supportsHighRefresh)
    XCTAssertEqual(StreamProfile.highRefresh.frameRate, 120)
  }
}
