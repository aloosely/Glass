import GlassCore
import SwiftUI

private struct MacIcon: View {
  let image: UIImage?
  let name: String
  var size: CGFloat = 42
  private var fallback: Color {
    let colors: [Color] = [.blue, .indigo, .teal, .purple, .pink, .orange]
    return colors[name.utf8.reduce(0) { ($0 * 31 + Int($1)) % colors.count }]
  }
  var body: some View {
    if let image {
      Image(uiImage: image).resizable().scaledToFit()
        .frame(width: size, height: size).accessibilityHidden(true)
    } else {
      Text(verbatim: String(name.prefix(1))).font(.system(size: size * 0.44, weight: .semibold))
        .frame(width: size * 0.82, height: size * 0.82)
        .foregroundStyle(.white).background(fallback.gradient, in: .rect(cornerRadius: size * 0.2))
        .frame(width: size, height: size).accessibilityHidden(true)
    }
  }
}

// A brief dwell reveals a name. Activation still requires a tap or a press.
private struct DockHint: ViewModifier {
  let title: String
  let top: Bool
  var trailing = false
  @State private var hovering = false
  @State private var visible = false
  func body(content: Content) -> some View {
    content.onHover { inside in
      hovering = inside
      if !inside { visible = false }
    }
    .task(id: hovering) {
      guard hovering else { return }
      do {
        try await Task.sleep(for: .milliseconds(320))
        if !Task.isCancelled && hovering { visible = true }
      } catch {}
    }
    .overlay(alignment: trailing ? .trailing : .center) {
      if visible {
        Text(verbatim: title).font(.subheadline.weight(.medium)).lineLimit(1)
          .padding(.horizontal, 13).padding(.vertical, 8)
          .background(.regularMaterial, in: .capsule)
          .fixedSize().offset(y: top ? 55 : -55)
          .allowsHitTesting(false).accessibilityHidden(true)
      }
    }
  }
}

private struct SwitcherPress: ButtonStyle {
  @Environment(\.accessibilityReduceMotion) private var reduced
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .opacity(configuration.isPressed ? 0.76 : 1)
      .scaleEffect(configuration.isPressed && !reduced ? 0.955 : 1)
      .animation(reduced ? nil : .snappy(duration: configuration.isPressed ? 0.1 : 0.21),
                 value: configuration.isPressed)
  }
}

struct QuickDock: View {
  @ObservedObject var client: Client
  @AppStorage("dockCollapsed") private var collapsed = false
  @AppStorage("dockTop") private var top = false
  @AppStorage("askForWindow") private var ask = false
  @AppStorage("workspaceSidebar") private var sidebar = true
  @Environment(\.accessibilityReduceMotion) private var reduced

  var body: some View {
    GeometryReader { proxy in
      let wide = proxy.size.width > 410
      HStack(spacing: 2) {
        if !collapsed {
          if proxy.size.width >= 700 && proxy.size.height + proxy.safeAreaInsets.bottom >= 440 {
            action("Show sidebar", "sidebar.leading") { sidebar = true }
          }
          action(
            "Switch back", "arrow.left.arrow.right",
            hint: client.switchBackLabel.map { "Back to \($0)" }
          ) {
            client.switchBack()
          }.disabled(client.previousWindow == nil)
          if wide && !client.dockGroups.isEmpty {
            Divider().frame(height: 30)
            let shown = client.workspaceItems.dockGroups(
              order: client.dockGroups, previous: client.previousWindow?.app,
              width: proxy.size.width - (proxy.size.width >= 700 ? 326 : 280))
            ForEach(shown, id: \.self) { group in
              appGroup(group)
            }
            Divider().frame(height: 30)
          }
          action("Window overview", "square.grid.2x2") { client.showOverlay(.overview(nil)) }
          if proxy.size.width > 278, let token = client.context.window {
            action("Arrange window", "rectangle.split.2x1") {
              client.showOverlay(.arrange(token, .zero, false))
            }
          }
        }
        action("Quick search", "magnifyingglass") { client.showOverlay(.find) }
          .keyboardShortcut("k", modifiers: [.command, .shift])
        action(
          collapsed ? "Show Dock" : "Collapse Dock",
          collapsed ? "chevron.left" : "chevron.right"
        ) {
          withAnimation(reduced ? nil : .snappy) { collapsed.toggle() }
        }
      }
      .padding(.horizontal, 8).padding(.vertical, 5)
      .glassEffect(.regular, in: .rect(cornerRadius: 25))
      .contextMenu {
        Button(top ? "Move Dock to bottom" : "Move Dock to top") { top.toggle() }
        Button("Hide controls", systemImage: "rectangle.expand.vertical") { client.hideControls() }
      }
      .frame(
        maxWidth: .infinity, maxHeight: .infinity,
        alignment: collapsed ? (top ? .topTrailing : .bottomTrailing) : (top ? .top : .bottom)
      )
      .padding(10)
    }
  }

