import GlassCore
import SwiftUI

struct SwitchingSettings: View {
  @AppStorage("hideQuickDock") private var hideDock = false
  @AppStorage("workspaceSidebar") private var sidebar = true
  @AppStorage("dockCollapsed") private var collapsed = false
  @AppStorage("dockTop") private var dockTop = false
  @AppStorage("windowPalette") private var palette = false
  @AppStorage("oneTapClose") private var oneTap = false
  @AppStorage("askForWindow") private var ask = false
  @AppStorage("iconsOnly") private var iconsOnly = false
  @ObservedObject var client: Client
  var body: some View {
    Form {
      if client.workspaceAvailable {
        Section {
          Picker("App switcher", selection: Binding(
            get: { hideDock ? 2 : (sidebar ? 1 : 0) },
            set: { value in
              hideDock = value == 2
              sidebar = value == 1
              collapsed = false
            }
          )) {
            Text("Quick Dock").tag(0)
            Text("Sidebar").tag(1)
            Text("Hidden").tag(2)
          }.pickerStyle(.segmented)
          if !hideDock && !sidebar {
            Picker("Dock position", selection: $dockTop) {
              Text("Bottom").tag(false)
              Text("Top").tag(true)
            }
            Toggle("Choose from multiple windows", isOn: $ask)
          }
        } header: { Text("App switcher") } footer: {
          if hideDock {
            Text("Hold two fingers on the desktop to reach search and window overview.")
          } else if sidebar {
            Text(client.canPairWindows
              ? "Swipe a window from the sidebar toward the desktop to start a pair. Narrow windows use the Dock."
              : "The sidebar keeps recent windows beside the desktop. Narrow windows use the Dock.")
          } else {
            Text("Tap an app to return to it. Tap its count to choose a specific window.")
          }
        }
        Section {
          Button("Quick search", systemImage: "magnifyingglass") { client.showOverlay(.find) }
          Button("Window overview", systemImage: "square.grid.2x2") { client.showOverlay(.overview(nil)) }
          if client.canPairWindows {
            Button("Pair windows", systemImage: "rectangle.split.2x1") { client.showOverlay(.pairing) }
          }
          if client.display?.previews == true {
            Toggle("Show window previews", isOn: Binding(get: { !iconsOnly }, set: { iconsOnly = !$0 }))
          }
        } footer: {
          if client.display?.allowsWindows != true {
            Text("Turn on Allow window selection in Glass Host to choose individual windows.")
          } else if client.canPairWindows {
            Text("Pair two windows in the same Space. Hold a saved pair to swap sides or remove it. Pairs reset when the stream changes.")
          }
        }
        if client.canPairWindows && !client.history.pairs.isEmpty {
          Section("Saved pairs") {
            ForEach(client.history.sidebarPairs, id: \.self) { pair in
              if let (a, b) = pair.members(in: client.workspaceItems) {
                HStack {
                  Button { client.openPair(pair) } label: {
                    VStack(alignment: .leading) {
                      Text(verbatim: a.label).lineLimit(1)
                      Text(verbatim: b.label).lineLimit(1)
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                  }.accessibilityLabel("Open pair, \(a.label) and \(b.label)")
                  Button { client.openPair(pair.swapped) } label: {
                    Image(systemName: "arrow.left.arrow.right").frame(width: 44, height: 44)
                  }.accessibilityLabel("Swap sides")
                  Button(role: .destructive) { client.forgetPair(pair) } label: {
                    Image(systemName: "minus.circle").frame(width: 44, height: 44)
                  }.accessibilityLabel("Remove pair")
                }.buttonStyle(.borderless)
              }
            }
          }
        }
      } else {
        Text("Switching is available while controlling a desktop outside secure fields.")
      }
      Section {
        Toggle("Show window controls before acting", isOn: $palette)
        Toggle("Confirm close", isOn: Binding(get: { !oneTap }, set: { oneTap = !$0 }))
      } header: { Text("Window buttons") } footer: {
        Text("Hold the green window button to arrange a window.")
      }
    }.accessibilityIdentifier("switchingList")
  }
}

struct WorkspaceActions: View {
  @ObservedObject var client: Client
  var body: some View {
    if client.control, client.display?.profile != nil, !client.context.secure {
      Section("Mac actions") {
        if !client.workspaceAvailable {
          Button("Switch app", systemImage: "square.grid.2x2") { client.showPage(.apps) }
        }
        if let window = client.context.window {
          Menu {
            ForEach(MacShortcut.allCases, id: \.self) { item in
              Button(item.rawValue) { client.shortcut(item, window: window) }
            }
          } label: {
            Label("Mac shortcuts", systemImage: "command")
          }.id(window)
        }
      }
      if let session = client.stream, client.display?.textSharing == true,
        client.context.window != nil
      {
        Section {
          Button("Copy Mac text to iPad", systemImage: "doc.on.clipboard") {
            client.transfer(nil, session: session)
          }
          HStack {
            Text("Replace Mac clipboard")
            Spacer()
            PasteButton(payloadType: String.self) { values in
              if let text = values.first { client.transfer(text, session: session) }
            }
          }
        } header: {
          Text("Copied text")
        } footer: {
          Text(
            client.transferStatus.isEmpty
              ? "Transfer up to 8 KB of plain text once. Paste replaces the Mac clipboard. Avoid secrets."
              : client.transferStatus)
        }.disabled(client.transferring)
      }
    }
  }
}

struct RunningApps: View {
  @ObservedObject var client: Client
  @State private var search = ""
  var body: some View {
    VStack(spacing: 0) {
      PanelFilter(label: "Running apps", text: $search)
      if let items = client.applications {
        let filtered = items.filter {
          search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)
        }
        if items.isEmpty {
          ContentUnavailableView(
            "Refresh the app list", systemImage: "arrow.clockwise",
            description: Text("Choices expire when the desktop changes or the list gets old."))
        } else if filtered.isEmpty {
          ContentUnavailableView.search(text: search)
        } else {
          List(filtered) { app in
            Button {
              client.activate(app)
            } label: {
              HStack {
                Label(app.name, systemImage: "macwindow")
                Spacer()
                if app.name == client.context.application {
                  Image(systemName: "checkmark").foregroundStyle(.tint)
                }
              }.frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain)
          }
        }
      } else {
        ProgressView("Finding running apps…")
      }
    }
    .onAppear { client.loadApps() }

  }
}

