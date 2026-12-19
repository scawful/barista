import AppKit
import SwiftUI

/// What Barista Files opens on cold launch when no folder URL was passed.
enum BaristaStartupMode: String, CaseIterable, Identifiable {
  case restoreSession = "restore_session"
  case startupFolder = "startup_folder"
  case aiMediaLab = "ai_media_lab"
  case agentHub = "agent_hub"

  var id: String { rawValue }
  var title: String {
    switch self {
    case .restoreSession: return "Restore Previous Tabs"
    case .startupFolder: return "Open Startup Folder"
    case .aiMediaLab: return "Open AI Media Lab"
    case .agentHub: return "Open Agent Hub"
    }
  }
}

/// Which folder `⌘N` (New Window) opens by default.
enum BaristaNewWindowMode: String, CaseIterable, Identifiable {
  case startupFolder = "startup_folder"
  case currentFolder = "current_folder"
  case home = "home"

  var id: String { rawValue }
  var title: String {
    switch self {
    case .startupFolder: return "Startup Folder"
    case .currentFolder: return "Current Folder"
    case .home: return "Home Folder (~)"
    }
  }
}

/// Environment key propagating whole-UI zoom scale smoothly into every SwiftUI view.
private struct BaristaUIScaleKey: EnvironmentKey {
  static let defaultValue: Double = 1.0
}

extension EnvironmentValues {
  var baristaUIScale: Double {
    get { self[BaristaUIScaleKey.self] }
    set { self[BaristaUIScaleKey.self] = newValue }
  }
}

extension View {
  /// Applies Barista's whole-app `⌘+` / `⌘-` / `⌘0` UI zoom scale consistently via SwiftUI
  /// Dynamic Type and the `baristaUIScale` environment value.
  func baristaScaledUI(_ scale: Double) -> some View {
    let dtSize: DynamicTypeSize = {
      switch scale {
      case ..<0.80: return .xSmall
      case ..<0.90: return .small
      case ..<0.96: return .medium
      case ..<1.06: return .large
      case ..<1.16: return .xLarge
      case ..<1.26: return .xxLarge
      case ..<1.40: return .xxxLarge
      case ..<1.55: return .accessibility1
      case ..<1.70: return .accessibility2
      default: return .accessibility3
      }
    }()
    return self
      .environment(\.baristaUIScale, scale)
      .dynamicTypeSize(dtSize)
  }
}

/// Sidebar, startup, browsing defaults, and whole-UI display preferences for Barista Suite.
final class SidebarPreferences: ObservableObject {
  static let shared = SidebarPreferences()
  static let uiScaleKey = "BaristaFilesUIScale"
  static let uiScales: [Double] = [0.80, 0.90, 1.0, 1.15, 1.30, 1.45, 1.65, 1.85, 2.05, 2.25, 2.50]
  static let defaultUIScale: Double = 1.0

  static let zoomPresets: [(label: String, scale: Double)] = [
    ("100%", 1.0),
    ("130% Large", 1.30),
    ("165% 4K", 1.65),
    ("200% Big", 2.05),
    ("250% Max", 2.50),
  ]

  static let startupModeKey = "BaristaFilesStartupMode"
  static let startupFolderKey = "BaristaFilesStartupFolder"
  static let newWindowModeKey = "BaristaFilesNewWindowMode"
  static let inheritDSStoreKey = "BaristaFilesInheritDSStore"
  static let foldersFirstKey = "BaristaFilesFoldersFirst"
  static let defaultShowHiddenKey = "BaristaFilesDefaultShowHidden"
  static let defaultShowPreviewKey = "BaristaFilesDefaultShowPreview"
  static let defaultShowViewBarKey = "BaristaFilesDefaultShowViewBar"

  static let markdownFontSizeKey = "BaristaFilesMarkdownFontSize"
  static let defaultMarkdownFontSize: Double = 14.0
  static let markdownFontSizeRange: ClosedRange<Double> = 10...28

  static let codeFontSizeKey = "BaristaFilesCodeFontSize"
  static let defaultCodeFontSize: Double = 12.0
  static let codeFontSizeRange: ClosedRange<Double> = 9...26

  static let codeWrapLinesKey = "BaristaFilesCodeWrapLines"

