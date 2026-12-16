import AppKit
import SwiftUI

/// Preference tabs in the Barista Settings window.
enum SettingsTab: String, CaseIterable, Identifiable {
  case dock = "Dock"
  case files = "Files"
  case agents = "Agents"
  case viewer = "Viewer"
  case advanced = "Advanced"

  var id: String { rawValue }

  var systemImage: String {
    switch self {
    case .dock: return "dock.rectangle"
    case .files: return "folder"
    case .agents: return "bubble.left.and.bubble.right"
    case .viewer: return "eye"
    case .advanced: return "gearshape"
    }
  }
}

/// Holds the active Settings tab so `SettingsWindowController.show(tab:)` can
/// switch tabs on an already-open window as well as a newly created one.
final class SettingsSelection: ObservableObject {
  @Published var tab: SettingsTab

  init(_ tab: SettingsTab = .dock) {
    self.tab = tab
  }
}

/// Native macOS settings view for Barista: Dock appearance & behavior,
/// default file browser, media viewer preferences, and integration settings.
struct SettingsView: View {
  @ObservedObject var store: DockStore
  @ObservedObject var selection: SettingsSelection
  @ObservedObject private var sidebarPrefs = SidebarPreferences.shared
  @State private var confirmingReset = false
  @AppStorage(AgentChatKeys.idleDays, store: BaristaDefaults.shared) private var agentIdleDays = AgentChatKeys.defaultIdleDays
  @AppStorage(AgentChatKeys.preferDirect, store: BaristaDefaults.shared) private var agentPreferDirect = true
  @AppStorage(AgentChatKeys.showNotes, store: BaristaDefaults.shared) private var agentShowNotes = false
  @AppStorage(AgentChatKeys.hiddenProviders, store: BaristaDefaults.shared) private var agentHiddenProviders = ""

  init(store: DockStore, selection: SettingsSelection = SettingsSelection()) {
    self.store = store
    self.selection = selection
  }

  private func binding<T>(_ keyPath: WritableKeyPath<DockSettings, T>) -> Binding<T> {
    Binding(
      get: { store.settings[keyPath: keyPath] },
      set: { val in store.updateSettings { $0[keyPath: keyPath] = val } }
    )
  }

  var body: some View {
    TabView(selection: $selection.tab) {
      dockTab
        .tabItem { Label("Dock", systemImage: SettingsTab.dock.systemImage) }
        .tag(SettingsTab.dock)

      filesTab
        .tabItem { Label("Files", systemImage: SettingsTab.files.systemImage) }
        .tag(SettingsTab.files)

      agentsTab
        .tabItem { Label("Agents", systemImage: SettingsTab.agents.systemImage) }
        .tag(SettingsTab.agents)

      viewerTab
        .tabItem { Label("Viewer", systemImage: SettingsTab.viewer.systemImage) }
        .tag(SettingsTab.viewer)

      advancedTab
        .tabItem { Label("Advanced", systemImage: SettingsTab.advanced.systemImage) }
        .tag(SettingsTab.advanced)
    }
    .safeAreaInset(edge: .bottom) {
      if let error = store.configError {
        HStack {
          Label(error, systemImage: "exclamationmark.triangle")
            .fixedSize(horizontal: false, vertical: true)
          Spacer()
          Button("Reload") { store.reloadConfigOnly() }
          Button("Edit File") { store.editConfig() }
        }
        .font(.callout).padding(10)
      }
    }
    .frame(width: 560, height: 540)
    .tint(sidebarPrefs.resolvedTheme.accent)
    .preferredColorScheme(sidebarPrefs.resolvedTheme.colorScheme)
  }

  // MARK: - Dock Tab

