import AppKit
import SwiftUI
import XCTest
@testable import barista_agent

final class SettingsViewTests: XCTestCase {
  func testSettingsTabs() {
    let tabs = SettingsTab.allCases
    XCTAssertEqual(tabs.count, 5)
    XCTAssertEqual(tabs, [.dock, .files, .agents, .viewer, .advanced])
    for tab in tabs {
      XCTAssertFalse(tab.systemImage.isEmpty)
      XCTAssertFalse(tab.id.isEmpty)
    }
  }

  func testViewerWindowDoubleTapMaximizes() {
    let window = NSWindow(
      contentRect: NSRect(x: 100, y: 100, width: 400, height: 300),
      styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
      backing: .buffered,
      defer: false
    )
    XCTAssertFalse(window.isZoomed, "Window starts unzoomed")

    ViewerController.toggleMaximize(window)
    XCTAssertTrue(window.isZoomed, "First toggle maximizes the window")

    ViewerController.toggleMaximize(window)
    XCTAssertFalse(window.isZoomed, "Second toggle restores the window")
  }

  func testSidebarPreferencesFontSizeAndCustomIcons() {
    let prefs = SidebarPreferences.shared
    let originalSize = prefs.fontSize
    let testURL = URL(fileURLWithPath: "/tmp/barista-test-\(UUID().uuidString)")

    prefs.fontSize = 14
    XCTAssertEqual(prefs.fontSize, 14)

    prefs.stepFontSize(by: 2)
    XCTAssertEqual(prefs.fontSize, 16)

    prefs.stepFontSize(by: -5)
    XCTAssertEqual(prefs.fontSize, 11)

    // Custom icons
    let defaultSymbol = prefs.symbol(for: testURL)
    prefs.setIcon("sparkles", for: testURL)
    XCTAssertEqual(prefs.symbol(for: testURL), "sparkles")

    prefs.setIcon(nil, for: testURL)
    XCTAssertEqual(prefs.symbol(for: testURL), defaultSymbol)

    // Preset icons
    XCTAssertFalse(SidebarPreferences.presetIcons.isEmpty)
    for category in SidebarPreferences.presetIcons {
      XCTAssertFalse(category.category.isEmpty)
      XCTAssertFalse(category.icons.isEmpty)
    }

    prefs.fontSize = originalSize
  }

  func testBrowserStateIconSizeStepping() {
    let state = BrowserState(location: FileManager.default.temporaryDirectory)
    state.layout = .icons
    state.iconSize = 64

    state.stepIconSize(1)
    XCTAssertGreaterThan(state.iconSize, 64)

    let larger = state.iconSize
    state.stepIconSize(-1)
    XCTAssertLessThan(state.iconSize, larger)
  }

  func testSettingsSelectionUpdatesTabAndRevealPushClampsTo100() {
    let selection = SettingsSelection()
    XCTAssertEqual(selection.tab, .dock)
    selection.tab = .viewer
    XCTAssertEqual(selection.tab, .viewer)

    var settings = DockSettings()
    settings.revealPush = 90
    XCTAssertEqual(settings.clamped.revealPush, 90)
    settings.revealPush = 140
    XCTAssertEqual(settings.clamped.revealPush, 100)
  }

  func testViewerZoomSettingsClampInvalidValuesAndRenderViewerTab() {
    var settings = DockSettings()
    settings.viewerScrollZoom = "invalid"
    settings.viewerZoomOutMode = "invalid"
    settings.viewerZoomStep = "invalid"
    settings.viewerMemoryProfile = "invalid"
    settings.viewerMaxActiveVideos = -99
    let clamped = settings.clamped
    XCTAssertEqual(clamped.viewerScrollZoom, "normal")
    XCTAssertEqual(clamped.viewerZoomOutMode, "shrink")
    XCTAssertEqual(clamped.viewerZoomStep, "subtle")
    XCTAssertEqual(clamped.viewerMemoryProfile, "high")
    XCTAssertEqual(clamped.viewerMaxActiveVideos, -1)
    XCTAssertTrue(clamped.viewerResizeWindowOnZoom)
    XCTAssertTrue(clamped.viewerPriorityBoost)
    XCTAssertTrue(clamped.viewerAllowFullHeight)

    settings.viewerScrollZoom = "off"
    settings.viewerZoomOutMode = "fit"
    settings.viewerZoomStep = "medium"
    settings.viewerMemoryProfile = "maximum"
    settings.viewerMaxActiveVideos = 64
    settings.viewerPriorityBoost = false
    settings.viewerAllowFullHeight = false
    settings.viewerResizeWindowOnZoom = false
    let valid = settings.clamped
    XCTAssertEqual(valid.viewerScrollZoom, "off")
    XCTAssertEqual(valid.viewerZoomOutMode, "fit")
    XCTAssertEqual(valid.viewerZoomStep, "medium")
    XCTAssertEqual(valid.viewerMemoryProfile, "maximum")
    XCTAssertEqual(valid.viewerMaxActiveVideos, 64)
    XCTAssertFalse(valid.viewerPriorityBoost)
    XCTAssertFalse(valid.viewerAllowFullHeight)
    XCTAssertFalse(valid.viewerResizeWindowOnZoom)

    let store = DockStore(passive: true)
    let selection = SettingsSelection(.viewer)
    let view = SettingsView(store: store, selection: selection)
    let hosting = NSHostingView(rootView: view)
    XCTAssertNotNil(hosting)
  }