  private func action(
    _ title: String, _ symbol: String, hint: String? = nil, perform: @escaping () -> Void
  ) -> some View {
    Button(action: perform) {
      Image(systemName: symbol).font(.system(size: 18, weight: .medium))
        .frame(width: 44, height: 46).contentShape(Rectangle())
    }.buttonStyle(.plain).hoverEffect(.highlight).accessibilityLabel(title)
      .modifier(DockHint(title: hint ?? title, top: top, trailing: collapsed))
  }

  @ViewBuilder private func appGroup(_ group: UUID) -> some View {
    let items = client.workspaceItems.filter { $0.app == group }
    if let first = items.first {
      let current = items.contains(where: \.active)
      Button {
        if let next = items.preferred(in: group, alwaysAsk: ask) {
          client.switchTo(next)
        } else {
          client.showOverlay(.overview(group))
        }
      } label: {
        VStack(spacing: 1) {
          MacIcon(image: client.appIcons[group], name: first.name)
          Capsule().fill(current ? Color.accentColor : Color.primary.opacity(0.6))
            .frame(width: current ? 15 : 4, height: 4).opacity(first.kind == .launch ? 0 : 1)
        }.frame(width: 46, height: 48).contentShape(Rectangle())
      }
      .buttonStyle(SwitcherPress()).accessibilityLabel(first.name)
      .animation(reduced ? nil : .snappy(duration: 0.22), value: current)
      .accessibilityAddTraits(current ? .isSelected : [])
      .hoverEffect(.highlight)
      .modifier(
        DockHint(
          title: items.count > 1 ? "\(first.name) · \(items.count) windows" : first.name, top: top)
      )
      .highPriorityGesture(
        LongPressGesture(minimumDuration: 0.46).onEnded { _ in client.showOverlay(.overview(group))
        }
      )
      if items.count > 1 {
        Button {
          client.showOverlay(.overview(group))
        } label: {
          Text(items.count, format: .number).font(.footnote.bold())
            .padding(6).background(.quaternary, in: .circle)
            .frame(width: 44, height: 46).contentShape(Rectangle())
        }.buttonStyle(.plain).hoverEffect(.highlight).accessibilityLabel(
          "Choose a \(first.name) window")
      }
    }
  }
}

// Keep the Mac canvas outside the rail, including its title bar and edge targets.
// Only icons and permitted text appear here. Image capture belongs to Overview.
struct WorkspaceSidebar: View {
  static let width: CGFloat = 126
  @ObservedObject var client: Client
  @Environment(\.accessibilityReduceMotion) private var reduced
  @Namespace private var selection
  @AppStorage("dockCollapsed") private var collapsed = false
  @AppStorage("workspaceSidebar") private var sidebar = true

  var body: some View {
    ZStack(alignment: .leading) {
      if collapsed {
        tool("Show sidebar", "sidebar.leading") { collapsed = false }
          .glassEffect(.regular.interactive(), in: .circle).padding(8)
          .transition(.opacity)
      } else {
        rail.transition(reduced ? .opacity : .move(edge: .leading).combined(with: .opacity))
      }
    }
    .animation(reduced ? nil : .snappy(duration: 0.24), value: collapsed)
    .sensoryFeedback(.selection, trigger: client.history.current) { before, after in
      before != nil && after != nil
    }
  }

