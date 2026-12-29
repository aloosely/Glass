import GlassCore
import UIKit

// Render only local metadata while the fingers move. The video stays in place.
final class SwitchFeedback: UIView {
  private let pill = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
  private let icon = UIImageView()
  private let title = UILabel()
  private let track = UIView()
  private let fill = UIView()
  private var symbol = ""

  init() {
    super.init(frame: .zero)
    isUserInteractionEnabled = false
    accessibilityElementsHidden = true
    isHidden = true
    pill.clipsToBounds = true
    pill.layer.cornerRadius = 22
    pill.layer.cornerCurve = .continuous
    title.font = .preferredFont(forTextStyle: .headline)
    title.adjustsFontForContentSizeCategory = true
    title.lineBreakMode = .byTruncatingMiddle
    icon.tintColor = .systemBlue
    icon.contentMode = .scaleAspectFit
    track.backgroundColor = .tertiaryLabel
    track.layer.cornerRadius = 1.5
    fill.backgroundColor = .systemBlue
    fill.layer.cornerRadius = 1.5
    addSubview(pill)
    for view in [icon, title, track, fill] { pill.contentView.addSubview(view) }
  }

  required init?(coder: NSCoder) { fatalError() }

  func show(_ name: String, image: String, swipe: WorkspaceSwipe, in area: CGRect) {
    let entering = isHidden
    let changed = title.text != name || area.size != bounds.size
    if image != symbol { symbol = image; icon.image = UIImage(systemName: image) }
    if changed {
      frame = area
      title.text = name
      let width = max(88, min(bounds.width - 32, title.intrinsicContentSize.width + 86))
      let height = max(62, title.font.lineHeight + 39)
      pill.transform = .identity
      pill.frame = CGRect(x: bounds.midX - width / 2, y: max(10, bounds.midY - height / 2),
                          width: width, height: height)
      icon.frame = CGRect(x: 17, y: 10, width: 26, height: height - 28)
      title.frame = CGRect(x: 53, y: 10, width: width - 68, height: height - 28)
      track.frame = CGRect(x: 18, y: height - 14, width: width - 36, height: 3)
    }
    var bar = track.frame
    bar.size.width *= swipe.ready ? 1 : swipe.progress
    fill.frame = bar
    let distance = UIAccessibility.isReduceMotionEnabled ? 0 : 26 * swipe.progress
    let translation: CGPoint
    switch swipe.direction {
    case .left: translation = CGPoint(x: -distance, y: 0)
    case .right: translation = CGPoint(x: distance, y: 0)
    case .up: translation = CGPoint(x: 0, y: -distance)
    case .down: translation = CGPoint(x: 0, y: distance)
    }
    // Keep the finger-to-preview movement unanimated. Only the initial reveal
    // uses a spring, on a separate layer so it cannot lag behind the gesture.
    pill.transform = CGAffineTransform(translationX: translation.x, y: translation.y)
    isHidden = false
    if entering && !UIAccessibility.isReduceMotionEnabled {
      let appear = CASpringAnimation(keyPath: "transform.scale")
      appear.fromValue = 0.94
      appear.toValue = 1
      appear.mass = 1
      appear.stiffness = 540
      appear.damping = 42
      appear.duration = appear.settlingDuration
      layer.add(appear, forKey: "reveal")
    }
  }

  func clear() {
    guard !isHidden else { return }
    layer.removeAnimation(forKey: "reveal")
    isHidden = true
    title.text = nil
  }
}

// All feedback stays on the iPad, above the decoded pixels and outside hit testing.
// Reuse the views during high-rate Pencil events. No frame capture or texture readback.
final class InteractionFeedback: UIView {
  private let focus = UIView()
  private let aim = UIView()
  private let ink = UIView()
  private let caption = UILabel()
  private let hold = CAShapeLayer()
  private var labelTask: DispatchWorkItem?
  private var labelKey: String?
  private var highlighted: FingerTarget?
  private(set) var hovering = false
  var tip: CGPoint { aim.center }
  private(set) var tile: WindowAction?

  init() {
    super.init(frame: .zero)
    autoresizingMask = [.flexibleWidth, .flexibleHeight]
    isUserInteractionEnabled = false
    accessibilityElementsHidden = true
    clipsToBounds = true
    for view in [focus, aim, caption] {
      view.isHidden = true
      view.layer.shadowColor = UIColor.black.cgColor
      view.layer.shadowOpacity = 0.48
      view.layer.shadowRadius = 2
      view.layer.shadowOffset = .zero
      addSubview(view)
    }
    aim.frame.size = CGSize(width: 18, height: 18)
    aim.layer.cornerRadius = 9
    aim.layer.borderColor = UIColor.white.cgColor
    aim.layer.borderWidth = 1.65
    aim.backgroundColor = .black.withAlphaComponent(0.23)
    ink.backgroundColor = .white
    ink.frame = CGRect(x: 7, y: 7, width: 4, height: 4)
    ink.layer.cornerRadius = 2
    aim.addSubview(ink)
    caption.backgroundColor = .black.withAlphaComponent(0.83)
    caption.textColor = .white
    caption.textAlignment = .center
    caption.font = .preferredFont(forTextStyle: .subheadline)
    caption.layer.cornerRadius = 13
    caption.clipsToBounds = true
    hold.fillColor = nil
    hold.strokeColor = UIColor.white.cgColor
    hold.lineWidth = 2.5
    hold.lineCap = .round
    hold.strokeEnd = 0
    layer.addSublayer(hold)
  }

