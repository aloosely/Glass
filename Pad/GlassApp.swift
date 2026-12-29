import GlassCore
import SwiftUI

#if canImport(VisionKit)
  import VisionKit
#endif

@main struct GlassApp: App {
  @StateObject var client = Client()
  @Environment(\.scenePhase) private var phase
  #if DEBUG && targetEnvironment(simulator)
    // Launch arguments take precedence over AppStorage writes. Use a separate,
    // writable suite so collapse, expand and layout changes work during a test.
    private static let probeDefaults: UserDefaults = {
      let process = ProcessInfo.processInfo
      let suite = "com.brianchen.glass.pad.workspaceProbe"
      guard process.arguments.contains("-GlassSettingsProbe"),
        let store = UserDefaults(suiteName: suite) else { return .standard }
      store.setPersistentDomain([
        "workspaceSidebar": !process.arguments.contains("-GlassProbeDock")
      ], forName: suite)
      return store
    }()
  #endif
  var body: some Scene {
    WindowGroup {
      Root(client: client)
        #if DEBUG && targetEnvironment(simulator)
          .defaultAppStorage(Self.probeDefaults)
        #endif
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
  @Environment(\.accessibilityReduceMotion) private var reduced
  @AppStorage("hideQuickDock") private var hideDock = false
  @AppStorage("hideSessionShortcut") private var hideShortcut = false
  @AppStorage("workspaceSidebar") private var sidebar = true
  @AppStorage("dockCollapsed") private var collapsed = false
  @ObservedObject var client: Client
  var body: some View {
    GeometryReader { area in
      let wide = area.size.width >= 700 && area.size.height + area.safeAreaInsets.bottom >= 440
      let useSidebar = client.workspaceAvailable && !client.controlsHidden && !hideDock && sidebar && wide
      session(sidebar: useSidebar, inset: useSidebar && !collapsed ? WorkspaceSidebar.width : 0)
    }
  }
  private func session(sidebar: Bool, inset: CGFloat) -> some View {
    ZStack {
      if let mac = client.target {
        Color.black.ignoresSafeArea()
        if client.hasImage, let stream = client.stream, let display = client.display {
          Desktop(client: client, id: stream, screen: display.bounds)
            .id(client.viewID).padding(.leading, inset).ignoresSafeArea()
            .transaction { $0.animation = nil }
            .allowsHitTesting(!client.menu)
            .accessibilityHidden(client.menu)
            .accessibilityAction(named: "Session controls") { client.showMenu() }
          if client.presented && client.markup == nil {
            if !client.controlsHidden {
              ZStack {
                if sidebar {
                  WorkspaceSidebar(client: client)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(reduced ? .opacity : .move(edge: .leading).combined(with: .opacity))
                } else if client.workspaceAvailable && !hideDock {
                  QuickDock(client: client)
                    .transition(reduced ? .opacity : .scale(scale: 0.96).combined(with: .opacity))
                }
                if !hideShortcut {
                  SessionHandle { client.showMenu() }.padding(.leading, inset)
                }
              }
              .animation(reduced ? nil : .snappy(duration: 0.24), value: sidebar)
              .opacity(client.panel == nil && client.overlay == nil ? 1 : 0)
              .animation(reduced ? nil : .easeOut(duration: 0.16), value: client.menu)
              .allowsHitTesting(!client.menu).accessibilityHidden(client.menu)
            }
            if !client.menu { FileNotice(exchange: client.exchange) { client.showMenu() } }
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
        ZStack {
          if client.presented && (client.overlay != nil || client.menuAnchor != nil) {
            WorkspaceLayer(client: client, leadingInset: inset).ignoresSafeArea(.container)
              .transition(.opacity)
          } else if let page = client.panel, client.presented {
            SessionPanel(client: client, page: page)
              .transition(.opacity)
          }
        }
        .animation(reduced ? nil : .easeOut(duration: 0.18), value: client.overlay != nil)
        .animation(reduced ? nil : .easeOut(duration: 0.2), value: client.panel != nil)
        if let pending = client.switching {
          SwitchProgress(title: client.switchingTitle).id(pending)
        }
        if !client.workspaceNotice.isEmpty {
          Text(client.workspaceNotice).font(.callout).padding(14).glassEffect()
            .padding(.top, 15).frame(maxHeight: .infinity, alignment: .top).allowsHitTesting(false)
        }
      } else {
        Chooser(client: client)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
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
private struct SwitchProgress: View {
  let title: String
  @Environment(\.accessibilityReduceMotion) private var reduced
  @State private var waiting = false
  var body: some View {
    // Block taps immediately. Avoid flashing a spinner over a quick switch.
    ZStack {
      Color.clear.contentShape(Rectangle()).ignoresSafeArea().onTapGesture {}
      if waiting {
        HStack(spacing: 12) {
          ProgressView()
          Text(verbatim: title).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
        }.padding(.horizontal, 20).padding(.vertical, 14).glassEffect(in: .capsule)
          .frame(maxWidth: 340).padding(.horizontal)
          .transition(reduced ? .opacity : .opacity.combined(with: .scale(scale: 0.94)))
      }
    }
    .accessibilityAddTraits(.isModal)
    .animation(reduced ? nil : .snappy(duration: 0.2), value: waiting)
    .task {
      do { try await Task.sleep(for: .milliseconds(220)); waiting = true } catch {}
    }
  }
}
private struct SessionHandle: View {
  var open: () -> Void
  @AppStorage("sessionLeft") private var left = false
  @AppStorage("sessionY") private var fraction = 0.35
  @GestureState private var drag = CGSize.zero
  @Environment(\.accessibilityReduceMotion) private var reduced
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
              withAnimation(reduced ? nil : .spring(response: 0.28, dampingFraction: 0.82)) {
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
  @State private var pendingAddress: ManualAddress?
  @State private var forgetting: String?
  @State private var showHelp = false
  private var address: ManualAddress? {
    ManualAddress(host: manualHost, port: manualPort, id: manualID)
  }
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
          Button("Forget \(client.remembered[id] ?? id)", role: .destructive) { forgetting = id }
        }
      } label: {
        Image(systemName: "ellipsis").font(.title3.bold()).frame(width: 34, height: 34)
      }
      .accessibilityLabel("Connection options").buttonStyle(.glass).padding(24)
    }
    .confirmationDialog(
      "Forget this Mac?",
      isPresented: Binding(
        get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }),
      titleVisibility: .visible, presenting: forgetting
    ) { id in
      Button("Forget Mac", role: .destructive) { client.forget(id) }
    } message: { id in
      Text(
        "This removes the pairing and input settings for " + (client.remembered[id] ?? id)
          + ". Choose Forget in Glass Host before pairing again.")
    }
    .sheet(
      isPresented: $showManual,
      onDismiss: {
        if let pendingAddress { client.connectManual(pendingAddress, code: manualCode) }
        pendingAddress = nil
        manualCode = ""
      }
    ) {
      NavigationStack {
        Form {
          Section {
            TextField("Hostname or IP address", text: $manualHost)
              .textInputAutocapitalization(.never).autocorrectionDisabled()
              .keyboardType(.URL)
            TextField("Port", text: $manualPort).keyboardType(.numberPad)
            TextField("8-character Mac ID", text: $manualID)
              .textInputAutocapitalization(.never).autocorrectionDisabled()
            SecureField("32-character pairing code (first time)", text: $manualCode)
              .textInputAutocapitalization(.never).autocorrectionDisabled()
          } header: {
            Text("Glass Host")
          } footer: {
            Text(
              "Find the hostname, current port and eight-character ID in the Mac menu bar. Leave the pairing code blank to use a saved pairing or scan a QR code."
            )
          }
          if !manualCode.isEmpty && NetworkPolicy.bootstrap(manualCode) == nil {
            Text("Enter all 32 characters of the pairing code or clear the field.")
              .foregroundStyle(.red)
          }
          if !manualID.isEmpty && !manualPort.isEmpty && !manualHost.isEmpty && address == nil {
            Text(
              "Use a hostname without a URL scheme, a port from 1 to 65535 and an ID with eight characters from 0–9 or A–F."
            )
            .foregroundStyle(.red)
          }
          Button("Connect") {
            guard let address else { return }
            UserDefaults.standard.set(address.host, forKey: "manualHost")
            UserDefaults.standard.set(String(address.port), forKey: "manualPort")
            UserDefaults.standard.set(address.id, forKey: "manualID")
            pendingAddress = address
            showManual = false
          }
          .disabled(
            address == nil || (!manualCode.isEmpty && NetworkPolicy.bootstrap(manualCode) == nil))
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
          HStack(spacing: 9) {
            ProgressView().controlSize(.small)
            Text("Looking for Macs").font(.headline)
          }.padding(.bottom, 2)
          if client.route != .automatic {
            Button("Use automatic discovery") { client.route = .automatic }
          }
          Text(
            client.route == .wired
              ? "Connect an Ethernet adapter to iPad or switch to automatic discovery."
              : "On your Mac, open Glass Host in the menu bar and choose Pair iPad."
          ).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          if !client.remembered.isEmpty {
            ForEach(client.remembered.keys.sorted(), id: \.self) { id in
              Label((client.remembered[id] ?? id) + " · Offline", systemImage: "laptopcomputer")
                .font(.footnote).foregroundStyle(.secondary)
            }
          }
          ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { discoveryButtons }
            VStack(spacing: 10) { discoveryButtons }
          }.controlSize(.large).padding(.vertical, 6)
          Button(showHelp ? "Hide connection help" : "Can’t find your Mac?") { showHelp.toggle() }
          if showHelp {
            VStack(alignment: .leading, spacing: 12) {
              Label(
                "Keep your Mac awake and unlocked. Connect both devices to the same network.",
                systemImage: "wifi")
              Label(
                "In Glass Host, allow Screen Recording. Choose Pair iPad or Resume sharing if paused.",
                systemImage: "macbook")
              Label("Allow Local Network access for Glass on both devices.", systemImage: "network")
              Button("Open iPad settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                  UIApplication.shared.open(url)
                }
              }
            }.font(.subheadline).multilineTextAlignment(.leading).padding()
              .background(.background, in: .rect(cornerRadius: 18))
          }
        }.padding(.horizontal, 8)
      } else {
        VStack(spacing: 12) {
          ForEach(client.macs) { mac in
            Button {
              client.choose(mac)
            } label: {
              HStack(spacing: 18) {
                Image(systemName: "laptopcomputer").font(.title2.weight(.medium))
                  .foregroundStyle(.tint).frame(width: 50, height: 50)
                  .background(.tint.opacity(0.10), in: .rect(cornerRadius: 14))
                VStack(alignment: .leading, spacing: 5) {
                  Text(verbatim: mac.displayName).font(.headline).lineLimit(2)
                  Text(verbatim: mac.id).font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                Spacer()
                Text(client.remembered[mac.id] == nil ? "Pair" : "Connect")
                  .font(.subheadline.weight(.semibold)).foregroundStyle(.tint)
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
              }.padding(18).contentShape(Rectangle())
            }.buttonStyle(.plain).glassEffect(.regular.interactive(), in: .rect(cornerRadius: 24))
          }
        }
        Label("Match the Mac ID with the one in Glass Host.", systemImage: "checkmark.shield")
          .font(.footnote).foregroundStyle(.secondary)
        Button("Enter address") { showManual = true }
      }
      if !client.status.isEmpty { Text(client.status).foregroundStyle(.secondary) }
    }.multilineTextAlignment(.center).frame(maxWidth: 460).padding(36)
      .animation(reduceMotion ? nil : .smooth, value: client.macs)
  }
  @ViewBuilder private var discoveryButtons: some View {
    Button("Look again", systemImage: "arrow.clockwise") { client.browse() }
      .buttonStyle(.glassProminent)
    Button("Enter address", systemImage: "network") { showManual = true }
      .buttonStyle(.glass)
  }
}
struct PairView: View {
  @ObservedObject var client: Client
  let mac: Mac
  @State private var code = ""
  @State private var camera = false
  @State private var scanFailed = false
  @FocusState private var typing: Bool
  @Environment(\.accessibilityReduceMotion) private var reduced
  @Environment(\.dismiss) var dismiss
  private var characters: String { code.filter { !$0.isWhitespace && $0 != "-" } }
  private var valid: Bool { NetworkPolicy.bootstrap(code) != nil }
  private var malformed: Bool {
    characters.count > 32 || !characters.allSatisfy { $0.isHexDigit && $0.isASCII }
  }
  private func submit(_ value: String) {
    guard client.pairing?.id == mac.id, NetworkPolicy.bootstrap(value) != nil else { return }
    typing = false
    camera = false
    client.pair(mac, code: value)
  }
  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: 22) {
          VStack(spacing: 9) {
            Image(systemName: "laptopcomputer.and.ipad")
              .font(.system(size: 44, weight: .medium)).foregroundStyle(.tint)
              .accessibilityHidden(true)
            Text(verbatim: mac.displayName).font(.title2.bold())
            Text("Mac ID \(mac.id)").font(.subheadline.monospaced())
              .padding(.horizontal, 12).padding(.vertical, 6)
              .background(.quaternary, in: .capsule)
            Text("Open **Glass Host** on this Mac and choose **Pair iPad**. Check that the Mac ID matches.")
              .foregroundStyle(.secondary).font(.callout).padding(.top, 4)
              .fixedSize(horizontal: false, vertical: true)
          }.multilineTextAlignment(.center)
          #if canImport(VisionKit)
            if camera {
              Scanner(found: submit, unavailable: {
                camera = false
                scanFailed = true
              })
              .frame(height: 240).clipShape(.rect(cornerRadius: 22))
              .accessibilityLabel("Point the camera at the Glass Host QR code")
              Button("Enter code instead") { camera = false; typing = true }
                .frame(minHeight: 44)
            } else if DataScannerViewController.isSupported && !scanFailed {
              Button {
                typing = false
                if DataScannerViewController.isAvailable { camera = true }
                else { scanFailed = true }
              } label: {
                Label("Scan QR code", systemImage: "qrcode.viewfinder")
                  .font(.headline).frame(maxWidth: .infinity, minHeight: 32)
              }
              .buttonStyle(.glassProminent).controlSize(.large)
              Divider()
            }
          #endif
          if !camera { manualEntry }
        }.frame(maxWidth: 408).padding(24).frame(maxWidth: .infinity)
          .animation(reduced ? nil : .smooth(duration: 0.22), value: camera)
      }.scrollBounceBehavior(.basedOnSize).scrollDismissesKeyboard(.interactively)
        .navigationTitle("Pair with Mac").navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        }
    }
    .onDisappear { camera = false; code = "" }
  }

  private var manualEntry: some View {
    VStack(alignment: .leading, spacing: 12) {
      if scanFailed {
        Label("The camera is unavailable. Use the pairing code below.", systemImage: "camera.fill")
          .font(.callout).foregroundStyle(.secondary)
      }
      HStack {
        Text("Pairing code").font(.headline)
        Spacer()
        if valid {
          Label("Complete", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            .font(.subheadline)
        } else {
          Text("\(characters.count) / 32").font(.subheadline.monospacedDigit())
            .foregroundStyle(.secondary)
        }
      }
      SecureField("32-character pairing code", text: $code)
        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.asciiCapable)
        .font(.body.monospaced()).privacySensitive().focused($typing)
        .padding(14).background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 14))
        .overlay {
          RoundedRectangle(cornerRadius: 14).strokeBorder(
            malformed ? Color.red : (typing ? Color.accentColor : .clear), lineWidth: 1.5)
        }.submitLabel(.go).onSubmit { submit(code) }
      Text(malformed ? "Use the 32 letters A–F and numbers 0–9 shown on your Mac."
                    : "Choose Show code on the Mac. Spaces and hyphens are optional.")
        .font(.footnote).foregroundStyle(malformed ? Color.red : .secondary)
      Button { submit(code) } label: {
        Text("Pair and connect").font(.headline).frame(maxWidth: .infinity, minHeight: 32)
      }.controlSize(.large).buttonStyle(.borderedProminent).disabled(!valid)
    }
  }
}
#if canImport(VisionKit)
  struct Scanner: UIViewControllerRepresentable {
    let found: (String) -> Void
    let unavailable: () -> Void
    class Coordinator: NSObject, DataScannerViewControllerDelegate {
      let found: (String) -> Void
      let unavailable: () -> Void
      var active = true
      init(_ scanner: Scanner) {
        found = scanner.found
        unavailable = scanner.unavailable
      }
      func fail() {
        guard active else { return }
        active = false
        unavailable()
      }
      func dataScanner(_ dataScanner: DataScannerViewController,
                       becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
        fail()
      }
      func dataScanner(
        _ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
        allItems: [RecognizedItem]
      ) {
        for case .barcode(let item) in addedItems {
          guard let value = item.payloadStringValue, value.hasPrefix("glass1:") else { continue }
          let raw = String(value.dropFirst(7))
          guard active, NetworkPolicy.bootstrap(raw) != nil else { continue }
          active = false
          dataScanner.stopScanning()
          found(raw)
          break
        }
      }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIViewController(context: UIViewControllerRepresentableContext<Scanner>)
      -> DataScannerViewController
    {
      let scanner = DataScannerViewController(
        recognizedDataTypes: [.barcode(symbologies: [.qr])], recognizesMultipleItems: false,
        isHighlightingEnabled: true)
      scanner.delegate = context.coordinator
      let handler = context.coordinator
      DispatchQueue.main.async { [weak scanner] in
        guard let scanner, handler.active else { return }
        do { try scanner.startScanning() } catch { handler.fail() }
      }
      return scanner
    }
    func updateUIViewController(
      _ uiViewController: DataScannerViewController,
      context: UIViewControllerRepresentableContext<Scanner>
    ) {}
    static func dismantleUIViewController(
      _ uiViewController: DataScannerViewController, coordinator: Coordinator
    ) {
      coordinator.active = false
      uiViewController.delegate = nil
      uiViewController.stopScanning()
    }
  }
#endif
// This stays inside the desktop hierarchy. Opening settings must not change
// the scene's presentation, safe area, or status-bar ownership.
private struct SessionPanel: View {
  @ObservedObject var client: Client
  let page: Client.PanelPage
  @Environment(\.accessibilityReduceMotion) private var reduced
  @State private var appeared = false

  private var title: String {
    switch page {
    case .settings: return "Session settings"
    case .switching: return "Apps & windows"
    case .input: return "Input & gestures"
    case .display: return "Display & sound"
    case .performance: return "Connection details"
    case .apps: return "Switch app"
    case .windows: return "Choose a window"
    case .commands:
      if case .list(let title, _, _) = client.commandResult { return title }
      return "Mac menus"
    }
  }

  var body: some View {
    ZStack(alignment: .trailing) {
      Color.black.opacity(0.22).ignoresSafeArea()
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
          VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title).font(.headline).lineLimit(1)
            if page == .settings, let mac = client.target {
              Label(mac.name, systemImage: "laptopcomputer")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
          }
          Spacer(minLength: 4)
          if page == .windows || page == .apps {
            Button {
              if page == .windows { client.loadWindows() } else { client.loadApps() }
            } label: {
              Image(systemName: "arrow.clockwise").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Refresh")
          }
          Button("Done") { client.closeMenu() }.fontWeight(.semibold).buttonStyle(.glass)
            .frame(minHeight: 44).keyboardShortcut(.cancelAction)
        }.padding(.horizontal, 20).padding(.vertical, 10)
        Group {
          switch page {
          case .settings: Controls(client: client)
          case .switching: SwitchingSettings(client: client)
          case .input: InputSettings(client: client)
          case .display: DisplaySettings(client: client)
          case .performance: PerformanceSettings(client: client)
          case .commands: CommandsView(client: client)
          case .windows: WindowPicker(client: client)
          case .apps: RunningApps(client: client)
          }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).scrollContentBackground(.hidden)
          .id(page)
          .transition(reduced ? .identity : .opacity.combined(with: .offset(x: page == .settings ? -14 : 14)))
          .animation(reduced ? nil : .snappy(duration: 0.22), value: page)
        if page == .settings {
          Divider()
          HStack {
            RefreshVideoButton(client: client, exchange: client.exchange)
            Spacer()
            Button("Disconnect", role: .destructive) { client.disconnect() }
              .frame(minHeight: 44)
          }.buttonStyle(.borderless).padding(.horizontal, 20).padding(.vertical, 6)
        }
      }
      .frame(maxWidth: 448, maxHeight: 790)
      .background(.regularMaterial)
      .background(Color(uiColor: .systemGroupedBackground).opacity(0.82))
      .clipShape(.rect(cornerRadius: 30))
      .overlay { RoundedRectangle(cornerRadius: 30).strokeBorder(.separator.opacity(0.3)).allowsHitTesting(false) }
      .shadow(color: .black.opacity(0.2), radius: 16, y: 4)
      .padding(12)
      .offset(x: appeared || reduced ? 0 : 32)
      .animation(reduced ? nil : .snappy(duration: 0.25), value: appeared)
      .onAppear { appeared = true }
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

private struct RefreshVideoButton: View {
  @ObservedObject var client: Client
  @ObservedObject var exchange: FileExchange
  var body: some View {
    if client.display?.allowsWindows != nil {
      TimelineView(.periodic(from: .now, by: 1)) { _ in
        let wait = client.refreshWait
        Button(wait > 0 ? "Retry in \(wait)s" : "Refresh video", systemImage: "arrow.clockwise") {
          client.refreshFromMenu()
        }.disabled(wait > 0 || exchange.phase != .idle)
          .frame(minHeight: 44)
          .accessibilityHint("Restarts video from this source after file transfers finish.")
      }
    }
  }
}

struct Controls: View {
  @ObservedObject var client: Client
  @AppStorage("workspaceSidebar") private var sidebar = true
  @AppStorage("hideQuickDock") private var hideDock = false
  @Environment(\.dynamicTypeSize) private var typeSize
  var body: some View {
    Form {
      Section {
        LazyVGrid(
          columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 150 : 82))],
          spacing: 8
        ) {
          if client.workspaceAvailable {
            action("Search", "magnifyingglass") { client.showOverlay(.find) }
              .accessibilityLabel("Quick search")
            action("Overview", "square.grid.2x2") { client.showOverlay(.overview(nil)) }
              .accessibilityLabel("Window overview")
            if client.canPairWindows {
              action("Pair", "rectangle.split.2x1") { client.showOverlay(.pairing) }
                .accessibilityLabel("Pair windows")
            }
          } else if client.control {
            action("Keyboard", "keyboard") { client.openKeyboard(draft: false) }
              .disabled(client.context.secure)
            action("Scribble", "pencil.and.scribble") { client.openKeyboard(draft: true) }
              .disabled(client.context.secure)
          }
          if !client.workspaceAvailable {
            action("Markup", "pencil.tip") {
              client.markup = client.snapshot?()
              client.closeMenu()
            }
          }
          action("Reset zoom", "arrow.down.right.and.arrow.up.left") { client.fitDesktop() }
        }.padding(.vertical, 4)
        Picker("View", selection: $client.mode) {
          ForEach(Mode.allCases.filter { $0 != .focus || client.control }, id: \.self) {
            Text($0.rawValue)
          }
        }.pickerStyle(.segmented)
        if client.control {
          Picker("Finger input", selection: $client.controls.trackpad) {
            Text("Direct touch").tag(false)
            Text("Trackpad").tag(true)
          }.pickerStyle(.segmented)
        }
        if let window = client.display?.window, let display = client.display {
          Button("Return to desktop", systemImage: "display") {
            client.select(display.id, client.codec)
          }
          Text(window.application + (client.pressControls ? " · Buttons only" : " · View only"))
            .foregroundStyle(.secondary)
        } else if !client.control {
          Text(
            "View only. Enable remote control and Accessibility in Glass Host to use the desktop."
          )
          .foregroundStyle(.secondary)
        } else if client.context.secure {
          Label("Typing is unavailable in secure fields.", systemImage: "lock")
        } else if let name = client.context.application {
          Button("Menus for " + name, systemImage: "menubar.rectangle") {
            client.showPage(.commands)
          }
        }
      } footer: {
        if client.control {
          if client.trackpad {
            Text("Slide to move, tap to click and scroll with two fingers.")
          } else if client.controls.dragWithOneFinger == true {
            Text("Drag with one finger. Use two to scroll in Fit or pan when zoomed.")
          } else {
            Text("Tap to click, swipe to scroll and pause before dragging.")
          }
        }
      }
      Section {
        if client.workspaceAvailable {
          row("Apps & windows", "square.grid.2x2.fill", .switching,
              hideDock ? "Hidden" : (sidebar ? "Sidebar" : "Dock"), tint: .indigo)
        }
        row("Display & sound", "display", .display, client.display?.profile?.label)
        row("Input & gestures", "hand.tap.fill", .input, tint: .orange)
        row("Connection details", "waveform.path.ecg", .performance, tint: .teal)
      }
      Section {
        Button("Hide controls", systemImage: "arrow.up.left.and.arrow.down.right") {
          client.hideControls()
        }.frame(minHeight: 36)
        if client.display?.allowsWindows == true {
          row("View one window", "macwindow", .windows, tint: .gray)
        }
      }
      if client.workspaceAvailable {
        Section {
          LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 150 : 96))]) {
            action("Keyboard", "keyboard") { client.openKeyboard(draft: false) }
            action("Scribble", "pencil.and.scribble") { client.openKeyboard(draft: true) }
            action("Markup", "pencil.tip") {
              client.markup = client.snapshot?()
              client.closeMenu()
            }
          }
        }
      }
      WorkspaceActions(client: client)
      if client.display?.fileSharing == true {
        Section("Exchange files") { TransferPanel(client.exchange) }
      }
      let others = client.macs.filter { $0.id != client.target?.id }
      if !others.isEmpty {
        Section("Switch Mac") {
          ForEach(others) { mac in
            Button(mac.name, systemImage: "laptopcomputer") { client.choose(mac) }
          }
        }
      }
    }.listSectionSpacing(16).contentMargins(.top, 6, for: .scrollContent)
      .accessibilityIdentifier("settingsList")
  }

  private func action(_ title: String, _ icon: String, perform: @escaping () -> Void) -> some View {
    Button(action: perform) {
      VStack(spacing: 6) {
        Image(systemName: icon).font(.title3).frame(height: 24)
        Text(title).font(.caption.weight(.medium)).multilineTextAlignment(.center)
      }.frame(maxWidth: .infinity, minHeight: 60).contentShape(Rectangle())
    }.buttonStyle(.borderless).accessibilityLabel(title)
  }
  private func row(
    _ title: String, _ icon: String, _ page: Client.PanelPage, _ detail: String? = nil,
    tint: Color = .blue
  ) -> some View {
    Button {
      client.showPage(page)
    } label: {
      HStack {
        Image(systemName: icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
          .frame(width: 29, height: 29).background(tint.gradient, in: .rect(cornerRadius: 7))
        Text(title).foregroundStyle(.primary).layoutPriority(1)
        Spacer()
        if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
        Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
      }.frame(minHeight: 36).contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityLabel(title).accessibilityValue(detail ?? "")
  }
}

private struct DisplaySettings: View {
  @ObservedObject var client: Client
  var body: some View {
    Form {
      if let display = client.display {
        Section("Display") {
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
                ? "Favors quick input and smooth motion. Up to 2420 pixels wide at 60 fps."
                : profile == .text
                  ? "Favors small text and fine detail. Sharpening eases while the desktop moves."
                  : profile == .economy
                    ? "Up to 30 fps and 1920 pixels wide for desktops."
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
            Button("Match iPad display", systemImage: "aspectratio") {
              let screen = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen
              let size = screen?.bounds.size ?? CGSize(width: 1210, height: 834)
              let supports120 = (screen?.maximumFramesPerSecond ?? 60) >= 120
              client.matchIPadDisplay(size: size, highRefresh: supports120)
              client.closeMenu()
            }
          }
        }
      }
    }.pickerStyle(.menu)
  }
}