  private var rail: some View {
      VStack(spacing: 3) {
        HStack(spacing: 2) {
          tool("Collapse sidebar", "chevron.backward") { collapsed = true }
          tool("Use Quick Dock", "dock.rectangle") { sidebar = false }
        }
        Divider().padding(.horizontal, 12)
        ScrollViewReader { reader in
          ScrollView {
            VStack(spacing: 5) {
              if client.canPairWindows {
                ForEach(client.history.sidebarPairs, id: \.self) { pair in
                  PairButton(client: client, pair: pair, selection: selection)
                    .id(WorkspaceDestination.pair(pair))
                }
              }
              ForEach(client.sidebarItems) { item in
                SidebarWindow(client: client, item: item, selection: selection)
                  .id(WorkspaceDestination.window(item.id))
              }
              if client.sidebarItems.isEmpty {
                if client.workspaceLoading { ProgressView().padding() }
                else { tool("Refresh apps", "arrow.clockwise") { client.loadWorkspace() } }
              }
            }.padding(.horizontal, 5).padding(.vertical, 6)
              .animation(reduced ? nil : .snappy(duration: 0.28), value: client.history.current)
          }.scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize)
            .onChange(of: client.history.current, initial: true) {
              guard let current = client.history.current else { return }
              withAnimation(reduced ? nil : .snappy(duration: 0.24)) { reader.scrollTo(current) }
            }
        }
        Divider().padding(.horizontal, 12)
        HStack(spacing: 2) {
          tool("Switch back", "arrow.left.arrow.right") { client.switchBack() }
            .disabled(client.previousWindow == nil)
            .accessibilityValue(client.switchBackLabel ?? "")
          if let token = client.context.window {
            tool("Arrange window", "rectangle.split.2x1") {
              client.showOverlay(.arrange(token, .zero, false))
            }
          }
        }
        HStack(spacing: 2) {
          tool("Window overview", "square.grid.2x2") { client.showOverlay(.overview(nil)) }
          tool("Quick search", "magnifyingglass") { client.showOverlay(.find) }
            .keyboardShortcut("k", modifiers: [.command, .shift])
        }
      }
      .padding(.vertical, 5).frame(width: Self.width - 20)
      .glassEffect(.regular, in: .rect(cornerRadius: 24)).padding(10)
  }

  private func tool(_ label: String, _ symbol: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol).font(.body.weight(.medium))
        .frame(width: 44, height: 44).contentShape(Rectangle())
    }.buttonStyle(SwitcherPress()).hoverEffect(.highlight).accessibilityLabel(label).help(label)
  }
}

private struct SidebarSelection: View {
  let selection: Namespace.ID
  var body: some View {
    RoundedRectangle(cornerRadius: 15).fill(Color.accentColor.opacity(0.22))
      .overlay(alignment: .leading) { Capsule().fill(.tint).frame(width: 3, height: 32) }
      .matchedGeometryEffect(id: "front", in: selection)
      .allowsHitTesting(false)
  }
}

private struct SidebarWindow: View {
  @ObservedObject var client: Client
  let item: WorkspaceItem
  let selection: Namespace.ID
  @Environment(\.layoutDirection) private var direction
  @Environment(\.accessibilityReduceMotion) private var reduced
  private struct Pull {
    var tracking = WorkspaceSwipe.Tracking()
    var swipe: WorkspaceSwipe?
    mutating func update(_ value: DragGesture.Value, sign: CGFloat) {
      swipe = tracking.update(
        travel: CGPoint(x: sign * value.translation.width, y: value.translation.height),
        velocity: CGPoint(x: sign * value.velocity.width, y: value.velocity.height))
    }
    var progress: Double { swipe?.direction == .right ? swipe?.progress ?? 0 : 0 }
    var ready: Bool { swipe?.direction == .right && swipe?.ready == true }
  }
  @GestureState private var pull = Pull()
  private var pairable: Bool { client.canPairWindows && item.canPair }
  private var sign: CGFloat { direction == .leftToRight ? 1 : -1 }
  private var selected: Bool { client.history.current == .window(item.id) }

