import GlassCore
import UIKit

extension Surface: UIIndirectScribbleInteractionDelegate {
  typealias ElementIdentifier = UUID
  func configureText() {
    keyboardLayoutGuide.followsUndockedKeyboard = true
    editor.isHidden = true
    editor.layer.cornerRadius = 16
    editor.backgroundColor = .secondarySystemBackground
    editor.font = .preferredFont(forTextStyle: .body)
    editor.adjustsFontForContentSizeCategory = true
    editor.textContainerInset = UIEdgeInsets(top: 14, left: 12, bottom: 14, right: 12)
    editor.autocorrectionType = .no
    editor.spellCheckingType = .no
    editor.smartQuotesType = .no
    editor.smartDashesType = .no
    editor.autocapitalizationType = .none
    editor.accessibilityLabel = "Type or Scribble for Mac"
    addSubview(editor)
    addInteraction(UIIndirectScribbleInteraction(delegate: self))
    let strip = UIToolbar()
    strip.sizeToFit()
    var actions = [UIBarButtonItem]()
    actions.append(
      UIBarButtonItem(
        systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.finishEditor() }))
    for (name, code) in [
      ("esc", 53), ("⇥", 48), ("⌘", 55), ("⌥", 58), ("⌃", 59), ("⇧", 56), ("←", 123), ("→", 124),
      ("↩", 36),
    ] {
      let item = UIBarButtonItem(
        title: name, primaryAction: UIAction { [weak self] _ in self?.virtualKey(code) })
      actions.append(item)
    }
    actions.append(UIBarButtonItem(systemItem: .flexibleSpace))
    actions.append(
      UIBarButtonItem(title: "Insert", primaryAction: UIAction { [weak self] _ in self?.commit() }))
    stripActions = actions
    strip.items = actions
    editor.inputAccessoryView = strip
    NotificationCenter.default.addObserver(
      self, selector: #selector(keyboardChanged),
      name: UIResponder.keyboardDidChangeFrameNotification, object: nil)
  }
  @objc func keyboardChanged() { setNeedsLayout() }
  @objc func openEditor() {
    guard live, client.control, !client.context.secure else { return }
    guard let token = client.context.field else {
      let banner = UILabel()
      banner.text = "  Tap a Mac field first. Glass can’t verify focus.  "
      banner.backgroundColor = .secondarySystemBackground
      banner.textColor = .label
      banner.sizeToFit()
      banner.center = CGPoint(x: bounds.midX, y: bounds.midY)
      addSubview(banner)
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) { banner.removeFromSuperview() }
      return
    }
    if editing == token { return }
    client.release()
    let strip = editor.inputAccessoryView as? UIToolbar
    let show = UserDefaults.standard.object(forKey: "macStrip") as? Bool ?? true
    if let strip {
      strip.items =
        [stripActions[0]] + (show ? Array(stripActions.dropFirst().dropLast(2)) : [])
        + Array(stripActions.suffix(2))
    }
    editing = token
    editor.isHidden = false
    editor.text = ""
    editor.undoManager?.removeAllActions()
    layoutEditor()
    editor.becomeFirstResponder()
  }
  func layoutEditor() {
    guard editing != nil, !bounds.isEmpty else { return }
    let keyboard = keyboardLayoutGuide.layoutFrame.intersection(bounds)
    let focus = (client.context.caret ?? client.context.editable).flatMap { map?.local($0) }
    let width = min(540, bounds.width - 32)
    let x = max(16, min((focus?.midX ?? bounds.midX) - width / 2, bounds.width - width - 16))
    let y = max(20, min((focus?.maxY ?? 30) + 12, bounds.maxY - 132))
    var frame = CGRect(x: x, y: y, width: width, height: 110)
    if frame.intersects(keyboard) { frame.origin.y = max(12, keyboard.minY - 122) }
    if let focus, focus.intersects(frame) {
      frame.origin.y = max(12, min(focus.minY - 120, frame.minY))
    }
    editor.frame = frame
    renderer.transform = .identity
    if let focus, focus.intersects(keyboard), keyboard.minY > 120 {
      renderer.transform = CGAffineTransform(translationX: 0, y: keyboard.minY - focus.maxY - 12)
      editor.frame.origin.y = max(12, keyboard.minY - 168)
    }
  }
  func finishEditor() {
    latch.removeAll()
    stripActions.forEach { $0.tintColor = nil }
    guard editing != nil else { return }
    editing = nil
    editor.text = ""
    editor.undoManager?.removeAllActions()
    editor.resignFirstResponder()
    editor.isHidden = true
    renderer.transform = .identity
    if live { becomeFirstResponder() }
  }
  private func virtualKey(_ code: Int) {
    guard live, editing == client.context.field, editing != nil else { return }
    if [55, 58, 59, 56].contains(code) {
      if !latch.insert(code).inserted { latch.remove(code) }
      for item in (editor.inputAccessoryView as? UIToolbar)?.items ?? [] {
        if let name = item.title, let k = ["⌘": 55, "⌥": 58, "⌃": 59, "⇧": 56][name] {
          item.tintColor = latch.contains(k) ? .systemOrange : nil
        }
      }
    } else {
      chord(code)
    }
  }
  private func chord(_ code: Int) {
    for k in latch { client.send(.key(k, true)) }
    client.send(.key(code, true))
    client.send(.key(code, false))
    for k in latch { client.send(.key(k, false)) }
    latch.removeAll()
    (editor.inputAccessoryView as? UIToolbar)?.items?.forEach { $0.tintColor = nil }
  }
  private func commit() {
    guard live, let token = editing, client.context.field == token, editor.markedTextRange == nil,
      !client.context.secure, let text = editor.text, !text.isEmpty
    else { return }
    if !latch.isEmpty {
      guard let scalar = text.lowercased().first?.asciiValue, text.count == 1,
        (97...122).contains(scalar), let code = KeyMap.mac(Int(scalar) - 97 + 4)
      else { return }
      chord(code)
    } else {
      guard text.utf16.count <= 4096, text.allSatisfy({ String($0).utf16.count <= 20 }) else {
        return
      }
      client.send(.text(text, token))
    }
    finishEditor()
  }
  func indirectScribbleInteraction(
    _ interaction: UIInteraction, requestElementsIn rect: CGRect,
    completion: @escaping ([UUID]) -> Void
  ) {
    guard live, client.control, !client.context.secure, let field = client.context.field,
      let r = client.context.editable, let box = map?.local(r), rect.intersects(box)
    else {
      completion([])
      return
    }
    completion([field])
  }
  func indirectScribbleInteraction(
    _ interaction: UIInteraction, isElementFocused elementIdentifier: UUID
  ) -> Bool { editing == elementIdentifier && editor.isFirstResponder }
  func indirectScribbleInteraction(
    _ interaction: UIInteraction, frameForElement elementIdentifier: UUID
  ) -> CGRect {
    guard client.context.field == elementIdentifier, let field = client.context.editable else {
      return .zero
    }
    return map?.local(field) ?? .zero
  }
  func indirectScribbleInteraction(
    _ interaction: UIInteraction, focusElementIfNeeded elementIdentifier: UUID,
    referencePoint focusReferencePoint: CGPoint,
    completion: @escaping ((UIResponder & UITextInput)?) -> Void
  ) {
    if client.context.field == elementIdentifier { openEditor() }
    completion(editing == elementIdentifier ? editor : nil)
  }
  override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
    guard live, editing == nil, client.control else {
      super.pressesBegan(presses, with: event)
      return
    }
    let remap = UserDefaults.standard.integer(forKey: "remap")
    let ordered = presses.sorted {
      KeyboardState.isModifier($0.key?.keyCode.rawValue ?? 0)
        && !KeyboardState.isModifier($1.key?.keyCode.rawValue ?? 0)
    }
    for press in ordered {
      guard let key = press.key, KeyMap.mac(key.keyCode.rawValue, remap: remap) != nil else {
        super.pressesBegan([press], with: event)
        continue
      }
      guard let code = keys.press(key.keyCode.rawValue, remap: remap) else { continue }
      client.send(.key(code, true))
      updateRepeat()
    }
  }
  private func updateRepeat() {
    repeatTimer?.invalidate()
    repeatTimer = nil
    guard let code = keys.repeating, client.context.application != nil, !client.context.secure
    else { return }
    let field = client.context.field
    let window = client.context.window
    let app = client.context.application
    let timer = Timer(fire: Date().addingTimeInterval(0.48), interval: 0.055, repeats: true) {
      [weak self] timer in
      guard let self, self.live, self.editing == nil, self.keys.repeating == code,
        self.client.context.window == window, self.client.context.field == field,
        self.client.context.application == app, !self.client.context.secure
      else {
        timer.invalidate()
        return
      }
      self.client.send(.repeatKey(code))
    }
    repeatTimer = timer
    RunLoop.main.add(timer, forMode: .common)
  }
  override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
    for press in presses.sorted(by: {
      !KeyboardState.isModifier($0.key?.keyCode.rawValue ?? 0)
        && KeyboardState.isModifier($1.key?.keyCode.rawValue ?? 0)
    }) {
      guard let k = press.key, let code = keys.release(k.keyCode.rawValue) else {
        super.pressesEnded([press], with: event)
        continue
      }
      if keys.repeating == nil {
        repeatTimer?.invalidate()
        repeatTimer = nil
      }
      if client.stream == id { client.send(.key(code, false)) }
    }
  }
  override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
    lostFocus()
    super.pressesCancelled(presses, with: event)
  }
}
