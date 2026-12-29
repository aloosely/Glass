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
  var rect: CGRect? {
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
  private struct Original {
    let window: AXUIElement
    let frame: CGRect
    let screen: CGRect
  }
  private var originals: [Original] = []
  private var dragStart: (UUID, CGRect)?
  private var dragEnded: Double?

  // Preserve the pre-drag frame, not the partially off-screen frame at mouse-up.
  func trackDrag(_ phase: ButtonPhase, at point: CGPoint) {
    if phase == .down {
      dragStart = nil
      dragEnded = nil
      if let token = context.window, let frame = context.frame, frame.contains(point),
        point.y - frame.minY < 32, !context.secure { dragStart = (token, frame) }
    } else if phase == .up, dragStart != nil {
      dragEnded = ProcessInfo.processInfo.systemUptime
    }
  }

  static func tilingArea(_ screen: CGRect) -> CGRect? {
    guard let display = NSScreen.screens.first(where: {
      CGDisplayBounds(($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32) ?? 0) == screen
    }) else { return nil }
    let v = display.visibleFrame
    return CGRect(x: screen.minX + v.minX - display.frame.minX,
                  y: screen.minY + display.frame.maxY - v.maxY,
                  width: v.width, height: v.height).intersection(screen)
  }
  private var context = Context()
  private var pid: pid_t?
  func reset() {
    originals.removeAll()
    dragStart = nil
    dragEnded = nil
    revision &+= 1
    window = nil
    field = nil
    pid = nil
    context = Context()
  }
  private var revision = 0
  private let worker = DispatchQueue(label: "glass.focus", qos: .userInitiated)
  private var polling = false
  // Accessed only on the AX worker. The actual heading is rechecked on open.
  private var headingCache: (pid_t, CGRect, Double, [MenuHeading])?

  // Poll slow AX clients away from video and event delivery. Only the main
  // queue owns the published window/field tokens. Discard stale observations.
  func poll(_ screen: CGRect, completion: @escaping (Context) -> Void) {
    guard !polling, let front = NSWorkspace.shared.frontmostApplication else { return }
    let version = revision
    let process = front.processIdentifier
    let name = front.localizedName ?? "Mac"
    polling = true
    worker.async {
      var result = Self.read(screen, process, name)
      if !result.value.secure, let frame = result.value.menuBar {
        let now = ProcessInfo.processInfo.systemUptime
        if let (owner, rect, time, items) = self.headingCache, owner == process,
          rect == frame, now - time < 1 {
          result.value.headings = items
        } else {
          let app = AXUIElementCreateApplication(process)
          AXUIElementSetMessagingTimeout(app, 0.035)
          let items = app.child(kAXMenuBarAttribute)?.menuChildren.prefix(28).compactMap {
            item -> MenuHeading? in
            guard ProcessInfo.processInfo.systemUptime - now < 0.12,
              let r = item.rect, frame.intersects(r),
              let title = item.value(kAXTitleAttribute) as? String,
              !title.isEmpty, title.utf8.count <= 180,
              item.value(kAXHiddenAttribute) as? Bool != true else { return nil }
            return MenuHeading(title, r)
          } ?? []
          self.headingCache = (process, frame, now, items)
          result.value.headings = items
        }
      }
      let observation = result
      DispatchQueue.main.async {
        self.polling = false
        guard self.revision == version, AXIsProcessTrusted(),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == process else { return }
        completion(self.accept(observation, pid: process))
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
      let keys: [(WindowAction, String)] = [
        (.close, kAXCloseButtonAttribute), (.minimize, kAXMinimizeButtonAttribute),
        (.zoom, kAXZoomButtonAttribute)
      ]
      let buttons = keys.compactMap { action, key -> WindowButton? in
        guard let button = w.child(key), let r = button.rect, screen.contains(r),
          button.value(kAXHiddenAttribute) as? Bool != true else { return nil }
        return WindowButton(action, r, enabled: button.value(kAXEnabledAttribute) as? Bool == true)
      }
      result.value.buttons = buttons
      if !buttons.isEmpty { result.value.controls = buttons.reduce(CGRect.null) { $0.union($1.frame) } }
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
      next.canRestore = !next.secure && originals.contains { CFEqual($0.window, w) }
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
    guard snapshot(screen).window == token, !context.secure, let w = window, let frame = context.frame else {
      return
    }
    switch action {
    case .close, .minimize, .zoom:
      let key =
        action == .close
        ? kAXCloseButtonAttribute
        : (action == .zoom ? kAXZoomButtonAttribute : kAXMinimizeButtonAttribute)
      if let button = w.child(key), let r = button.rect, screen.contains(r),
        button.value(kAXEnabledAttribute) as? Bool == true,
        button.value(kAXHiddenAttribute) as? Bool != true {
        AXUIElementPerformAction(button, kAXPressAction as CFString)
      }
    case .left, .right, .center, .fill, .topLeft, .topRight, .bottomLeft, .bottomRight, .restore:
      guard let area = Self.tilingArea(screen), !area.isEmpty else { return }
      let existing = originals.firstIndex { CFEqual($0.window, w) && $0.screen == screen }
      let destination: CGRect
      if action == .restore {
        guard let existing else { return }
        destination = originals[existing].frame
      } else if let rect = action.target(in: area, current: frame) {
        destination = rect
      } else { return }
      var point = destination.origin
      var size = destination.size
      guard destination.intersects(screen), let p = AXValueCreate(.cgPoint, &point),
        let s = AXValueCreate(.cgSize, &size),
        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
      else { return }
      let original: CGRect
      if let start = dragStart, start.0 == token, let end = dragEnded,
         (0...0.45).contains(ProcessInfo.processInfo.systemUptime - end) {
        original = start.1
      } else { original = frame }
      dragStart = nil
      dragEnded = nil
      // Some apps constrain the first move to the old size. Reposition after resize.
      let moved = AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, p)
      let resized = AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, s)
      if action != .restore, let actual = w.rect?.size {
        point = action.alignedOrigin(in: area, requested: destination, actual: actual)
      }
      let finalPosition = AXValueCreate(.cgPoint, &point) ?? p
      let placed = AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, finalPosition)
      if action == .restore {
        if let existing, (placed == .success || moved == .success),
          resized == .success || frame.size == size { originals.remove(at: existing) }
      } else if existing == nil, original != destination,
        moved == .success || placed == .success || resized == .success {
        if originals.count == 16 { originals.removeFirst() }
        originals.append(Original(window: w, frame: original, screen: screen))
      }
    }
  }
}