  var body: some View {
    Button {
      if selected { client.showOverlay(.overview(item.app)) }
      else { client.switchTo(item) }
    } label: {
      VStack(spacing: 3) {
        MacIcon(image: client.appIcons[item.app], name: item.name, size: 39)
        Text(verbatim: item.label).font(.caption.weight(.medium))
          .lineLimit(2).truncationMode(.middle).multilineTextAlignment(.center)
      }
      .padding(.horizontal, 4).padding(.vertical, 7)
      .frame(maxWidth: .infinity)
      .offset(x: reduced ? 0 : sign * 14 * pull.progress)
      .background { if selected { SidebarSelection(selection: selection) } }
      .overlay(alignment: .leading) {
        if pull.progress > 0 {
          Image(systemName: pull.ready ? "checkmark.circle.fill" : "plus.circle.fill")
            .symbolRenderingMode(.palette).foregroundStyle(.white, Color.accentColor)
            .opacity(min(1, pull.progress * 1.6)).accessibilityHidden(true)
        }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(SwitcherPress()).hoverEffect(.highlight)
    .accessibilityLabel(item.label).accessibilityValue(item.active ? "Current" : item.name)
    .accessibilityAddTraits(item.active ? .isSelected : [])
    .accessibilityHint(pairable ? "Swipe toward the desktop to pair with another window." : "")
    .sensoryFeedback(.selection, trigger: pull.ready) { _, ready in ready }
    .contextMenu {
      if pairable {
        Button("Pair with…", systemImage: "rectangle.split.2x1") {
          client.showOverlay(.pairing, startingWith: item)
        }
      }
      Button("Show \(item.name) windows", systemImage: "macwindow.on.rectangle") {
        client.showOverlay(.overview(item.app))
      }
    }
    .simultaneousGesture(
      DragGesture(minimumDistance: 16, coordinateSpace: .global)
        .updating($pull) { value, state, _ in state.update(value, sign: sign) }
        .onEnded { value in
          var final = pull
          final.update(value, sign: sign)
          guard pairable, final.ready else { return }
          client.showOverlay(.pairing, startingWith: item)
        }, isEnabled: pairable)
  }
}

private struct PairButton: View {
  @ObservedObject var client: Client
  let pair: WindowPair
  var selection: Namespace.ID? = nil
  private var selected: Bool { pair == client.history.activePair }
  var body: some View {
    if let (a, b) = pair.members(in: client.workspaceItems) {
      Button {
        client.openPair(pair)
      } label: {
        VStack(spacing: 4) {
          HStack(spacing: 0) {
            MacIcon(image: client.appIcons[a.app], name: a.name, size: 36)
            MacIcon(image: client.appIcons[b.app], name: b.name, size: 36)
          }.environment(\.layoutDirection, .leftToRight)
          Text(verbatim: a.app == b.app ? a.label + " + " + b.label : a.name + " + " + b.name)
            .font(.caption.weight(.medium)).lineLimit(2).multilineTextAlignment(.center)
        }
        .frame(width: selection != nil ? 96 : 144).padding(.vertical, 8)
        .background {
          if let selection {
            if selected { SidebarSelection(selection: selection) }
          } else {
            RoundedRectangle(cornerRadius: 16)
              .fill(selected ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.11))
          }
        }.contentShape(Rectangle())
      }
      .buttonStyle(SwitcherPress()).hoverEffect(.highlight)
      .accessibilityLabel("Open pair, \(a.label) and \(b.label)")
      .accessibilityAddTraits(selected ? .isSelected : [])
      .contextMenu {
        Button("Swap sides", systemImage: "arrow.left.arrow.right") { client.openPair(pair.swapped) }
        Button("Remove pair", systemImage: "minus.circle", role: .destructive) {
          client.forgetPair(pair)
        }
      }
    }
  }
}

struct WorkspaceLayer: View {
  @ObservedObject var client: Client
  let leadingInset: CGFloat
  @Environment(\.layoutDirection) private var direction
  @Environment(\.accessibilityReduceMotion) private var reduced
  @State private var query = ""
  @State private var selectedID: UUID?
  @FocusState private var focused: Bool

  var body: some View {
    GeometryReader { area in
      ZStack {
        Color.black.opacity(client.menuAnchor == nil ? 0.29 : 0.035)
          .contentShape(Rectangle()).onTapGesture { point in
            client.outsideMenu(at: CGPoint(x: point.x - offset, y: point.y))
          }
          .accessibilityHidden(true)
        if let anchor = client.menuAnchor {
          let height = menuHeight
          anchored(anchor, area: area.size, width: 350, height: height) {
            CommandsView(client: client, compact: true)
          }
        } else {
          switch client.overlay {
          case .find:
            launcher.frame(maxWidth: 540, maxHeight: 510)
              .background(.regularMaterial, in: .rect(cornerRadius: 25))
              .clipShape(.rect(cornerRadius: 25)).padding(18)
              .transition(panelTransition)
          case .overview(let group):
            let count = client.selectedItems.count
            let width: CGFloat = count == 1 && group != nil ? 350 : count <= 2 ? 562 : 890
            let columns = max(1, Int((min(area.size.width - 36, width) - 24) / 216))
            let rows = max(1, (count + columns - 1) / columns)
            let extra: CGFloat = group == nil && client.canPairWindows ? (client.history.pairs.isEmpty ? 56 : 156) : 0
            let height = min(690, 108 + CGFloat(rows) * 222 + extra)
            overview(group).frame(maxWidth: width, maxHeight: height)
              .background(.regularMaterial, in: .rect(cornerRadius: 28))
              .clipShape(.rect(cornerRadius: 28)).padding(18)
              .transition(panelTransition)
          case .pairing:
            PairPicker(client: client)
              .frame(maxWidth: 580, maxHeight: 600)
              .background(.regularMaterial, in: .rect(cornerRadius: 28))
              .clipShape(.rect(cornerRadius: 28)).padding(18)
              .transition(panelTransition)
          case .arrange(let token, let point, let confirm):
            let expanded = client.display?.tilingArea != nil
            anchored(
              point, area: area.size, width: confirm ? 304 : 366,
              height: confirm ? 158 : (expanded ? (client.canPairWindows ? 486 : 430) : 304)
            ) {
              WindowPalette(client: client, token: token, confirm: confirm, point: point)
            }
          case nil: EmptyView()
          }
        }
      }
      .accessibilityAddTraits(.isModal).accessibilityAction(.escape) { client.closeMenu() }
      .animation(reduced ? nil : .snappy(duration: 0.23), value: client.overlay)
      .onChange(of: area.size) { old, new in
        if old.width != new.width && client.menuAnchor != nil { client.closeMenu() }
      }
    }
  }

