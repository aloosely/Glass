import ApplicationServices
import CoreImage.CIFilterBuiltins
import GlassCore
import SwiftUI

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
  private static let qrContext = CIContext()
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        Label("Glass Host", systemImage: "rectangle.on.rectangle").font(.title2.bold())
        Text(host.name).font(.headline).textSelection(.enabled)
        if let port = host.listenPort {
          Text("Port \(port)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            .textSelection(.enabled)
        }
        HStack {
          Circle().fill(host.sharing ? Color.green : Color.secondary).frame(width: 8, height: 8)
          Text(host.status).foregroundStyle(.secondary)
        }
        Button("Show diagnostics", systemImage: "waveform.path.ecg") {
          NSWorkspace.shared.open(SessionLog.directory)
        }.disabled(!FileManager.default.fileExists(atPath: SessionLog.directory.path))
        if host.sharing || host.code != nil {
          Button(host.sharing ? "Stop sharing" : "Cancel pairing", role: .destructive) {
            host.stop()
          }
          .buttonStyle(.borderedProminent)
        }
        if let code = host.code {
          if let image = qr(code) {
            Image(nsImage: image).interpolation(.none).resizable().frame(width: 166, height: 166)
              .padding(12).background(.white, in: RoundedRectangle(cornerRadius: 15)).frame(
                maxWidth: .infinity)
          }
          HStack {
            Text(code).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            Spacer()
            Button("Copy", systemImage: "doc.on.doc") {
              NSPasteboard.general.clearContents()
              NSPasteboard.general.setString(code, forType: .string)
            }.buttonStyle(.borderless).controlSize(.small)
          }
          Text(
            "Scan only with your iPad. This grants access until you forget it. Code expires in two minutes."
          ).font(.caption).foregroundStyle(.secondary)
        } else if let peer = host.trusted {
          HStack {
            Label("iPad · " + peer.prefix(6), systemImage: "ipad")
            Spacer()
            Button("Forget", role: .destructive) { host.forget() }
          }
          if !host.sharing && !host.paused {
            if host.bridge == nil {
              Button("Connect over USB…", systemImage: "cable.connector") { host.connectUSB() }
              Text("First choose Wait for USB on the paired iPad. Experimental.").font(.caption)
                .foregroundStyle(.secondary)
            } else {
              Button("Cancel USB") { host.cancelUSB() }
            }
          }
          if host.paused {
            Button("Resume sharing") { host.resume() }.buttonStyle(.borderedProminent)
          }
        } else {
          Button("Pair iPad") { host.pair() }.buttonStyle(.borderedProminent)
        }
        Divider()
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
            Toggle("Request 120 Hz", isOn: $host.experimental120)
            Button("Create iPad display") { host.createSpace() }
            Text(
              "Adds a display to macOS until you remove it or quit. Uses a private system interface."
            )
            .font(.caption).foregroundStyle(.secondary)
          }
        }
        Toggle("Allow window selection", isOn: $host.allowWindows).toggleStyle(.switch)
        if host.allowWindows {
          Text(
            "The paired iPad can list titles and view individual windows, including covered content."
          )
          .font(.caption).foregroundStyle(.secondary)
        }
        if host.sharing {
          Toggle("Allow desktop audio this session", isOn: $host.allowSound).toggleStyle(.switch)
          if host.allowSound {
            Text(
              host.soundOn
                ? "System audio is streaming to iPad."
                : "Enable Mac audio on the iPad to hear all desktop apps. No microphone."
            )
            .font(.caption).foregroundStyle(.secondary)
          }
          Toggle("Exchange files this session", isOn: $host.shareFiles).toggleStyle(.switch)
          if host.shareFiles {
            if host.filesReady {
              TransferPanel(host.exchange)
            } else {
              Text("Available while sharing a desktop.").font(.caption)
            }
          }
        }
        if host.control {
          Toggle("Share copied text this session", isOn: $host.shareText).toggleStyle(.switch)
            .disabled(!host.sharing || !host.accessibility)
          if host.shareText {
            Text(
              "The paired iPad can read or replace plain text on this Mac’s clipboard until disconnect."
            )
            .font(.caption).foregroundStyle(.secondary)
          }
        }
        Toggle("Allow remote control", isOn: $host.control).toggleStyle(.switch)
        if host.control && !host.accessibility {
          Button("Allow Accessibility…") {
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            settings("Accessibility")
          }
        }
        Toggle("Allow nearby wireless (AWDL)", isOn: $host.allowNearby).toggleStyle(.switch)
        Text("Keep off on home Wi-Fi to avoid periodic 100 ms radio stalls.").font(.caption)
          .foregroundStyle(.secondary)
        Toggle("Launch at login", isOn: $host.launchAtLogin).toggleStyle(.switch)
        Divider()
        HStack {
          Button("Refresh access") {
            host.permissions()
            host.restart()
          }
          Spacer()
          Button("Quit") {
            host.stop()
            NSApplication.shared.terminate(nil)
          }
        }
      }.padding(20)
    }.scrollBounceBehavior(.basedOnSize).frame(width: 348).frame(
      maxHeight: min(620, (NSScreen.main?.visibleFrame.height ?? 780) - 70)
    ).onAppear { host.permissions() }
  }
  func settings(_ key: String) {
    NSWorkspace.shared.open(
      URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + key)!)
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
