import GameController
import GlassCore
import UIKit

final class Surface: UIView, UIGestureRecognizerDelegate, UIPencilInteractionDelegate {
  let renderer = Renderer()
  let client: Client
  var id: UUID
  let screen: CGRect
  var map: Mapping? { didSet { renderer.mapping = map } }
  var mode: Mode = .fit
  private var pointer = UIView()
  private let remoteCursor = UIImageView()
  private var remoteCursorStyle: CursorStyle = .arrow
  private var remoteCursorPoint: CGPoint?
  private let hapticLight = UIImpactFeedbackGenerator(style: .light)
  private let hapticMedium = UIImpactFeedbackGenerator(style: .medium)
  private var keyboardButtonTask: DispatchWorkItem?
  private var touch: UITouch?
  private var start = CGPoint.zero
  private var last = CGPoint.zero
  private var origin = CGPoint.zero
  private var startTime: TimeInterval = 0
  private var held = false
  private var drawing = false
  private var right = false
  private var scrolling = false
  private var title: UUID?
  private var resize = false
  private var clicks = 1
  private var anchor = CGPoint.zero
  private var motion: CADisplayLink?
  private var impulse = ScrollMotion()
  private var panScroll = false
  private var pinchSession = false
  private var pairStart: [UITouch: CGPoint] = [:]
  private let contact = UIView(frame: CGRect(x: 0, y: 0, width: 38, height: 38))
  private var cancelledCoast = false
  private var wheel = CGPoint.zero
  private var panel: UIView?
  private var windowToken: UUID?
  private var field: UUID?
  private var request = 0
  private var active = false
  var keys = KeyboardState()
  var repeatTimer: Timer?
  private var cursor: CGPoint?
  private var tracking = false
  private var movedPointer = false
  private var pinching = false
  private var trackpad: Bool { client.control && client.trackpad }
  private var scrollDirection: CGFloat { client.invertScroll ? -1 : 1 }
  lazy var editor = RemoteEditor()
  let draftAction = UIButton(type: .system)
  let entryStatus = UILabel()
  var draft = false
  var commitScheduled = false
  var editing: UUID?
  var autoOffer: Date?
  var latch = Set<Int>()
  var stripActions: [UIBarButtonItem] = []
  private var keyboardButton = UIButton(type: .system)

