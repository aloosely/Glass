import AppKit
import ApplicationServices
import GlassCore

extension AXUIElement {
  func value(_ key: String) -> CFTypeRef? {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(self, key as CFString, &v) == .success else { return nil }
    return v
  }
  func child(_ key: String) -> AXUIElement? {
    guard let v = value(key), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
    let element = v as! AXUIElement
    AXUIElementSetMessagingTimeout(element, 0.035)
    return element
  }
  fileprivate func read<T>(_ key: String, _ kind: AXValueType, _ result: inout T) -> Bool {
    guard let v = value(key), CFGetTypeID(v) == AXValueGetTypeID() else { return false }
    return withUnsafeMutablePointer(to: &result) { AXValueGetValue(v as! AXValue, kind, $0) }
  }
  fileprivate var rect: CGRect? {
    var p = CGPoint.zero
    var s = CGSize.zero
    guard read(kAXPositionAttribute, .cgPoint, &p), read(kAXSizeAttribute, .cgSize, &s),
      s.width > 0, s.height > 0
    else { return nil }
    return CGRect(origin: p, size: s)
  }
  fileprivate var insertion: CGRect? {
    guard let range = value(kAXSelectedTextRangeAttribute) else { return nil }
    var v: CFTypeRef?
    var r = CGRect.zero
    guard
      AXUIElementCopyParameterizedAttributeValue(
        self, kAXBoundsForRangeParameterizedAttribute as CFString, range, &v) == .success,
      let v, CFGetTypeID(v) == AXValueGetTypeID(), AXValueGetValue(v as! AXValue, .cgRect, &r),
      r.height > 0
    else { return nil }
    return r
  }
}

final class Accessibility {
  private var window, field: AXUIElement?
  private var context = Context()
  private var pid: pid_t?
  func reset() {
    revision &+= 1
    window = nil
    field = nil
    pid = nil
    context = Context()
  }
  private var revision = 0
  private let worker = DispatchQueue(label: "glass.focus", qos: .userInitiated)
  private var polling = false

  // Poll slow AX clients away from video and event delivery. Only the main
  // queue owns the published window/field tokens. Discard stale observations.
  func poll(_ screen: CGRect, completion: @escaping (Context) -> Void) {
    guard !polling, let front = NSWorkspace.shared.frontmostApplication else { return }
    let version = revision
    let process = front.processIdentifier
    let name = front.localizedName ?? "Mac"
    polling = true
    worker.async {
      let result = Self.read(screen, process, name)
      DispatchQueue.main.async {
        self.polling = false
        guard self.revision == version, AXIsProcessTrusted(),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == process else { return }
        completion(self.accept(result, pid: process))
      }
    }
  }
  private struct Observation {
    var value = Context()
    var window: AXUIElement?
    var field: AXUIElement?
  }
  private static func read(_ screen: CGRect, _ pid: pid_t, _ name: String) -> Observation {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.035)
    var result = Observation()
    if let w = app.child(kAXFocusedWindowAttribute), let rect = w.rect, rect.intersects(screen) {
      result.window = w
      result.value.frame = rect
      let buttons = [kAXCloseButtonAttribute, kAXMinimizeButtonAttribute, kAXZoomButtonAttribute]
        .compactMap { w.child($0)?.rect }
      if !buttons.isEmpty { result.value.controls = buttons.reduce(CGRect.null) { $0.union($1) } }
      if let f = app.child(kAXFocusedUIElementAttribute) {
        result.value.secure = (f.value(kAXSubroleAttribute) as? String) == kAXSecureTextFieldSubrole
        if !result.value.secure {
          result.field = f
          if let role = f.value(kAXRoleAttribute) as? String,
            [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role) {
            result.value.editable = f.rect
            result.value.caret = f.insertion
          }
        }
      }
    }
    if !result.value.secure {
      result.value.application = name
      if let bar = app.child(kAXMenuBarAttribute)?.rect, screen.intersects(bar) {
        result.value.menuBar = bar.intersection(screen)
      }
    }
    return result
  }
  private func accept(_ sample: Observation, pid: pid_t) -> Context {
    revision &+= 1
    var next = sample.value
    if let w = sample.window {
      let same = self.pid == pid && window.map { CFEqual($0, w) } == true
      next.window = same ? context.window : UUID()
      if let f = sample.field {
        next.field = same && field.map { CFEqual($0, f) } == true ? context.field ?? UUID() : UUID()
      }
    }
    window = sample.window
    field = sample.field
    self.pid = pid
    context = next
    return next
  }
  func snapshot(_ screen: CGRect) -> Context {
    guard AXIsProcessTrusted(), let front = NSWorkspace.shared.frontmostApplication else {
      reset()
      return context
    }
    let process = front.processIdentifier
    return accept(Self.read(screen, process, front.localizedName ?? "Mac"), pid: process)
  }

  // A keystroke only needs the exact target, not every traffic light and menu.
  func matches(_ token: UUID, screen: CGRect) -> Bool {
    guard token == context.field, !context.secure, let field, let window, let pid,
          NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.025)
    guard let current = app.child(kAXFocusedWindowAttribute), CFEqual(current, window),
          current.rect?.intersects(screen) == true,
          let target = app.child(kAXFocusedUIElementAttribute), CFEqual(target, field),
          (target.value(kAXSubroleAttribute) as? String) != kAXSecureTextFieldSubrole,
          NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
    return true
  }
  func perform(_ action: WindowAction, token: UUID, screen: CGRect) {
    guard snapshot(screen).window == token, let w = window, let frame = context.frame else {
      return
    }
    switch action {
    case .close, .minimize, .zoom:
      let key =
        action == .close
        ? kAXCloseButtonAttribute
        : (action == .zoom ? kAXZoomButtonAttribute : kAXMinimizeButtonAttribute)
      if let button = w.child(key), let r = button.rect, screen.contains(r) {
        AXUIElementPerformAction(button, kAXPressAction as CFString)
      }
    case .left, .right, .center:
      guard
        let display = NSScreen.screens.first(where: {
          CGDisplayBounds(
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32) ?? 0)
            == screen
        })
      else { return }
      let v = display.visibleFrame
      let top = screen.minY + display.frame.maxY - v.maxY
      var size = action == .center ? frame.size : CGSize(width: v.width / 2, height: v.height)
      var point = CGPoint(x: action == .right ? v.midX : v.minX, y: top)
      if action == .center {
        point = CGPoint(x: v.midX - size.width / 2, y: top + (v.height - size.height) / 2)
      }
      if let p = AXValueCreate(.cgPoint, &point), let s = AXValueCreate(.cgSize, &size) {
        AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, p)
        AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, s)
        AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, p)
      }
    }
  }
}