extension Accessibility {
  // Pair only independently resizable, on-screen windows. Check both before
  // moving either. The ID resolves to an AX element, never to a title match.
  func arrangePair(_ left: MacWorkspace.Target, _ right: MacWorkspace.Target,
                   screen: CGRect, valid: () -> Bool) -> Bool {
    guard valid(), let area = Self.tilingArea(screen),
      let a = left.window, let b = right.window, !CFEqual(a, b),
      let beforeA = left.frame, let beforeB = right.frame,
      let first = WindowAction.left.target(in: area, current: beforeA),
      let second = WindowAction.right.target(in: area, current: beforeB),
      let visible = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
        kCGNullWindowID) as? [[String: Any]]
    else { return false }

    func eligible(_ target: MacWorkspace.Target, _ window: AXUIElement, _ frame: CGRect) -> Bool {
      guard valid(), !target.minimized, let app = target.running, !app.isTerminated,
        !app.isHidden, app.activationPolicy == .regular, screen.contains(CGPoint(x: frame.midX, y: frame.midY)),
        visible.contains(where: { entry in
          guard entry[kCGWindowOwnerPID as String] as? pid_t == app.processIdentifier,
            entry[kCGWindowLayer as String] as? Int == 0,
            let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
            let box = CGRect(dictionaryRepresentation: bounds)
          else { return false }
          return box.integral == frame.integral
        })
      else { return false }
      var owner: pid_t = 0
      var writable: DarwinBoolean = false
      return AXUIElementGetPid(window, &owner) == .success && owner == app.processIdentifier
        && window.rect == frame && (window.value(kAXTitleAttribute) as? String ?? "") == target.title
        && window.value(kAXSubroleAttribute) as? String == kAXStandardWindowSubrole
        && window.value(kAXMinimizedAttribute) as? Bool == false
        && window.value("AXFullScreen") as? Bool != true
        && window.value(kAXModalAttribute) as? Bool != true
        && !(window.value(kAXChildrenAttribute) as? [AXUIElement] ?? []).prefix(24).contains {
          AXUIElementSetMessagingTimeout($0, 0.015)
          return !valid() || $0.value(kAXRoleAttribute) as? String == kAXSheetRole
        }
        && AXUIElementIsAttributeSettable(window, kAXPositionAttribute as CFString, &writable) == .success
        && writable.boolValue
        && AXUIElementIsAttributeSettable(window, kAXSizeAttribute as CFString, &writable) == .success
        && writable.boolValue
    }
    func place(_ window: AXUIElement, _ goal: CGRect) -> Bool {
      var point = goal.origin
      var size = goal.size
      guard valid(), let p = AXValueCreate(.cgPoint, &point), let s = AXValueCreate(.cgSize, &size)
      else { return false }
      if let frame = window.rect, WindowPair.fits(frame, target: goal) { return true }
      guard valid() else { return false }
      AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, p)
      guard valid(), AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, s) == .success,
        valid() else { return false }
      AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, p)
      return window.rect.map { WindowPair.fits($0, target: goal) } == true
    }
    func remember(_ w: AXUIElement, _ frame: CGRect, _ goal: CGRect) {
      guard !WindowPair.fits(frame, target: goal),
        !originals.contains(where: { CFEqual($0.window, w) && $0.screen == screen }) else { return }
      if originals.count == 16 { originals.removeFirst() }
      originals.append(Original(window: w, frame: frame, screen: screen))
    }
    guard eligible(left, a, beforeA), eligible(right, b, beforeB), valid(),
      a.rect == beforeA, b.rect == beforeB else { return false }
    remember(a, beforeA, first)
    remember(b, beforeB, second)
    guard place(a, first) else {
      _ = place(a, beforeA)
      return false
    }
    guard place(b, second), valid(), AXUIElementPerformAction(b, kAXRaiseAction as CFString) == .success
    else {
      _ = place(b, beforeB)
      _ = place(a, beforeA)
      return false
    }
    return true
  }

  func pairIsPlaced(_ left: MacWorkspace.Target, _ right: MacWorkspace.Target?, screen: CGRect)
    -> Bool
  {
    guard let area = Self.tilingArea(screen), let a = left.window?.rect, let b = right?.window?.rect,
      let first = WindowAction.left.target(in: area, current: a),
      let second = WindowAction.right.target(in: area, current: b)
    else { return false }
    return WindowPair.fits(a, target: first) && WindowPair.fits(b, target: second)
  }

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
