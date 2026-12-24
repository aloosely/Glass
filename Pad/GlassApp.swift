import GlassCore
import SwiftUI

#if canImport(VisionKit)
  import VisionKit
#endif

@main struct GlassApp: App {
  @StateObject var client = Client()
  @Environment(\.scenePhase) private var phase
  var body: some Scene {
    WindowGroup {
      Root(client: client)
        .overlay {
          if phase != .active && client.target != nil { Color.black.ignoresSafeArea() }
        }
        .onChange(of: phase) {
          if phase != .active { client.release() }
          if phase == .background { client.enterBackground() }
          if phase == .active { client.enterForeground() }
        }
    }
  }
}
struct Root: View {
  @AppStorage("hideSessionShortcut") private var hideShortcut = false
  @ObservedObject var client: Client
  var body: some View {
    ZStack {
      if let mac = client.target {
        Color.black.ignoresSafeArea()
        if client.hasImage, let stream = client.stream, let display = client.display {
          Desktop(client: client, id: stream, screen: display.bounds)
            .id(client.viewID).ignoresSafeArea()
            .allowsHitTesting(!client.menu)
            .accessibilityHidden(client.menu)
            .accessibilityAction(named: "Session controls") { client.showMenu() }
          if client.presented && !client.menu && client.markup == nil {
            FileNotice(exchange: client.exchange) { client.showMenu() }
            if !hideShortcut { SessionHandle { client.showMenu() } }
          }
        }
        if !client.presented {
          VStack(spacing: 18) {
            ProgressView()
            Text(mac.name).font(.headline)
            Text(client.status).foregroundStyle(.secondary)
            Button("Cancel") { client.disconnect() }.buttonStyle(.glass)
          }.environment(\.colorScheme, .dark)
        }
        if client.controlHint {
          Text("Keep the window in front and tap a visible Mac button.").padding().glassEffect()
            .allowsHitTesting(false)
        }
        if let image = client.markup { Markup(image: image) { client.markup = nil } }
        if let page = client.panel, client.presented {
          SessionPanel(client: client, page: page)
        }
      } else {
        Chooser(client: client)
      }
    }
    .statusBarHidden(client.target != nil)
    .persistentSystemOverlays(client.target == nil ? .automatic : .hidden)
    .sheet(item: $client.pairing) { mac in PairView(client: client, mac: mac) }
    .onChange(of: client.presented) {
      UIApplication.shared.isIdleTimerDisabled = client.presented || client.waitingUSB
    }
    .onChange(of: client.target) {
      UIApplication.shared.isIdleTimerDisabled = client.presented || client.waitingUSB
    }
  }
}
private struct SessionHandle: View {
  var open: () -> Void
  @AppStorage("sessionLeft") private var left = false
  @AppStorage("sessionY") private var fraction = 0.35
  @GestureState private var drag = CGSize.zero
  var body: some View {
    GeometryReader { area in
      let width = area.size.width
      let height = max(1, area.size.height)
      let x: CGFloat = left ? 24 : width - 24
      Button(action: open) {
        Image(systemName: "slider.horizontal.3")
          .font(.body.weight(.semibold)).frame(width: 44, height: 48)
          .contentShape(Rectangle())
      }.buttonStyle(.plain).glassEffect(.regular.interactive(), in: .capsule)
        .opacity(drag == .zero ? 0.78 : 1)
        .accessibilityLabel("Session settings")
        .accessibilityHint("Drag to move this button to either edge.")
        .highPriorityGesture(
          DragGesture(minimumDistance: 10, coordinateSpace: .global)
            .updating($drag) { value, state, _ in state = value.translation }
            .onEnded { value in
              withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                left = x + value.translation.width < width / 2
                fraction = min(0.95, max(0.05, fraction + value.translation.height / height))
              }
            }
        )
        .position(
          x: max(24, min(width - 24, x + drag.width)),
          y: max(28, min(height - 28, height * fraction + drag.height)))
    }
  }
}
struct Chooser: View {
  @ObservedObject var client: Client
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorScheme) private var scheme
  @State private var showManual = false
  @State private var manualHost = UserDefaults.standard.string(forKey: "manualHost") ?? ""
  @State private var manualPort = UserDefaults.standard.string(forKey: "manualPort") ?? ""
  @State private var manualID = UserDefaults.standard.string(forKey: "manualID") ?? ""
  @State private var manualCode = ""
  var body: some View {
    ZStack {
      Color(uiColor: .systemGroupedBackground)
      RadialGradient(
        colors: [.blue.opacity(scheme == .dark ? 0.20 : 0.10), .clear], center: .top,
        startRadius: 0, endRadius: 560)
      ViewThatFits(in: .vertical) {
        content
        ScrollView { content }
      }
    }
    .overlay(alignment: .topTrailing) {
      Menu {
        Text(
          "Glass "
            + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
              ?? ""))
        Picker("Connection", selection: $client.route) {
          ForEach(Route.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        if !client.remembered.isEmpty {
          Menu("Wait for USB", systemImage: "cable.connector") {
            ForEach(client.remembered.keys.sorted(), id: \.self) { id in
              Button(client.remembered[id] ?? id) { client.waitForUSB(id) }
            }
          }
        }
        if FileManager.default.fileExists(atPath: client.log.current.path) {
          ShareLink(item: client.log.current) {
            Label("Export diagnostics", systemImage: "square.and.arrow.up")
          }
        }
        Button("Connect by address…", systemImage: "network") { showManual = true }
        Button("Refresh", systemImage: "arrow.clockwise") { client.browse() }
        ForEach(client.remembered.keys.sorted(), id: \.self) { id in
          Button("Forget \(client.remembered[id] ?? id)", role: .destructive) { client.forget(id) }
        }
      } label: {
        Image(systemName: "ellipsis").font(.title3.bold()).frame(width: 34, height: 34)
      }
      .accessibilityLabel("Connection options").buttonStyle(.glass).padding(24)
    }
    .sheet(isPresented: $showManual) {
      NavigationStack {
        Form {
          Section("Mac Address (LAN / Tailscale)") {
            TextField("IP or hostname (e.g. 100.64.0.1)", text: $manualHost)
              .textInputAutocapitalization(.never).autocorrectionDisabled()
              .keyboardType(.URL)
            TextField("Port", text: $manualPort).keyboardType(.numberPad)
            TextField("8-character Mac ID", text: $manualID)
              .textInputAutocapitalization(.never).autocorrectionDisabled()
            SecureField("32-character pairing code (first time)", text: $manualCode)
              .textInputAutocapitalization(.never).autocorrectionDisabled()
          }
          Button("Connect") {
            UserDefaults.standard.set(manualHost, forKey: "manualHost")
            UserDefaults.standard.set(manualPort, forKey: "manualPort")
            UserDefaults.standard.set(manualID, forKey: "manualID")
            showManual = false
            client.connectManual(
              host: manualHost, port: UInt16(manualPort) ?? 0, id: manualID,
              code: manualCode.isEmpty ? nil : manualCode)
          }
          .disabled(manualHost.isEmpty || (UInt16(manualPort) ?? 0) == 0 || manualID.count != 8)
        }
        .navigationTitle("Connect by Address")
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { showManual = false }
          }
        }
      }
    }
  }
  private var content: some View {
    VStack(spacing: 26) {
      VStack(spacing: 14) {
        Image(systemName: "rectangle.on.rectangle.fill").font(.system(size: 58, weight: .medium))
          .symbolRenderingMode(.palette).foregroundStyle(
            .linearGradient(
              colors: [.cyan, .blue, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing),
            .blue.opacity(0.35))
        Text("Glass").font(.system(.largeTitle, design: .default, weight: .bold))
      }
      if client.macs.isEmpty {
        VStack(spacing: 12) {
          HStack {
            ProgressView().controlSize(.small)
            Text("Looking for Macs").font(.headline)
          }
          if client.route != .automatic {
            Button("Use automatic discovery") { client.route = .automatic }
          }
          Text(
            client.route == .wired
              ? "Connect an Ethernet adapter to iPad or switch to automatic discovery."
              : "Open Glass Host in the Mac menu bar and choose Pair iPad."
          ).foregroundStyle(.secondary)
          if !client.remembered.isEmpty {
            ForEach(client.remembered.keys.sorted(), id: \.self) { id in
              Label((client.remembered[id] ?? id) + " · Offline", systemImage: "laptopcomputer")
                .font(.footnote).foregroundStyle(.secondary)
            }
            Button("Look again") { client.browse() }
          }
        }.padding(22)
      } else {
        VStack(spacing: 12) {
          ForEach(client.macs) { mac in
            Button {
              client.choose(mac)
            } label: {
              HStack(spacing: 18) {
                Image(systemName: "laptopcomputer").font(.largeTitle).foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 5) {
                  Text(mac.name).font(.headline)
                  Text(client.remembered[mac.id] == nil ? "Pair with Mac" : "Connect").font(
                    .subheadline
                  ).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
              }.padding(18).contentShape(Rectangle())
            }.buttonStyle(.plain).glassEffect(.regular.interactive(), in: .rect(cornerRadius: 24))
          }
        }
        Label("Hold two fingers on the desktop for settings.", systemImage: "hand.tap").font(
          .footnote
        ).foregroundStyle(.secondary)
      }
      if !client.status.isEmpty { Text(client.status).foregroundStyle(.secondary) }
    }.multilineTextAlignment(.center).frame(maxWidth: 460).padding(36)
      .animation(reduceMotion ? nil : .smooth, value: client.macs)
  }
}
struct PairView: View {
  @ObservedObject var client: Client
  let mac: Mac
  @State private var code = ""
  @State private var camera = false
  @Environment(\.dismiss) var dismiss
  var body: some View {
    NavigationStack {
      Form {
        Section {
          Text("Choose Pair iPad in Glass Host on \(mac.name). Scan the code or enter it below.")
          #if canImport(VisionKit)
            if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
              if camera {
                Scanner { value in client.pair(mac, code: value) }.frame(height: 240).clipShape(
                  .rect(cornerRadius: 16))
              } else {
                Button("Scan code", systemImage: "qrcode.viewfinder") { camera = true }
              }
            }
          #endif
          SecureField("32-character pairing code", text: $code).textInputAutocapitalization(.never)
            .autocorrectionDisabled().keyboardType(.asciiCapable)
          Button("Pair and connect") { client.pair(mac, code: code) }.disabled(
            NetworkPolicy.bootstrap(code) == nil)
        }
      }.navigationTitle("Pair with Mac")
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
    }
  }
}
#if canImport(VisionKit)
  struct Scanner: UIViewControllerRepresentable {
    let found: (String) -> Void
    class Coordinator: NSObject, DataScannerViewControllerDelegate {
      let found: (String) -> Void
      init(_ found: @escaping (String) -> Void) { self.found = found }
      func dataScanner(
        _ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
        allItems: [RecognizedItem]
      ) {
        for case .barcode(let item) in addedItems {
          guard let value = item.payloadStringValue, value.hasPrefix("glass1:") else { continue }
          let raw = String(value.dropFirst(7))
          guard NetworkPolicy.bootstrap(raw) != nil else { continue }
          dataScanner.stopScanning()
          found(raw)
          break
        }
      }
    }
    func makeCoordinator() -> Coordinator { Coordinator(found) }
    func makeUIViewController(context: UIViewControllerRepresentableContext<Scanner>)
      -> DataScannerViewController
    {
      let scanner = DataScannerViewController(
        recognizedDataTypes: [.barcode(symbologies: [.qr])], recognizesMultipleItems: false,
        isHighlightingEnabled: true)
      scanner.delegate = context.coordinator
      DispatchQueue.main.async { try? scanner.startScanning() }
      return scanner
    }
    func updateUIViewController(
      _ uiViewController: DataScannerViewController,
      context: UIViewControllerRepresentableContext<Scanner>
    ) {}
    static func dismantleUIViewController(
      _ uiViewController: DataScannerViewController, coordinator: Coordinator
    ) {
      uiViewController.stopScanning()
    }
  }