  private var dockTab: some View {
    Form {
      Section("Icons & Magnification") {
        HStack {
          Slider(value: binding(\.iconSize), in: 24...96, step: 1) {
            Text("Icon Size")
          }
          Text("\(Int(store.settings.iconSize)) pt")
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .frame(width: 48, alignment: .trailing)
        }

        Toggle("Magnification", isOn: Binding(
          get: { store.settings.magnification > 1.0 },
          set: { enabled in
            store.updateSettings { $0.magnification = enabled ? 1.6 : 1.0 }
          }
        ))

        if store.settings.magnification > 1.0 {
          HStack {
            Slider(value: binding(\.magnification), in: 1.0...2.5, step: 0.1) {
              Text("Magnified Size")
            }
            Text(String(format: "%.1f×", store.settings.magnification))
              .monospacedDigit()
              .foregroundStyle(.secondary)
              .frame(width: 48, alignment: .trailing)
          }
        }

        HStack {
          Slider(value: binding(\.spacing), in: 0...16, step: 1) {
            Text("Tile Spacing")
          }
          Text("\(Int(store.settings.spacing)) pt")
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .frame(width: 48, alignment: .trailing)
        }
      }

      Section("Auto-Hide & Reveal") {
        HStack {
          Slider(value: binding(\.revealDelay), in: 0.0...2.0, step: 0.1) {
            Text("Reveal Delay")
          }
          Text(String(format: "%.1f s", store.settings.revealDelay))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .frame(width: 48, alignment: .trailing)
        }

        HStack {
          Slider(value: binding(\.revealPush), in: 0...100, step: 2) {
            Text("Reveal Push")
          }
          Text("\(Int(store.settings.revealPush)) pt")
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .frame(width: 48, alignment: .trailing)
        }

        HStack {
          Slider(value: binding(\.hideDelay), in: 0.0...3.0, step: 0.1) {
            Text("Hide Delay")
          }
          Text(String(format: "%.1f s", store.settings.hideDelay))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .frame(width: 48, alignment: .trailing)
        }
      }

      Section("Contents & Behavior") {
        Toggle("Show unpinned running applications", isOn: binding(\.showRunning))
        Toggle("Show Trash in Dock", isOn: binding(\.showTrash))
        Toggle("Show minimized windows in Dock", isOn: binding(\.showMinimized))
        Toggle("Expand active group automatically", isOn: binding(\.expandActiveGroup))
        Toggle("Show popup card when an agent asks a question", isOn: binding(\.showQuestionPopup))
      }

      Section("Appearance") {
        Picker("Theme", selection: binding(\.theme)) {
          Text("Barista (follows sketchybar colors)").tag("barista")
          Text("System (native vibrancy)").tag("system")
        }
      }
    }
    .formStyle(.grouped)
    .padding(12)
  }

  // MARK: - Files Tab

