import ApplicationServices
import CoreImage.CIFilterBuiltins
import GlassCore
import SwiftUI
import SystemConfiguration

@main struct HostApp: App {
  @StateObject private var host = Host()
  var body: some Scene {
    MenuBarExtra {
      HostPanel(host: host)
    } label: {
      HostSymbol(exchange: host.exchange, sharing: host.sharing)
    }.menuBarExtraStyle(.window)
  }
}

private struct HostSymbol: View {
  @ObservedObject var exchange: FileExchange
  let sharing: Bool
  var body: some View {
    if exchange.phase == .offered || exchange.phase == .ready {
      Label("Glass Host · File waiting", systemImage: "tray.and.arrow.down.fill")
    } else {
      Label(
        "Glass Host",
        systemImage: sharing ? "rectangle.inset.filled.and.person.filled" : "rectangle.on.rectangle"
      )
    }
  }
}

struct HostPanel: View {
  @ObservedObject var host: Host
  @Environment(\.accessibilityReduceMotion) private var reduced
  private enum Page: String, CaseIterable {
    case connection = "Connection", access = "Access", general = "General"
  }
  @State private var page: Page = .connection
  @State private var confirmForget = false
  @State private var contentHeight: CGFloat = 250

  var body: some View {
    VStack(spacing: 0) {
      header.padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 12)
      Picker("Glass Host", selection: $page) {
        ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
      }.labelsHidden().pickerStyle(.segmented).padding(.horizontal, 16).padding(.bottom, 10)
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          switch page {
          case .connection: connection
          case .access: access
          case .general: general
          }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16)
          .padding(.top, 4).padding(.bottom, 16)
          .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = ceil($0) }
      }
      .scrollBounceBehavior(.basedOnSize).id(page).transition(.opacity)
      .frame(height: min(contentHeight, 478, (NSScreen.main?.visibleFrame.height ?? 780) - 230))
      Divider()
      HStack {
        Button("Refresh access", systemImage: "arrow.clockwise") {
          host.permissions()
          host.restart()
        }
        Spacer()
        Button("Quit Glass Host") {
          host.stop()
          NSApplication.shared.terminate(nil)
        }
      }.buttonStyle(.borderless).padding(.horizontal, 18).padding(.vertical, 12)
    }.frame(width: 376)
      .animation(reduced ? nil : .easeOut(duration: 0.15), value: page)
      .onAppear {
        host.permissions()
        if host.code != nil { page = .connection }
      }
      .confirmationDialog("Forget this iPad?", isPresented: $confirmForget, titleVisibility: .visible) {
        Button("Forget iPad", role: .destructive) { host.forget() }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("Sharing will stop. You’ll need to pair this iPad again to reconnect.")
      }
  }

  private var header: some View {
    HStack(spacing: 11) {
      Image(systemName: "rectangle.on.rectangle.fill")
        .font(.system(size: 20, weight: .medium)).symbolRenderingMode(.hierarchical)
        .foregroundStyle(.tint).frame(width: 40, height: 40)
        .background(Color.accentColor.opacity(0.12), in: .rect(cornerRadius: 12))
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 3) {
        Text("Glass Host").font(.title3.bold())
        HStack(spacing: 5) {
          Circle().fill(host.sharing ? Color.green : host.code != nil ? Color.accentColor : .secondary)
            .frame(width: 7, height: 7).accessibilityHidden(true)
          Text(host.status).font(.callout).foregroundStyle(.secondary).lineLimit(2)
        }
      }
      Spacer(minLength: 4)
      if host.sharing || host.code != nil {
        Button(host.sharing ? "Stop sharing" : "Cancel pairing", role: .destructive) {
          host.stop()
          page = .connection
        }.controlSize(.regular).buttonStyle(.bordered)
      }
    }
  }

  @ViewBuilder private var connection: some View {
    GroupBox {
      VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 10) {
          Image(systemName: "laptopcomputer").font(.title2).foregroundStyle(.secondary)
          VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: host.displayName).font(.headline).lineLimit(2)
            Text("Mac ID \(host.hostID)").font(.caption.monospaced()).foregroundStyle(.secondary)
          }.textSelection(.enabled)
          Spacer(minLength: 0)
          if host.code == nil, host.trusted == nil {
            Button("Pair iPad") { host.pair() }.buttonStyle(.borderedProminent)
          }
        }
        if let code = host.code {
          Divider()
          PairInvitation(code: code, remaining: { host.pairingSeconds }).id(code)
        } else if let peer = host.trusted {
          Divider()
          HStack {
            Label("iPad · " + peer.prefix(6), systemImage: "ipad")
            Spacer()
            if host.paused {
              Button("Resume sharing") { host.resume() }.buttonStyle(.borderedProminent)
            }
            Button("Forget…", role: .destructive) { confirmForget = true }
              .buttonStyle(.borderless)
          }
          if !host.sharing && !host.paused {
            if host.bridge == nil {
              Button("Connect over USB…", systemImage: "cable.connector") { host.connectUSB() }
              Text("First choose Wait for USB on the paired iPad. Experimental.")
                .font(.caption).foregroundStyle(.secondary)
            } else {
              Button("Cancel USB") { host.cancelUSB() }
            }
          }
          if host.sharing {
            Button("Session permissions", systemImage: "hand.raised") { page = .access }
          }
        } else {
          Text("Choose Pair iPad, then select this Mac in Glass on your iPad.")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if let port = host.listenPort {
          DisclosureGroup("Connect by address") {
            VStack(alignment: .leading, spacing: 6) {
              if let local = SCDynamicStoreCopyLocalHostName(nil) as String? {
                LabeledContent("Host", value: local + ".local")
              }
              LabeledContent("Port", value: String(port))
              LabeledContent("Mac ID", value: host.hostID)
            }.font(.callout.monospaced()).textSelection(.enabled).padding(.top, 6)
          }.font(.callout)
        }
      }.padding(8)
    }
    if host.code == nil || !host.recording {
      section("Desktop", icon: "display") {
        Picker(
          "Display",
          selection: Binding(
            get: { host.selected },
            set: { next in
              guard next != host.selected else { return }
              host.selected = next
              host.restart()
            })
        ) {
          ForEach(host.screens) { Text($0.name).tag($0.id) }
        }
        if !host.recording {
          Button("Allow Screen Recording…") {
            if !CGRequestScreenCaptureAccess() { settings("ScreenCapture") }
            host.permissions()
          }
        }
        if host.space != nil {
          Button("Remove extended display", role: .destructive) { host.removeSpace() }
        } else if !host.sharing && host.code == nil && GlassSpace.isSupported() {
          DisclosureGroup("Extended desktop · Experimental") {
            option("Request 120 Hz", isOn: $host.experimental120)
            Button("Create iPad display") { host.createSpace() }
            Text(
              "Adds a display to macOS until you remove it or quit. Uses a private system interface."
            )
            .font(.caption).foregroundStyle(.secondary)
          }
        }
      }
    }
  }

  @ViewBuilder private var access: some View {
    section("Mac access", icon: "hand.raised") {
      option("Allow remote control", isOn: $host.control)
      if host.control && !host.accessibility {
        Button("Allow Accessibility…") {
          _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
          settings("Accessibility")
        }
      }
      option("Allow window selection", isOn: $host.allowWindows)
      if host.allowWindows {
        Text(
          "The iPad can list titles and view covered windows. Remote control also allows arranging window pairs."
        )
        .font(.caption).foregroundStyle(.secondary)
      }
    }
    if host.sharing {
      section("This session", icon: "ipad") {
        if host.control && host.accessibility {
          if host.allowWindows {
            option("Share window previews", isOn: $host.sharePreviews)
            Text("Overview and the pair picker can show covered windows.")
              .font(.caption).foregroundStyle(.secondary)
          }
          DisclosureGroup("Apps the iPad can launch") {
            ForEach(Launchable.allCases) { app in
              option(app.rawValue, isOn: Binding(
                get: { host.approvedLaunches.contains(app) },
                set: { enabled in
                  if enabled { host.approvedLaunches.insert(app) }
                  else { host.approvedLaunches.remove(app) }
                }
              ))
            }
          }
        }
        option("Allow desktop audio", isOn: $host.allowSound)
        if host.allowSound {
          Text(
            host.soundOn
              ? "System audio is streaming to iPad."
              : "Enable Mac audio on the iPad to hear all desktop apps. No microphone."
          )
          .font(.caption).foregroundStyle(.secondary)
        }
        option("Exchange files", isOn: $host.shareFiles)
        if host.shareFiles {
          if host.filesReady {
            TransferPanel(host.exchange)
          } else {
            Text("Available while sharing a desktop.").font(.caption)
          }
        }
        if host.control {
          option("Share copied text", isOn: $host.shareText)
            .disabled(!host.sharing || !host.accessibility)
          if host.shareText {
            Text(
              "The paired iPad can read or replace plain text on this Mac’s clipboard until disconnect."
            )
            .font(.caption).foregroundStyle(.secondary)
          }
        }
      }
    } else {
      Label("Audio, file transfer, app launching and clipboard access are available during a session.",
            systemImage: "info.circle")
        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
  }

  @ViewBuilder private var general: some View {
    section("General", icon: "gearshape") {
      option("Launch at login", isOn: $host.launchAtLogin)
      Divider()
      option("Allow nearby wireless (AWDL)", isOn: $host.allowNearby)
      Text("Leave off when both devices are on the same Wi-Fi network.")
        .font(.caption).foregroundStyle(.secondary)
    }
    section("About Glass Host", icon: "info.circle") {
      if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
         let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
        LabeledContent("Version", value: "\(version) (\(build))")
      }
      Button("Show diagnostics", systemImage: "waveform.path.ecg") {
        NSWorkspace.shared.open(SessionLog.directory)
      }.disabled(!FileManager.default.fileExists(atPath: SessionLog.directory.path))
    }
  }

  private func option(_ title: String, isOn: Binding<Bool>) -> some View {
    Toggle(isOn: isOn) {
      Text(title).frame(maxWidth: .infinity, alignment: .leading)
    }.toggleStyle(.switch).controlSize(.small).frame(minHeight: 25)
  }

  private func section<Content: View>(_ title: String, icon: String,
                                      @ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 7) {
      Label(title, systemImage: icon).font(.headline).foregroundStyle(.secondary)
      GroupBox {
        VStack(alignment: .leading, spacing: 10) { content() }
          .frame(maxWidth: .infinity, alignment: .leading).padding(8)
      }
    }
  }

  func settings(_ key: String) {
    NSWorkspace.shared.open(
      URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + key)!)
  }
}

