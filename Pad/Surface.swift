import GameController
import GlassCore
import UIKit

final class Surface: UIView, UIGestureRecognizerDelegate, UIPencilInteractionDelegate {
  let renderer = Renderer()
  let client: Client
  var id: UUID
  let screen: CGRect
  var map: Mapping? {
    didSet {
      renderer.mapping = map
      if let point = remoteCursorPoint { updateRemoteCursor(point, style: remoteCursorStyle) }
    }
  }
  var mode: Mode = .fit
  private let preview = InteractionFeedback()
  private let switchFeedback = SwitchFeedback()
  private var swipeStart: WorkspaceDestination?
  private var swipeChoice: WorkspaceDestination?
  private var swipeDirection: WorkspaceSwipe.Direction?
  private var swipeTracking = WorkspaceSwipe.Tracking()
  private var swipeInFlight = false
  private var swipeReady = false
  private var multiPan = UIPanGestureRecognizer()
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
  private var fingerTarget: FingerTarget?
  private var fingerWindow: UUID?
  private var holdLayout: DispatchWorkItem?
  private var field: UUID?
  private var fitRequest = 0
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
    fitRequest = client.fitRequest
    super.init(frame: .zero)
    isMultipleTouchEnabled = true
    backgroundColor = .black
    addSubview(renderer)
    #if !targetEnvironment(simulator)
      renderer.timing = client.timing
      renderer.configureColor(wide: client.display?.wideColor == true)
      renderer.profile = client.display?.profile ?? .automatic
      renderer.visible = { [weak self] stream, n, lag in
        guard let self else { return }
        self.client.didPresent(stream, n, lag: lag)
      }
    #endif
    renderer.drawn = { [weak self] stream, n in
      guard let self else { return }
      self.client.didDraw(stream, n)
    }
    client.paint = { [weak self] in self?.renderer.update($0, $1, $2) }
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
    preview.frame = bounds
    addSubview(preview)
    addSubview(switchFeedback)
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
    magnify.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
    addGestureRecognizer(magnify)
    multiPan.addTarget(self, action: #selector(threeFingerSwipe))
    multiPan.minimumNumberOfTouches = 3
    multiPan.maximumNumberOfTouches = 3
    multiPan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
    multiPan.delegate = self
    addGestureRecognizer(multiPan)
    // Multi-finger gestures must never delay a completed single tap.
    for gesture in [pinch, pan, menu, secondary, magnify, multiPan] as [UIGestureRecognizer] {
      gesture.delaysTouchesBegan = false
      gesture.delaysTouchesEnded = false
      gesture.delegate = self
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
    endSwipe()
    pinching = false
    panScroll = false
    pinchSession = false
    scrolling = false
    preview.clear()
    title = nil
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
    holdLayout?.cancel()
    holdLayout = nil
    fingerTarget = nil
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
    if mode != client.mode || fitRequest != client.fitRequest {
      fitRequest = client.fitRequest
      mode = client.mode
      resetMap()
    }
    if mode == .focus, touch == nil, !pinching, editing == nil, client.context.frame != focusedFrame
    {
      resetMap()
      if trackpad { showCursor() }
    }
    if client.context.secure || !live || title != nil && title != client.context.window {
      endSwipe()
      finishHover()
      preview.clear()
    } else if preview.hovering, let map {
      let tip = preview.tip
      let offset = renderer.transform.ty
      let local = CGPoint(x: tip.x, y: tip.y - offset)
      // A window can move under a stationary Pencil. Never keep a stale label.
      if !preview.matchesTarget(at: local, context: client.context, map: map) { finishHover() }
    }
    if field != client.context.field {
      if editing != nil { finishEditor() }
      keyboardButton.isHidden = true
      field = client.context.field
    }
    if active != live {
      active = live
      if live && client.control {
        if let point = remoteCursorPoint { updateRemoteCursor(point, style: remoteCursorStyle) }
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
    preview.frame = bounds
    if renderer.bounds.size != bounds.size {
      renderer.transform = .identity
      if touch != nil || swipeInFlight || held || fingerTarget != nil { client.release() }
      preview.clear()
      renderer.frame = bounds
      // Opening the sidebar or resizing Glass should not send a manually
      // zoomed document back to Fit. Keep the same Mac point under the center.
      if manualZoom, let previous = map, previous.canPan,
         previous.screen == screen, !previous.viewport.isEmpty {
        let fit = Mapping(screen: screen, viewport: previous.viewport)
        var resized = Mapping(screen: screen, viewport: bounds)
        let zoom = previous.image.width / max(1, fit.image.width)
        resized.zoom(zoom, from: resized.cursorLocation(previous.visibleCenter),
                     to: CGPoint(x: bounds.midX, y: bounds.midY))
        map = resized
      } else {
        resetMap()
      }
      if live && trackpad { showCursor() }
    }
    layoutEditor()
  }
  private var focusedFrame: CGRect?
  private var manualZoom = false
  private func resetMap() {
    guard !bounds.isEmpty else { return }
    manualZoom = false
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
    guard live, editing == nil, let q = map?.remote(p) else { return }
    client.send(.pointer(q, .move, right: right, count: clicks))
  }
  private func updateRemoteCursor(_ pos: CGPoint, style: CursorStyle) {
    remoteCursorPoint = style == .hidden ? nil : pos
    guard let mapping = map, style != .hidden, !trackpad, !preview.hovering,
      touch?.type != .pencil else {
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
  override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
    if gesture === multiPan {
      return live && editing == nil && client.control && !client.context.secure &&
        !pinching && !drawing && touch?.type != .pencil && client.swipeMode != .off
    }
    if gesture is UIPinchGestureRecognizer && multiPan.numberOfTouches >= 3 { return false }
    return super.gestureRecognizerShouldBegin(gesture)
  }

  func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive contact: UITouch) -> Bool {
    // A palm beside a Pencil stroke must not trigger a second gesture.
    contact.view === self && touch?.type != .pencil && !drawing
  }

  private func endSwipe() {
    swipeInFlight = false
    swipeStart = nil
    swipeChoice = nil
    swipeDirection = nil
    swipeTracking = .init()
    swipeReady = false
    switchFeedback.clear()
  }

  @objc private func threeFingerSwipe(_ gesture: UIPanGestureRecognizer) {
    let ended = gesture.state == .ended
    guard live, client.control, editing == nil, !client.context.secure, !pinching, !drawing,
          gesture.state == .began || gesture.state == .changed || ended,
          client.swipeMode != .off else { endSwipe(); return }
    if gesture.state == .began {
      endSwipe()
      swipeStart = client.history.current
      swipeInFlight = true
    }
    guard swipeInFlight, swipeStart == client.history.current else { endSwipe(); return }
    defer { if ended { endSwipe() } }
    guard let swipe = swipeTracking.update(travel: gesture.translation(in: self),
                                          velocity: gesture.velocity(in: self)) else {
      swipeReady = false
      switchFeedback.clear()
      return
    }
    let label, icon: String
    let perform: () -> Void
    if client.swipeMode == .spaces {
      let action: GestureAction
      switch swipe.direction {
      case .up: action = .missionControl; label = "Mission Control"; icon = "macwindow.on.rectangle"
      case .down: action = .appExpose; label = "App windows"; icon = "square.grid.2x2"
      case .left: action = .spaceRight; label = "Next Space"; icon = "arrow.right"
      case .right: action = .spaceLeft; label = "Previous Space"; icon = "arrow.left"
      }
      perform = { [client] in _ = client.send(.gesture(action)) }
    } else {
      guard client.workspaceAvailable else { endSwipe(); return }
      switch swipe.direction {
      case .left, .right:
        let forward = swipe.direction == .left
        if swipeDirection != swipe.direction {
          swipeChoice = client.history.neighbor(forward: forward)
        }
        guard let destination = swipeChoice, let name = destination.label(in: client.workspaceItems)
        else { switchFeedback.clear(); return }
        label = name
        if case .pair = destination { icon = "rectangle.split.2x1" }
        else { icon = forward ? "arrow.left" : "arrow.right" }
        perform = { [client] in client.open(destination) }
      case .up:
        label = "Window overview"; icon = "square.grid.2x2"
        perform = { [client] in client.showOverlay(.overview(nil)) }
      case .down:
        let canPair = client.canPairWindows
        let current = canPair ? client.workspaceItems.first { $0.active && $0.canPair } : nil
        label = current.map { "Pair with \($0.label)" } ?? (canPair ? "Pair windows" : "Quick search")
        icon = canPair ? "rectangle.split.2x1" : "magnifyingglass"
        perform = { [client] in client.showOverlay(canPair ? .pairing : .find, startingWith: current) }
      }
    }
    if swipe.ready && (!swipeReady || swipeDirection != swipe.direction) { hapticLight.impactOccurred() }
    swipeDirection = swipe.direction
    swipeReady = swipe.ready
    if ended {
      if swipe.ready { perform() }
    } else {
      switchFeedback.show(label, image: icon, swipe: swipe, in: bounds)
    }
  }
  private func finishHover() {
    guard preview.hovering else { return }
    preview.clear()
    guard live, touch == nil else { return }
    if trackpad { showCursor() }
    else if let point = remoteCursorPoint { updateRemoteCursor(point, style: remoteCursorStyle) }
  }
  @objc func hovered(_ g: UIHoverGestureRecognizer) {
    guard live, editing == nil, touch == nil, !pinching,
      g.state == .began || g.state == .changed, let map else { finishHover(); return }
    let local = g.location(in: self)
    let offset = renderer.transform.ty
    guard let hover = PencilPreview(
      point: CGPoint(x: local.x, y: local.y - offset), height: g.zOffset,
      map: map, context: client.context, mode: client.controls.hoverMode ?? .pointer,
      control: client.control, drawing: client.controls.pencilPressure == true && client.display?.stylus == true,
      toolPreviews: UIPencilInteraction.prefersHoverToolPreview
    ) else { finishHover(); return }
    pointer.isHidden = true
    remoteCursor.isHidden = true
    preview.showTarget(hover.target, at: local, map: map, offset: offset, pencil: true, opacity: hover.opacity)
    if hover.sendsMotion {
      if trackpad { cursor = hover.remote }
      client.send(.pointer(hover.remote, .move, right: false, count: 1))
    }
  }
  @objc func mouseMoved(_ g: UIHoverGestureRecognizer) {
    if touch == nil {
      finishHover()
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
    guard live, editing == nil else { return }
    switch client.threeFingerTap {
    case .off: return
    case .keyboard:
      client.openKeyboard(draft: false)
      return
    case .search: client.showOverlay(.find); return
    case .overview: client.showOverlay(.overview(nil)); return
    case .back: client.switchBack(); return
    case .settings:
      client.showMenu()
      return
    case .zoom: break
    }
    if map?.canPan == true {
      fit()
      return
    }
    let p = g.location(in: self)
    map?.zoom(2.5, from: p, to: CGPoint(x: bounds.midX, y: bounds.midY))
    manualZoom = true
    if trackpad { showCursor() }
  }
  func gestureRecognizer(
    _ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
  ) -> Bool {
    guard g !== multiPan, other !== multiPan else { return false }
    return (g is UIPinchGestureRecognizer && other is UIPanGestureRecognizer)
      || (other is UIPinchGestureRecognizer && g is UIPanGestureRecognizer)
  }
  @objc func pinched(_ g: UIPinchGestureRecognizer) {
    guard live, editing == nil, !swipeInFlight else { pinching = false; return }
    let p = g.location(in: self)
    pinching = g.state == .began || g.state == .changed
    if pinching { pinchSession = true }
    if g.state == .changed {
      map?.zoom(g.scale, from: p, to: p)
      manualZoom = map?.canPan == true
      if trackpad { showCursor() }
      g.scale = 1
    }
  }
  @objc func panned(_ g: UIPanGestureRecognizer) {
    guard live, editing == nil, !swipeInFlight else { return }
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
        if live && editing == nil {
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
    guard live, editing == nil else { return }
    let delta = g.translation(in: self)
    g.setTranslation(.zero, in: self)
    if let p = map?.remote(g.location(in: self)) {
      client.send(.scroll(p, scrollDirection * delta.x, scrollDirection * delta.y))
    }
  }
  private func pencilAction(_ action: UIPencilPreferredAction, key: String, pose: UIPencilHoverPose?) {
    guard live, touch == nil, !pinching, editing == nil,
      action != .ignore, action != .runSystemShortcut,
      UserDefaults.standard.object(forKey: "pencilMenu") as? Bool != false
    else { return }
    let custom = PencilAction(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .system
    let tip = pose.map { $0.location }.flatMap { bounds.contains($0) ? $0 : nil } ?? (preview.hovering ? preview.tip : nil)
    switch custom {
    case .search: client.showOverlay(.find); return
    case .overview: client.showOverlay(.overview(nil)); return
    case .back: client.switchBack(); return
    case .arrange:
      if let token = client.context.window {
        client.showOverlay(.arrange(token, tip ?? .zero, false))
      }
      return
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
      let target = tip ?? (pointer.isHidden ? center : pointer.center)
      client.release()
      map?.zoom(2.5, from: target, to: center)
      manualZoom = true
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
      pencilAction(UIPencilInteraction.preferredSqueezeAction, key: "squeeze", pose: squeeze.hoverPose)
    }
  }
  func pencilInteraction(
    _ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap
  ) { pencilAction(UIPencilInteraction.preferredTapAction, key: "doubleTap", pose: tap.hoverPose) }
  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
    guard live, let t = touches.first(where: { $0.type == .pencil }) ?? touches.first,
      t.view === self else { return }
    if touch?.type == .pencil && t.type == .direct { return }
    finishHover()
    preview.clear()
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
    // If a palm rested first and Apple Pencil touches down, promote the Pencil.
    if touch?.type == .direct && t.type == .pencil {
      client.release()
      touch = nil
    }
    pairStart.removeAll()
    let fingers = (event?.allTouches ?? touches).filter {
      $0.view === self && $0.type == .direct && $0.phase != .ended && $0.phase != .cancelled
    }
    if touch != nil || (t.type == .direct && fingers.count > 1) {
      client.release()
      for finger in fingers {
        pairStart[finger] = finger.location(in: self)
      }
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
    fingerTarget = nil
    fingerWindow = client.context.window
    if t.type == .pencil {
      pointer.isHidden = true
      remoteCursor.isHidden = true
    }
    if drawing {
      held = true
      sendPen(t, .down)
      return
    }
    if tracking { return }
    if let map, client.control, !right, t.type == .direct || t.type == .pencil {
      fingerTarget = t.type == .pencil
        ? FingerTarget.precise(onImage, context: client.context, map: map)
        : FingerTarget.resolve(onImage, context: client.context, map: map)
      if let target = fingerTarget {
        preview.showTarget(target, at: start, map: map, offset: offset, pencil: false)
      }
      if case .button(let button) = fingerTarget, button.action == .zoom, button.enabled,
        let token = fingerWindow {
        let hold = DispatchWorkItem { [weak self] in
          guard let self, self.live, self.touch != nil, !self.held, !self.scrolling,
            self.client.context.window == token, self.client.context.buttons?.contains(button) == true
          else { return }
          self.hapticLight.impactOccurred()
          self.client.showOverlay(.arrange(token, self.start, false))
        }
        holdLayout = hold
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.48, execute: hold)
      }
    }
    if t.type != .direct {
      if fingerTarget == nil { press() }
      return
    }
    if (client.control || client.pressControls) && fingerTarget == nil {
      if client.control && !cancelledCoast { preview.beginHold(at: start, duration: 0.5) }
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
    if t.type == .pencil && fingerTarget == nil {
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
    if let target = fingerTarget, !held, !scrolling {
      if !stillOnTarget(target, at: p) { client.release() }
      return
    }
    if !held && !scrolling {
      switch FingerMotion.resolve(
        distance: hypot(p.x - start.x, p.y - start.y),
        elapsed: t.timestamp - startTime, delay: client.controls.delay,
        handle: title != nil || resize, clicks: clicks,
        dragWithOneFinger: client.controls.dragWithOneFinger == true)
      {
      case .pending: return
      case .drag:
        preview.clear()
        press()
      case .scroll:
        preview.clear()
        scrolling = true
      }
    }
    // Follow the finger locally before the next Mac frame arrives.
    contact.isHidden = !held || t.type != .direct || !client.control
    if held {
      contact.center = p
      updateTile(at: p)
      move(p)
    } else {
      let dx = p.x - last.x
      let dy = p.y - last.y
      wheel = origin
      scroll(delta: CGPoint(x: dx, y: dy), at: t.timestamp)
    }
    last = p
  }
  private func stillOnTarget(_ target: FingerTarget, at point: CGPoint) -> Bool {
    guard let map, fingerWindow == client.context.window, !client.context.secure else { return false }
    let offset = renderer.transform.ty
    return target.matchesRelease(
      from: CGPoint(x: start.x, y: start.y - offset),
      to: CGPoint(x: point.x, y: point.y - offset),
      context: client.context, map: map)
  }

  private func updateTile(at point: CGPoint) {
    guard let title, title == client.context.window, client.control, !client.context.secure,
      !right, !resize, !trackpad, client.controls.edgeTiling != false,
      let area = client.display?.tilingArea, let map else {
      if preview.tile != nil { preview.clear() }
      return
    }
    let action = EdgeTile.candidate(start: start, point: point, map: map, previous: preview.tile)
    guard action != preview.tile else { return }
    let rect = action?.target(in: area, current: client.context.frame ?? area)
      .map { map.local($0).intersection(bounds) }
    preview.showTile(action, rect: rect)
    if action != nil { hapticLight.impactOccurred() }
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
    guard live, let t = touch, touches.contains(t) else { return }
    let tile = preview.tile
    preview.clear()
    touch = nil
    if t.type == .pencil, let point = remoteCursorPoint {
      updateRemoteCursor(point, style: remoteCursorStyle)
    }
    holdLayout?.cancel()
    holdLayout = nil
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
      if let target = fingerTarget, let map, client.control {
        defer { fingerTarget = nil }
        guard stillOnTarget(target, at: p) else { return }
        switch target {
        case .heading(let heading):
          let targets = (client.context.headings ?? []).map {
            ($0, map.local($0.frame).offsetBy(dx: 0, dy: renderer.transform.ty))
          }
          client.showHeading(heading, targets: targets)
        case .button(let button):
          guard button.enabled, let token = fingerWindow else { return }
          if dt >= 0.48 || UserDefaults.standard.bool(forKey: "windowPalette") {
            client.showOverlay(.arrange(token, start, false))
          } else {
            client.performWindow(button.action, token: token, at: start)
          }
        case .ambiguous:
          if let token = fingerWindow { client.showOverlay(.arrange(token, start, false)) }
        }
        return
      }
      if dt >= 0.5 {
        right = true
        clicks = 1
      } else if client.control, client.context.headings == nil,
        client.context.menuBar?.contains(origin) == true, client.context.application != nil {
        client.showMenu(commands: true)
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
    if !tap, let title, let tile, let map,
      EdgeTile.candidate(start: start, point: p, map: map, previous: tile) == tile {
      client.performWindow(tile, token: title)
    } else if let title, client.display?.tilingArea == nil,
      client.controls.edgeTiling != false, dt < 0.38,
      abs(p.x - start.x) > bounds.width * 0.18, abs(p.y - start.y) < abs(p.x - start.x) * 0.55 {
      client.performWindow(p.x > start.x ? .right : .left, token: title)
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
}
