import GlassCore
import SwiftUI

struct CommandsView: View {
  @ObservedObject var client: Client
  var compact = false
  @State private var filter = ""

  var body: some View {
    Group {
      switch client.commandResult {
      case .list(let title, let rows, let back):
        let matches = rows.filter {
          filter.isEmpty || $0.title.localizedCaseInsensitiveContains(filter)
        }
        VStack(spacing: 0) {
          if compact {
            HStack {
              if back {
                Button { load(.parent) } label: {
                  Image(systemName: "chevron.left").frame(width: 44, height: 44)
                }.accessibilityLabel("Parent menu")
              }
              Text(verbatim: title).font(.headline).lineLimit(1)
              Spacer()
              Button { client.closeMenu() } label: {
                Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
              }.accessibilityLabel("Dismiss").keyboardShortcut(.cancelAction)
            }.padding(.horizontal, 8)
            Divider()
          } else { PanelFilter(label: "Find in this menu", text: $filter) }
          List {
            if back && !compact {
              Button("Parent menu", systemImage: "arrow.turn.up.left") { load(.parent) }
            }
            Section {
              ForEach(matches) { row in
                Button {
                  load(.choose(row.id))
                } label: {
                  HStack(spacing: 12) {
                    Image(systemName: "checkmark").font(.callout.bold())
                      .foregroundStyle(.tint).opacity(row.checked ? 1 : 0)
                    Text(verbatim: row.title).multilineTextAlignment(.leading)
                    Spacer()
                    if !row.shortcut.isEmpty {
                      Text(verbatim: row.shortcut).foregroundStyle(.secondary)
                    }
                    if row.submenu {
                      Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(
                        .tertiary)
                    }
                  }.frame(minHeight: 44).contentShape(Rectangle())
                    .padding(.top, row.startsGroup && filter.isEmpty ? 9 : 0)
                }
                .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 14))
                .listRowSeparator(compact && !row.startsGroup ? .hidden : .automatic)
                .buttonStyle(.plain)
                .disabled(!row.enabled)
                .opacity(row.enabled ? 1 : 0.42)
                .accessibilityAddTraits(row.checked ? .isSelected : [])
                .accessibilityHint(row.submenu ? "Opens submenu" : "Runs on Mac")
              }
            }
          }
          .listStyle(.plain)
          .overlay {
            if matches.isEmpty { ContentUnavailableView.search(text: filter) }
          }
        }
      case .unavailable:
        ContentUnavailableView {
          Label("Menu unavailable", systemImage: "menubar.rectangle")
        } description: {
          Text(
            "The app may have changed or may not share its menus. Try again or use a pointer on the desktop."
          )
        } actions: {
          Button("Reload menus") { load(.root) }.buttonStyle(.borderedProminent)
        }
      default: ProgressView("Reading Mac menus…")
      }
    }
    .onAppear { if !compact && client.commandResult == nil { load(.root) } }

  }

  private func load(_ request: MenuRequest) {
    filter = ""
    client.requestCommands(request)
  }
}
