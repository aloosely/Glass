import CoreGraphics
import Foundation

public struct PenSample: Codable, Equatable {
  public let pressure: Double
  public let tiltX: Double
  public let tiltY: Double
  public let rotation: Double

  public init?(force: Double, maximum: Double, altitude: Double, azimuth: Double, roll: Double) {
    guard [force, maximum, altitude, azimuth, roll].allSatisfy({ $0.isFinite }), maximum > 0 else {
      return nil
    }
    pressure = min(1, max(0, force / maximum))
    let lean = 1 - min(1, max(0, altitude / (.pi / 2)))
    tiltX = lean * cos(azimuth)
    tiltY = lean * sin(azimuth)
    let angle = roll.truncatingRemainder(dividingBy: 2 * .pi) * 180 / .pi
    rotation = (angle + 360).truncatingRemainder(dividingBy: 360)
  }
  public var valid: Bool {
    (0...1).contains(pressure) && hypot(tiltX, tiltY) <= 1.000001 && (0..<360).contains(rotation)
  }

  #if os(macOS)
    public func decorate(_ event: CGEvent, phase: ButtonPhase, screen: CGRect) {
      guard valid else { return }
      let amount = phase == .up ? 0 : pressure
      event.setIntegerValueField(.mouseEventSubtype, value: 1)
      event.setDoubleValueField(.mouseEventPressure, value: amount)
      event.setDoubleValueField(.tabletEventPointPressure, value: amount)
      event.setDoubleValueField(.tabletEventTiltX, value: tiltX)
      event.setDoubleValueField(.tabletEventTiltY, value: tiltY)
      event.setDoubleValueField(.tabletEventRotation, value: rotation)
      event.setIntegerValueField(.tabletEventDeviceID, value: 1)
      event.setIntegerValueField(.tabletEventPointButtons, value: phase == .up ? 0 : 1)
      event.setIntegerValueField(
        .tabletEventPointX, value: Int64((event.location.x - screen.minX).rounded()))
      event.setIntegerValueField(
        .tabletEventPointY, value: Int64((screen.maxY - event.location.y).rounded()))
    }
  #endif
}