extension Accessibility {
  // Offer a transition back to the desktop. Never translate input from a
  // covered single-window video into synthetic mouse coordinates.
  func raise(owner: pid_t, title: String, frame: CGRect, valid: () -> Bool) -> Bool {
    guard let process = NSRunningApplication(processIdentifier: owner),
      !process.isTerminated, process.activationPolicy == .regular, !title.isEmpty
    else { return false }
    let app = AXUIElementCreateApplication(owner)
    AXUIElementSetMessagingTimeout(app, 0.04)
    guard let windows = app.value(kAXWindowsAttribute) as? [AXUIElement], windows.count <= 60
    else { return false }
    var match: AXUIElement?
    for window in windows {
      guard valid() else { return false }
      AXUIElementSetMessagingTimeout(window, 0.04)
      guard window.rect == frame, window.value(kAXTitleAttribute) as? String == title else {
        continue
      }
      guard match == nil else { return false }
      match = window
    }
    guard let match, valid(), process.activate(options: []), valid() else { return false }
    return AXUIElementPerformAction(match, kAXRaiseAction as CFString) == .success
  }
}

extension Accessibility {
  // Send AXPress directly to a verified control. There is no global mouse
  // fallback, even when another app covers the selected point.
  func pressControl(owner: pid_t, title: String, frame: CGRect, point: CGPoint, valid: () -> Bool)
    -> Bool
  {
    guard AXIsProcessTrusted(), !title.isEmpty, frame.contains(point),
      NSWorkspace.shared.frontmostApplication?.processIdentifier == owner
    else { return false }
    let app = AXUIElementCreateApplication(owner)
    AXUIElementSetMessagingTimeout(app, 0.035)
    guard let focused = app.child(kAXFocusedWindowAttribute), focused.rect == frame,
      focused.value(kAXTitleAttribute) as? String == title,
      let windows = app.value(kAXWindowsAttribute) as? [AXUIElement], windows.count <= 40
    else { return false }
    for other in windows {
      guard valid() else { return false }
      AXUIElementSetMessagingTimeout(other, 0.035)
      if !CFEqual(other, focused), other.rect == frame { return false }
    }
    let system = AXUIElementCreateSystemWide()
    AXUIElementSetMessagingTimeout(system, 0.035)
    func hit() -> AXUIElement? {
      var element: AXUIElement?
      guard
        AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &element)
          == .success
      else { return nil }
      if let element { AXUIElementSetMessagingTimeout(element, 0.035) }
      return element
    }
    var pid: pid_t = 0
    guard let control = hit(), AXUIElementGetPid(control, &pid) == .success, pid == owner,
      let window = control.child(kAXWindowAttribute), CFEqual(window, focused),
      let role = control.value(kAXRoleAttribute) as? String,
      [
        kAXButtonRole, kAXCheckBoxRole, kAXRadioButtonRole, kAXPopUpButtonRole,
        kAXDisclosureTriangleRole,
      ].contains(role),
      control.value(kAXEnabledAttribute) as? Bool == true,
      control.rect?.contains(point) == true, let fresh = hit(), CFEqual(fresh, control),
      let current = app.child(kAXFocusedWindowAttribute), CFEqual(current, focused),
      NSWorkspace.shared.frontmostApplication?.processIdentifier == owner, valid()
    else { return false }
    return AXUIElementPerformAction(control, kAXPressAction as CFString) == .success
  }
}