  func testPerElementFontSizesAndThemePreferences() {
    let suiteName = "dev.barista.test.prefs.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let prefs = SidebarPreferences(store: defaults)
    XCTAssertEqual(prefs.markdownFontSize, 14.0)
    XCTAssertEqual(prefs.codeFontSize, 12.0)
    XCTAssertFalse(prefs.codeWrapLines)
    XCTAssertEqual(prefs.listFontSize, 13.0)
    XCTAssertTrue(prefs.viewBarShowKindFilters)
    XCTAssertTrue(prefs.viewBarShowGitActions)
    XCTAssertTrue(prefs.viewBarShowQuickToggles)
    XCTAssertTrue(prefs.viewBarShowIconSizing)
    XCTAssertEqual(prefs.themePreset, .system)
    XCTAssertEqual(prefs.accentChoice, .themeDefault)
    XCTAssertEqual(prefs.customAccentHex, "#B4BEFE")
    XCTAssertEqual(prefs.appearanceMode, .auto)
    XCTAssertFalse(prefs.resolvedTheme.isCustomSurface)
    XCTAssertNil(prefs.resolvedTheme.colorScheme)

    prefs.markdownFontSize = 40
    XCTAssertEqual(prefs.markdownFontSize, 28.0)
    prefs.markdownFontSize = 4
    XCTAssertEqual(prefs.markdownFontSize, 10.0)
    prefs.stepMarkdownFontSize(3)
    XCTAssertEqual(prefs.markdownFontSize, 13.0)
    prefs.resetMarkdownFontSize()
    XCTAssertEqual(prefs.markdownFontSize, 14.0)

    prefs.codeFontSize = 40
    XCTAssertEqual(prefs.codeFontSize, 26.0)
    prefs.codeFontSize = 2
    XCTAssertEqual(prefs.codeFontSize, 9.0)
    prefs.stepCodeFontSize(2)
    XCTAssertEqual(prefs.codeFontSize, 11.0)
    prefs.resetCodeFontSize()
    XCTAssertEqual(prefs.codeFontSize, 12.0)

    prefs.listFontSize = 30
    XCTAssertEqual(prefs.listFontSize, 20.0)
    prefs.listFontSize = 3
    XCTAssertEqual(prefs.listFontSize, 10.0)
    prefs.resetListFontSize()
    XCTAssertEqual(prefs.listFontSize, 13.0)

    prefs.markdownFontSize = 18.0
    prefs.codeFontSize = 15.0
    prefs.codeWrapLines = true
    prefs.listFontSize = 15.0
    prefs.viewBarShowKindFilters = false
    prefs.viewBarShowGitActions = false
    prefs.viewBarShowQuickToggles = false
    prefs.viewBarShowIconSizing = false
    prefs.themePreset = .mocha
    prefs.accentChoice = .custom
    prefs.customAccentHex = "#FAB387"
    prefs.appearanceMode = .light

    let resolved = prefs.resolvedTheme
    XCTAssertTrue(resolved.isCustomSurface)
    XCTAssertEqual(resolved.preset, .mocha)
    XCTAssertEqual(resolved.colorScheme, .light)
    XCTAssertEqual(resolved.accent, Color(baristaHex: "#FAB387"))
    XCTAssertNotNil(BaristaThemePreset.mocha.surfaceNSColor)
    XCTAssertNil(BaristaThemePreset.system.surfaceNSColor)
    XCTAssertEqual(BaristaThemePreset.mocha.swatchColors.count, 4)
    XCTAssertNil(Color(baristaHex: "not-a-color"))

    let reloaded = SidebarPreferences(store: defaults)
    XCTAssertEqual(reloaded.markdownFontSize, 18.0)
    XCTAssertEqual(reloaded.codeFontSize, 15.0)
    XCTAssertTrue(reloaded.codeWrapLines)
    XCTAssertEqual(reloaded.listFontSize, 15.0)
    XCTAssertFalse(reloaded.viewBarShowKindFilters)
    XCTAssertFalse(reloaded.viewBarShowGitActions)
    XCTAssertFalse(reloaded.viewBarShowQuickToggles)
    XCTAssertFalse(reloaded.viewBarShowIconSizing)
    XCTAssertEqual(reloaded.themePreset, .mocha)
    XCTAssertEqual(reloaded.accentChoice, .custom)
    XCTAssertEqual(reloaded.customAccentHex, "#FAB387")
    XCTAssertEqual(reloaded.appearanceMode, .light)

    defaults.set(999.0, forKey: SidebarPreferences.markdownFontSizeKey)
    defaults.set(1.0, forKey: SidebarPreferences.codeFontSizeKey)
    defaults.set(99.0, forKey: SidebarPreferences.listFontSizeKey)
    let clampedOnInit = SidebarPreferences(store: defaults)
    XCTAssertEqual(clampedOnInit.markdownFontSize, 28.0)
    XCTAssertEqual(clampedOnInit.codeFontSize, 9.0)
    XCTAssertEqual(clampedOnInit.listFontSize, 20.0)
  }

  func testSuiteBackgroundPolicyAndDoubleClickSettingsClamping() {
    var settings = DockSettings()
    XCTAssertEqual(settings.viewerBackgroundPolicy, "smart")
    XCTAssertTrue(settings.viewerFreeResizeVideos)
    XCTAssertTrue(settings.viewerFillMultiTiles)
    XCTAssertEqual(settings.filesDoubleClickMode, "default")

    settings.viewerBackgroundPolicy = "invalid"
    settings.filesDoubleClickMode = "bogus"
    let clamped = settings.clamped()
    XCTAssertEqual(clamped.viewerBackgroundPolicy, "smart")
    XCTAssertEqual(clamped.filesDoubleClickMode, "default")

    settings.viewerBackgroundPolicy = "pause_unfocused"
    settings.filesDoubleClickMode = "last_used"
    let valid = settings.clamped()
    XCTAssertEqual(valid.viewerBackgroundPolicy, "pause_unfocused")
    XCTAssertEqual(valid.filesDoubleClickMode, "last_used")
  }
}
