import AppKit
import ApplicationServices
import GlassCore
import ScreenCaptureKit

// Launch destinations are supplied by the Mac. No client paths or arguments.
enum Launchable: String, CaseIterable, Identifiable {
  case safari = "Safari"
  case notes = "Notes"
  case reminders = "Reminders"
  case calendar = "Calendar"
  case preview = "Preview"
  case photos = "Photos"
  var id: String { rawValue }
  var url: URL {
    URL(
      fileURLWithPath: (self == .safari ? "/Applications/" : "/System/Applications/")
        + rawValue + ".app"
    ).resolvingSymlinksInPath()
  }
}

final class MacWorkspace {
  struct Target {
    let running: NSRunningApplication?
    var window: AXUIElement?
    var launch: Launchable?
    var title: String?
    var frame: CGRect?
    var minimized = false
  }
  private var catalog = WorkspaceCatalog<Target>()
  private var groups: [NSRunningApplication: UUID] = [:]
  private var launchGroups: [Launchable: UUID] = [:]
  private var icons = Set<UUID>()
  private var previous: [(WorkspaceItem, Target)] = []
  private var recents: [UUID] = []
  private var loading: UUID?
  private var focusing: UUID?
  private var previews: Task<Void, Never>?
  private let worker = DispatchQueue(label: "glass.workspace", qos: .userInitiated)
  private var now: Double { ProcessInfo.processInfo.systemUptime }
  private var lastList = -1.0

  func reset() {
    previews?.cancel()
    loading = nil
    focusing = nil
    catalog = WorkspaceCatalog()
    previous.removeAll()
    recents.removeAll()
    groups.removeAll()
    launchGroups.removeAll()
    icons.removeAll()
    lastList = -1
  }

  private struct WindowInfo {
    let element: AXUIElement
    let frame: CGRect
    let title: String
    let minimized: Bool
    let pairable: Bool
  }
  // One cross-process AX request per window. An unsupported optional attribute
  // is returned as an error value in its own slot. Never infer a missing frame.
  private static let attributes = [
    kAXPositionAttribute, kAXSizeAttribute, kAXRoleAttribute, kAXTitleAttribute,
    kAXMinimizedAttribute, kAXSubroleAttribute, "AXFullScreen", kAXModalAttribute
  ] as CFArray

  private static func windows(_ ax: AXUIElement, on screen: CGRect, deadline: Double)
    -> [WindowInfo]
  {
    var result: CFArray?
    guard
      AXUIElementCopyAttributeValues(ax, kAXWindowsAttribute as CFString, 0, 40, &result)
        == .success, let windows = result as? [AXUIElement]
    else { return [] }
    var found: [WindowInfo] = []
    for window in windows {
      guard ProcessInfo.processInfo.systemUptime < deadline else { break }
      guard !found.contains(where: { CFEqual($0.element, window) }) else { continue }
      AXUIElementSetMessagingTimeout(window, 0.025)
      var result: CFArray?
      let status = AXUIElementCopyMultipleAttributeValues(window, attributes, [], &result)
      let frame: CGRect, title: String, minimized: Bool, pairable: Bool
      if status == .success, let fields = result as? [AnyObject], fields.count == 8 {
        var point = CGPoint.zero, size = CGSize.zero
        guard fields[2] as? String == kAXWindowRole,
          CFGetTypeID(fields[0]) == AXValueGetTypeID(), CFGetTypeID(fields[1]) == AXValueGetTypeID(),
          AXValueGetValue(fields[0] as! AXValue, .cgPoint, &point),
          AXValueGetValue(fields[1] as! AXValue, .cgSize, &size),
          size.width > 36, size.height > 36 else { continue }
        frame = CGRect(origin: point, size: size)
        title = fields[3] as? String ?? ""
        minimized = fields[4] as? Bool == true
        pairable = fields[4] as? Bool == false && fields[5] as? String == kAXStandardWindowSubrole
          && fields[6] as? Bool != true && fields[7] as? Bool != true
      } else if status == .notImplemented || status == .illegalArgument {
        // Keep switching available with older or custom AX implementations.
        guard let box = window.rect, window.value(kAXRoleAttribute) as? String == kAXWindowRole
        else { continue }
        frame = box
        title = window.value(kAXTitleAttribute) as? String ?? ""
        minimized = window.value(kAXMinimizedAttribute) as? Bool == true
        pairable = false
      } else { continue }
      guard screen.intersects(frame), min(frame.width, frame.height) > 36 else { continue }
      found.append(WindowInfo(element: window, frame: frame, title: title,
                              minimized: minimized, pairable: pairable))
    }
    return found
  }