  private var panelTransition: AnyTransition {
    reduced ? .opacity : .scale(scale: 0.965).combined(with: .opacity)
  }

  private var offset: CGFloat { direction == .leftToRight ? leadingInset : 0 }

  private var menuHeight: CGFloat {
    if case .list(_, let rows, _) = client.commandResult {
      return min(540, CGFloat(rows.count * 49 + 66))
    }
    return 225
  }

  private func anchored<Content: View>(
    _ point: CGPoint, area: CGSize, width: CGFloat, height: CGFloat,
    @ViewBuilder content: () -> Content
  ) -> some View {
    let w = min(width, max(1, area.width - 20))
    let h = min(height, max(1, area.height - 20))
    let x = point == .zero ? area.width / 2 : point.x + offset + w / 2 - 6
    let y = point == .zero ? area.height / 2 : point.y + h / 2 + 4
    return content().frame(width: w, height: h)
      .background(Color(uiColor: .secondarySystemGroupedBackground))
      .clipShape(.rect(cornerRadius: 19)).shadow(color: .black.opacity(0.23), radius: 22, y: 8)
      .position(
        x: min(max(w / 2 + 10, x), area.width - w / 2 - 10),
        y: min(max(h / 2 + 10, y), area.height - h / 2 - 10))
  }

  private var close: some View {
    Button {
      client.closeMenu()
    } label: {
      Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(.secondary)
        .frame(width: 44, height: 44)
    }.keyboardShortcut(.cancelAction).accessibilityLabel("Dismiss")
  }

  private var refresh: some View {
    Button {
      client.loadWorkspace()
    } label: {
      Group {
        if client.workspaceLoading { ProgressView() } else { Image(systemName: "arrow.clockwise") }
      }.frame(width: 44, height: 44)
    }.disabled(client.workspaceLoading).accessibilityLabel("Refresh apps")
  }