  required init?(coder: NSCoder) { fatalError() }

  func clear() {
    labelTask?.cancel()
    labelTask = nil
    labelKey = nil
    highlighted = nil
    hovering = false
    tile = nil
    focus.isHidden = true
    aim.isHidden = true
    caption.isHidden = true
    hold.removeAllAnimations()
    hold.isHidden = true
  }

  func matchesTarget(at point: CGPoint, context: Context, map: Mapping) -> Bool {
    guard let highlighted else { return map.remote(point) != nil }
    return FingerTarget.precise(point, context: context, map: map) == highlighted
  }

  func beginHold(at point: CGPoint, duration: TimeInterval) {
    guard !UIAccessibility.isReduceMotionEnabled else { return }
    hold.isHidden = false
    hold.path =
      UIBezierPath(
        arcCenter: point, radius: 21, startAngle: -.pi / 2,
        endAngle: .pi * 1.5, clockwise: true
      ).cgPath
    let progress = CABasicAnimation(keyPath: "strokeEnd")
    progress.fromValue = 0
    progress.toValue = 1
    progress.duration = duration - 0.18
    progress.beginTime = CACurrentMediaTime() + 0.18
    progress.fillMode = .forwards
    progress.isRemovedOnCompletion = false
    hold.add(progress, forKey: "press")
  }

  private func outline(_ rect: CGRect, radius: CGFloat, color: UIColor) {
    focus.isHidden = false
    focus.frame = rect
    focus.layer.cornerRadius = radius
    focus.layer.borderWidth = 2
    focus.layer.borderColor = color.cgColor
    focus.backgroundColor = color.withAlphaComponent(0.21)
  }

  private func showLabel(_ text: String, point: CGPoint, delayed: Bool, centered: Bool = false) {
    if labelKey != text {
      labelKey = text
      labelTask?.cancel()
      caption.text = text
      caption.sizeToFit()
      caption.bounds.size = CGSize(
        width: min(caption.bounds.width + 26, max(10, bounds.width - 24)),
        height: max(32, caption.bounds.height + 12))
      caption.isHidden = delayed
      if delayed {
        let task = DispatchWorkItem { [weak self] in
          guard self?.labelKey == text else { return }
          self?.caption.isHidden = false
        }
        labelTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: task)
      }
    }
    let dx = caption.bounds.midX + 10
    let dy = caption.bounds.midY + 10
    let offset = centered ? 0 : point.y < 55 + dy ? 49 : -49
    caption.center = CGPoint(
      x: min(max(point.x, dx), bounds.width - dx),
      y: min(max(point.y + CGFloat(offset), dy), bounds.height - dy))
  }

  func showTarget(
    _ target: FingerTarget?, at point: CGPoint, map: Mapping,
    offset: CGFloat, pencil: Bool, opacity: CGFloat = 1
  ) {
    highlighted = target
    hovering = pencil
    aim.isHidden = !pencil
    aim.center = point
    aim.alpha = opacity
    focus.alpha = opacity
    caption.alpha = opacity
    guard let target else {
      focus.isHidden = true
      labelTask?.cancel()
      labelKey = nil
      caption.isHidden = true
      return
    }
    var label = target.label
    switch target {
    case .button(let b):
      let r = map.local(b.frame).offsetBy(dx: 0, dy: offset)
      let size = max(25, max(r.width, r.height) + 8)
      outline(
        CGRect(x: r.midX - size / 2, y: r.midY - size / 2, width: size, height: size),
        radius: size / 2, color: !b.enabled ? .systemGray : b.action == .close ? .systemRed : .white
      )
      if b.enabled && b.action == .zoom { label = "Zoom · Hold to arrange" }
      if b.enabled && UserDefaults.standard.bool(forKey: "windowPalette") {
        label = "Window controls"
      }
    case .heading(let item):
      let r = map.local(item.frame).offsetBy(dx: 0, dy: offset)
      outline(r.insetBy(dx: -2, dy: -2), radius: 5, color: .white)
    case .ambiguous:
      focus.isHidden = true
    }
    showLabel(label, point: point, delayed: pencil)
  }

  func showTile(_ action: WindowAction?, rect: CGRect?) {
    guard tile != action else { return }
    clear()
    guard let action, let rect, !rect.isEmpty else { return }
    tile = action
    focus.alpha = 1
    caption.alpha = 1
    outline(rect.insetBy(dx: 5, dy: 5), radius: 16, color: .white)
    focus.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.24)
    showLabel(
      action.label, point: CGPoint(x: rect.midX, y: rect.midY), delayed: false, centered: true)
  }
}