struct PencilSettings: View {
  @ObservedObject var client: Client
  @AppStorage("pencilMenu") private var enabled = true
  @AppStorage("squeeze") private var squeeze = PencilAction.system.rawValue
  @AppStorage("doubleTap") private var doubleTap = PencilAction.system.rawValue
  var body: some View {
    Section {
      Picker("Pencil hover", selection: Binding(
        get: { !client.control && client.controls.hoverMode != .off ? .local : client.controls.hoverMode ?? .pointer },
        set: { client.controls.hoverMode = $0 })) {
          ForEach(PencilHoverMode.allCases.filter { client.control || $0 != .pointer }, id: \.self) {
            Text($0.rawValue).tag($0)
          }
        }
      Toggle("Pencil gestures", isOn: $enabled)
      if enabled {
        action("Squeeze", $squeeze)
        action("Double-tap", $doubleTap)
      }
    } header: {
      Text("Apple Pencil")
    } footer: {
      Text(
        "On supported iPads, hover to aim without clicking. Preview only keeps the Mac pointer still. Window shortcuts require desktop control. Gestures reserved for Shortcuts stay with iPadOS."
      )
    }
  }
  private func action(_ name: String, _ binding: Binding<String>) -> some View {
    Picker(name, selection: binding) {
      ForEach(PencilAction.allCases, id: \.self) { item in
        let workspace = [PencilAction.search, .overview, .back].contains(item)
        Text(item.rawValue).tag(item.rawValue)
          .disabled((workspace && !client.workspaceAvailable) || (item == .arrange && !client.control))
      }
    }
  }
}

struct FileNotice: View {
  @ObservedObject var exchange: FileExchange
  let review: () -> Void
  @State private var visible = false
  var body: some View {
    VStack {
      if visible {
        Button(action: review) {
          Label(
            exchange.phase == .ready ? "Save received file" : "Review incoming file",
            systemImage: "tray.and.arrow.down"
          ).padding(8)
        }.buttonStyle(.glass).padding(.top, 16)
      }
      Spacer()
    }
    .task(id: exchange.phase) {
      visible = exchange.phase == .offered || exchange.phase == .ready
      guard visible else { return }
      try? await Task.sleep(for: .seconds(6))
      if !Task.isCancelled { visible = false }
    }
  }
}