  static let listFontSizeKey = "BaristaFilesListFontSize"
  static let defaultListFontSize: Double = 13.0
  static let listFontSizeRange: ClosedRange<Double> = 10...20

  static let viewBarKindFiltersKey = "BaristaFilesViewBarKindFilters"
  static let viewBarGitActionsKey = "BaristaFilesViewBarGitActions"
  static let viewBarQuickTogglesKey = "BaristaFilesViewBarQuickToggles"
  static let viewBarIconSizingKey = "BaristaFilesViewBarIconSizing"

  static let themePresetKey = "BaristaFilesThemePreset"
  static let accentChoiceKey = "BaristaFilesAccentChoice"
  static let customAccentHexKey = "BaristaFilesCustomAccentHex"
  static let defaultCustomAccentHex = "#B4BEFE"
  static let appearanceModeKey = "BaristaFilesAppearanceMode"

  private let store: UserDefaults

  @Published var uiScale: Double {
    didSet {
      let minScale = Self.uiScales.first ?? 0.85
      let maxScale = Self.uiScales.last ?? 1.5
      let clamped = min(max(uiScale, minScale), maxScale)
      if clamped != uiScale {
        uiScale = clamped
        return
      }
      store.set(uiScale, forKey: Self.uiScaleKey)
    }
  }

  @Published var fontSize: Double {
    didSet {
      store.set(fontSize, forKey: "BaristaFilesSidebarFontSize")
    }
  }

  @Published var customIcons: [String: String] {
    didSet {
      if let data = try? JSONEncoder().encode(customIcons) {
        store.set(data, forKey: "BaristaFilesSidebarCustomIcons")
      }
    }
  }

  @Published var markdownFontSize: Double {
    didSet {
      let clamped = Self.clamp(markdownFontSize, to: Self.markdownFontSizeRange, fallback: Self.defaultMarkdownFontSize)
      if clamped != markdownFontSize {
        markdownFontSize = clamped
        return
      }
      store.set(markdownFontSize, forKey: Self.markdownFontSizeKey)
    }
  }

  @Published var codeFontSize: Double {
    didSet {
      let clamped = Self.clamp(codeFontSize, to: Self.codeFontSizeRange, fallback: Self.defaultCodeFontSize)
      if clamped != codeFontSize {
        codeFontSize = clamped
        return
      }
      store.set(codeFontSize, forKey: Self.codeFontSizeKey)
    }
  }

  @Published var codeWrapLines: Bool {
    didSet {
      store.set(codeWrapLines, forKey: Self.codeWrapLinesKey)
    }
  }

  @Published var listFontSize: Double {
    didSet {
      let clamped = Self.clamp(listFontSize, to: Self.listFontSizeRange, fallback: Self.defaultListFontSize)
      if clamped != listFontSize {
        listFontSize = clamped
        return
      }
      store.set(listFontSize, forKey: Self.listFontSizeKey)
    }
  }

  @Published var viewBarShowKindFilters: Bool {
    didSet { store.set(viewBarShowKindFilters, forKey: Self.viewBarKindFiltersKey) }
  }

  @Published var viewBarShowGitActions: Bool {
    didSet { store.set(viewBarShowGitActions, forKey: Self.viewBarGitActionsKey) }
  }

  @Published var viewBarShowQuickToggles: Bool {
    didSet { store.set(viewBarShowQuickToggles, forKey: Self.viewBarQuickTogglesKey) }
  }

  @Published var viewBarShowIconSizing: Bool {
    didSet { store.set(viewBarShowIconSizing, forKey: Self.viewBarIconSizingKey) }
  }

  @Published var themePreset: BaristaThemePreset {
    didSet { store.set(themePreset.rawValue, forKey: Self.themePresetKey) }
  }

  @Published var accentChoice: BaristaAccentChoice {
    didSet { store.set(accentChoice.rawValue, forKey: Self.accentChoiceKey) }
  }

  @Published var customAccentHex: String {
    didSet { store.set(customAccentHex, forKey: Self.customAccentHexKey) }
  }

  @Published var appearanceMode: BaristaAppearanceMode {
    didSet { store.set(appearanceMode.rawValue, forKey: Self.appearanceModeKey) }
  }

  @Published var startupMode: BaristaStartupMode {
    didSet { store.set(startupMode.rawValue, forKey: Self.startupModeKey) }
  }