  private var launcher: some View {
    let items = client.workspaceItems.matching(query)
    let selection = selectedID ?? items.first?.id
    return VStack(spacing: 0) {
      HStack(spacing: 9) {
        HStack(spacing: 9) {
          Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
          TextField("Find an app or window", text: $query)
            .font(.title3).focused($focused).autocorrectionDisabled()
            .textInputAutocapitalization(.never).submitLabel(.go)
            .onSubmit {
              if let item = items.first(where: { $0.id == selection }) { client.switchTo(item) }
            }
            .onKeyPress(.downArrow) { step(1, in: items) }
            .onKeyPress(.upArrow) { step(-1, in: items) }
        }
        .frame(maxWidth: .infinity, minHeight: 50).contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { focused = true })
        if !query.isEmpty {
          Button {
            query = ""
            focused = true
          } label: {
            Image(systemName: "delete.left").frame(width: 44, height: 44)
          }.accessibilityLabel("Clear search")
        }
        close
      }.padding(.leading, 18).padding(.trailing, 7).padding(.vertical, 6)
      Divider()
      ScrollViewReader { reader in
        ScrollView {
          LazyVStack(spacing: 3) {
            ForEach(items) { item in
              Button {
                client.switchTo(item)
              } label: {
                HStack(spacing: 12) {
                  MacIcon(image: client.appIcons[item.app], name: item.name, size: 38)
                  VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: item.label).fontWeight(.medium).lineLimit(1)
                    if item.name != item.label && item.name != item.detail {
                      Text(verbatim: item.name).font(.caption).foregroundStyle(.secondary)
                    }
                  }
                  Spacer()
                  Text(item.detail).font(.subheadline).lineLimit(1)
                  if selection == item.id { Image(systemName: "return") }
                }
                .padding(.horizontal, 10).frame(minHeight: 56)
                .background(
                  selection == item.id ? Color.accentColor.opacity(0.19) : .clear,
                  in: .rect(cornerRadius: 13)
                ).contentShape(Rectangle())
              }.buttonStyle(.plain).hoverEffect(.highlight).id(item.id)
                .accessibilityLabel(item.label).accessibilityValue(item.detail)
                .accessibilityAddTraits(selection == item.id ? .isSelected : [])
            }
          }.padding(8)
        }.scrollDismissesKeyboard(.interactively)
          .onChange(of: selection) { if let selection { reader.scrollTo(selection, anchor: .center) } }
          .overlay { if items.isEmpty { empty } }
      }
      Divider()
      HStack {
        Button("Overview", systemImage: "square.grid.2x2") {
          focused = false
          client.showOverlay(.overview(nil))
        }.frame(minHeight: 44)
        Spacer()
        refresh
      }.padding(.horizontal, 18)
    }
    .onAppear { focused = true; selectedID = items.first?.id }
    .onChange(of: query) { selectedID = items.first?.id }
    .onChange(of: items.map(\.id)) {
      // If a chosen item vanished, Return must not activate its replacement.
      if selectedID == nil { selectedID = items.first?.id }
    }
  }

  private func step(_ delta: Int, in items: [WorkspaceItem]) -> KeyPress.Result {
    guard !items.isEmpty else { return .handled }
    let index = items.firstIndex { $0.id == selectedID } ?? (delta > 0 ? -1 : 0)
    selectedID = items[(index + delta + items.count) % items.count].id
    return .handled
  }

  @ViewBuilder private var empty: some View {
    if client.workspaceLoading {
      ProgressView("Finding apps…")
    } else if client.overlay == .find && !query.isEmpty {
      ContentUnavailableView.search(text: query)
    } else {
      ContentUnavailableView("No apps available", systemImage: "macwindow")
    }
  }

  private func overview(_ group: UUID?) -> some View {
    let items = client.selectedItems
    let title =
      group == nil
      ? (client.display?.allowsWindows == true ? "Windows & apps" : "Running apps")
      : (items.first?.name ?? "Windows")
    return VStack(spacing: 0) {
      HStack(spacing: 5) {
        if group != nil {
          Button {
            client.showOverlay(.overview(nil))
          } label: {
            Image(systemName: "chevron.left").frame(width: 44, height: 44)
          }.accessibilityLabel("All apps")
        }
        Text(verbatim: title).font(.title3.bold()).lineLimit(1)
        Spacer()
        Button {
          client.showOverlay(.find)
        } label: {
          Image(systemName: "magnifyingglass").frame(width: 44, height: 44)
        }.accessibilityLabel("Quick search")
        refresh
        close
      }.padding(.horizontal, 16).padding(.vertical, 8)
      Divider()
      ScrollView {
        if group == nil && client.canPairWindows {
          HStack {
            Button("Pair windows", systemImage: "rectangle.split.2x1") {
              client.showOverlay(.pairing)
            }.buttonStyle(.bordered)
            Spacer()
            if !client.history.pairs.isEmpty {
              Text("Saved pairs").font(.subheadline).foregroundStyle(.secondary)
            }
          }.padding(.horizontal, 20).padding(.top, 12)
          if !client.history.pairs.isEmpty {
            ScrollView(.horizontal) {
              HStack {
                ForEach(client.history.sidebarPairs, id: \.self) { pair in
                  PairButton(client: client, pair: pair)
                }
              }.padding(.horizontal, 20)
            }.scrollIndicators(.hidden)
          }
        }
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 192), spacing: 16)], spacing: 20) {
          ForEach(items) { item in
            Button {
              client.switchTo(item)
            } label: {
              VStack(alignment: .leading, spacing: 8) {
                ZStack {
                  RoundedRectangle(cornerRadius: 15).fill(.thinMaterial)
                  if let image = client.thumbnails[item.id] {
                    Image(uiImage: image).resizable().scaledToFit()
                  } else {
                    MacIcon(image: client.appIcons[item.app], name: item.name, size: 64)
                  }
                }
                .frame(height: 135).clipShape(.rect(cornerRadius: 15))
                .overlay {
                  if item.active { RoundedRectangle(cornerRadius: 15).stroke(.tint, lineWidth: 3) }
                }
                HStack {
                  if client.thumbnails[item.id] != nil {
                    MacIcon(image: client.appIcons[item.app], name: item.name, size: 34)
                  } else if item.kind == .minimized {
                    Image(systemName: "arrow.up.backward.square").foregroundStyle(.secondary)
                  }
                  VStack(alignment: .leading) {
                    Text(verbatim: item.label).font(.headline).lineLimit(1).truncationMode(.middle)
                    Text(group != nil && item.detail == item.name ? "Open" : item.detail)
                      .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                  }
                }
              }.contentShape(Rectangle())
            }.buttonStyle(.plain).hoverEffect(.highlight).accessibilityLabel(item.label)
              .accessibilityValue(item.detail)
              .accessibilityAddTraits(item.active ? .isSelected : [])
          }
        }.padding(20)
      }.overlay { if items.isEmpty { empty } }
    }
  }
}

