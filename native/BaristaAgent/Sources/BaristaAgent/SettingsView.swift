import AppKit
import SwiftUI
import UniformTypeIdentifiers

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
  @State private var backupStatus: String?
  @State private var dockSyncStatus: String?
  @State private var baristaDockEnabled = DockStore.isBaristaDockEnabled
  @State private var switchingDock = false
  @State private var confirmingNativeDockReplace = false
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
    .frame(minWidth: 620, idealWidth: 680, minHeight: 540, idealHeight: 650)
    .tint(sidebarPrefs.resolvedTheme.accent)
    .preferredColorScheme(sidebarPrefs.resolvedTheme.colorScheme)
    .baristaScaledUI(sidebarPrefs.uiScale)
  }

  // MARK: - Dock Tab

  private var dockTab: some View {
    Form {
      Section("Active Dock") {
        HStack(spacing: 10) {
          Circle()
            .fill(baristaDockEnabled ? Color.green : Color.secondary)
            .frame(width: 9, height: 9)
          VStack(alignment: .leading, spacing: 2) {
            Text(baristaDockEnabled ? "Barista Dock is active" : "macOS Dock is active")
              .font(.callout.weight(.semibold))
            Text("Toggle anytime from Control Center, ⌘⌥⇧D, or right-clicking the Dock.")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
          Spacer()
          Button(baristaDockEnabled ? "Use macOS Dock" : "Enable Barista Dock") {
            let next = !baristaDockEnabled
            switchingDock = true
            DockStore.setBaristaDockEnabled(next) {
              baristaDockEnabled = DockStore.isBaristaDockEnabled
              switchingDock = false
            }
          }
          .buttonStyle(.borderedProminent)
          .controlSize(.small)
          .disabled(switchingDock)
        }

        HStack(spacing: 8) {
          Button("Import New Pins from macOS Dock") {
            let imported = store.syncFromNativeDock()
            dockSyncStatus = imported == 0
              ? "All macOS Dock pins are already in Barista Dock."
              : "Imported \(imported) pin\(imported == 1 ? "" : "s") from macOS Dock."
          }
          .buttonStyle(.bordered)
          .controlSize(.small)

          Button("Reset Pins to macOS Dock…") {
            confirmingNativeDockReplace = true
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
          .confirmationDialog(
            "Replace Barista Dock pins with your macOS Dock layout?",
            isPresented: $confirmingNativeDockReplace,
            titleVisibility: .visible
          ) {
            Button("Replace Pins", role: .destructive) {
              store.replaceFromNativeDock()
              dockSyncStatus = "Replaced pins and folders with current macOS Dock layout."
            }
            Button("Cancel", role: .cancel) {}
          } message: {
            Text("Custom groups and actions in pinned/others will be replaced. Your settings, shelf, and controls stay intact.")
          }
        }

        HStack(spacing: 8) {
          Button("Add Spacer") {
            store.addSpacer(small: false)
            dockSyncStatus = "Added a full-width spacer to Barista Dock."
          }
          .buttonStyle(.bordered)
          .controlSize(.small)

          Button("Add Small Spacer") {
            store.addSpacer(small: true)
            dockSyncStatus = "Added a small spacer to Barista Dock."
          }
          .buttonStyle(.bordered)
          .controlSize(.small)

          Button("Edit dock.json…") { store.editConfig() }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }

        if let dockSyncStatus {
          Text(dockSyncStatus)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
      .onAppear { baristaDockEnabled = DockStore.isBaristaDockEnabled }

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
        Toggle("Automatically hide and show the Dock", isOn: binding(\.autoHide))
          .help("Turn off to keep Barista Dock permanently visible along the bottom edge, just like macOS Dock.")

        if !store.settings.autoHide {
          Toggle("Follow pointer across displays", isOn: binding(\.followActiveDisplay))
            .help("Automatically moves the visible Barista Dock to whichever monitor your pointer is on.")
        }

        HStack {
          Slider(value: binding(\.revealDelay), in: 0.0...2.0, step: 0.1) {
            Text("Reveal Delay")
          }
          Text(String(format: "%.1f s", store.settings.revealDelay))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .frame(width: 48, alignment: .trailing)
        }
        .disabled(!store.settings.autoHide)

        HStack {
          Slider(value: binding(\.revealPush), in: 0...100, step: 2) {
            Text("Reveal Push")
          }
          Text("\(Int(store.settings.revealPush)) pt")
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .frame(width: 48, alignment: .trailing)
        }
        .disabled(!store.settings.autoHide)

        HStack {
          Slider(value: binding(\.hideDelay), in: 0.0...3.0, step: 0.1) {
            Text("Hide Delay")
          }
          Text(String(format: "%.1f s", store.settings.hideDelay))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .frame(width: 48, alignment: .trailing)
        }
        .disabled(!store.settings.autoHide)
      }

      Section("Contents & Behavior") {
        Toggle("Show unpinned running applications", isOn: binding(\.showRunning))
        Toggle("Show recent applications in Dock", isOn: binding(\.showRecentApps))
        Toggle("Show macOS app notification badges", isOn: binding(\.showNativeBadges))
        Toggle("Show floating icon names on hover", isOn: binding(\.showHoverLabels))
        Toggle("Scroll up on icon to open stacks & App Exposé", isOn: binding(\.scrollToOpen))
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
      Section("Startup & Default Folder") {
        Picker("On Launch", selection: $sidebarPrefs.startupMode) {
          ForEach(BaristaStartupMode.allCases) { Text($0.title).tag($0) }
        }
        Picker("New Window (⌘N)", selection: $sidebarPrefs.newWindowMode) {
          ForEach(BaristaNewWindowMode.allCases) { Text($0.title).tag($0) }
        }
        HStack(spacing: 8) {
          Text("Startup Folder")
          Spacer()
          Text(sidebarPrefs.startupFolderPath)
            .font(.system(.caption, design: .monospaced))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
          Button("Choose…") {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = false
            panel.directoryURL = sidebarPrefs.startupFolderURL
            if panel.runModal() == .OK, let url = panel.url {
              sidebarPrefs.setStartupFolder(url)
            }
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
        }
        HStack(spacing: 6) {
          Text("Quick Set:").font(.caption).foregroundStyle(.secondary)
          ForEach([("Home", "~"), ("Desktop", "~/Desktop"), ("Documents", "~/Documents"), ("Downloads", "~/Downloads")], id: \.0) { label, path in
            Button(label) { sidebarPrefs.startupFolderPath = path }
              .buttonStyle(.bordered).controlSize(.small)
          }
          Spacer()
        }
      }

      Section("Standalone File Manager (Crate)") {
        HStack {
          VStack(alignment: .leading, spacing: 2) {
            Text("Folder browsing, per-folder layouts, tags, and encrypted vaults now live in Crate.app.")
              .font(.caption).foregroundStyle(.secondary)
          }
          Spacer()
          Button("Open Crate") { SuiteHandoff.launchCrate() }
            .buttonStyle(.borderedProminent).controlSize(.small)
        }
      }

      Section("Default File Manager") {
        Picker("Open Folders With", selection: binding(\.filesBrowser)) {
          Text("Crate (Barista Suite)").tag("barista")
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

      Section("Per-Element Text Sizes & Whole-UI Zoom") {
        LabeledContent("Whole-UI Zoom (⌘+ / ⌘− / ⌘0)") {
          HStack(spacing: 6) {
            Button { sidebarPrefs.stepUIScale(-1) } label: { Image(systemName: "minus") }
              .disabled(!sidebarPrefs.canZoomOutUI)
            Text("\(sidebarPrefs.uiScalePercent)%").monospacedDigit().frame(width: 52)
            Button { sidebarPrefs.stepUIScale(1) } label: { Image(systemName: "plus") }
              .disabled(!sidebarPrefs.canZoomInUI)
            Button("Reset") { sidebarPrefs.resetUIScale() }
              .disabled(sidebarPrefs.uiScale == 1.0)
          }
          .buttonStyle(.bordered).controlSize(.regular)
        }
        HStack(spacing: 6) {
          Text("Display Presets:").font(.caption).foregroundStyle(.secondary)
          ForEach(SidebarPreferences.zoomPresets, id: \.label) { preset in
            Button(preset.label) { sidebarPrefs.uiScale = preset.scale }
              .buttonStyle(.bordered)
              .controlSize(.small)
              .tint(abs(sidebarPrefs.uiScale - preset.scale) < 0.03 ? .accentColor : nil)
          }
          Spacer()
        }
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

      Section("Double-Click & File Opening") {
        Picker("Double-Click Behavior (⌥⌘D)", selection: binding(\.filesDoubleClickMode)) {
          Text("Default / Barista Suite").tag("default")
          Text("Last Used App").tag("last_used")
        }
        .help("Shared preference read by Crate.app for folder & file opening behavior")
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

      Section("Standalone Media Viewer (Prism)") {
        HStack {
          Text("Images, videos, galleries, and collections now live in Prism.app.")
            .font(.caption).foregroundStyle(.secondary)
          Spacer()
          Button("Open Prism") { SuiteHandoff.launchPrism() }
            .buttonStyle(.borderedProminent).controlSize(.small)
        }
      }

      Section("Media Playback") {
        Toggle("Loop movies automatically", isOn: binding(\.viewerLoopsMovies))
        Picker("Background Playback Policy", selection: binding(\.viewerBackgroundPolicy)) {
          Text("Smart (pause off-space / minimized)").tag("smart")
          Text("Keep Playing in Background").tag("keep_playing")
          Text("Pause When Unfocused").tag("pause_unfocused")
        }
        .help("Shared preference read by Prism.app")
      }

      Section("Performance, Memory & Priority") {
        Picker("Memory Scaling Profile", selection: binding(\.viewerMemoryProfile)) {
          Text("Low (conserve RAM)").tag("low")
          Text("Balanced").tag("balanced")
          Text("High").tag("high")
          Text("Maximum").tag("maximum")
        }
        .help("Shared memory profile read by Prism.app")

        Picker("Max Simultaneous Videos", selection: binding(\.viewerMaxActiveVideos)) {
          Text("Auto (from Memory Profile)").tag(0)
          Text("8 Videos").tag(8)
          Text("16 Videos").tag(16)
          Text("24 Videos").tag(24)
          Text("32 Videos").tag(32)
          Text("64 Videos").tag(64)
          Text("Unlimited (No Eviction)").tag(-1)
        }

        Toggle("Prioritize over other apps while viewing & browsing", isOn: binding(\.viewerPriorityBoost))
      }

      Section("Window Height, Resizing & Multi-Tile") {
        Toggle("Allow full display height (unconstrained by SketchyBar & Dock)", isOn: binding(\.viewerAllowFullHeight))
          .help("Viewer and Files windows can span full screen height instead of hiding under SketchyBar or reserving Dock space")
        Toggle("Free-resize video windows (no forced aspect ratio lock)", isOn: binding(\.viewerFreeResizeVideos))
          .help("Resize video windows to any dimensions you want; use ⌥F to snap tightly to media or F to fill without black bars")
        Toggle("Fill multi-video tiles by default (reduce black bars)", isOn: binding(\.viewerFillMultiTiles))
          .help("Fills multi-video cells tightly with minimal gaps to eliminate black letterbox bars")

        VStack(alignment: .leading, spacing: 6) {
          Label("Title Bar Double-Tap & Full Height (⇧⌘F)", systemImage: "arrow.up.left.and.arrow.down.right")
            .font(.subheadline.bold())
            .help("Double-click a viewer window's top bar to fill the screen, or press ⇧⌘F for full vertical height")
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

            Button("Export Files Prefs…") {
              let panel = NSSavePanel()
              panel.nameFieldStringValue = "barista-files-settings.json"
              if panel.runModal() == .OK, let url = panel.url, let data = sidebarPrefs.exportSettingsBackup() {
                try? data.write(to: url, options: .atomic)
                backupStatus = "Exported to \(url.lastPathComponent)"
              }
            }

            Button("Import Files Prefs…") {
              let panel = NSOpenPanel()
              panel.allowedContentTypes = [.json]
              if panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) {
                backupStatus = sidebarPrefs.importSettingsBackup(from: data) ? "Imported settings cleanly" : "Invalid settings JSON"
              }
            }

            Spacer()

            Button("Reset to Defaults", role: .destructive) { confirmingReset = true }
              .confirmationDialog("Reset every Dock, Files, and Viewer setting?", isPresented: $confirmingReset) {
                Button("Reset to Defaults", role: .destructive) { store.updateSettings { $0 = DockSettings() } }
              }
          }
          .padding(.top, 4)
          if let backupStatus {
            Text(backupStatus).font(.caption).foregroundStyle(.mint)
          }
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
    Yabai.ensureSettingsRuleAsync()
    if let tab { selection.tab = tab }

    if let existingWindow = window {
      AgentWindows.bringForward(existingWindow)
      return
    }

    let store = AgentDelegate.shared?.store
      ?? HubAppDelegate.shared?.dockSettingsStore
      ?? DockStore(passive: true)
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
    window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
    window.minSize = NSSize(width: 580, height: 500)
    window.tabbingMode = .disallowed
    window.isReleasedWhenClosed = false
    return window
  }
}
