import AVFoundation
import BaristaCore
import SwiftUI
import UIKit

struct SettingsTabView: View {
  @EnvironmentObject private var store: BaristaAppState
  @EnvironmentObject private var theme: BaristaThemeSettings
  @Environment(\.dismiss) private var dismiss
  @Environment(\.horizontalSizeClass) private var sizeClass
  @Environment(\.colorScheme) private var colorScheme

  @State private var host: String = ""
  @State private var lanHost: String = ""
  @State private var fallbackIP: String = ""
  @State private var portText: String = "55270"
  @State private var token: String = ""
  @State private var defaultProvider: String = "auto"
  @State private var defaultProject: String = ""
  @State private var showScanner = false
  @State private var testStatus: (text: String, isError: Bool)?
  @State private var testing = false

  private var hasDraftHostAndToken: Bool {
    let anyHost = !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      || !lanHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      || !fallbackIP.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    return anyHost && !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  private var headerTitle: String {
    if let hostname = store.snapshot?.hostname, !hostname.isEmpty {
      return hostname
    }
    if !store.config.host.isEmpty {
      return store.config.host
    }
    if !store.config.lanHost.isEmpty {
      return store.config.lanHost
    }
    if !store.config.fallbackIP.isEmpty {
      return store.config.fallbackIP
    }
    return "Mac Pocket Hub"
  }

  private var liveConnectionSummary: String {
    guard store.config.isConfigured else {
      return "Not Paired — scan QR or paste a link"
    }
    if testing {
      return "Reconnecting…"
    }
    switch store.connectionState {
    case .connected(let activeHost):
      return "Connected via \(activeHost)"
    case .connecting:
      return "Reconnecting…"
    case .offline(let reason):
      return reason.isEmpty ? "Offline" : "Offline: \(reason)"
    case .idle:
      let endpoint = store.config.candidateHosts.first ?? "Mac"
      return "Configured (\(endpoint):\(store.config.port))"
    }
  }

  private var connectionBadge: (label: String, icon: String, tint: Color) {
    if !store.config.isConfigured {
      return ("Not Paired", "exclamationmark.circle", .orange)
    }
    if testing {
      return ("Reconnecting…", "arrow.triangle.2.circlepath", .accentColor)
    }
    switch store.connectionState {
    case .connected(let activeHost):
      let lower = activeHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      if lower == "127.0.0.1" || lower == "localhost" || lower == "::1" {
        return ("Local", "laptopcomputer", .green)
      }
      if BaristaPairing.isPrivateLANIPv4(activeHost) || lower.hasSuffix(".local") {
        return ("LAN", "wifi", .green)
      }
      return ("Tailscale", "network", .blue)
    case .connecting:
      return ("Reconnecting…", "arrow.triangle.2.circlepath", .accentColor)
    case .offline:
      return ("Offline", "wifi.exclamationmark", .orange)
    case .idle:
      return ("Configured", "link", .teal)
    }
  }

  var body: some View {
    NavigationStack {
      Form {
        Section("Live Connection") {
          HStack(spacing: BaristaTheme.Spacing.md) {
            let badge = connectionBadge
            Circle()
              .fill(badge.tint.opacity(BaristaTheme.tonalOpacity(for: colorScheme)))
              .frame(width: 40, height: 40)
              .overlay(
                Image(systemName: "desktopcomputer")
                  .font(.system(size: 17, weight: .semibold))
                  .foregroundStyle(badge.tint)
              )
              .overlay(
                Circle()
                  .stroke(badge.tint.opacity(BaristaTheme.hairlineOpacity(for: colorScheme)), lineWidth: BaristaTheme.hairlineWidth)
              )

            VStack(alignment: .leading, spacing: 2) {
              Text(headerTitle)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
              Text(liveConnectionSummary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            }

            Spacer(minLength: BaristaTheme.Spacing.sm)

            BaristaPill(text: badge.label, icon: badge.icon, tint: badge.tint)
              .layoutPriority(1)
          }
          .padding(.vertical, 2)

          Button {
            Task { await testAndSave() }
          } label: {
            HStack {
              Label(testing ? "Reconnecting…" : "Test & Reconnect", systemImage: "arrow.triangle.2.circlepath")
              Spacer()
              if testing { ProgressView() }
            }
          }
          .disabled(testing || !hasDraftHostAndToken)
        }

        appearanceAndThemeSection

        if !store.discoveredMacHosts.isEmpty {
          Section("Nearby Macs (Bonjour)") {
            ForEach(store.discoveredMacHosts, id: \.self) { discovered in
              let cleanLan = lanHost.trimmingCharacters(in: .whitespacesAndNewlines)
              let isActive = discovered == store.client.activeHost || (!cleanLan.isEmpty && discovered == cleanLan)
              Button {
                selectDiscoveredHost(discovered)
              } label: {
                HStack(spacing: BaristaTheme.Spacing.md) {
                  Image(systemName: BaristaPairing.isPrivateLANIPv4(discovered) ? "wifi" : "bonjour")
                    .foregroundStyle(isActive ? .green : Color.accentColor)
                    .frame(width: 22)
                  VStack(alignment: .leading, spacing: 2) {
                    Text(discovered)
                      .font(.subheadline.weight(.medium))
                      .foregroundStyle(.primary)
                      .lineLimit(1)
                    Text(BaristaPairing.isPrivateLANIPv4(discovered) ? "Local Wi-Fi IP" : "Bonjour .local host")
                      .font(.caption)
                      .foregroundStyle(.secondary)
                  }
                  Spacer()
                  if isActive {
                    BaristaPill(text: "Selected", icon: "checkmark", tint: .green)
                  } else {
                    Text("Connect")
                      .font(.caption.weight(.semibold))
                      .foregroundStyle(Color.accentColor)
                  }
                }
                .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
            }
          }
        }

        Section("Pairing") {
          Button {
            showScanner = true
          } label: {
            Label("Scan QR Code from Mac Hub", systemImage: "qrcode.viewfinder")
          }

          Button {
            pasteFromClipboard()
          } label: {
            Label("Paste Pair Link, URL, or Token", systemImage: "doc.on.clipboard")
          }
        }

        Section("Connection") {
          TextField("Tailscale Host / MagicDNS", text: $host)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
          TextField("LAN Host / .local (e.g. Oracle-M5.local)", text: $lanHost)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
          TextField("Fallback IP (e.g. 100.115.9.3)", text: $fallbackIP)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.numbersAndPunctuation)
          TextField("Port", text: $portText)
            .keyboardType(.numberPad)
          SecureField("Pocket Hub Token", text: $token)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()

          Button {
            Task { await testAndSave() }
          } label: {
            HStack {
              Text(testing ? "Testing…" : "Save & Test Connection")
              Spacer()
              if testing { ProgressView() }
            }
          }
          .disabled(testing)

          if let testStatus {
            Label(testStatus.text, systemImage: testStatus.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
              .font(.caption)
              .foregroundStyle(testStatus.isError ? .orange : .green)
          }
        }

        Section("Defaults") {
          Picker("Default Provider", selection: $defaultProvider) {
            Text("Auto").tag("auto")
            ForEach(store.snapshot?.report.providers ?? []) { prov in
              Text(prov.displayTitle).tag(prov.id)
            }
          }
          if let projects = store.snapshot?.projects, !projects.isEmpty {
            Picker("Default Project", selection: $defaultProject) {
              Text("First Available").tag("")
              ForEach(projects) { proj in
                Text(proj.name).tag(proj.path)
              }
            }
          }
        }
        .onChange(of: defaultProvider) { _, _ in savePreferences() }
        .onChange(of: defaultProject) { _, _ in savePreferences() }

        Section("iOS Integrations") {
          LabeledContent("Share Sheet", value: "Upload, Show on Mac, Dispatch")
          LabeledContent("Shortcuts & Action Button", value: "Dispatch, Check Needs, Approve")
          LabeledContent("Widgets", value: "Home & Lock Screen")
        }
      }
      .formStyle(.grouped)
      .scrollContentBackground(.hidden)
      .scrollDismissesKeyboard(.interactively)
      .frame(maxWidth: sizeClass == .regular ? 720 : .infinity)
      .frame(maxWidth: .infinity)
      .background(BaristaGroupedBackground())
      .navigationTitle("Settings")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        if store.config.isConfigured {
          ToolbarItem(placement: .topBarLeading) {
            Button("Done") {
              store.showSettings = false
              dismiss()
            }
          }
        }
      }
      .onAppear { syncFields() }
      .sheet(isPresented: $showScanner) {
        QRScannerSheet { code in
          showScanner = false
          if let parsed = BaristaPairing.parse(uri: code) {
            let updated = BaristaSharedStore.applyPairing(parsed)
            store.config = updated
            syncFields()
            testStatus = ("Paired to \(updated.host). Reconnecting…", false)
            Task {
              await store.reconnect(force: true)
              syncFields()
              if case .connected(let active) = store.connectionState {
                testStatus = ("Connected via \(active)", false)
              } else if case .offline(let msg) = store.connectionState {
                testStatus = (msg, true)
              }
            }
          } else {
            testStatus = ("Scanned QR wasn't a Barista pair link.", true)
          }
        }
      }
    }
  }

  private var appearanceAndThemeSection: some View {
    Section("Appearance & Theme") {
      VStack(alignment: .leading, spacing: BaristaTheme.Spacing.md) {
        Picker("Appearance", selection: $theme.appearance) {
          ForEach(BaristaMobileAppearance.allCases) { mode in
            Text(mode.title).tag(mode)
          }
        }
        .pickerStyle(.segmented)

        VStack(alignment: .leading, spacing: BaristaTheme.Spacing.sm) {
          Text("Theme Presets")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)

          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
              ForEach(BaristaMobileThemePreset.allCases) { preset in
                let selected = theme.preset == preset
                Button {
                  withAnimation(.easeInOut(duration: 0.18)) {
                    theme.applyPreset(preset)
                  }
                } label: {
                  VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 5) {
                      ForEach(Array(preset.swatchColors.enumerated()), id: \.offset) { _, swatch in
                        Circle()
                          .fill(swatch)
                          .frame(width: 14, height: 14)
                          .overlay(
                            Circle()
                              .stroke(Color(.separator).opacity(0.55), lineWidth: 0.75)
                          )
                      }
                      Spacer(minLength: 4)
                      if selected {
                        Image(systemName: "checkmark.circle.fill")
                          .font(.caption.weight(.bold))
                          .foregroundStyle(theme.accentColor)
                      }
                    }

                    Text(preset.title)
                      .font(.caption.weight(.semibold))
                      .foregroundStyle(.primary)
                      .lineLimit(1)
                  }
                  .padding(.horizontal, 10)
                  .padding(.vertical, 9)
                  .frame(width: 136, alignment: .leading)
                  .background(
                    RoundedRectangle(cornerRadius: BaristaTheme.Radius.chip, style: .continuous)
                      .fill(
                        selected
                          ? theme.accentColor.opacity(BaristaTheme.tonalOpacity(for: colorScheme) * 0.75)
                          : Color(.tertiarySystemFill).opacity(colorScheme == .dark ? 0.65 : 0.75)
                      )
                  )
                  .overlay(
                    RoundedRectangle(cornerRadius: BaristaTheme.Radius.chip, style: .continuous)
                      .stroke(
                        selected
                          ? theme.accentColor
                          : Color(.separator).opacity(BaristaTheme.hairlineOpacity(for: colorScheme)),
                        lineWidth: selected ? 1.75 : BaristaTheme.hairlineWidth
                      )
                  )
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
              }
            }
            .padding(.vertical, 2)
          }
        }

        VStack(alignment: .leading, spacing: BaristaTheme.Spacing.sm) {
          HStack {
            Text("Accent Color")
              .font(.caption.weight(.semibold))
              .foregroundStyle(.secondary)
            Spacer()
            if !theme.isDefaultAccentForPreset {
              Button("Theme Default") {
                withAnimation(.easeInOut(duration: 0.15)) {
                  theme.resetAccentToPresetDefault()
                }
              }
              .font(.caption.weight(.semibold))
              .foregroundStyle(theme.accentColor)
              .buttonStyle(.plain)
            }
          }

          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
              ForEach(BaristaMobileAccent.allCases) { item in
                let selected = theme.accent == item
                Button {
                  withAnimation(.easeInOut(duration: 0.15)) {
                    theme.accent = item
                  }
                } label: {
                  VStack(spacing: 5) {
                    ZStack {
                      Circle()
                        .fill(item.color)
                        .frame(width: 28, height: 28)
                        .overlay(
                          Circle()
                            .stroke(Color.primary.opacity(colorScheme == .dark ? 0.25 : 0.14), lineWidth: 0.75)
                        )
                      if selected {
                        Image(systemName: "checkmark")
                          .font(.system(size: 12, weight: .bold))
                          .foregroundStyle(.white)
                      }
                    }
                    .padding(3)
                    .overlay(
                      Circle()
                        .stroke(selected ? item.color : Color.clear, lineWidth: 2)
                    )

                    Text(item.title)
                      .font(.caption2.weight(selected ? .semibold : .regular))
                      .foregroundStyle(selected ? .primary : .secondary)
                      .lineLimit(1)
                  }
                  .frame(minWidth: 46)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(item.title) accent")
                .accessibilityAddTraits(selected ? .isSelected : [])
              }
            }
            .padding(.vertical, 2)
          }
        }
      }
      .padding(.vertical, 4)
    }
  }

  private func syncFields() {
    host = store.config.host
    lanHost = store.config.lanHost
    fallbackIP = store.config.fallbackIP
    portText = String(store.config.port)
    token = store.config.token
    defaultProvider = store.config.defaultProvider
    defaultProject = store.config.defaultProject
  }

  private func selectDiscoveredHost(_ discovered: String) {
    if host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      host = discovered
    }
    lanHost = discovered
    testStatus = ("Selected \(discovered). Testing…", false)
    Task { await testAndSave() }
  }

  private func savePreferences() {
    guard store.config.defaultProvider != defaultProvider || store.config.defaultProject != defaultProject else {
      return
    }
    var updated = store.config
    updated.defaultProvider = defaultProvider
    updated.defaultProject = defaultProject
    store.saveConfig(updated)
  }

  private func pasteFromClipboard() {
    let raw = (UIPasteboard.general.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !raw.isEmpty else {
      testStatus = ("Clipboard is empty.", true)
      return
    }

    if let parsed = BaristaPairing.parse(uri: raw) {
      let updated = BaristaSharedStore.applyPairing(parsed)
      store.config = updated
      syncFields()
      let routeLabel = updated.host.isEmpty ? updated.lanHost : updated.host
      testStatus = ("Applied link for \(routeLabel). Testing…", false)
      Task { await testAndSave() }
      return
    }

    if raw.lowercased().hasPrefix("barista://") {
      testStatus = ("Pair link is missing a valid host or token.", true)
      return
    }

    if let comps = URLComponents(string: raw),
       let scheme = comps.scheme?.lowercased(),
       scheme == "http" || scheme == "https",
       let pastedHost = comps.host,
       !pastedHost.isEmpty {
      host = pastedHost
      if let pastedPort = comps.port, pastedPort > 0 {
        portText = String(pastedPort)
      }
      if !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        testStatus = ("Updated host to \(pastedHost). Testing…", false)
        Task { await testAndSave() }
      } else {
        testStatus = ("Updated host to \(pastedHost). Paste token to finish pairing.", false)
      }
      return
    }

    token = raw
    let hasAnyHost = !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      || !lanHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      || !fallbackIP.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    if hasAnyHost {
      testStatus = ("Pasted token. Testing connection…", false)
      Task { await testAndSave() }
    } else {
      testStatus = ("Pasted clipboard value into Token field.", false)
    }
  }

  private func testAndSave() async {
    testing = true
    defer { testing = false }
    let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
    let cleanLan = lanHost.trimmingCharacters(in: .whitespacesAndNewlines)
    let cleanFallback = fallbackIP.trimmingCharacters(in: .whitespacesAndNewlines)
    let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
    let parsedPort = Int(portText.trimmingCharacters(in: .whitespaces)) ?? BaristaConnectionConfig.defaultPort

    guard !cleanHost.isEmpty || !cleanLan.isEmpty || !cleanFallback.isEmpty else {
      testStatus = ("Enter a Mac host, LAN host, or fallback IP.", true)
      return
    }
    guard !cleanToken.isEmpty else {
      testStatus = ("Enter your Pocket Hub token.", true)
      return
    }

    let next = BaristaConnectionConfig(
      host: cleanHost,
      lanHost: cleanLan,
      fallbackIP: cleanFallback,
      port: parsedPort > 0 ? parsedPort : BaristaConnectionConfig.defaultPort,
      token: cleanToken,
      defaultProvider: defaultProvider,
      defaultProject: defaultProject
    )
    store.saveConfig(next)
    await store.reconnect(force: true)
    do {
      let res = try await store.client.testPair()
      let viaHost = store.client.activeHost ?? next.candidateHosts.first ?? res.hostname
      testStatus = ("Connected to \(res.hostname) via \(viaHost) (port \(res.port))", false)
      syncFields()
    } catch {
      testStatus = (error.localizedDescription, true)
    }
  }
}