private struct PairPicker: View {
  @ObservedObject var client: Client
  @State private var picks: [UUID]
  @Environment(\.accessibilityReduceMotion) private var reduced
  @Namespace private var slots
  private var items: [WorkspaceItem] { client.selectedItems }

  init(client: Client) {
    self.client = client
    _picks = State(initialValue: client.firstPairWindow.map { [$0] } ?? [])
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Button("Cancel") { client.cancelPairing() }
          .keyboardShortcut(.cancelAction).frame(minHeight: 44)
        Spacer()
        Button("Tile windows") {
          guard picks.count == 2 else { return }
          client.openPair(WindowPair(left: picks[0], right: picks[1]))
        }.buttonStyle(.borderedProminent).disabled(picks.count != 2 || client.workspaceLoading)
      }.padding(.horizontal, 20).padding(.top, 10)
      VStack(alignment: .leading, spacing: 6) {
        Text("Pair windows").font(.title2.bold())
        Text("Choose two open windows on this desktop. Glass tiles them side by side and saves the pair until the stream changes.")
          .foregroundStyle(.secondary).font(.subheadline).fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 6) {
          slot(0, "Left")
          Button { if picks.count == 2 { picks.swapAt(0, 1) } } label: {
            Image(systemName: "arrow.left.arrow.right").frame(width: 44, height: 44)
          }.disabled(picks.count != 2).accessibilityLabel("Swap sides")
          slot(1, "Right")
        }.environment(\.layoutDirection, .leftToRight).padding(.vertical, 10)
      }.padding(.horizontal, 20)
      Divider()
      ScrollView {
        LazyVStack(spacing: 3) {
          ForEach(items) { item in
            let index = picks.firstIndex(of: item.id)
            Button {
              if let position = picks.firstIndex(of: item.id) { picks.remove(at: position) }
              else if picks.count < 2 { picks.append(item.id) }
            } label: {
              HStack(spacing: 12) {
                MacIcon(image: client.appIcons[item.app], name: item.name, size: 42)
                VStack(alignment: .leading, spacing: 2) {
                  Text(verbatim: item.label).font(.headline).lineLimit(1).truncationMode(.middle)
                  Text(verbatim: item.name).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                if let preview = client.thumbnails[item.id] {
                  Image(uiImage: preview).resizable().scaledToFit().frame(width: 62, height: 42)
                }
                Image(systemName: index == nil ? "circle" : "checkmark.circle.fill")
                  .font(.title2).foregroundStyle(index == nil ? Color.secondary : Color.accentColor)
                  .contentTransition(.symbolEffect(.replace))
              }.padding(10).contentShape(Rectangle())
            }
            .buttonStyle(SwitcherPress()).hoverEffect(.highlight).accessibilityLabel(item.label)
            .accessibilityValue(index == nil ? item.name : (index == 0 ? "Left" : "Right"))
            .accessibilityAddTraits(index == nil ? [] : .isSelected)
            .disabled(index == nil && picks.count == 2)
          }
          if items.count < 2 {
            Text("Open or restore two windows on this display, then refresh.")
              .foregroundStyle(.secondary).padding()
            Button("Refresh apps") { client.loadWorkspace() }.disabled(client.workspaceLoading)
          }
        }.padding(10)
      }.scrollBounceBehavior(.basedOnSize)
    }
    .animation(reduced ? nil : .snappy(duration: 0.25), value: picks)
    .sensoryFeedback(.selection, trigger: picks)
    .onChange(of: items.map(\.id), initial: true) {
      if !Set(picks).isSubset(of: items.map(\.id)) { picks.removeAll() }
    }
  }

  private func slot(_ index: Int, _ title: String) -> some View {
    let item = picks.indices.contains(index) ? items.first { $0.id == picks[index] } : nil
    return VStack(spacing: 5) {
      Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
      if let item {
        HStack(spacing: 5) {
          MacIcon(image: client.appIcons[item.app], name: item.name, size: 26)
          Text(verbatim: item.label).lineLimit(1).truncationMode(.middle)
            .font(.subheadline.weight(.medium))
        }.matchedGeometryEffect(id: item.id, in: slots).padding(.horizontal, 5)
      } else {
        Text("Choose a window").lineLimit(1).font(.subheadline).foregroundStyle(.secondary)
      }
    }.frame(maxWidth: .infinity, minHeight: 64).background(.quaternary, in: .rect(cornerRadius: 14))
  }
}

