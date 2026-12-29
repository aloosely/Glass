import ApplicationServices
import Foundation
import GlassCore

final class InputRouter {
  let ax = Accessibility()
  private var held = Set<CGKeyCode>()
  private var scroll = PixelScroll()
  private var button: Bool?
  private var last = CGPoint.zero
  private let source = CGEventSource(stateID: .privateState)
  private var flags: CGEventFlags {
    var f: CGEventFlags = []
    for code in held {
      switch code {
      case 55, 54: f.insert(.maskCommand)
      case 56, 60: f.insert(.maskShift)
      case 57: f.insert(.maskAlphaShift)
      case 58, 61: f.insert(.maskAlternate)
      case 59, 62: f.insert(.maskControl)
      default: break
      }
    }
    return f
  }
  private static func isModifierKey(_ code: CGKeyCode) -> Bool {
    [54, 55, 56, 57, 58, 59, 60, 61, 62].contains(code)
  }
  private func postKey(_ code: CGKeyCode, down: Bool) {
    let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
    if Self.isModifierKey(code) { e?.type = .flagsChanged }
    post(e)
  }
  private func post(_ e: CGEvent?) {
    e?.flags = flags
    e?.post(tap: .cghidEventTap)
  }
  func apply(_ input: Input, screen: CGRect) {
    guard AXIsProcessTrusted() else {
      release()
      return
    }
    switch input {
    case .tap(let p, let right, let count):
      guard button == nil, screen.contains(p) else {
        release()
        return
      }
      point(p, .down, right, count, screen, nil)
      point(p, .up, right, count, screen, nil)
    case .pointer(let p, let phase, let right, let count):
      if !right && phase != .move { ax.trackDrag(phase, at: p) }
      point(p, phase, right, count, screen, nil)
    case .pen(let p, let phase, let sample):
      guard sample.valid else {
        release()
        return
      }
      point(p, phase, false, 1, screen, sample)
    case .scroll(let p, let dx, let dy):
      guard screen.contains(p),
        let pixels = scroll.consume(dx, dy, at: ProcessInfo.processInfo.systemUptime)
      else { return }
      let e = CGEvent(
        scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: Int32(pixels.y),
        wheel2: Int32(pixels.x), wheel3: 0)
      e?.location = p
      post(e)
    case .key(let code, let down):
      guard (0...126).contains(code) else { return }
      let k = CGKeyCode(code)
      if down {
        guard held.insert(k).inserted else { return }
      } else if held.remove(k) == nil {
        return
      }
      postKey(k, down: down)
    case .repeatKey(let code):
      guard (0...126).contains(code), held.contains(CGKeyCode(code)),
        flags.intersection([.maskCommand, .maskControl]).isEmpty
      else { return }
      let repeatEvent = CGEvent(
        keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: true)
      repeatEvent?.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
      post(repeatEvent)
    case .fieldKey(let code, let token):
      guard [36, 48, 51, 53, 123, 124, 125, 126].contains(code),
        ax.matches(token, screen: screen)
      else { return }
      for down in [true, false] {
        let e = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: down)
        e?.flags = []
        e?.post(tap: .cghidEventTap)
      }
    case .text(let text, let token):
      guard let chunks = KeyboardCommit.chunks(text), ax.matches(token, screen: screen) else {
        return
      }
      for units in chunks {
        for down in [true, false] {
          let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
          e?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
          e?.flags = []
          e?.post(tap: .cghidEventTap)
        }
      }
    case .window(let action, let token): ax.perform(action, token: token, screen: screen)
    case .gesture(let action):
      release()
      let chord: [CGKeyCode]
      switch action {
      case .missionControl: chord = [59, 126]
      case .appExpose: chord = [59, 125]
      case .spaceLeft: chord = [59, 123]
      case .spaceRight: chord = [59, 124]
      case .showDesktop: chord = [103]
      }
      let extraFlags: CGEventFlags = chord.first == 59 ? .maskControl : []
      for k in chord {
        let e = CGEvent(keyboardEventSource: source, virtualKey: k, keyDown: true)
        if Self.isModifierKey(k) { e?.type = .flagsChanged }
        e?.flags = extraFlags
        e?.post(tap: .cghidEventTap)
      }
      for k in chord.reversed() {
        let e = CGEvent(keyboardEventSource: source, virtualKey: k, keyDown: false)
        if Self.isModifierKey(k) { e?.type = .flagsChanged }
        e?.flags = k == 59 ? [] : extraFlags
        e?.post(tap: .cghidEventTap)
      }
    case .release: release()
    }
  }
  private func point(
    _ p: CGPoint, _ phase: ButtonPhase, _ right: Bool, _ count: Int,
    _ screen: CGRect, _ sample: PenSample?
  ) {
    guard screen.contains(p) else {
      release()
      return
    }
    last = p
    let type: CGEventType
    switch phase {
    case .move:
      type = button.map { $0 ? CGEventType.rightMouseDragged : .leftMouseDragged } ?? .mouseMoved
    case .down:
      guard button == nil else {
        release()
        return
      }
      button = right
      type = right ? .rightMouseDown : .leftMouseDown
    case .up:
      guard button == right else {
        release()
        return
      }
      button = nil
      type = right ? .rightMouseUp : .leftMouseUp
    }
    let e = CGEvent(
      mouseEventSource: source, mouseType: type, mouseCursorPosition: p,
      mouseButton: (button ?? right) ? .right : .left)
    e?.setIntegerValueField(.mouseEventClickState, value: Int64(max(1, min(count, 3))))
    if let e, let sample { sample.decorate(e, phase: phase, screen: screen) }
    post(e)
  }
  func release() {
    scroll = PixelScroll()
    if let right = button {
      button = nil
      post(
        CGEvent(
          mouseEventSource: source, mouseType: right ? .rightMouseUp : .leftMouseUp,
          mouseCursorPosition: last, mouseButton: right ? .right : .left))
    }
    releaseKeys()
  }
  func releaseKeys() {
    for k in Array(held) {
      held.remove(k)
      postKey(k, down: false)
    }
  }
}