private struct PairInvitation: View {
  let code: String
  let remaining: () -> Int
  @State private var image: NSImage?
  @State private var revealed = false
  @State private var copied = false
  private static let qrContext = CIContext()

  var body: some View {
    VStack(spacing: 10) {
      if let image {
        Image(nsImage: image).interpolation(.none).resizable().frame(width: 156, height: 156)
          .padding(14).background(.white, in: .rect(cornerRadius: 16))
          .privacySensitive().accessibilityLabel("Pairing QR code for Glass on iPad")
      } else if !revealed {
        ProgressView().frame(width: 184, height: 184)
      }
      Text(image == nil && revealed ? "Enter this code in Glass on your iPad." : "Scan with Glass on your iPad.")
        .font(.headline)
      TimelineView(.periodic(from: .now, by: 1)) { _ in
        let seconds = remaining()
        Label(String(format: "Expires in %d:%02d", seconds / 60, seconds % 60), systemImage: "timer")
          .monospacedDigit().foregroundStyle(seconds <= 20 ? Color.orange : .secondary)
      }
      if image != nil {
        Button(revealed ? "Hide code" : "Show code") { revealed.toggle() }
          .buttonStyle(.borderless).foregroundStyle(.tint)
      }
      if revealed {
        HStack {
          Text(verbatim: grouped).font(.body.monospaced()).textSelection(.enabled).privacySensitive()
          Spacer(minLength: 5)
          Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") {
            NSPasteboard.general.clearContents()
            copied = NSPasteboard.general.setString(code, forType: .string)
          }.controlSize(.small)
        }.padding(9).background(.quaternary, in: .rect(cornerRadius: 9))
      }
      Text("Pair only your own iPad. It keeps access until you forget it.")
        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
    }.frame(maxWidth: .infinity)
      .onAppear {
        if image == nil { image = qr(code) }
        revealed = image == nil
      }
      .onDisappear { revealed = false }
      .task(id: copied) {
        guard copied else { return }
        do { try await Task.sleep(for: .seconds(2)); copied = false } catch {}
      }
  }

  private var grouped: String {
    let chars = Array(code.uppercased())
    return stride(from: 0, to: chars.count, by: 4).map { start in
      let joiner = start == 0 ? "" : (start.isMultiple(of: 16) ? "\n" : " ")
      return joiner + String(chars[start..<min(start + 4, chars.count)])
    }.joined()
  }

  func qr(_ code: String) -> NSImage? {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(("glass1:" + code).utf8)
    guard let result = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
      let cg = Self.qrContext.createCGImage(result, from: result.extent)
    else { return nil }
    return NSImage(cgImage: cg, size: .zero)
  }
}