struct QRScannerSheet: View {
  @Environment(\.dismiss) private var dismiss
  let onCode: (String) -> Void

  var body: some View {
    NavigationStack {
      ZStack {
        if AVCaptureDevice.default(for: .video) != nil {
          QRCameraPreview(onCode: onCode)
            .ignoresSafeArea(edges: .bottom)
        } else {
          ContentUnavailableView {
            Label("Camera Unavailable", systemImage: "camera.slash")
          } description: {
            Text("Use 'Paste Pair Link' in Settings when running on the iOS Simulator.")
          }
        }
      }
      .navigationTitle("Scan Mac QR Code")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
        }
      }
    }
  }
}

private struct QRCameraPreview: UIViewControllerRepresentable {
  let onCode: (String) -> Void

  func makeUIViewController(context: Context) -> QRCameraViewController {
    let vc = QRCameraViewController()
    vc.onCode = onCode
    return vc
  }

  func updateUIViewController(_ uiViewController: QRCameraViewController, context: Context) {}
}

private final class QRCameraViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
  var onCode: ((String) -> Void)?
  private let session = AVCaptureSession()
  private var previewLayer: AVCaptureVideoPreviewLayer?
  private var didEmit = false

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .black
    guard let device = AVCaptureDevice.default(for: .video),
          let input = try? AVCaptureDeviceInput(device: device),
          session.canAddInput(input)
    else { return }
    session.addInput(input)

    let output = AVCaptureMetadataOutput()
    guard session.canAddOutput(output) else { return }
    session.addOutput(output)
    output.setMetadataObjectsDelegate(self, queue: .main)
    output.metadataObjectTypes = [.qr]

    let layer = AVCaptureVideoPreviewLayer(session: session)
    layer.videoGravity = .resizeAspectFill
    layer.frame = view.bounds
    view.layer.addSublayer(layer)
    previewLayer = layer

    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      self?.session.startRunning()
    }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    previewLayer?.frame = view.bounds
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    if session.isRunning { session.stopRunning() }
  }

  func metadataOutput(
    _ output: AVCaptureMetadataOutput,
    didOutput metadataObjects: [AVMetadataObject],
    from connection: AVCaptureConnection
  ) {
    guard !didEmit,
          let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
          let value = obj.stringValue,
          !value.isEmpty
    else { return }
    didEmit = true
    session.stopRunning()
    onCode?(value)
  }
}