  func list(
    _ stream: UUID, ticket: UUID, screen: CGRect, windows: Bool, allowed: Set<Launchable>,
    valid: @escaping () -> Bool, send: @escaping (Message) -> Void
  ) {
    guard loading == nil, focusing == nil else { return }
    if now - lastList < 0.25 {
      // A fast switch often finishes during the throttle interval. Keep the refresh.
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) { [weak self] in
        guard let self, valid(), self.now - self.lastList >= 0.25 else { return }
        self.list(
          stream, ticket: ticket, screen: screen, windows: windows, allowed: allowed,
          valid: valid, send: send)
      }
      return
    }
    lastList = now
    loading = ticket
    let front = NSWorkspace.shared.frontmostApplication
    let running = NSWorkspace.shared.runningApplications.filter {
      !$0.isTerminated && $0.activationPolicy == .regular && $0.localizedName != nil
    }.sorted {
      if $0.isActive != $1.isActive { return $0.isActive }
      return ($0.localizedName ?? "").localizedStandardCompare($1.localizedName ?? "")
        == .orderedAscending
    }
    groups = groups.filter { !$0.key.isTerminated }
    let apps = running.prefix(48).map { app -> (NSRunningApplication, UUID, String) in
      let key = groups[app] ?? UUID()
      groups[app] = key
      return (app, key, app.localizedName ?? "Mac")
    }
    let stopped = Launchable.allCases.filter { choice in
      guard allowed.contains(choice), let bundleID = Bundle(url: choice.url)?.bundleIdentifier
      else { return false }
      return !running.contains(where: { $0.bundleIdentifier == bundleID })
    }.map { choice -> (WorkspaceItem, Target) in
      let group = launchGroups[choice] ?? UUID()
      launchGroups[choice] = group
      return (
        WorkspaceItem(id: group, app: group, name: choice.rawValue, kind: .launch),
        Target(running: nil, launch: choice)
      )
    }
    let prior = Dictionary(grouping: previous, by: { $0.0.app })
    worker.async { [weak self] in
      let end = ProcessInfo.processInfo.systemUptime + 1.25
      var rows: [(WorkspaceItem, Target)] = []
      for (app, group, name) in apps {
        let pid = app.processIdentifier
        let active = app == front
        guard windows, ProcessInfo.processInfo.systemUptime < end else {
          rows.append((WorkspaceItem(id: group, app: group, name: name, active: active), Target(running: app)))
          continue
        }
        let owner = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(owner, 0.035)
        let list = Self.windows(owner, on: screen, deadline: end)
        let focused = active && !list.isEmpty ? owner.child(kAXFocusedWindowAttribute) : nil
        let before = rows.count
        for info in list {
          let window = info.element, title = info.title, minimized = info.minimized
          let old = prior[group]?.first { _, target in
            target.window.map { CFEqual($0, window) } == true
          }
          let row = WorkspaceItem(
            id: old?.0.id ?? UUID(), app: group, name: name,
            title: title.isEmpty ? "Window \(rows.count - before + 1)" : title,
            kind: minimized ? .minimized : .window,
            active: !minimized && focused.map { CFEqual(window, $0) } == true,
            pairable: info.pairable && !app.isHidden)
          rows.append((row, Target(running: app, window: window, title: title, frame: info.frame, minimized: minimized)))
        }
        if rows.count == before {
          rows.append(
            (
              WorkspaceItem(id: group, app: group, name: name, active: active),
              Target(running: app)
            ))
        }
      }
      let entries = rows + stopped
      DispatchQueue.main.async {
        guard let self, self.loading == ticket else { return }
        self.loading = nil
        guard valid(), self.focusing == nil else { return }
        if let front = entries.first(where: { $0.0.active })?.0.id {
          self.recents.removeAll { $0 == front }
          self.recents.insert(front, at: 0)
        }
        let live = Set(entries.map { $0.0.id })
        self.recents.removeAll { !live.contains($0) }
        let rank = Dictionary(uniqueKeysWithValues: self.recents.enumerated().map { ($1, $0) })
        let ordered = entries.sorted { (rank[$0.0.id] ?? Int.max) < (rank[$1.0.id] ?? Int.max) }
        self.previous = ordered
        let items = self.catalog.replace(ordered, stream: stream, ticket: ticket, now: self.now)
        self.icons.formIntersection(items.map(\.app))
        send(.workspace(stream, ticket, items))
        // Stagger icon work so the initial list and input stay responsive.
        var pending = Set<UUID>()
        for (row, target) in entries
        where !self.icons.contains(row.app) && pending.insert(row.app).inserted {
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.035 * Double(pending.count)) {
            [weak self] in
            guard let self, valid(), self.catalog.ticket == ticket, !self.icons.contains(row.app),
              let source = target.running?.icon
                ?? target.launch.map({ NSWorkspace.shared.icon(forFile: $0.url.path) }),
              let data = Self.icon(source), data.count <= 22000
            else { return }
            self.icons.insert(row.app)
            send(.workspaceIcon(stream, row.app, data))
          }
        }
      }
    }
  }

  private static func icon(_ image: NSImage) -> Data? {
    let size = NSSize(width: 40, height: 40)
    let icon = NSImage(size: size)
    icon.lockFocus()
    image.draw(in: NSRect(origin: .zero, size: size))
    icon.unlockFocus()
    guard let data = icon.tiffRepresentation else { return nil }
    return NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:])
  }

  func focus(
    _ stream: UUID, ticket: UUID, id: UUID, screen: CGRect, allowed: Set<Launchable>,
    pair: WindowPair? = nil, accessibility: Accessibility, valid: @escaping () -> Bool,
    reply: @escaping (Bool) -> Void
  ) {
    guard focusing == nil, valid() else {
      reply(false)
      return
    }
    let target: Target
    var partner: Target?
    if let pair {
      guard id == pair.left, let (a, b) = catalog.takePair(pair, stream: stream, ticket: ticket, now: now)
      else { reply(false); return }
      target = a
      partner = b
    } else {
      guard let choice = catalog.take(id, stream: stream, ticket: ticket, now: now)
      else { reply(false); return }
      target = choice
    }
    loading = nil
    previews?.cancel()
    // A later switch may target this same window. Bind all callbacks to this attempt.
    let operation = UUID()
    focusing = operation
    let finish: (Bool) -> Void = { [weak self] success in
      guard let self, self.focusing == operation else { return }
      self.focusing = nil
      reply(success)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { finish(false) }
    if let partner {
      guard accessibility.arrangePair(target, partner, screen: screen, valid: valid)
      else { finish(false); return }
    } else if let option = target.launch {
      guard allowed.contains(option), let bundle = Bundle(url: option.url),
        bundle.bundleIdentifier != nil, valid()
      else {
        finish(false)
        return
      }
      NSWorkspace.shared.openApplication(at: option.url, configuration: .init()) { app, error in
        DispatchQueue.main.async {
          guard self.focusing == operation, error == nil, let app, app.isActive
          else { finish(false); return }
          let owner = AXUIElementCreateApplication(app.processIdentifier)
          AXUIElementSetMessagingTimeout(owner, 0.035)
          finish(owner.child(kAXFocusedWindowAttribute)?.rect?.intersects(screen) == true)
        }
      }
      return
    }
    guard let app = target.running, !app.isTerminated, app.activationPolicy == .regular else {
      finish(false)
      return
    }
    let ax = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(ax, 0.035)
    if partner == nil, let window = target.window {
      guard let windows = ax.value(kAXWindowsAttribute) as? [AXUIElement],
        windows.contains(where: { CFEqual($0, window) }),
        let frame = window.rect, screen.intersects(frame),
        (window.value(kAXTitleAttribute) as? String ?? "") == target.title, valid()
      else {
        finish(false)
        return
      }
      let minimized = window.value(kAXMinimizedAttribute) as? Bool == true
      guard minimized == target.minimized else { finish(false); return }
      if minimized {
        guard
          AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            == .success
        else {
          finish(false)
          return
        }
      }
    }
    guard valid(), app.isActive || app.activate(options: []) else {
      finish(false)
      return
    }
    if let window = target.window {
      guard valid() else {
        finish(false)
        return
      }
      AXUIElementPerformAction(window, kAXRaiseAction as CFString)
    }
    func confirm(_ attempts: Int) {
      guard self.focusing == operation else { return }
      if app.isActive {
        if let window = target.window {
          if let focused = ax.child(kAXFocusedWindowAttribute), CFEqual(window, focused),
            focused.rect?.intersects(screen) == true,
            partner == nil || accessibility.pairIsPlaced(target, partner, screen: screen)
          {
            finish(true)
            return
          }
        } else {
          if let frame = ax.child(kAXFocusedWindowAttribute)?.rect, screen.intersects(frame) {
            finish(true)
            return
          }
        }
      }
      guard attempts > 0 else {
        finish(false)
        return
      }
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { confirm(attempts - 1) }
    }
    confirm(10)
  }

  func thumbnails(
    _ stream: UUID, ticket: UUID, ids: [UUID], valid: @escaping () -> Bool,
    send: @escaping (Message) -> Void
  ) {
    previews?.cancel()
    guard !ids.isEmpty, catalog.ticket == ticket else { return }
    previews = Task { @MainActor [weak self] in
      guard let self,
        let content = try? await SCShareableContent.excludingDesktopWindows(
          true, onScreenWindowsOnly: true)
      else { return }
      for id in ids.prefix(8) {
        guard !Task.isCancelled, valid(), self.catalog.ticket == ticket else { return }
        guard let target = self.catalog.lookup(id, stream: stream, ticket: ticket, now: self.now),
          let owner = target.running, !owner.isTerminated, let rect = target.frame,
          let name = target.title, !name.isEmpty, target.window?.rect == rect,
          target.window?.value(kAXMinimizedAttribute) as? Bool != true
        else { continue }
        let matches = content.windows.filter {
          $0.windowLayer == 0 && $0.owningApplication?.processID == owner.processIdentifier
            && $0.frame == rect && $0.title == name
        }
        guard matches.count == 1, let match = matches.first else { continue }
        let filter = SCContentFilter(desktopIndependentWindow: match)
        let config = SCStreamConfiguration()
        let scale = min(320 / rect.width, 200 / rect.height)
        config.width = max(1, Int(rect.width * scale))
        config.height = max(1, Int(rect.height * scale))
        config.showsCursor = false
        guard
          let image = try? await SCScreenshotManager.captureImage(
            contentFilter: filter, configuration: config),
          !Task.isCancelled, valid(), self.catalog.ticket == ticket,
          target.window?.value(kAXTitleAttribute) as? String == name,
          let bytes = NSBitmapImageRep(cgImage: image).representation(
            using: .jpeg, properties: [.compressionFactor: 0.58]), bytes.count <= 22000
        else { continue }
        send(.workspacePreview(stream, ticket, id, bytes))
      }
    }
  }
}
