import GlassCore
import SwiftUI

struct WindowPicker: View {
  @ObservedObject var client: Client
  @State private var query = ""

  var body: some View {
    Group {
      if let windows = client.windows {
        let results = windows.filter {
          query.isEmpty || $0.application.localizedCaseInsensitiveContains(query)
            || $0.title.localizedCaseInsensitiveContains(query)
        }
        if results.isEmpty {
          if query.isEmpty {
            ContentUnavailableView(
              "No windows available", systemImage: "macwindow",
              description: Text("Check the selected display, then refresh."))
          } else {
            ContentUnavailableView.search(text: query)
          }
        } else {
          List {
            Section {
              ForEach(results) { window in
                Button {
                  client.watch(window)
                } label: {
                  HStack(spacing: 14) {
                    Image(systemName: "macwindow").font(.title2).foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 4) {
                      Text(verbatim: window.application).font(.headline)
                      if !window.title.isEmpty {
                        Text(verbatim: window.title).foregroundStyle(.secondary).lineLimit(2)
                      }
                    }
                    Spacer()
                    Image(systemName: "eye").foregroundStyle(.secondary)
                  }.frame(minHeight: 50).contentShape(Rectangle())
                }.buttonStyle(.plain)
              }
            } footer: {
              Text(
                "Window sharing starts view-only. Covered content can remain visible. Button access requires a visible, focused Mac window."
              )
            }
          }
        }
      } else {
        ProgressView("Looking for windows…")
      }
    }
    .navigationTitle("Choose a window")
    .navigationBarTitleDisplayMode(.inline)
    .searchable(text: $query, prompt: "App or window title")
    .toolbar {
      Button("Refresh", systemImage: "arrow.clockwise") { client.loadWindows() }
        .disabled(client.windows == nil)
    }
    .onAppear { client.loadWindows() }
    .onDisappear { client.clearWindows() }
  }
}