private struct InputSettings: View {
  @AppStorage("hideSessionShortcut") private var hideShortcut = false
  @ObservedObject var client: Client
  var body: some View {
    Form {
      if let display = client.display {
        if client.control {
          Section {
            Picker("Finger input", selection: $client.controls.trackpad) {
              Text("Direct touch").tag(false)
              Text("Trackpad").tag(true)
            }.pickerStyle(.segmented)
            if !client.trackpad {
              if display.tilingArea != nil {
                Toggle("Tile windows at edges", isOn: Binding(
                  get: { client.controls.edgeTiling ?? true },
                  set: { client.controls.edgeTiling = $0 }))
              }
              Toggle(
                "Drag with one finger",
                isOn: Binding(
                  get: { client.controls.dragWithOneFinger ?? false },
                  set: { client.controls.dragWithOneFinger = $0 }))
            }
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
            if client.trackpad || client.controls.dragWithOneFinger != true {
              Picker(
                "Hold before dragging",
                selection: Binding(
                  get: { client.controls.delay }, set: { client.controls.dragDelay = $0 })
              ) {
                Text("Short").tag(0.14)
                Text("Standard").tag(0.23)
                Text("Long").tag(0.36)
              }
            }
          } header: {
            Text("Touch for this Mac")
          } footer: {
            if client.trackpad {
              Text(
                "Slide to move the pointer. Tap to click. Pause then drag to select. Scroll with two fingers. Pinch to zoom."
              )
            } else if client.controls.dragWithOneFinger == true {
              Text(
                "Swipe to select text or move objects immediately. Two fingers scroll in Fit and pan when zoomed."
              )
            } else {
              Text(
                "Tap to click, swipe to scroll, pause to drag. Tap with two fingers for a right click. Two fingers scroll in Fit and pan when zoomed. Pinch to zoom."
              )
            }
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
        Section {
          Picker(
            "Three-finger tap",
            selection: Binding(
              get: { client.threeFingerTap },
              set: { client.controls.threeFingerTap = $0 }
            )
          ) {
            ForEach(
              client.availableTaps, id: \.self
            ) {
              Text($0.rawValue).tag($0)
            }
          }
          if client.workspaceAvailable || (client.control && display.gestures == true) {
            Picker("Three-finger swipes", selection: Binding(
              get: { client.swipeMode },
              set: { client.controls.swipeMode = $0 }
            )) {
              if client.workspaceAvailable { Text("Glass windows").tag(ThreeFingerSwipes.windows) }
              if display.gestures == true { Text("Mac Spaces").tag(ThreeFingerSwipes.spaces) }
              Text("Off").tag(ThreeFingerSwipes.off)
            }
          }
        } header: {
          Text("Gestures for this Mac")
        } footer: {
          if client.swipeMode == .windows {
            Text(client.canPairWindows
              ? "Swipe sideways through open windows and saved pairs. Swipe up for overview or down to pair windows. Lift to switch, or move back to cancel."
              : "Swipe sideways through running apps. Swipe up for overview or down for search. Move back to cancel.")
          } else if client.swipeMode == .spaces {
            Text(
              "Swipe up for Mission Control, down for app windows, or sideways to change Spaces. Tap with two fingers for a right click."
            )
          } else {
            Text("Pinch to zoom. Hold two fingers still for session settings.")
          }
        }
        PencilSettings(client: client)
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
    }.pickerStyle(.menu)
  }
}

private struct PerformanceSettings: View {
  @ObservedObject var client: Client
  var body: some View {
    Form {
      Section {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
          VStack(alignment: .leading, spacing: 14) {
            Text(client.stats).font(.subheadline).foregroundStyle(.secondary)
            if let sample = client.lastSample {
              LabeledContent("Frames received", value: String(sample.received))
              LabeledContent("Frames drawn", value: String(sample.rendered))
              if sample.rendered > 0 {
                LabeledContent("Receive to draw · p95", value: "\(sample.drawP95) ms")
              }
              if let response = sample.receiptP95 {
                LabeledContent("Input round trip · p95", value: "\(response) ms")
              }
            }
          }.monospacedDigit().padding(.vertical, 6)
        }
      } header: {
        Text("Last interval")
      } footer: {
        Text(
          "A still desktop may send no frames. If changes stop appearing, use Refresh video in session settings. For lag, try Responsive under Display & sound."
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
      Section {
        LabeledContent(
          "Glass for iPad",
          value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "")
      }
    }
  }
}
