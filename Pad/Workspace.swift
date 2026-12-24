import GlassCore
import SwiftUI

struct WorkspaceActions: View {
  @ObservedObject var client: Client
  var body: some View {
    if client.control, client.display?.profile != nil, !client.context.secure {
      Section("Workspace") {
        NavigationLink {
          RunningApps(client: client)
        } label: {
          Label("Switch app", systemImage: "square.grid.2x2")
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

private struct RunningApps: View {
  @ObservedObject var client: Client
  @State private var search = ""
  var body: some View {
    Group {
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
    .navigationTitle("Switch app")
    .searchable(text: $search, prompt: "Running apps")
    .toolbar { Button("Refresh", systemImage: "arrow.clockwise") { client.loadApps() } }
    .onAppear { client.loadApps() }
    .onDisappear { client.clearSessionActions() }
  }
}

struct PencilSettings: View {
  @AppStorage("pencilMenu") private var enabled = true
  @AppStorage("squeeze") private var squeeze = PencilAction.system.rawValue
  @AppStorage("doubleTap") private var doubleTap = PencilAction.system.rawValue
  var body: some View {
    Section {
      Toggle("Pencil gestures", isOn: $enabled)
      if enabled {
        action("Squeeze", $squeeze)
        action("Double-tap", $doubleTap)
      }
    } header: {
      Text("Apple Pencil")
    } footer: {
      Text(
        "Applies to the desktop. Glass respects gestures disabled or reserved for Shortcuts in iPad settings."
      )
    }
  }
  private func action(_ name: String, _ binding: Binding<String>) -> some View {
    Picker(name, selection: binding) {
      ForEach(PencilAction.allCases, id: \.self) { item in Text(item.rawValue).tag(item.rawValue) }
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