  private var filesTab: some View {
    Form {
      Section("Default File Manager") {
        Picker("Open Folders With", selection: binding(\.filesBrowser)) {
          Text("Barista Files").tag("barista")
          Text("macOS Finder").tag("finder")
        }
        .help("Folder tiles in the dock open here; ⌥-click opens Finder. Finder's own tile always opens Finder.")
      }

      Section("Theme & Colors") {
        Picker("Appearance", selection: $sidebarPrefs.appearanceMode) {
          ForEach(BaristaAppearanceMode.allCases) { mode in
            Text(mode.title).tag(mode)
          }
        }
        .pickerStyle(.segmented)

        LazyVGrid(columns: [GridItem(.adaptive(minimum: 146), spacing: 8)], spacing: 8) {
          ForEach(BaristaThemePreset.allCases) { preset in
            themePresetCard(preset)
          }
        }
        .padding(.vertical, 4)

        VStack(alignment: .leading, spacing: 8) {
          Text("Accent Color")
            .font(.subheadline.weight(.medium))
          LazyVGrid(columns: [GridItem(.adaptive(minimum: 108), spacing: 6)], spacing: 6) {
            ForEach(BaristaAccentChoice.allCases) { choice in
              accentChoiceButton(choice)
            }
          }
          if sidebarPrefs.accentChoice == .custom {
            HStack(spacing: 8) {
              Circle()
                .fill(Color(baristaHex: sidebarPrefs.customAccentHex) ?? sidebarPrefs.resolvedTheme.accent)
                .frame(width: 16, height: 16)
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.2)))
              TextField("#B4BEFE", text: $sidebarPrefs.customAccentHex)
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
              if Color(baristaHex: sidebarPrefs.customAccentHex) == nil {
                Text("Invalid hex")
                  .font(.caption)
                  .foregroundStyle(.orange)
              }
            }
            .padding(.top, 2)
          }
        }
        .padding(.vertical, 2)
      }

      Section("Per-Element Text Sizes") {
        HStack {
          Slider(value: $sidebarPrefs.fontSize, in: 9...22, step: 1) {
            Text("Sidebar")
          }
          Text("\(Int(sidebarPrefs.fontSize)) pt")
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .frame(width: 44, alignment: .trailing)
          Button("Reset") { sidebarPrefs.fontSize = 12 }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(sidebarPrefs.fontSize == 12)
        }

        HStack(spacing: 8) {
          Text("Sidebar Presets:")
            .font(.caption)
            .foregroundStyle(.secondary)
          Button("Small (11 pt)") { sidebarPrefs.fontSize = 11 }.buttonStyle(.bordered).controlSize(.small)
          Button("Medium (13 pt)") { sidebarPrefs.fontSize = 13 }.buttonStyle(.bordered).controlSize(.small)
          Button("Large (15 pt)") { sidebarPrefs.fontSize = 15 }.buttonStyle(.bordered).controlSize(.small)
          Spacer()
        }

        HStack {
          Slider(value: $sidebarPrefs.listFontSize, in: SidebarPreferences.listFontSizeRange, step: 1) {
            Text("File List")
          }
          Text("\(Int(sidebarPrefs.listFontSize)) pt")
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .frame(width: 44, alignment: .trailing)
          Button("Reset") { sidebarPrefs.resetListFontSize() }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(sidebarPrefs.listFontSize == SidebarPreferences.defaultListFontSize)
        }

        VStack(alignment: .leading, spacing: 6) {
          Label("Custom Sidebar Icons", systemImage: "paintbrush")
            .font(.subheadline.bold())
            .help("Right-click a folder or location in the Barista Files sidebar to pick an icon or enter an SF Symbol name")

          if !sidebarPrefs.customIcons.isEmpty {
            HStack {
              Text("\(sidebarPrefs.customIcons.count) custom icon\(sidebarPrefs.customIcons.count == 1 ? "" : "s") configured")
                .font(.caption)
                .foregroundStyle(.secondary)
              Spacer()
              Button("Reset All Custom Icons", role: .destructive) {
                sidebarPrefs.removeAllCustomIcons()
              }
              .buttonStyle(.bordered)
              .controlSize(.small)
            }
            .padding(.top, 2)
          }
        }
        .padding(.vertical, 4)
      }

      Section("Filter & Actions Bar") {
        Toggle("Kind Filters (All / Images / Video / Code / Docs / Folders)", isOn: $sidebarPrefs.viewBarShowKindFilters)
        Toggle("Git Branch, Star, Terminal & Editor Actions", isOn: $sidebarPrefs.viewBarShowGitActions)
        Toggle("Quick Toggles (Hidden, Sizes, Preview, Sort)", isOn: $sidebarPrefs.viewBarShowQuickToggles)
        Toggle("Icon Grid Sizing Controls", isOn: $sidebarPrefs.viewBarShowIconSizing)
      }

      Section("Window Management & Tiling") {
        VStack(alignment: .leading, spacing: 8) {
          Label("yabai Space Coordination", systemImage: "macwindow.on.rectangle")
            .font(.subheadline.bold())
            .help("Barista Files windows tile with editors and terminals; viewer windows float on the below layer, so a click on any tiled window focuses it")

          HStack {
            Button("Balance Space Windows") {
              Yabai.runAsync(["space", "--balance"])
            }
            .buttonStyle(.bordered)

            Spacer()
          }
          .padding(.top, 4)
        }
        .padding(.vertical, 4)
      }
    }
    .formStyle(.grouped)
    .padding(12)
  }

  private func themePresetCard(_ preset: BaristaThemePreset) -> some View {
    let selected = sidebarPrefs.themePreset == preset
    let accent = sidebarPrefs.resolvedTheme.accent
    return Button {
      sidebarPrefs.themePreset = preset
    } label: {
      HStack(spacing: 8) {
        HStack(spacing: 2) {
          ForEach(Array(preset.swatchColors.enumerated()), id: \.offset) { _, color in
            RoundedRectangle(cornerRadius: 2, style: .continuous)
              .fill(color)
              .frame(width: 8, height: 18)
          }
        }
        .padding(2)
        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4, style: .continuous))

        Text(preset.title)
          .font(.caption.weight(selected ? .semibold : .regular))
          .lineLimit(1)
        Spacer(minLength: 0)
        if selected {
          Image(systemName: "checkmark.circle.fill")
            .font(.caption)
            .foregroundStyle(accent)
        }
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 6)
      .background(
        RoundedRectangle(cornerRadius: 7, style: .continuous)
          .fill(selected ? accent.opacity(0.14) : Color.primary.opacity(0.04))
      )
      .overlay(
        RoundedRectangle(cornerRadius: 7, style: .continuous)
          .strokeBorder(selected ? accent : Color.primary.opacity(0.10), lineWidth: selected ? 1.5 : 1)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  private func accentChoiceButton(_ choice: BaristaAccentChoice) -> some View {
    let selected = sidebarPrefs.accentChoice == choice
    let previewColor = choice.color(for: sidebarPrefs.themePreset, customHex: sidebarPrefs.customAccentHex)
    return Button {
      sidebarPrefs.accentChoice = choice
    } label: {
      HStack(spacing: 6) {
        Circle()
          .fill(previewColor)
          .frame(width: 11, height: 11)
          .overlay(Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 0.75))
        Text(choice.title)
          .font(.caption.weight(selected ? .semibold : .regular))
          .lineLimit(1)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 7)
      .padding(.vertical, 5)
      .background(
        RoundedRectangle(cornerRadius: 6, style: .continuous)
          .fill(selected ? previewColor.opacity(0.18) : Color.primary.opacity(0.04))
      )
      .overlay(
        RoundedRectangle(cornerRadius: 6, style: .continuous)
          .strokeBorder(selected ? previewColor : Color.primary.opacity(0.08), lineWidth: selected ? 1.25 : 0.75)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  // MARK: - Agents Tab

  /// Agent Chat. Zoom and sidebar text are Barista Files' own, so they show
  /// here as shared rather than as a second copy.
  private var agentsTab: some View {
    Form {
      Section("Agent Chat") {
        Picker("Idle Sessions", selection: $agentIdleDays) {
          ForEach(AgentChatKeys.idleChoices, id: \.self) { days in
            Text(days == 0 ? "All" : days == 1 ? "Last day" : "Last \(days) days").tag(days)
          }
        }
        .help("Idle sessions older than this stay out of the lists")
        Toggle("Message agy Sessions Directly", isOn: $agentPreferDirect)
          .help("On: a message resumes the agy conversation (agy -r). Off: it goes to the AFS bus.")
        Toggle("Show System Notes in Transcripts", isOn: $agentShowNotes)
          .help("Tool notices and harness reminders between messages")
        Button("Open Agent Chat") { AgentChatController.shared.show() }
          .help("⌥⌘J in Barista Files")
      }

      Section("Providers") {
        ForEach(Self.agentProviders, id: \.self) { key in
          Toggle(isOn: providerShown(key)) {
            Label {
              Text(AgentProviderStyle.of(key).name)
            } icon: {
              ProviderAvatar(app: key, size: 16)
            }
          }
        }
      }

      Section("Shared with Barista Files") {
        LabeledContent("UI Zoom") {
          HStack(spacing: 6) {
            Button { sidebarPrefs.stepUIScale(-1) } label: { Image(systemName: "minus") }
              .disabled(!sidebarPrefs.canZoomOutUI)
            Text("\(sidebarPrefs.uiScalePercent)%").monospacedDigit().frame(width: 44)
            Button { sidebarPrefs.stepUIScale(1) } label: { Image(systemName: "plus") }
              .disabled(!sidebarPrefs.canZoomInUI)
          }
          .controlSize(.small)
        }
        .help("⌘+ and ⌘- in Barista Files and Agent Chat; ⌘0 resets")
        LabeledContent("Sidebar Text") {
          Stepper("\(Int(sidebarPrefs.fontSize)) pt", value: $sidebarPrefs.fontSize, in: 9...22, step: 1)
            .monospacedDigit()
        }
      }

      Section("Pocket Hub") {
        LabeledContent("Address") {
          Text("127.0.0.1:\(AgentChatConnection.port())").monospaced().textSelection(.enabled)
        }
        LabeledContent("Pairing Token") {
          Text(AgentChatConnection.config().isConfigured ? "Present" : "Missing")
            .foregroundStyle(AgentChatConnection.config().isConfigured ? Color.secondary : Color.orange)
        }
        .help("~/.local/state/barista/pocket_hub.token")
        Button("Start Pocket Hub") { AgentChatController.shared.model.startHub() }
          .help("launchctl kickstart dev.barista.pocket-hub")
      }
    }
    .formStyle(.grouped)
  }

  private static let agentProviders = ["claude", "codex", "agy", "gemini", "cursor", "local"]

  private func providerShown(_ key: String) -> Binding<Bool> {
    Binding {
      !agentHiddenProviders.split(separator: "\n").contains(Substring(key))
    } set: { shown in
      var hidden = Set(agentHiddenProviders.split(separator: "\n").map(String.init))
      if shown { hidden.remove(key) } else { hidden.insert(key) }
      agentHiddenProviders = hidden.sorted().joined(separator: "\n")
    }
  }

  // MARK: - Viewer Tab

  private var viewerTab: some View {
    Form {
      Section("Reader & Code Text Sizes") {
        HStack {
          Slider(value: $sidebarPrefs.markdownFontSize, in: SidebarPreferences.markdownFontSizeRange, step: 1) {
            Text("Markdown Viewer")
          }
          Text("\(Int(sidebarPrefs.markdownFontSize)) pt")
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .frame(width: 44, alignment: .trailing)
          Button("Reset") { sidebarPrefs.resetMarkdownFontSize() }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(sidebarPrefs.markdownFontSize == SidebarPreferences.defaultMarkdownFontSize)
        }

        HStack {
          Slider(value: $sidebarPrefs.codeFontSize, in: SidebarPreferences.codeFontSizeRange, step: 1) {
            Text("Code Preview")
          }
          Text("\(Int(sidebarPrefs.codeFontSize)) pt")
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .frame(width: 44, alignment: .trailing)
          Button("Reset") { sidebarPrefs.resetCodeFontSize() }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(sidebarPrefs.codeFontSize == SidebarPreferences.defaultCodeFontSize)
        }

        Toggle("Wrap long lines in code preview", isOn: $sidebarPrefs.codeWrapLines)
      }

      Section("Scroll Wheel Navigation") {
        Picker("Scroll Wheel Action", selection: binding(\.viewerScrollZoom)) {
          Text("Normal Zoom (4% per notch)").tag("normal")
          Text("Fine Zoom (2% per notch)").tag("fine")
          Text("Fast Zoom (10% per notch)").tag("fast")
          Text("Scrub / Scroll (Zoom Off)").tag("off")
        }
        .help("Scroll or pinch over a picture or movie to zoom at the pointer; Scrub steps through movie frames")
      }

      Section("Zoom Behavior") {
        Picker("Zoom-out Behavior", selection: binding(\.viewerZoomOutMode)) {
          Text("Zoom Inside Window").tag("canvas")
          Text("Stop at Window Fit").tag("fit")
          Text("Shrink Window").tag("shrink")
        }

        Picker("Key & Button Step", selection: binding(\.viewerZoomStep)) {
          Text("Subtle (10%)").tag("subtle")
          Text("Medium (20%)").tag("medium")
          Text("Large (35%)").tag("large")
        }

        Toggle("Resize window while zooming", isOn: binding(\.viewerResizeWindowOnZoom))

        if store.settings.viewerZoomOutMode == "shrink" && !store.settings.viewerResizeWindowOnZoom {
          Text("Window shrinking applies only when window resizing on zoom is enabled.")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }

      Section("Media Playback") {
        Toggle("Loop movies automatically", isOn: binding(\.viewerLoopsMovies))
      }

      Section("Window Gestures") {
        VStack(alignment: .leading, spacing: 6) {
          Label("Title Bar Double-Tap", systemImage: "arrow.up.left.and.arrow.down.right")
            .font(.subheadline.bold())
            .help("Double-click a viewer window's top bar to fill the screen, again to restore its size")
        }
        .padding(.vertical, 4)
      }
    }
    .formStyle(.grouped)
    .padding(12)
  }

  // MARK: - Advanced Tab

  private var advancedTab: some View {
    Form {
      Section("Shelf & Staging") {
        Stepper(value: binding(\.shelfDays), in: 0.5...30, step: 0.5) {
          HStack {
            Text("Keep Shelf Items For")
            Spacer()
            Text(String(format: "%.1f days", store.settings.shelfDays))
              .monospacedDigit()
              .foregroundStyle(.secondary)
          }
        }
        .help("Dropped files and snippets in the dock shelf are removed after this long")
      }

      Section("Shortcuts Automation") {
        TextField("Focus Shortcut Name", text: binding(\.focusShortcut))
          .help("The shortcut the dock's Focus toggle runs; empty opens System Settings")
      }

      Section("Configuration File") {
        VStack(alignment: .leading, spacing: 8) {
          LabeledContent("Saved To") {
            Text("~/.config/barista/dock.json")
              .font(.system(.body, design: .monospaced))
              .foregroundStyle(.secondary)
              .textSelection(.enabled)
          }

          HStack(spacing: 12) {
            Button("Open in Editor…") {
              NSWorkspace.shared.open(DockConfigFile.url)
            }

            Button("Reveal in Finder") {
              NSWorkspace.shared.activateFileViewerSelecting([DockConfigFile.url])
            }

            Spacer()

            Button("Reset to Defaults", role: .destructive) { confirmingReset = true }
              .confirmationDialog("Reset every Dock, Files, and Viewer setting?", isPresented: $confirmingReset) {
                Button("Reset to Defaults", role: .destructive) { store.updateSettings { $0 = DockSettings() } }
              }
          }
          .padding(.top, 4)
        }
        .padding(.vertical, 4)
      }
    }
    .formStyle(.grouped)
    .padding(12)
  }
}

/// Manages the single native Settings window instance.
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
  static let shared = SettingsWindowController()
  /// Also what `Yabai.ensureSettingsRule` matches.
  static let title = "Barista Settings"

  private let selection = SettingsSelection()
  private var closeObserver: NSObjectProtocol?

  func show(tab: SettingsTab? = nil) {
    Yabai.ensureSettingsRule()
    if let tab { selection.tab = tab }

    if let existingWindow = window {
      AgentWindows.bringForward(existingWindow)
      return
    }

    let store = AgentDelegate.shared?.store ?? FilesAppDelegate.shared?.dockSettingsStore ?? DockStore(passive: true)
    let newWindow = Self.makeWindow(store: store, selection: selection)
    newWindow.delegate = self
    newWindow.center()

    self.window = newWindow

    if let observer = closeObserver {
      NotificationCenter.default.removeObserver(observer)
    }
    closeObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.willCloseNotification,
      object: newWindow,
      queue: .main
    ) { [weak newWindow] _ in
      guard let newWindow else { return }
      AgentWindows.closed(newWindow)
    }

    AgentWindows.bringForward(newWindow)
  }

  private static func makeWindow(store: DockStore, selection: SettingsSelection) -> NSWindow {
    let view = SettingsView(store: store, selection: selection)
    let window = NSWindow(contentViewController: NSHostingController(rootView: view))
    window.title = title
    window.styleMask = [.titled, .closable, .miniaturizable]
    window.tabbingMode = .disallowed
    window.isReleasedWhenClosed = false
    return window
  }
}
