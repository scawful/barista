import AppKit
import SwiftUI

/// Sidebar and UI display preferences for Barista Files: UI zoom scale, sidebar font sizing, and custom icons.
final class SidebarPreferences: ObservableObject {
  static let shared = SidebarPreferences()
  static let uiScaleKey = "BaristaFilesUIScale"
  static let uiScales: [Double] = [0.85, 0.92, 1.0, 1.1, 1.2, 1.35, 1.5]
  static let defaultUIScale: Double = 1.0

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
  }

  /// Resets the whole-app UI zoom scale back to 100% (`1.0`).
  func resetUIScale() {
    if uiScale != Self.defaultUIScale {
      uiScale = Self.defaultUIScale
    }
  }

  /// Scales a base point value by the current `uiScale`.
  func scaled(_ base: CGFloat) -> CGFloat {
    base * CGFloat(uiScale)
  }

  var uiScalePercent: Int {
    Int((uiScale * 100).rounded())
  }

  var canZoomInUI: Bool {
    uiScale < (Self.uiScales.last ?? 1.5) - 0.001
  }

  var canZoomOutUI: Bool {
    uiScale > (Self.uiScales.first ?? 0.85) + 0.001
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
