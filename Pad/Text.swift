import GlassCore
import UIKit

// The system owns composition. Only committed text leaves this view.
// Empty backspace has meaning on the Mac even when the local view is empty.
final class RemoteEditor: UITextView {
  var direct = false
  var backspace: (() -> Void)?
  var unmarked: (() -> Void)?
  override var hasText: Bool { direct || super.hasText }
  override func deleteBackward() {
    if direct && text.isEmpty && markedTextRange == nil {
      backspace?()
    } else {
      super.deleteBackward()
    }
  }
  override func unmarkText() {
    super.unmarkText()
    if direct { unmarked?() }
  }
}

extension Surface: UIIndirectScribbleInteractionDelegate, UIScribbleInteractionDelegate,
  UITextViewDelegate
{
  typealias ElementIdentifier = UUID
  func configureText() {
    keyboardLayoutGuide.followsUndockedKeyboard = true
    editor.isHidden = true
    editor.delegate = self
    editor.addInteraction(UIScribbleInteraction(delegate: self))
    editor.backspace = { [weak self] in self?.virtualKey(51) }
    editor.unmarked = { [weak self] in self?.scheduleCommit() }
    editor.smartInsertDeleteType = .no
    draftAction.configuration = .prominentGlass()
    draftAction.isHidden = true
    draftAction.addTarget(self, action: #selector(entryAction), for: .touchUpInside)
    entryStatus.isHidden = true
    entryStatus.font = .preferredFont(forTextStyle: .subheadline)
    entryStatus.textColor = .secondaryLabel
    entryStatus.isUserInteractionEnabled = false
    editor.layer.cornerRadius = 16
    editor.backgroundColor = .secondarySystemBackground
    editor.font = .preferredFont(forTextStyle: .body)
    editor.adjustsFontForContentSizeCategory = true
    editor.textContainerInset = UIEdgeInsets(top: 14, left: 12, bottom: 10, right: 98)
    editor.autocorrectionType = .no
    editor.spellCheckingType = .no
    editor.smartQuotesType = .no
    editor.smartDashesType = .no
    editor.autocapitalizationType = .none
    editor.accessibilityLabel = "Type or Scribble for Mac"
    addSubview(editor)
    addSubview(entryStatus)
    addSubview(draftAction)
    addInteraction(UIIndirectScribbleInteraction(delegate: self))
    let strip = UIToolbar()
    strip.sizeToFit()
    var actions = [UIBarButtonItem]()
    actions.append(
      UIBarButtonItem(
        systemItem: .close,
        primaryAction: UIAction { [weak self] _ in
          guard let self else { return }
          if self.draft { self.finishEditor() } else { self.entryAction() }
        }))
    for (name, code) in [
      ("esc", 53), ("⇥", 48), ("⌘", 55), ("⌥", 58), ("⌃", 59), ("⇧", 56), ("←", 123), ("→", 124),
      ("↑", 126), ("↓", 125), ("↩", 36),
    ] {
      let item = UIBarButtonItem(
        title: name, primaryAction: UIAction { [weak self] _ in self?.accessoryKey(code) })
      actions.append(item)
    }
    actions.append(UIBarButtonItem(systemItem: .flexibleSpace))
    actions.append(
      UIBarButtonItem(
        title: "Done", primaryAction: UIAction { [weak self] _ in self?.entryAction() }))
    stripActions = actions
    strip.items = actions
    editor.inputAccessoryView = strip
    NotificationCenter.default.addObserver(
      self, selector: #selector(keyboardChanged),
      name: UIResponder.keyboardDidChangeFrameNotification, object: nil)
  }
  @objc func keyboardChanged() { setNeedsLayout() }
  @objc func openEditor() { beginEntry(draft: false) }
  func beginEntry(draft wantsDraft: Bool) {
    guard live, client.control, !client.context.secure else { return }
    guard let token = client.context.field else {
      let banner = UILabel()
      banner.text = "Tap a Mac field first. Glass can’t verify focus."
      banner.numberOfLines = 0
      banner.textAlignment = .center
      banner.backgroundColor = .secondarySystemBackground
      banner.textColor = .label
      banner.layer.cornerRadius = 12
      banner.clipsToBounds = true
      let maxW = max(200, bounds.width - 48)
      let fit = banner.sizeThatFits(CGSize(width: maxW - 24, height: 120))
      banner.frame = CGRect(x: 0, y: 0, width: min(maxW, fit.width + 28), height: fit.height + 16)
      banner.center = CGPoint(x: bounds.midX, y: bounds.midY)
      addSubview(banner)
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) { banner.removeFromSuperview() }
      return
    }
    if editing == token {
      setDraft(wantsDraft || client.display?.directTyping != true)
      editor.becomeFirstResponder()
      return
    }
    client.release()
    let strip = editor.inputAccessoryView as? UIToolbar
    let show = client.controls.macStrip
    if let strip {
      strip.items =
        [stripActions[0]] + (show ? Array(stripActions.dropFirst().dropLast(2)) : [])
        + Array(stripActions.suffix(2))
    }
    editing = token
    editor.isHidden = false
    setDraft(wantsDraft || client.display?.directTyping != true)
    editor.text = ""
    editor.undoManager?.removeAllActions()
    layoutEditor()
    editor.becomeFirstResponder()
  }
  private func setDraft(_ enabled: Bool) {
    draft = enabled
    editor.direct = !enabled
    entryStatus.text = enabled ? "Write or type here" : "Typing on Mac"
    entryStatus.isHidden = !editor.text.isEmpty
    draftAction.configuration?.title = enabled ? "Insert" : "Done"
    draftAction.isHidden = false
    stripActions.last?.title = enabled ? "Insert" : "Done"
    setNeedsLayout()
  }
  @objc private func entryAction() {
    guard editor.markedTextRange == nil else { return }
    if draft && editor.text.isEmpty {
      finishEditor()
    } else if draft {
      commit()
    } else {
      flushText()
      if !draft { finishEditor() }
    }
  }
  func scribbleInteractionWillBeginWriting(_ interaction: UIScribbleInteraction) {
    if editing != nil { setDraft(true) }
    entryStatus.isHidden = true
  }
  func textViewDidChange(_ textView: UITextView) {
    entryStatus.isHidden = !textView.text.isEmpty || editing == nil
    scheduleCommit()
  }
  private func scheduleCommit() {
    guard !draft, editing != nil, !commitScheduled else { return }
    commitScheduled = true
    DispatchQueue.main.async { [weak self] in
      self?.commitScheduled = false
      self?.flushText()
    }
  }
  func flushText() {
    guard !draft, live, let token = editing, client.context.field == token,
      !client.context.secure
    else { return }
    switch KeyboardCommit.resolve(editor.text, marked: editor.markedTextRange != nil) {
    case .wait: return
    case .draft:
      setDraft(true)
      return
    case .key(let code):
      if latch.isEmpty {
        guard client.send(.fieldKey(code, token)) else {
          setDraft(true)
          return
        }
      } else {
        chord(code)
      }
    case .text(let value):
      if !latch.isEmpty {
        guard value.count == 1, let key = Self.chordKey(value) else {
          setDraft(true)
          return
        }
        chord(key)
      } else if !client.send(.text(value, token)) {
        setDraft(true)
        return
      }
    }
    editor.text = ""
    editor.undoManager?.removeAllActions()
    entryStatus.isHidden = false
  }
  func layoutEditor() {
    guard editing != nil, !bounds.isEmpty else { return }
    let keyboard = keyboardLayoutGuide.layoutFrame.intersection(bounds)
    let focus = (client.context.caret ?? client.context.editable).flatMap { map?.local($0) }
    let width = min(draft ? 540 : 310, bounds.width - 32)
    let height: CGFloat = draft ? 120 : 52
    let x = max(
      16,
      min(
        (draft ? (focus?.midX ?? bounds.midX) : bounds.midX) - width / 2, bounds.width - width - 16)
    )
    let y =
      draft
      ? max(20, min((focus?.maxY ?? 30) + 12, bounds.maxY - height - 12))
      : bounds.maxY - height - max(12, safeAreaInsets.bottom)
    var frame = CGRect(x: x, y: y, width: width, height: height)
    if frame.intersects(keyboard) { frame.origin.y = max(12, keyboard.minY - height - 10) }
    if draft, let focus, focus.intersects(frame) {
      frame.origin.y = max(12, min(focus.minY - height - 10, frame.minY))
    }
    editor.frame = frame
    renderer.transform = .identity
    if let focus, focus.intersects(keyboard) || focus.intersects(editor.frame),
      focus.height < bounds.height / 2
    {
      let top = min(keyboard.isEmpty ? bounds.maxY : keyboard.minY, editor.frame.minY)
      renderer.transform = CGAffineTransform(translationX: 0, y: min(0, top - focus.maxY - 12))
    }
    entryStatus.frame = CGRect(
      x: frame.minX + 18, y: frame.minY + 5, width: width - 116, height: 42)
    draftAction.frame = CGRect(x: frame.maxX - 90, y: frame.maxY - 48, width: 86, height: 44)
  }
  func finishEditor() {
    latch.removeAll()
    stripActions.forEach { $0.tintColor = nil }
    guard editing != nil else { return }
    editing = nil
    editor.direct = false
    draftAction.isHidden = true
    entryStatus.isHidden = true
    editor.text = ""
    editor.undoManager?.removeAllActions()
    editor.resignFirstResponder()
    editor.isHidden = true
    renderer.transform = .identity
    if live { becomeFirstResponder() }
  }
  private func accessoryKey(_ code: Int) {
    guard editor.markedTextRange == nil else { return }
    if !draft {
      flushText()
      guard !draft, editor.text.isEmpty else { return }
    }
    virtualKey(code)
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
    } else if latch.isEmpty, let token = editing, client.display?.directTyping == true {
      client.send(.fieldKey(code, token))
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
  private static func chordKey(_ value: String) -> Int? {
    guard let ch = value.lowercased().first else { return nil }
    if let ascii = ch.asciiValue, (97...122).contains(ascii) {
      return KeyMap.mac(Int(ascii) - 93)
    }
    let map: [Character: Int] = [
      "1": 18, "2": 19, "3": 20, "4": 21, "5": 23, "6": 22, "7": 26, "8": 28, "9": 25, "0": 29,
      " ": 49, "-": 27, "=": 24, "+": 24, "[": 33, "]": 30, "\\": 42, ";": 41, "'": 39,
      ",": 43, ".": 47, "/": 44, "`": 50,
    ]
    return map[ch]
  }
  private func commit() {
    guard live, let token = editing, client.context.field == token, editor.markedTextRange == nil,
      !client.context.secure, let text = editor.text, !text.isEmpty
    else { return }
    if !latch.isEmpty {
      guard text.count == 1, let code = Self.chordKey(text) else { return }
      chord(code)
    } else {
      guard text.utf16.count <= 4096, text.allSatisfy({ String($0).utf16.count <= 20 }) else {
        return
      }
      guard client.send(.text(text, token)) else { return }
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
  ) -> Bool { draft && editing == elementIdentifier && editor.isFirstResponder }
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
    if client.context.field == elementIdentifier { beginEntry(draft: true) }
    completion(editing == elementIdentifier ? editor : nil)
  }
  override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
    // Allow direct hardware keyboards in secure/password fields (raw HID
    // keycodes without iPadOS text buffering); software keyboard/Scribble stay blocked.
    guard live, editing == nil, client.control else {
      super.pressesBegan(presses, with: event)
      return
    }
    let remap = client.controls.remap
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
    guard let code = keys.repeating, client.context.application != nil else { return }
    let field = client.context.field
    let window = client.context.window
    let app = client.context.application
    let timer = Timer(fire: Date().addingTimeInterval(0.48), interval: 0.055, repeats: true) {
      [weak self] timer in
      guard let self, self.live, self.editing == nil, self.keys.repeating == code,
        self.client.context.window == window, self.client.context.field == field,
        self.client.context.application == app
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