  @Published var startupFolderPath: String {
    didSet { store.set(startupFolderPath, forKey: Self.startupFolderKey) }
  }

  @Published var newWindowMode: BaristaNewWindowMode {
    didSet { store.set(newWindowMode.rawValue, forKey: Self.newWindowModeKey) }
  }

  @Published var inheritDSStore: Bool {
    didSet { store.set(inheritDSStore, forKey: Self.inheritDSStoreKey) }
  }

  @Published var foldersFirst: Bool {
    didSet { store.set(foldersFirst, forKey: Self.foldersFirstKey) }
  }

  @Published var defaultShowHidden: Bool {
    didSet { store.set(defaultShowHidden, forKey: Self.defaultShowHiddenKey) }
  }

  @Published var defaultShowPreview: Bool {
    didSet { store.set(defaultShowPreview, forKey: Self.defaultShowPreviewKey) }
  }

  @Published var defaultShowViewBar: Bool {
    didSet { store.set(defaultShowViewBar, forKey: Self.defaultShowViewBarKey) }
  }

  @Published private(set) var showZoomHUD = false
  private var zoomHUDWork: DispatchWorkItem?

  /// Validated startup folder URL (falls back cleanly to Home if missing/moved).
  var startupFolderURL: URL {
    let trimmed = startupFolderPath.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmed.isEmpty {
      let expanded = (trimmed as NSString).expandingTildeInPath
      var isDir: ObjCBool = false
      if FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir), isDir.boolValue {
        return URL(fileURLWithPath: expanded).standardizedFileURL
      }
    }
    return FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
  }

  func setStartupFolder(_ url: URL) {
    startupFolderPath = (url.standardizedFileURL.path as NSString).abbreviatingWithTildeInPath
  }

  init(store: UserDefaults = BaristaDefaults.shared) {
    self.store = store

    let minScale = Self.uiScales.first ?? 0.85
    let maxScale = Self.uiScales.last ?? 1.5
    if store.object(forKey: Self.uiScaleKey) != nil {
      let savedScale = store.double(forKey: Self.uiScaleKey)
      if savedScale >= minScale - 0.001 && savedScale <= maxScale + 0.001 {
        self.uiScale = Self.nearestUIScale(to: savedScale)
      } else {
        self.uiScale = Self.defaultUIScale
      }
    } else {
      self.uiScale = Self.defaultUIScale
    }

    let savedSize = store.double(forKey: "BaristaFilesSidebarFontSize")
    self.fontSize = savedSize >= 9 && savedSize <= 24 ? savedSize : 12.0

    if let data = store.data(forKey: "BaristaFilesSidebarCustomIcons"),
       let icons = try? JSONDecoder().decode([String: String].self, from: data) {
      self.customIcons = icons
    } else {
      self.customIcons = [:]
    }

    self.markdownFontSize = Self.loadClamped(
      from: store, key: Self.markdownFontSizeKey, range: Self.markdownFontSizeRange, fallback: Self.defaultMarkdownFontSize
    )
    self.codeFontSize = Self.loadClamped(
      from: store, key: Self.codeFontSizeKey, range: Self.codeFontSizeRange, fallback: Self.defaultCodeFontSize
    )
    self.codeWrapLines = store.object(forKey: Self.codeWrapLinesKey) as? Bool ?? false
    self.listFontSize = Self.loadClamped(
      from: store, key: Self.listFontSizeKey, range: Self.listFontSizeRange, fallback: Self.defaultListFontSize
    )

    self.viewBarShowKindFilters = store.object(forKey: Self.viewBarKindFiltersKey) as? Bool ?? true
    self.viewBarShowGitActions = store.object(forKey: Self.viewBarGitActionsKey) as? Bool ?? true
    self.viewBarShowQuickToggles = store.object(forKey: Self.viewBarQuickTogglesKey) as? Bool ?? true
    self.viewBarShowIconSizing = store.object(forKey: Self.viewBarIconSizingKey) as? Bool ?? true

    self.themePreset = store.string(forKey: Self.themePresetKey).flatMap(BaristaThemePreset.init(rawValue:)) ?? .system
    self.accentChoice = store.string(forKey: Self.accentChoiceKey).flatMap(BaristaAccentChoice.init(rawValue:)) ?? .themeDefault
    self.customAccentHex = store.string(forKey: Self.customAccentHexKey) ?? Self.defaultCustomAccentHex
    self.appearanceMode = store.string(forKey: Self.appearanceModeKey).flatMap(BaristaAppearanceMode.init(rawValue:)) ?? .auto

    self.startupMode = store.string(forKey: Self.startupModeKey).flatMap(BaristaStartupMode.init(rawValue:)) ?? .restoreSession
    self.startupFolderPath = store.string(forKey: Self.startupFolderKey) ?? "~"
    self.newWindowMode = store.string(forKey: Self.newWindowModeKey).flatMap(BaristaNewWindowMode.init(rawValue:)) ?? .startupFolder
    self.inheritDSStore = store.object(forKey: Self.inheritDSStoreKey) as? Bool ?? true
    self.foldersFirst = store.object(forKey: Self.foldersFirstKey) as? Bool ?? true
    self.defaultShowHidden = store.object(forKey: Self.defaultShowHiddenKey) as? Bool ?? false
    self.defaultShowPreview = store.object(forKey: Self.defaultShowPreviewKey) as? Bool ?? false
    self.defaultShowViewBar = store.object(forKey: Self.defaultShowViewBarKey) as? Bool ?? true
  }

  private static func loadClamped(from store: UserDefaults, key: String, range: ClosedRange<Double>, fallback: Double) -> Double {
    guard let number = store.object(forKey: key) as? NSNumber else { return fallback }
    return clamp(number.doubleValue, to: range, fallback: fallback)
  }

  private static func clamp(_ value: Double, to range: ClosedRange<Double>, fallback: Double) -> Double {
    guard value.isFinite else { return fallback }
    return min(max(value, range.lowerBound), range.upperBound)
  }

  /// Index of the UI scale step nearest `scale`.
  static func uiScaleStep(of scale: Double) -> Int {
    uiScales.indices.min { abs(uiScales[$0] - scale) < abs(uiScales[$1] - scale) } ?? 2
  }

  /// Nearest supported scale step to `scale`.
  static func nearestUIScale(to scale: Double) -> Double {
    uiScales[uiScaleStep(of: scale)]
  }

  /// Steps `uiScale` by `steps` discrete zoom stops within `uiScales`.
  func stepUIScale(_ steps: Int) {
    let index = min(max(Self.uiScaleStep(of: uiScale) + steps, 0), Self.uiScales.count - 1)
    let next = Self.uiScales[index]
    if next != uiScale {
      uiScale = next
    }
    flashZoomHUD()
  }

  /// Resets the whole-app UI zoom scale back to 100% (`1.0`).
  func resetUIScale() {
    if uiScale != Self.defaultUIScale {
      uiScale = Self.defaultUIScale
    }
    flashZoomHUD()
  }

  private func flashZoomHUD() {
    zoomHUDWork?.cancel()
    showZoomHUD = true
    let work = DispatchWorkItem { [weak self] in
      self?.showZoomHUD = false
    }
    zoomHUDWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.15, execute: work)
  }

  /// Exports user-configurable Barista Files preferences to JSON data for portable backup.
  func exportSettingsBackup() -> Data? {
    let dict: [String: Any] = [
      "ui_scale": uiScale,
      "sidebar_font_size": fontSize,
      "list_font_size": listFontSize,
      "markdown_font_size": markdownFontSize,
      "code_font_size": codeFontSize,
      "code_wrap_lines": codeWrapLines,
      "theme_preset": themePreset.rawValue,
      "accent_choice": accentChoice.rawValue,
      "custom_accent_hex": customAccentHex,
      "appearance_mode": appearanceMode.rawValue,
      "startup_mode": startupMode.rawValue,
      "startup_folder": startupFolderPath,
      "new_window_mode": newWindowMode.rawValue,
      "inherit_ds_store": inheritDSStore,
      "folders_first": foldersFirst,
      "default_show_hidden": defaultShowHidden,
      "default_show_preview": defaultShowPreview,
      "default_show_view_bar": defaultShowViewBar,
      "custom_icons": customIcons,
    ]
    return try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys])
  }

  /// Restores Barista Files preferences from a previously exported JSON backup.
  @discardableResult
  func importSettingsBackup(from data: Data) -> Bool {
    guard let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return false }
    if let v = dict["ui_scale"] as? Double { uiScale = Self.nearestUIScale(to: v) }
    if let v = dict["sidebar_font_size"] as? Double { fontSize = v }
    if let v = dict["list_font_size"] as? Double { listFontSize = v }
    if let v = dict["markdown_font_size"] as? Double { markdownFontSize = v }
    if let v = dict["code_font_size"] as? Double { codeFontSize = v }
    if let v = dict["code_wrap_lines"] as? Bool { codeWrapLines = v }
    if let v = dict["theme_preset"] as? String, let p = BaristaThemePreset(rawValue: v) { themePreset = p }
    if let v = dict["accent_choice"] as? String, let c = BaristaAccentChoice(rawValue: v) { accentChoice = c }
    if let v = dict["custom_accent_hex"] as? String { customAccentHex = v }
    if let v = dict["appearance_mode"] as? String, let m = BaristaAppearanceMode(rawValue: v) { appearanceMode = m }
    if let v = dict["startup_mode"] as? String, let m = BaristaStartupMode(rawValue: v) { startupMode = m }
    if let v = dict["startup_folder"] as? String { startupFolderPath = v }
    if let v = dict["new_window_mode"] as? String, let m = BaristaNewWindowMode(rawValue: v) { newWindowMode = m }
    if let v = dict["inherit_ds_store"] as? Bool { inheritDSStore = v }
    if let v = dict["folders_first"] as? Bool { foldersFirst = v }
    if let v = dict["default_show_hidden"] as? Bool { defaultShowHidden = v }
    if let v = dict["default_show_preview"] as? Bool { defaultShowPreview = v }
    if let v = dict["default_show_view_bar"] as? Bool { defaultShowViewBar = v }
    if let icons = dict["custom_icons"] as? [String: String] { customIcons = icons }
    return true
  }

  /// Scales a base point value by the current `uiScale`.
  func scaled(_ base: CGFloat) -> CGFloat {
    base * CGFloat(uiScale)
  }

  /// Generous minimum clickable button dimension (34pt at 100%, scaling cleanly up to 85pt at 250%).
  var hitTarget: CGFloat {
    max(32, (34 * CGFloat(uiScale)).rounded())
  }

  /// Comfortable SwiftUI control size that scales cleanly with `uiScale` (never `.mini`).
  var controlSize: ControlSize {
    uiScale >= 1.20 ? .large : .regular
  }

  /// Scaled system font for crisp readability on standard and large 4K/5K displays.
  func font(_ base: CGFloat, weight: Font.Weight = .regular) -> Font {
    .system(size: max(11, (base * CGFloat(uiScale)).rounded()), weight: weight)
  }

  /// Scaled monospaced-digit system font for zoom percentages, counts, and metrics.
  func monoFont(_ base: CGFloat, weight: Font.Weight = .regular) -> Font {
    .system(size: max(11, (base * CGFloat(uiScale)).rounded()), weight: weight).monospacedDigit()
  }

  var uiScalePercent: Int {
    Int((uiScale * 100).rounded())
  }

  var canZoomInUI: Bool {
    uiScale < (Self.uiScales.last ?? 2.50) - 0.001
  }

  var canZoomOutUI: Bool {
    uiScale > (Self.uiScales.first ?? 0.80) + 0.001
  }

  /// Returns the symbol for `url`, checking custom overrides first, then Finder defaults.
  func symbol(for url: URL) -> String {
    let path = url.standardizedFileURL.path
    let tilde = (path as NSString).abbreviatingWithTildeInPath
    let name = url.lastPathComponent
    if let custom = customIcons[path] ?? customIcons[tilde] ?? customIcons[name] {
      return custom
    }
    return FinderFavorites.symbol(for: url)
  }

  /// Sets or clears a custom icon symbol for `url`.
  func setIcon(_ symbol: String?, for url: URL) {
    let path = url.standardizedFileURL.path
    let tilde = (path as NSString).abbreviatingWithTildeInPath
    if let symbol = symbol?.trimmingCharacters(in: .whitespaces), !symbol.isEmpty {
      customIcons[path] = symbol
    } else {
      customIcons.removeValue(forKey: path)
      customIcons.removeValue(forKey: tilde)
      customIcons.removeValue(forKey: url.lastPathComponent)
    }
  }

  /// Clears all custom icons.
  func removeAllCustomIcons() {
    customIcons.removeAll()
  }

  /// Steps the font size up or down within [9, 22].
  func stepFontSize(by delta: Double) {
    let newSize = min(max(fontSize + delta, 9), 22)
    if newSize != fontSize {
      fontSize = newSize
    }
  }

  /// Steps the markdown viewer font size within [10, 28].
  func stepMarkdownFontSize(_ delta: Double) {
    let next = Self.clamp(markdownFontSize + delta, to: Self.markdownFontSizeRange, fallback: Self.defaultMarkdownFontSize)
    if next != markdownFontSize {
      markdownFontSize = next
    }
  }

  func resetMarkdownFontSize() {
    if markdownFontSize != Self.defaultMarkdownFontSize {
      markdownFontSize = Self.defaultMarkdownFontSize
    }
  }

  /// Steps the code preview font size within [9, 26].
  func stepCodeFontSize(_ delta: Double) {
    let next = Self.clamp(codeFontSize + delta, to: Self.codeFontSizeRange, fallback: Self.defaultCodeFontSize)
    if next != codeFontSize {
      codeFontSize = next
    }
  }

  func resetCodeFontSize() {
    if codeFontSize != Self.defaultCodeFontSize {
      codeFontSize = Self.defaultCodeFontSize
    }
  }

  /// Steps the file list font size within [10, 20].
  func stepListFontSize(_ delta: Double) {
    let next = Self.clamp(listFontSize + delta, to: Self.listFontSizeRange, fallback: Self.defaultListFontSize)
    if next != listFontSize {
      listFontSize = next
    }
  }

  func resetListFontSize() {
    if listFontSize != Self.defaultListFontSize {
      listFontSize = Self.defaultListFontSize
    }
  }

  /// Effective resolved colors and appearance scheme for Barista Files windows.
  var resolvedTheme: ResolvedAppTheme {
    let scheme: ColorScheme?
    switch appearanceMode {
    case .auto:
      scheme = themePreset.preferredScheme
    case .dark:
      scheme = .dark
    case .light:
      scheme = .light
    }
    return ResolvedAppTheme(
      preset: themePreset,
      accent: accentChoice.color(for: themePreset, customHex: customAccentHex),
      surface: themePreset.surfaceColor,
      sidebarSurface: themePreset.sidebarColor,
      elevatedSurface: themePreset.elevatedColor,
      colorScheme: scheme,
      isCustomSurface: themePreset != .system
    )
  }

  /// Popular SF Symbols grouped by category for quick customization.
  static let presetIcons: [(category: String, icons: [String])] = [
    ("Folders & Places", [
      "folder", "folder.fill", "house", "building.columns", "briefcase", "archivebox", "cloud"
    ]),
    ("Development", [
      "curlybraces", "terminal", "hammer", "wrench.and.screwdriver", "cpu", "gearshape", "arrow.triangle.branch"
    ]),
    ("Media & Creative", [
      "photo", "film", "music.note", "waveform", "paintpalette", "camera", "theatermasks"
    ]),
    ("Documents & Notes", [
      "doc", "doc.text", "book", "note.text", "list.bullet.clipboard", "newspaper"
    ]),
    ("Symbols & Badges", [
      "star", "star.fill", "heart", "heart.fill", "tag", "bookmark", "sparkles", "flame", "gamecontroller"
    ]),
  ]

  /// Displays a native alert to prompt for a custom SF Symbol name.
  static func promptForCustomIcon(for url: URL, current: String, onDone: @escaping (String?) -> Void) {
    let alert = NSAlert()
    alert.messageText = "Custom Sidebar Icon"
    alert.informativeText = "Enter any SF Symbol name (e.g. gamecontroller, hammer.fill, sparkles, chevron.left.forwardslash.chevron.right):"
    alert.alertStyle = .informational

    let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
    input.stringValue = current
    alert.accessoryView = input
    alert.addButton(withTitle: "Set Icon")
    alert.addButton(withTitle: "Cancel")

    let response = alert.runModal()
    if response == .alertFirstButtonReturn {
      let symbol = input.stringValue.trimmingCharacters(in: .whitespaces)
      onDone(symbol.isEmpty ? nil : symbol)
    }
  }
}