private struct WindowPalette: View {
  @ObservedObject var client: Client
  let token: UUID
  let confirm: Bool
  let point: CGPoint
  var body: some View {
    VStack(spacing: 8) {
      HStack {
        Text(confirm ? "Close this window?" : "Arrange window").font(.headline)
        Spacer()
        Button {
          client.closeMenu()
        } label: {
          Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).font(.title2)
            .frame(width: 44, height: 44)
        }.accessibilityLabel("Cancel").keyboardShortcut(.cancelAction)
      }
      if confirm {
        Text(verbatim: client.context.application ?? "Mac").foregroundStyle(.secondary).lineLimit(1)
        HStack {
          Button("Cancel") { client.closeMenu() }.buttonStyle(.bordered).frame(maxWidth: .infinity)
          Button("Close", role: .destructive) {
            client.performWindow(.close, token: token, confirmed: true)
          }.buttonStyle(.borderedProminent).frame(maxWidth: .infinity)
        }.controlSize(.large)
      } else {
        ScrollView {
          VStack(spacing: 8) {
            let extended = client.display?.tilingArea != nil
            HStack(spacing: 8) {
              tile(.left)
              tile(.right)
              if extended { tile(.fill) }
            }
            if client.canPairWindows, let item = client.workspaceItems.first(where: { $0.active && $0.canPair }) {
              Button("Pair with…", systemImage: "rectangle.split.2x1") {
                client.showOverlay(.pairing, startingWith: item)
              }.buttonStyle(.bordered).frame(minHeight: 44)
            }
            if extended {
              HStack(spacing: 8) {
                tile(.topLeft)
                tile(.topRight)
              }
              HStack(spacing: 8) {
                tile(.bottomLeft)
                tile(.bottomRight)
              }
            }
            HStack(spacing: 8) {
              tile(.center)
              if extended { tile(.restore, "arrow.uturn.backward") }
            }
            Divider().padding(.vertical, 3)
            HStack(spacing: 8) {
              tile(.zoom, "arrow.up.left.and.arrow.down.right")
              tile(.minimize, "minus.circle")
              tile(.close, "xmark.circle")
            }
          }
        }.scrollBounceBehavior(.basedOnSize)
      }
    }.padding(.horizontal, 16).padding(.vertical, 10)
  }

  private func tile(_ action: WindowAction, _ symbol: String? = nil) -> some View {
    let requiresButton = [WindowAction.close, .minimize, .zoom].contains(action)
    let enabled =
      action == .restore
      ? client.context.canRestore == true
      : (!requiresButton
        || client.context.buttons?.contains {
          $0.action == action && $0.enabled
        } != false)
    return Button {
      client.performWindow(action, token: token, at: point)
    } label: {
      VStack(spacing: 4) {
        if let symbol {
          Image(systemName: symbol).font(.title3)
        } else {
          LayoutGlyph(action: action)
        }
        Text(action.label).font(.subheadline).multilineTextAlignment(.center)
      }.frame(maxWidth: .infinity, minHeight: 61)
        .background(.quaternary, in: .rect(cornerRadius: 12))
        .contentShape(.rect(cornerRadius: 12))
    }
    .foregroundStyle(action == .close ? Color.red : Color.accentColor)
    .hoverEffect(.highlight).accessibilityLabel(action.label).disabled(!enabled)
  }
}

// Use the same geometry as the host. Fixed physical left and right also apply in RTL.
private struct LayoutGlyph: View {
  let action: WindowAction
  var body: some View {
    let box = CGRect(x: 0, y: 0, width: 30, height: 20)
    let current = box.insetBy(dx: 6, dy: 4)
    ZStack {
      RoundedRectangle(cornerRadius: 4).stroke(lineWidth: 1.4)
      if let r = action.target(in: box.insetBy(dx: 2, dy: 2), current: current) {
        RoundedRectangle(cornerRadius: 2).frame(width: r.width, height: r.height)
          .position(x: r.midX, y: r.midY)
      }
    }.frame(width: box.width, height: box.height).accessibilityHidden(true)
  }
}
