import AppKit
import ApplicationServices
import GlassCore

// All enumeration runs on one worker. Only the host can commit an AX press,
// after rechecking the stream, foreground app and input deadline on main.
final class AppMenus {
  struct Entry {
    let row: MenuRow
    let element: AXUIElement
    let child: AXUIElement?
  }
  struct Page {
    let title: String
    let container: AXUIElement
  }
  private let queue = DispatchQueue(label: "glass.appmenus", qos: .userInitiated)
  private var trail: [Page] = []
  private var listing: MenuListing<Entry>?
  private var current: UUID?
  private var owner: pid_t?
  private var window: UUID?

  func invalidate() {
    trail.removeAll()
    listing = nil
    current = nil
    owner = nil
    window = nil
  }

  func request(
    _ action: MenuRequest, stream: UUID, app: NSRunningApplication, window: UUID?,
    valid: @escaping (Bool) -> Bool, reply: @escaping (MenuResponse) -> Void
  ) {
    let pid = app.processIdentifier
    let now = ProcessInfo.processInfo.systemUptime
    let transaction = UUID()
    let name = app.localizedName ?? "Mac"
    let heading: MenuHeading?
    if case .heading(let item, let token) = action {
      guard window == token else { reply(.unavailable); return }
      heading = item
    } else { heading = nil }
    if action == .root || heading != nil {
      invalidate()
      owner = pid
      self.window = window
    }
    guard owner == pid, self.window == window else {
      invalidate()
      reply(.unavailable)
      return
    }
    var selected: Entry?
    switch action {
    case .root, .heading: break
    case .parent:
      guard trail.count > 1 else {
        reply(.unavailable)
        return
      }
      trail.removeLast()
    case .choose(let id):
      selected = listing?.take(id, process: pid, window: window, stream: stream, now: now)
      guard selected != nil else {
        reply(.unavailable)
        return
      }
    }
    listing = nil
    current = transaction
    let previous = trail
    let entry = selected
    queue.async { [weak self] in
      var path = previous
      let application = AXUIElementCreateApplication(pid)
      AXUIElementSetMessagingTimeout(application, 0.05)
      func failed() {
        DispatchQueue.main.async {
          guard let self, self.current == transaction else { return }
          self.invalidate()
          reply(.unavailable)
        }
      }
      guard let bar = application.child(kAXMenuBarAttribute) else {
        failed()
        return
      }
      if path.isEmpty { path.append(Page(title: name, container: bar)) }
      guard let root = path.first, CFEqual(root.container, bar), let parent = path.last else {
        failed()
        return
      }
      if let heading {
        guard let item = bar.menuChildren.first(where: {
          $0.rect == heading.frame && $0.menuTitle == heading.title
        }), item.menuEnabled, item.value(kAXHiddenAttribute) as? Bool != true,
          let child = item.submenu else { failed(); return }
        path.append(Page(title: heading.title, container: child))
      }
      if let entry {
        guard parent.container.menuChildren.contains(where: { CFEqual($0, entry.element) }),
          entry.element.menuTitle == entry.row.title, entry.element.menuEnabled,
          entry.element.value(kAXHiddenAttribute) as? Bool != true
        else {
          failed()
          return
        }
        if let child = entry.child {
          guard path.count < 9, let fresh = entry.element.submenu, CFEqual(child, fresh) else {
            failed()
            return
          }
          path.append(Page(title: entry.row.title, container: child))
        } else {
          guard path.count > 1, entry.element.submenu == nil,
            entry.element.value(kAXRoleAttribute) as? String == kAXMenuItemRole
          else {
            failed()
            return
          }
          DispatchQueue.main.async {
            guard let self, self.current == transaction else { return }
            self.invalidate()
            guard valid(true),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              entry.element.menuEnabled, entry.element.menuTitle == entry.row.title
            else {
              reply(.unavailable)
              return
            }
            let result = AXUIElementPerformAction(entry.element, kAXPressAction as CFString)
            reply(result == .success ? .performed : .unavailable)
          }
          return
        }
      }
      guard let page = path.last else {
        failed()
        return
      }
      let rows = Self.entries(page.container, root: path.count == 1)
      guard !rows.isEmpty else {
        failed()
        return
      }
      let newTrail = path
      DispatchQueue.main.async {
        guard let self, self.current == transaction else { return }
        guard valid(false), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
          self.invalidate()
          reply(.unavailable)
          return
        }
        self.trail = newTrail
        self.listing = MenuListing(
          process: pid, window: window, stream: stream,
          now: ProcessInfo.processInfo.systemUptime, entries: rows.map { ($0.row, $0) })
        reply(.list(page.title, rows.map(\.row), canGoBack: newTrail.count > 1))
      }
    }
  }

  private static func entries(_ container: AXUIElement, root: Bool) -> [Entry] {
    var entries: [Entry] = []
    var separator = false
    let start = ProcessInfo.processInfo.systemUptime
    var budget = 48000
    let encoder = JSONEncoder()
    for item in container.menuChildren {
      guard ProcessInfo.processInfo.systemUptime - start < 1.5 else { return [] }
      guard item.value(kAXHiddenAttribute) as? Bool != true else { continue }
      guard let title = item.menuTitle, !title.isEmpty else {
        separator = !entries.isEmpty
        continue
      }
      guard title.utf8.count <= 512 else { continue }
      let child = item.submenu
      let key = item.value(kAXMenuItemCmdCharAttribute) as? String ?? ""
      let mask = item.value(kAXMenuItemCmdModifiersAttribute) as? Int ?? 0
      let mark = item.value(kAXMenuItemMarkCharAttribute) as? String ?? ""
      let row = MenuRow(
        title: title, shortcut: MenuRow.shortcut(character: key, modifiers: mask),
        enabled: item.menuEnabled && (!root || child != nil), checked: !mark.isEmpty,
        submenu: child != nil, startsGroup: separator)
      budget -= (try? encoder.encode(row).count) ?? 65536
      guard budget > 0 else { break }
      entries.append(Entry(row: row, element: item, child: child))
      separator = false
    }
    return entries
  }
}

extension AXUIElement {
  fileprivate var menuEnabled: Bool { value(kAXEnabledAttribute) as? Bool == true }
  fileprivate var menuTitle: String? { value(kAXTitleAttribute) as? String }
  var menuChildren: [AXUIElement] {
    var values: CFArray?
    guard
      AXUIElementCopyAttributeValues(self, kAXChildrenAttribute as CFString, 0, 180, &values)
        == .success
    else { return [] }
    let list = values as? [AXUIElement] ?? []
    for element in list { AXUIElementSetMessagingTimeout(element, 0.05) }
    return list
  }
  fileprivate var submenu: AXUIElement? {
    menuChildren.first { $0.value(kAXRoleAttribute) as? String == kAXMenuRole }
  }
}