#endif
// This stays inside the desktop hierarchy. Opening settings must not change
// the scene's presentation, safe area, or status-bar ownership.
private struct SessionPanel: View {
  @ObservedObject var client: Client
  let page: Client.PanelPage

  private var title: String {
    switch page {
    case .settings: return "Session settings"
    case .apps: return "Switch app"
    case .windows: return "Choose a window"
    case .commands:
      if case .list(let title, _, _) = client.commandResult { return title }
      return "Mac menus"
    }
  }

  var body: some View {
    ZStack(alignment: .trailing) {
      Color.black.opacity(0.30).ignoresSafeArea()
        .contentShape(Rectangle()).onTapGesture { client.closeMenu() }
        .accessibilityHidden(true)
      VStack(spacing: 0) {
        HStack(spacing: 8) {
          if page != .settings {
            Button {
              client.showPage(.settings)
            } label: {
              Image(systemName: "chevron.left").frame(width: 44, height: 44)
            }.accessibilityLabel("Back to settings")
          }
          Text(verbatim: title).font(.headline).lineLimit(1)
          Spacer(minLength: 4)
          if page == .windows || page == .apps {
            Button {
              if page == .windows { client.loadWindows() } else { client.loadApps() }
            } label: {
              Image(systemName: "arrow.clockwise").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Refresh")
          }
          Button("Done") { client.closeMenu() }.fontWeight(.semibold).frame(minHeight: 44)
        }.padding(.horizontal, 20).padding(.vertical, 6)
        Divider()
        Group {
          switch page {
          case .settings: Controls(client: client)
          case .commands: CommandsView(client: client)
          case .windows: WindowPicker(client: client)
          case .apps: RunningApps(client: client)
          }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      .frame(maxWidth: 450, maxHeight: 790)
      .background(Color(uiColor: .systemGroupedBackground))
      .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
      .shadow(color: .black.opacity(0.2), radius: 16, y: 4)
      .padding(12)
      .accessibilityAddTraits(.isModal)
      .accessibilityAction(.escape) { client.closeMenu() }
    }
  }
}

struct PanelFilter: View {
  let label: String
  @Binding var text: String
  var body: some View {
    TextField(label, text: $text)
      .textFieldStyle(.roundedBorder).autocorrectionDisabled()
      .textInputAutocapitalization(.never).padding(.horizontal).padding(.vertical, 8)
  }
}

struct Controls: View {
  @AppStorage("hideSessionShortcut") private var hideShortcut = false
  @ObservedObject var client: Client
  var body: some View {
    Form {
      Section {
        Picker("View", selection: $client.mode) {
          ForEach(Mode.allCases, id: \.self) { Text($0.rawValue) }
        }.pickerStyle(.segmented)
        if client.control && !client.context.secure, let name = client.context.application {
          Button("Menus for " + name, systemImage: "menubar.rectangle") {
            client.showPage(.commands)
          }
        }
        if client.control {
          HStack {
            Button("Keyboard", systemImage: "keyboard") {
              client.requestDraft = false
              client.closeMenu()
              client.keyboardRequest += 1
            }
            Spacer()
            Button("Scribble", systemImage: "pencil.and.scribble") {
              client.requestDraft = true
              client.closeMenu()
              client.keyboardRequest += 1
            }
          }.buttonStyle(.borderless).disabled(client.context.secure)
        }
        Button("Mark up screen", systemImage: "pencil.tip") {
          client.markup = client.snapshot?()
          client.closeMenu()
        }
        if let window = client.display?.window {
          Label(
            window.application + (client.pressControls ? " · Buttons only" : " · View only"),
            systemImage: "macwindow")
        } else if !client.control {
          Text("View only. Allow remote control and Accessibility on your Mac.").foregroundStyle(
            .secondary)
        }
      } footer: {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
          Text(client.stats).font(.caption.monospacedDigit()).lineLimit(2)
        }
      }
      WorkspaceActions(client: client)
      if client.display?.fileSharing == true {
        Section("Exchange files") { TransferPanel(client.exchange) }
      }
      if let display = client.display {
        Section("Display") {
          if display.allowsWindows == true {
            Button {
              client.showPage(.windows)
            } label: {
              Label("Choose a window", systemImage: "macwindow")
            }
          }
          if display.audioAvailable == true {
            Toggle(
              "Mac audio",
              isOn: Binding(get: { display.audioActive == true }, set: client.setSound))
            if client.soundProblem {
              Text("Check the iPad audio output, then try again.").foregroundStyle(.secondary)
            }
          }
          if let profile = display.profile {
            Picker(
              "Stream quality", selection: Binding(get: { profile }, set: { client.profile($0) })
            ) {
              ForEach(
                StreamProfile.allCases.filter {
                  ($0 != .highRefresh || display.supportsHighRefresh)
                    && ($0 != .text || display.lowLatency == true)
                    && ($0 != .responsive || display.pacing == true)
                    && ($0 != .balanced || display.pacing != true || profile == .balanced)
                }, id: \.self
              ) { Text($0.label).tag($0) }
            }
            Text(
              profile == .responsive
                ? "Favors quick input and smooth motion. Up to 1920 pixels wide at 60 fps."
                : profile == .text
                  ? "Favors small text and fine detail. Sharpening eases while the desktop moves."
                  : profile == .economy
                    ? "Up to 30 fps and 1440 pixels on the long edge for windows."
                    : (profile == .highRefresh
                      ? "120 fps target. Check rendered updates during motion."
                      : "Up to 60 fps. Adjusts to network delays and restores detail when motion stops.")
            )
            .font(.footnote).foregroundStyle(.secondary)
          }
          if display.window != nil {
            if display.windowControls == true {
              Toggle("Tap visible Mac buttons", isOn: $client.pressControls)
              Text(
                "Requires an exposed, focused window. Use the desktop for typing, scrolling and dragging."
              )
              .font(.footnote).foregroundStyle(.secondary)
            }
            if display.canRefit == true {
              Button("Refit resized window", systemImage: "arrow.up.left.and.arrow.down.right") {
                client.refitWindow()
              }
            }
            if display.canReveal == true {
              Button("Bring forward on desktop", systemImage: "macwindow.on.rectangle") {
                client.reveal()
              }
            }
            Button("Return to desktop", systemImage: "display") {
              client.select(display.id, client.codec)
            }
          } else {
            Picker(
              "Screen",
              selection: Binding(get: { display.id }, set: { client.select($0, client.codec) })
            ) {
              ForEach(client.displays) { Text($0.name).tag($0.id) }
            }
            Picker(
              "Codec",
              selection: Binding(get: { client.codec }, set: { client.select(display.id, $0) })
            ) {
              ForEach(Codec.allCases, id: \.self) { Text($0.rawValue) }
            }
            Button("Match iPad Display (120 Hz)", systemImage: "aspectratio") {
              let screen = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen
              let size = screen?.bounds.size ?? CGSize(width: 1210, height: 834)
              let supports120 = (screen?.maximumFramesPerSecond ?? 60) >= 120
              client.matchIPadDisplay(size: size, highRefresh: supports120)
              client.closeMenu()
            }
          }
        }
        if client.control {
          Section {
            Picker("Finger input", selection: $client.controls.trackpad) {
              Text("Direct touch").tag(false)
              Text("Trackpad").tag(true)
            }.pickerStyle(.segmented)
            Toggle("Reverse finger scrolling", isOn: $client.controls.invertScroll)
            if client.trackpad {
              VStack(alignment: .leading) {
                LabeledContent(
                  "Pointer speed",
                  value: client.controls.gain.formatted(.percent.precision(.fractionLength(0))))
                Slider(
                  value: Binding(
                    get: { client.controls.gain }, set: { client.controls.pointerSpeed = $0 }),
                  in: 0.4...2, step: 0.1
                ).accessibilityLabel("Pointer speed")
              }
            }
            Picker(
              "Hold before dragging",
              selection: Binding(
                get: { client.controls.delay }, set: { client.controls.dragDelay = $0 })
            ) {
              Text("Short").tag(0.14)
              Text("Standard").tag(0.23)
              Text("Long").tag(0.36)
            }
          } header: {
            Text("Touch for this Mac")
          } footer: {
            Text(
              client.trackpad
                ? "Slide to move the pointer. Tap to click. Pause then drag to select. Scroll with two fingers. Pinch to zoom."
                : "Tap to click, swipe to scroll, pause to drag. Tap with two fingers for a right click. Two fingers scroll in Fit and pan when zoomed. Tap with three fingers to zoom or reset."
            )
          }
          Section("Keyboard for this Mac") {
            Picker("Keyboard", selection: $client.controls.remap) {
              Text("Standard").tag(0)
              Text("Swap Option and Command").tag(1)
              Text("Swap Control and Command").tag(2)
            }
            Toggle("Mac keys above the keyboard", isOn: $client.controls.macStrip)
            Toggle(
              "Open keyboard on text field taps",
              isOn: Binding(
                get: { client.controls.autoKeyboard ?? true },
                set: { client.controls.autoKeyboard = $0 }))
          }
        }
        PencilSettings()
        if client.control, display.stylus == true {
          Section {
            Toggle(
              "Send tablet pressure and tilt",
              isOn: Binding(
                get: { client.controls.pencilPressure ?? false },
                set: { client.controls.pencilPressure = $0 }))
          } footer: {
            Text(
              "Experimental. Includes Pencil rotation. Mac drawing apps may require a hardware tablet driver."
            )
          }
        }
      }
      Section {
        Toggle(
          "Show settings button",
          isOn: Binding(get: { !hideShortcut }, set: { hideShortcut = !$0 }))
      } footer: {
        Text(
          "Drag the button to either edge. You can always hold two fingers still to open settings."
        )
      }
      Section {
        if client.display?.diagnostics == true {
          Toggle(
            "Send diagnostics to Mac",
            isOn: Binding(
              get: { client.controls.sendDiagnostics ?? true },
              set: { client.controls.sendDiagnostics = $0 }))
        }
        ShareLink(item: client.log.current) {
          Label("Export diagnostics", systemImage: "square.and.arrow.up")
        }
      } header: {
        Text("Performance")
      } footer: {
        Text(
          "Records input response times, video and GPU timing, queue counts, connection type, quality mode and thermal state. Sharing sends live samples only to this paired Mac. No screen content, typing or touch locations are recorded."
        )
      }
      Section("Macs") {
        ForEach(client.macs.filter { $0.id != client.target?.id }) { mac in
          Button(mac.name, systemImage: "laptopcomputer") { client.choose(mac) }
        }
        Button("Disconnect", role: .destructive) { client.disconnect() }
      }
      Section {
        LabeledContent(
          "Glass for iPad",
          value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "")
      }
    }.pickerStyle(.menu).accessibilityIdentifier("settingsList")
  }
}