  init(_ client: Client, _ id: UUID, _ screen: CGRect) {
    self.client = client
    self.id = id
    self.screen = screen
    request = client.keyboardRequest
    super.init(frame: .zero)
    isMultipleTouchEnabled = true
    backgroundColor = .black
    addSubview(renderer)
    #if !targetEnvironment(simulator)
      renderer.timing = client.timing
      renderer.configureColor(wide: client.display?.wideColor == true)
      renderer.profile = client.display?.profile ?? .automatic
      renderer.visible = { [weak self] n, lag in
        guard let self else { return }
        self.client.didPresent(self.id, n, lag: lag)
      }
    #endif
    renderer.drawn = { [weak self] n in
      guard let self else { return }
      self.client.didDraw(self.id, n)
    }
    client.paint = { [weak self] in self?.renderer.update($0, $1) }
    client.snapshot = { [weak self] in self?.renderer.freeze() }
    client.resetInput = { [weak self] in self?.cancelLocal() }
    client.cursorMoved = { [weak self] pos, style in self?.updateRemoteCursor(pos, style: style) }
    client.flush()
    pointer.frame.size = CGSize(width: 14, height: 14)
    pointer.layer.cornerRadius = 7
    pointer.layer.borderWidth = 2
    pointer.layer.borderColor = UIColor.white.cgColor
    pointer.backgroundColor = .black.withAlphaComponent(0.6)
    pointer.isUserInteractionEnabled = false
    pointer.isHidden = true
    remoteCursor.isUserInteractionEnabled = false
    remoteCursor.isHidden = true
    remoteCursor.tintColor = .white
    remoteCursor.layer.shadowColor = UIColor.black.cgColor
    remoteCursor.layer.shadowOpacity = 0.85
    remoteCursor.layer.shadowRadius = 1.5
    remoteCursor.layer.shadowOffset = CGSize(width: 0, height: 1)
    remoteCursor.contentMode = .scaleAspectFit
    contact.isUserInteractionEnabled = false
    contact.isHidden = true
    contact.layer.cornerRadius = 19
    contact.layer.borderColor = UIColor.white.cgColor
    contact.layer.borderWidth = 1.5
    contact.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.23)
    addSubview(contact)
    addSubview(remoteCursor)
    addSubview(pointer)
    let hover = UIHoverGestureRecognizer(target: self, action: #selector(hovered))
    hover.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
    addGestureRecognizer(hover)
    let mouse = UIHoverGestureRecognizer(target: self, action: #selector(mouseMoved))
    mouse.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
    addGestureRecognizer(mouse)
    let pencil = UIPencilInteraction()
    pencil.delegate = self
    addInteraction(pencil)
    let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched))
    pinch.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
    pinch.delegate = self
    addGestureRecognizer(pinch)
    let pan = UIPanGestureRecognizer(target: self, action: #selector(panned))
    pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
    pan.minimumNumberOfTouches = 2
    pan.maximumNumberOfTouches = 2
    pan.delegate = self
    addGestureRecognizer(pan)
    let menu = UILongPressGestureRecognizer(target: self, action: #selector(heldMenu))
    menu.minimumPressDuration = 0.46
    menu.numberOfTouchesRequired = 2
    menu.allowableMovement = 10
    menu.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
    addGestureRecognizer(menu)
    let scroll = UIPanGestureRecognizer(target: self, action: #selector(scrolled))
    scroll.allowedScrollTypesMask = .all
    scroll.maximumNumberOfTouches = 0
    addGestureRecognizer(scroll)
    let secondary = UITapGestureRecognizer(target: self, action: #selector(secondaryTap))
    secondary.numberOfTouchesRequired = 2
    secondary.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
    addGestureRecognizer(secondary)
    let magnify = UITapGestureRecognizer(target: self, action: #selector(magnified))
    magnify.numberOfTouchesRequired = 3
    addGestureRecognizer(magnify)
    var swipes: [UIGestureRecognizer] = []
    for direction: UISwipeGestureRecognizer.Direction in [.up, .down, .left, .right] {
      let swipe = UISwipeGestureRecognizer(target: self, action: #selector(threeFingerSwipe))
      swipe.numberOfTouchesRequired = 3
      swipe.direction = direction
      swipe.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
      addGestureRecognizer(swipe)
      swipes.append(swipe)
    }
    // Multi-finger gestures must never delay a completed single tap.
    for gesture in ([pinch, pan, menu, secondary, magnify] + swipes) as [UIGestureRecognizer] {
      gesture.delaysTouchesBegan = false
      gesture.delaysTouchesEnded = false
    }
    if client.control { configureText() }
    NotificationCenter.default.addObserver(
      self, selector: #selector(accessoryChanged), name: .GCKeyboardDidConnect, object: nil)
    NotificationCenter.default.addObserver(
      self, selector: #selector(accessoryChanged), name: .GCKeyboardDidDisconnect, object: nil)
    NotificationCenter.default.addObserver(
      self, selector: #selector(accessoryChanged), name: .GCMouseDidDisconnect, object: nil)
    NotificationCenter.default.addObserver(
      self, selector: #selector(windowLostKey(_:)), name: UIWindow.didResignKeyNotification,
      object: nil)
  }
  required init?(coder: NSCoder) { fatalError() }
  override var canBecomeFirstResponder: Bool { true }
  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window == nil { cancelLocal() } else if client.control && live { becomeFirstResponder() }
  }
  var live: Bool {
    client.stream == id && client.presented && client.markup == nil && !client.menu
      && window?.isKeyWindow == true
  }
  @objc private func windowLostKey(_ notification: Notification) {
    guard let lost = notification.object as? UIWindow, lost === window else { return }
    lostFocus()
  }
  @objc func lostFocus() { if client.stream == id { client.release() } }
  @objc func accessoryChanged() {
    lostFocus()
    if live && client.control { becomeFirstResponder() }
  }
  func cancelLocal() {
    contact.isHidden = true
    motion?.invalidate()
    motion = nil
    touch = nil
    pairStart.removeAll()
    autoOffer = nil
    held = false
    drawing = false
    keys.reset()
    repeatTimer?.invalidate()
    repeatTimer = nil
    tracking = false
    movedPointer = false
    panel?.removeFromSuperview()
    panel = nil
    pointer.isHidden = true
    keyboardButtonTask?.cancel()
    keyboardButton.isHidden = true
    finishEditor()
  }
  func sync() {
    if let stream = client.stream, stream != id {
      id = stream
      #if !targetEnvironment(simulator)
        renderer.configureColor(wide: client.display?.wideColor == true)
        renderer.profile = client.display?.profile ?? .automatic
      #endif
    }
    guard client.stream == id else { return }
    if mode != client.mode {
      mode = client.mode
      resetMap()
    }
    if mode == .focus, touch == nil, !pinching, editing == nil, client.context.frame != focusedFrame
    {
      resetMap()
      if trackpad { showCursor() }
    }
    if windowToken != client.context.window {
      panel?.removeFromSuperview()
      panel = nil
      windowToken = client.context.window
    }
    if field != client.context.field {
      if editing != nil { finishEditor() }
      keyboardButton.isHidden = true
      field = client.context.field
    }
    if active != live {
      active = live
      if live && client.control {
        becomeFirstResponder()
        if trackpad { showCursor() }
      }
    }
    if !trackpad { cursor = nil }
    if editing != nil { setNeedsLayout() }
    if request != client.keyboardRequest {
      request = client.keyboardRequest
      let scribble = client.requestDraft
      DispatchQueue.main.async { [weak self] in
        guard let self, self.editing == nil else { return }
        self.beginEntry(draft: scribble)
      }
    }
    if let date = autoOffer, (0.06...1).contains(Date().timeIntervalSince(date)), touch == nil,
      let fieldBox = client.context.editable, fieldBox.contains(origin),
      GCKeyboard.coalesced == nil, editing == nil, live
    {
      autoOffer = nil
      if client.controls.autoKeyboard != false, client.context.field != nil, !client.context.secure
      {
        openEditor()
      } else {
        offerKeyboard()
      }
    }
  }
  override func layoutSubviews() {
    super.layoutSubviews()
    guard !bounds.isEmpty else { return }
    if renderer.bounds.size != bounds.size {
      renderer.transform = .identity
      if held { client.release() }
      renderer.frame = bounds
      resetMap()
      if live && trackpad { showCursor() }
    }
    layoutEditor()
  }
  private var focusedFrame: CGRect?
  private func resetMap() {
    guard !bounds.isEmpty else { return }
    focusedFrame = client.context.frame
    map = Mapping(
      screen: screen, viewport: bounds, mode: mode,
      focus: client.context.frame?.insetBy(dx: -12, dy: -12))
  }
  private func showCursor() {
    guard let mapping = map, trackpad else { return }
    let candidate = cursor ?? mapping.visibleCenter
    let next =
      mapping.viewport.contains(mapping.cursorLocation(candidate))
      ? candidate : mapping.visibleCenter
    cursor = next
    pointer.center = mapping.cursorLocation(next)
    pointer.isHidden = false
  }
  private func move(_ p: CGPoint) {
    guard live, editing == nil, panel == nil, let q = map?.remote(p) else { return }
    client.send(.pointer(q, .move, right: right, count: clicks))
  }
  private func updateRemoteCursor(_ pos: CGPoint, style: CursorStyle) {
    remoteCursorPoint = pos
    guard let mapping = map, style != .hidden, !trackpad else {
      remoteCursor.isHidden = true
      return
    }
    if style != remoteCursorStyle || remoteCursor.image == nil {
      remoteCursorStyle = style
      let symbol: String
      switch style {
      case .arrow, .hidden: symbol = "cursorarrow"
      case .iBeam: symbol = "character.cursor.ibeam"
      case .pointingHand: symbol = "hand.point.up.left.fill"
      case .openHand: symbol = "hand.raised.fill"
      case .closedHand: symbol = "hand.grab.fill"
      case .crosshair: symbol = "plus"
      case .resizeLeftRight: symbol = "arrow.left.and.right"
      case .resizeUpDown: symbol = "arrow.up.and.down"
      case .notAllowed: symbol = "nosign"
      }
      let cfg = UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
      remoteCursor.image = UIImage(systemName: symbol, withConfiguration: cfg)
      remoteCursor.frame.size = CGSize(width: 22, height: 22)
    }
    let local = mapping.cursorLocation(pos)
    guard mapping.viewport.contains(local) else {
      remoteCursor.isHidden = true
      return
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    remoteCursor.center = CGPoint(x: local.x + (style == .arrow ? 6 : 0), y: local.y + (style == .arrow ? 8 : 0))
    remoteCursor.isHidden = false
    CATransaction.commit()
  }
  @objc func threeFingerSwipe(_ g: UISwipeGestureRecognizer) {
    guard live, client.control, editing == nil, panel == nil,
      client.display?.gestures == true
    else { return }
    let action: GestureAction
    switch g.direction {
    case .up: action = .missionControl
    case .down: action = .appExpose
    case .left: action = .spaceRight
    case .right: action = .spaceLeft
    default: return
    }
    hapticLight.impactOccurred()
    client.send(.gesture(action))
  }
  @objc func hovered(_ g: UIHoverGestureRecognizer) {
    guard live, editing == nil else { return }
    let p = g.location(in: self)
    let ended = g.state == .ended || g.state == .cancelled || map?.remote(p) == nil
    if ended && trackpad {
      showCursor()
      return
    }
    pointer.isHidden = ended
    pointer.center = p
    if !pointer.isHidden, touch == nil {
      if trackpad { cursor = map?.remote(p) }
      move(p)
    }
  }
  @objc func mouseMoved(_ g: UIHoverGestureRecognizer) {
    if touch == nil {
      if trackpad { cursor = map?.remote(g.location(in: self)) }
      pointer.isHidden = true
      move(g.location(in: self))
    }
  }
  @objc func heldMenu(_ g: UILongPressGestureRecognizer) {
    if live, g.state == .began { client.showMenu() }
  }
  @objc func fit() {
    mode = .fit
    client.mode = .fit
    resetMap()
    if trackpad { showCursor() }
  }
  @objc func secondaryTap(_ g: UITapGestureRecognizer) {
    guard live, client.control, editing == nil, !pinching, g.state == .ended,
      let p = trackpad ? cursor : map?.remote(g.location(in: self))
    else { return }
    hapticMedium.impactOccurred()
    tapAt(p, right: true, count: 1)
    feedback(p)
    if trackpad { showCursor() }
  }
  private func tapAt(_ point: CGPoint, right: Bool, count: Int) {
    if client.display?.lowLatency == true {
      client.send(.tap(point, right: right, count: count))
    } else {
      client.send(.pointer(point, .down, right: right, count: count))
      client.send(.pointer(point, .up, right: right, count: count))
    }
  }
  private func feedback(_ point: CGPoint) {
    guard let local = map?.cursorLocation(point) else { return }
    let ring = UIView(frame: CGRect(x: 0, y: 0, width: 32, height: 32))
    ring.center = local
    ring.isUserInteractionEnabled = false
    ring.layer.cornerRadius = 16
    ring.layer.borderWidth = 2
    ring.layer.borderColor = UIColor.white.cgColor
    ring.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.34)
    addSubview(ring)
    UIView.animate(withDuration: 0.20, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
      if !UIAccessibility.isReduceMotionEnabled { ring.transform = .init(scaleX: 1.42, y: 1.42) }
      ring.alpha = 0
    } completion: { _ in
      ring.removeFromSuperview()
    }
  }
  @objc func magnified(_ g: UITapGestureRecognizer) {
    guard live, editing == nil, panel == nil else { return }
    if map?.canPan == true {
      fit()
      return
    }
    let p = g.location(in: self)
    map?.zoom(2.5, from: p, to: CGPoint(x: bounds.midX, y: bounds.midY))
    if trackpad { showCursor() }
  }
  func gestureRecognizer(
    _ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
  ) -> Bool {
    (g is UIPinchGestureRecognizer && other is UIPanGestureRecognizer)
      || (other is UIPinchGestureRecognizer && g is UIPanGestureRecognizer)
  }
  @objc func pinched(_ g: UIPinchGestureRecognizer) {
    guard live, editing == nil, panel == nil else { return }
    let p = g.location(in: self)
    pinching = g.state == .began || g.state == .changed
    if pinching { pinchSession = true }
    if g.state == .changed {
      map?.zoom(g.scale, from: p, to: p)
      if trackpad { showCursor() }
      g.scale = 1
    }
  }
  @objc func panned(_ g: UIPanGestureRecognizer) {
    guard live, editing == nil, panel == nil else { return }
    let p = g.location(in: self)
    if g.state == .began {
      let travel = g.translation(in: self)
      anchor = CGPoint(x: p.x - travel.x, y: p.y - travel.y)
      let deltas = pairStart.map { touch, start in
        let point = touch.location(in: self)
        return CGPoint(x: point.x - start.x, y: point.y - start.y)
      }
      pinchSession = pinching || (deltas.count == 2 && TwoFingerIntent.zoom(deltas[0], deltas[1]))
      pairStart.removeAll()
      panScroll = client.control && (trackpad || map?.canPan == false)
      if trackpad { showCursor() }
      if let target = trackpad ? cursor : map?.remote(anchor) {
        wheel = target
      } else {
        panScroll = false
      }
      impulse.begin(at: CACurrentMediaTime() - 1.0 / 60)
    }
    if g.state == .began || g.state == .changed {
      if panScroll && !pinchSession {
        if live && editing == nil && panel == nil {
          scroll(delta: CGPoint(x: p.x - anchor.x, y: p.y - anchor.y), at: CACurrentMediaTime())
        }
      } else if !trackpad {
        map?.zoom(1, from: anchor, to: p)
      }
      anchor = p
    }
    if g.state == .ended && panScroll && !pinchSession { beginCoast(at: CACurrentMediaTime()) }
  }
  @objc func scrolled(_ g: UIPanGestureRecognizer) {
    guard live, editing == nil, panel == nil else { return }
    let delta = g.translation(in: self)
    g.setTranslation(.zero, in: self)
    if let p = map?.remote(g.location(in: self)) {
      client.send(.scroll(p, scrollDirection * delta.x, scrollDirection * delta.y))
    }
  }
  private func pencilAction(_ action: UIPencilPreferredAction, key: String) {
    guard live, action != .ignore, action != .runSystemShortcut,
      UserDefaults.standard.object(forKey: "pencilMenu") as? Bool != false
    else { return }
    let custom = PencilAction(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .system
    switch custom {
    case .none: return
    case .menu:
      client.showMenu()
      return
    case .markup:
      client.release()
      client.markup = renderer.freeze()
      return
    case .fit:
      client.release()
      fit()
      return
    case .zoom:
      let center = CGPoint(x: bounds.midX, y: bounds.midY)
      let target = pointer.isHidden ? center : pointer.center
      client.release()
      map?.zoom(2.5, from: target, to: center)
      if trackpad { showCursor() }
      return
    case .system: break
    }
    if action == .showContextualPalette {
      client.showMenu()
    } else if action == .switchPrevious || action == .switchEraser || action == .showColorPalette
      || action == .showInkAttributes
    {
      client.release()
      client.markup = renderer.freeze()
    }
  }
  func pencilInteraction(
    _ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze
  ) {
    if squeeze.phase == .ended {
      pencilAction(UIPencilInteraction.preferredSqueezeAction, key: "squeeze")
    }
  }
  func pencilInteraction(
    _ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap
  ) { pencilAction(UIPencilInteraction.preferredTapAction, key: "doubleTap") }
  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
    guard live, let t = touches.first, t.view === self else { return }
    if let panel {
      panel.removeFromSuperview()
      self.panel = nil
      return
    }
    let wasDrafting = editing != nil && (draft || editor.markedTextRange != nil)
    let offset = renderer.transform.ty
    if editing != nil {
      if wasDrafting {
        if draft && editor.text.isEmpty { finishEditor() }
        return
      }
      flushText()
      finishEditor()
    }
    keyboardButton.isHidden = true
    autoOffer = nil
    cancelledCoast = motion != nil
    motion?.invalidate()
    motion = nil
    if touch?.type == .pencil && t.type == .direct { return }
    // If a palm rested first and Apple Pencil touches down, promote the Pencil.
    if touch?.type == .direct && t.type == .pencil {
      client.release()
      touch = nil
    }
    pairStart.removeAll()
    if touch != nil || touches.count > 1 {
      for finger in event?.allTouches ?? touches
      where finger.view === self && finger.type == .direct {
        pairStart[finger] = finger.location(in: self)
      }
      client.release()
      return
    }
    start = t.preciseLocation(in: self)
    last = start
    startTime = t.timestamp
    tracking = trackpad && t.type == .direct
    movedPointer = false
    if tracking { showCursor() }
    let onImage = CGPoint(x: start.x, y: start.y - offset)
    guard let p = tracking ? cursor : map?.remote(onImage) else { return }
    origin = p
    touch = t
    clicks = min(2, max(1, t.tapCount))
    scrolling = false
    held = false
    right = event?.buttonMask.contains(.secondary) == true
    title = nil
    resize = false
    impulse.begin(at: t.timestamp)
    drawing =
      t.type == .pencil && client.controls.pencilPressure == true && client.display?.stylus == true
    if drawing {
      held = true
      sendPen(t, .down)
      return
    }
    if t.type != .direct {
      press()
      return
    }
    if tracking { return }
    if client.control || client.pressControls {
      contact.center = start
      contact.isHidden = false
    }
    if let r = client.context.frame, let id = client.context.window {
      if r.contains(p), p.y - r.minY < 32 { title = id }
      resize = r.insetBy(dx: -6, dy: -6).contains(p) && !r.insetBy(dx: 6, dy: 6).contains(p)
    }
  }
  private func sendPen(_ t: UITouch, _ phase: ButtonPhase) {
    let p = t.preciseLocation(in: self)
    let sample = PenSample(
      force: Double(t.force), maximum: max(1, Double(t.maximumPossibleForce)),
      altitude: Double(t.altitudeAngle), azimuth: Double(t.azimuthAngle(in: self)),
      roll: Double(t.rollAngle))
    guard let sample else {
      client.release()
      return
    }
    if let remote = map?.remote(p) {
      last = p
      client.send(.pen(remote, phase, sample))
    } else if phase == .up {
      client.send(.pen(map?.remote(last) ?? origin, phase, sample))
    }
  }
  private func press() {
    held = true
    if touch?.type == .direct { hapticLight.impactOccurred() }
    client.send(.pointer(origin, .down, right: right, count: clicks))
  }
  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
    guard live, let t = touch, touches.contains(t) else { return }
    let p = t.preciseLocation(in: self)
    if t.type == .pencil {
      pointer.center = p
      pointer.isHidden = false
      if drawing {
        let samples = event?.coalescedTouches(for: t) ?? [t]
        for sample in samples.suffix(6) where drawing { sendPen(sample, .move) }
        return
      }
    }
    if tracking {
      if !movedPointer {
        guard hypot(p.x - start.x, p.y - start.y) > 4 else { return }
        movedPointer = true
        if t.timestamp - startTime >= client.controls.delay || clicks > 1 { press() }
      }
      let gain = CGFloat(client.controls.gain)
      let delta = CGPoint(x: (p.x - last.x) * gain, y: (p.y - last.y) * gain)
      if let next = map?.track(cursor, by: delta) {
        cursor = next
        showCursor()
        client.send(.pointer(next, .move, right: false, count: clicks))
      }
      last = p
      return
    }
    if !held && !scrolling {
      switch FingerMotion.resolve(
        distance: hypot(p.x - start.x, p.y - start.y),
        elapsed: t.timestamp - startTime, delay: client.controls.delay,
        handle: title != nil || resize, clicks: clicks)
      {
      case .pending: return
      case .drag: press()
      case .scroll: scrolling = true
      }
    }
    // Follow the finger locally before the next Mac frame arrives.
    contact.isHidden = !held || t.type != .direct || !client.control
    if held {
      contact.center = p
      move(p)
    } else {
      let dx = p.x - last.x
      let dy = p.y - last.y
      wheel = origin
      scroll(delta: CGPoint(x: dx, y: dy), at: t.timestamp)
    }
    last = p
  }
  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
    guard live, let t = touch, touches.contains(t) else { return }
    touch = nil
    contact.isHidden = true
    pointer.isHidden = true
    let p = t.preciseLocation(in: self)
    let dt = t.timestamp - startTime
    if cancelledCoast && !held && !scrolling && !movedPointer && dt < 0.32 {
      tracking = false
      if trackpad { showCursor() }
      return
    }
    if client.pressControls, client.display?.window != nil {
      held = false
      if dt < 0.5 && hypot(p.x - start.x, p.y - start.y) < 10 && !scrolling && !right {
        client.pressWindowControl(origin)
      }
      return
    }
    if drawing {
      sendPen(t, .up)
      drawing = false
      held = false
      return
    }
    if tracking {
      tracking = false
      showCursor()
      if !movedPointer {
        right = dt >= 0.45
        if right { clicks = 1 }
        tapAt(cursor ?? origin, right: right, count: clicks)
        feedback(cursor ?? origin)
      }
      if held { client.send(.pointer(cursor ?? origin, .up, right: right, count: clicks)) }
      held = false
      return
    }
    if scrolling {
      beginCoast(at: t.timestamp)
      return
    }
    let tap = !held
    if tap {
      if dt >= 0.5 {
        right = true
        clicks = 1
      } else if client.control, let bar = client.context.menuBar, bar.contains(origin),
        client.context.application != nil
      {
        client.showMenu(commands: true)
        return
      } else if let controls = client.context.controls, let id = client.context.window,
        map?.local(controls).insetBy(dx: -8, dy: -10).contains(start) == true
      {
        showWindow(id)
        return
      } else if let title, clicks == 2 {
        client.send(.window(.zoom, title))
        return
      }
      tapAt(origin, right: right, count: clicks)
      if client.control { feedback(origin) }
    } else {
      let destination = map?.remote(p) ?? map?.remote(last) ?? origin
      client.send(.pointer(destination, .up, right: right, count: clicks))
    }
    held = false
    if let title, dt < 0.38, abs(p.x - start.x) > bounds.width * 0.18,
      abs(p.y - start.y) < abs(p.x - start.x) * 0.55
    {
      client.send(.window(p.x > start.x ? .right : .left, title))
    }
    if tap && client.control && !right && dt < 0.5 {
      autoOffer = Date()
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.sync() }
    }
  }
  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
    if let touch, touches.contains(touch) { client.release() }
  }
  private func scroll(delta: CGPoint, at time: Double) {
    let movement = impulse.move(by: delta, at: time)
    let gain = scrollDirection * min(1.8, screen.width / max(1, map?.image.width ?? screen.width))
    client.send(.scroll(wheel, movement.x * gain, movement.y * gain))
  }
  private func beginCoast(at time: Double) {
    guard live, client.control else { return }
    motion?.invalidate()
    impulse.end(at: time)
    let m = CADisplayLink(target: self, selector: #selector(coast))
    motion = m
    m.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
    m.add(to: .main, forMode: .common)
  }
  @objc func coast() {
    guard live, let delta = impulse.coast(at: CACurrentMediaTime()) else {
      motion?.invalidate()
      motion = nil
      return
    }
    let gain = scrollDirection * min(1.8, screen.width / max(1, map?.image.width ?? screen.width))
    client.send(.scroll(wheel, delta.x * gain, delta.y * gain))
  }
  private func offerKeyboard() {
    guard let r = client.context.caret ?? client.context.editable, let rect = map?.local(r) else {
      return
    }
    keyboardButton.configuration = .prominentGlass()
    keyboardButton.configuration?.image = UIImage(systemName: "keyboard")
    keyboardButton.accessibilityLabel = "Type or Scribble"
    keyboardButton.addTarget(self, action: #selector(openEditor), for: .touchUpInside)
    keyboardButton.frame = CGRect(
      x: max(8, min(rect.maxX, bounds.width - 64)),
      y: max(8, min(rect.maxY + 6, bounds.height - 60)), width: 52, height: 44)
    keyboardButton.isHidden = false
    addSubview(keyboardButton)
    keyboardButtonTask?.cancel()
    let task = DispatchWorkItem { [weak self] in self?.keyboardButton.isHidden = true }
    keyboardButtonTask = task
    DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: task)
  }
  private func showWindow(_ token: UUID) {
    let stack = UIStackView()
    stack.axis = .vertical
    stack.spacing = 3
    stack.distribution = .fillEqually
    for action in WindowAction.allCases {
      let b = UIButton(
        type: .system,
        primaryAction: UIAction(title: action.rawValue.capitalized) { [weak self] _ in
          guard let self, self.client.context.window == token else { return }
          self.panel?.removeFromSuperview()
          self.panel = nil
          self.client.send(.window(action, token))
        })
      b.configuration = .glass()
      b.configuration?.title = action.rawValue.capitalized
      b.tintColor = action == .close ? .systemRed : .label
      stack.addArrangedSubview(b)
    }
    let card = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
    card.frame = CGRect(
      x: max(6, min(start.x - 32, bounds.width - 194)),
      y: max(6, min(start.y + 8, bounds.height - 330)), width: 188, height: 320)
    card.layer.cornerRadius = 24
    card.clipsToBounds = true
    card.contentView.addSubview(stack)
    stack.frame = card.bounds.insetBy(dx: 10, dy: 10)
    panel = card
    addSubview(card)
  }
}
