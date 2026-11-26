import Foundation
import XCTest
@testable import BaristaControlPanelCore

final class SurfaceTests: XCTestCase {
  func testObjectiveCTabIdsMapToSurfaces() {
    let expected: [String: Surface] = [
      "home": .style, "appearance": .style, "themes": .style, "icons": .style,
      "widgets": .layout, "spaces": .layout, "menu": .layout,
      "shortcuts": .keys, "integrations": .keys,
      "launchAgents": .system, "performance": .system, "debug": .system, "advanced": .system,
    ]
    for (tab, surface) in expected {
      XCTAssertEqual(Surface.from(tab: tab), surface, tab)
    }
  }

  func testSurfaceNamesAndSpellings() {
    for surface in Surface.allCases {
      XCTAssertEqual(Surface.from(tab: surface.rawValue), surface)
      XCTAssertEqual(Surface.from(tab: surface.title.uppercased()), surface)
    }
    XCTAssertEqual(Surface.from(tab: "launch-agents"), .system)
    XCTAssertEqual(Surface.from(tab: "dock"), .layout)
    XCTAssertNil(Surface.from(tab: "nope"))
    XCTAssertNil(Surface.from(tab: ""))
  }
}

final class StyleTokenTests: XCTestCase {
  private let state = try! JSONParser.parse("""
  {"appearance": {"bar_color": "0xC021162F", "menu_popup_bg_color": "0xE0112233", "popup_bg_color": "0xD0445566",
   "submenu_hover_color": "0x80cba6f7", "bar_height": 28, "widget_scale": 1.05, "font_text": "SF Pro"}}
  """).value

  private func applied(_ patches: [StylePatch], to base: JSONValue) throws -> JSONValue {
    var value = base
    for patch in patches { try value.set(patch.value, at: jsonPath(patch.path)) }
    return value
  }

  func testEveryTokenWritesOnlyItsKeys() {
    let samples: [StyleToken: StyleValue] = [
      .accent: .color(RGBA(hex: "0xFF89B4FA")!), .surface: .color(RGBA(hex: "0xFF101820")!), .opacity: .number(0.6),
      .blur: .number(45), .text: .color(RGBA(hex: "0xFFFFFFFF")!), .radius: .number(10), .height: .number(32),
      .density: .number(10), .font: .text("Menlo"), .size: .number(1.15),
    ]
    for token in StyleToken.allCases {
      let patches = token.patches(samples[token]!, state: state)
      XCTAssertFalse(patches.isEmpty, token.rawValue)
      XCTAssertTrue(Set(patches.map(\.path)).isSubset(of: Set(token.keys)), token.rawValue)
      let reset = token.resetPatches(theme: nil, state: state)
      XCTAssertEqual(Set(reset.map(\.path)), Set(token.keys), "\(token.rawValue) reset covers its keys")
    }
  }

  func testValuesRoundTrip() throws {
    let cases: [(StyleToken, StyleValue)] = [
      (.accent, .color(RGBA(hex: "0xFF89B4FA")!)), (.surface, .color(RGBA(hex: "0xFF101820")!)),
      (.opacity, .number(0.6)), (.blur, .number(45)), (.text, .color(RGBA(hex: "0xFFEEEEEE")!)),
      (.radius, .number(10)), (.height, .number(32)), (.density, .number(10)), (.font, .text("Menlo")),
      (.size, .number(1.15)),
    ]
    for (token, value) in cases {
      let updated = try applied(token.patches(value, state: state), to: state)
      switch (token.value(in: updated), value) {
      case let (.number(read), .number(written)):
        XCTAssertEqual(read, written, accuracy: 0.005, token.rawValue)
      default:
        XCTAssertEqual(token.value(in: updated), value, token.rawValue)
      }
    }
  }

  func testAccentAlphas() {
    let patches = StyleToken.accent.patches(.color(RGBA(hex: "0xFF89B4FA")!), state: state)
    XCTAssertEqual(patches, [
      StylePatch("appearance.submenu_hover_color", .string("0x8089B4FA")),
      StylePatch("appearance.hover_color", .string("0x4089B4FA")),
      StylePatch("appearance.hover_border_color", .string("0x6089B4FA")),
    ])
  }

  func testSurfaceKeepsEachBackgroundsAlpha() {
    let patches = StyleToken.surface.patches(.color(RGBA(hex: "0xFF0A0B0C")!), state: state)
    XCTAssertEqual(patches, [
      StylePatch("appearance.bar_color", .string("0xC00A0B0C")),
      StylePatch("appearance.menu_popup_bg_color", .string("0xE00A0B0C")),
      StylePatch("appearance.popup_bg_color", .string("0xD00A0B0C")),
    ])
  }

  func testOpacityKeepsPopupsMoreOpaque() {
    let patches = StyleToken.opacity.patches(.number(0.5), state: state)
    XCTAssertEqual(patches[0], StylePatch("appearance.bar_color", .string("0x8021162F")))
    XCTAssertEqual(patches[1], StylePatch("appearance.menu_popup_bg_color", .string("0x9F112233")))
    XCTAssertEqual(patches[2], StylePatch("appearance.popup_bg_color", .string("0x9F445566")))
  }

  func testDerivedMembers() {
    XCTAssertEqual(StyleToken.blur.patches(.number(30), state: state)
      .first { $0.path == "appearance.popup_blur_radius" }?.value, .int(20))
    let radius = StyleToken.radius.patches(.number(10), state: state)
    XCTAssertEqual(radius.first { $0.path == "appearance.widget_corner_radius" }?.value, .int(6))
    XCTAssertEqual(radius.first { $0.path == "appearance.popup_item_corner_radius" }?.value, .int(4))
    let density = StyleToken.density.patches(.number(20), state: state)
    XCTAssertEqual(density.first { $0.path == "appearance.menu_padding" }?.value, .int(9))
    let size = StyleToken.size.patches(.number(1.2), state: state)
    XCTAssertEqual(size.first { $0.path == "appearance.menu_font_size_offset" }?.value, .int(2))
    XCTAssertEqual(StyleToken.font.patches(.text(""), state: state).map(\.value), [nil, nil])
  }

  func testResetUsesTheTheme() throws {
    let theme = ThemeCatalog.parse("""
    return {
      bar = { bg = 0xF06F4E37 },
      WHITE = "0xFFF5E6D3",
      LAVENDER = "0xFFB4BEFE",
    }
    """, name: "t", url: URL(fileURLWithPath: "/tmp/t.lua"))
    let surface = StyleToken.surface.resetPatches(theme: theme, state: state)
    XCTAssertEqual(surface.first?.value, .string("0xC06F4E37"))
    let opacity = StyleToken.opacity.resetPatches(theme: theme, state: state)
    XCTAssertEqual(opacity.first?.value, .string("0xF021162F"))
    XCTAssertEqual(StyleToken.text.resetPatches(theme: theme, state: state),
                   [StylePatch("appearance.menu_label_color", .string("0xFFF5E6D3"))])
    XCTAssertEqual(StyleToken.accent.resetPatches(theme: theme, state: state).first?.value, .string("0x80B4BEFE"))
    XCTAssertEqual(StyleToken.height.resetPatches(theme: theme, state: state),
                   [StylePatch("appearance.bar_height", nil)])
  }

  func testRepoThemesLoadForTheStyleSurface() throws {
    let themes = ThemeCatalog.themes(in: BaristaPaths().config("themes"))
    guard let mocha = themes.first(where: { $0.name == "mocha" }) else { throw XCTSkip("no repo themes") }
    XCTAssertGreaterThanOrEqual(themes.count, 10)
    XCTAssertFalse(themes.contains { $0.name == "theme.local" })
    XCTAssertEqual(mocha.title, "Mocha Coffee Theme")
    XCTAssertEqual(mocha.widgets["clock"], RGBA(hex: "0x80CDAF95"))
    XCTAssertNil(mocha.color("clock"), "lowercase widget colors stay out of the palette")
    XCTAssertEqual(StyleToken.accent.resetPatches(theme: mocha, state: state).first?.value, .string("0x80D4A574"))
    for theme in themes {
      let patches = StyleToken.applyTheme(theme, state: state)
      XCTAssertEqual(patches.first, StylePatch("appearance.theme", .string(theme.name)))
      XCTAssertTrue(patches.contains { $0.path == "appearance.bar_color" && $0.value != nil }, theme.name)
    }
  }

  func testApplyThemeComposesSurfaceAndOpacity() throws {
    let theme = ThemeCatalog.parse("return {\n  bar = { bg = 0xF06F4E37 },\n  WHITE = 0xFFF5E6D3,\n}",
                                   name: "t", url: URL(fileURLWithPath: "/tmp/t.lua"))
    var result = state
    for patch in StyleToken.applyTheme(theme, state: state) { try result.set(patch.value, at: jsonPath(patch.path)) }
    XCTAssertEqual(result[jsonPath("appearance.bar_color")], .string("0xF06F4E37"))
    XCTAssertEqual(result[jsonPath("appearance.theme")], .string("t"))
    XCTAssertNil(result[jsonPath("appearance.submenu_hover_color")], "no accent in the theme: the bar default applies")
  }

  func testThemeValueComparesValuesNotKeys() throws {
    XCTAssertTrue(StyleToken.height.isThemeValue(theme: nil, state: state), "bar_height 28 equals the default")
    let taller = try applied(StyleToken.height.patches(.number(32), state: state), to: state)
    XCTAssertFalse(StyleToken.height.isThemeValue(theme: nil, state: taller))
    XCTAssertFalse(StyleToken.font.isThemeValue(theme: nil, state: state), "SF Pro is not the default font")
    XCTAssertTrue(StyleToken.font.isThemeValue(theme: nil, state: .emptyObject))
  }

  func testDefaultsWhenStateIsEmpty() {
    XCTAssertEqual(StyleToken.height.value(in: .emptyObject), .number(28))
    XCTAssertEqual(StyleToken.surface.value(in: .emptyObject), .color(RGBA(hex: "0xFF21162F")!))
    XCTAssertEqual(StyleToken.font.value(in: .emptyObject), .text("Source Code Pro"))
  }
}

final class BarLayoutTests: XCTestCase {
  func testDefaultZonesFollowLua() {
    let zones = BarLayout.zones(from: .emptyObject)
    XCTAssertEqual(zones[.left], ["apple", "spaces", "front_app", "agents"])
    XCTAssertEqual(zones[.center], [])
    XCTAssertEqual(zones[.right]?.last, "clock")
    XCTAssertTrue(BarLayout.isDefault(zones))
  }

  func testSavedArrangementWinsAndUnknownIdsDrop() throws {
    let state = try JSONParser.parse(#"{"bar_layout": {"left": ["clock", "bogus"], "center": ["apple"], "right": []}}"#).value
    let zones = BarLayout.zones(from: state)
    XCTAssertEqual(zones[.left], ["clock", "spaces", "front_app", "agents"])
    XCTAssertEqual(zones[.center], ["apple"])
    XCTAssertFalse(zones[.right]!.contains("clock"))
  }

  func testMoveAndJSON() {
    var zones = BarLayout.zones(from: .emptyObject)
    zones = BarLayout.move("clock", to: .center, before: nil, in: zones)
    zones = BarLayout.move("battery", to: .center, before: "clock", in: zones)
    XCTAssertEqual(zones[.center], ["battery", "clock"])
    XCTAssertFalse(zones[.right]!.contains("clock"))
    let round = BarLayout.zones(from: .object(JSONObject(["bar_layout": BarLayout.json(zones)])))
    XCTAssertEqual(round, zones)
  }

  func testVisibility() throws {
    let state = try JSONParser.parse(#"{"widgets": {"clock": false}, "menus": {"apple": {"enabled": false}}}"#).value
    XCTAssertFalse(BarLayout.item("clock")!.isVisible(in: state))
    XCTAssertFalse(BarLayout.item("apple")!.isVisible(in: state))
    XCTAssertTrue(BarLayout.item("battery")!.isVisible(in: state))
    XCTAssertFalse(BarLayout.item("agents")!.isVisible(in: state), "opt-in widgets start hidden")
  }
}

final class KeysCatalogTests: XCTestCase {
  func testConflictsIgnoreModifierOrderAndCase() {
    let a = Shortcut(mods: ["cmd", "alt"], key: "p", action: "a", desc: "A", symbol: "⌘⌥P")
    let b = Shortcut(mods: ["alt", "cmd"], key: "P", action: "b", desc: "B", symbol: "⌘⌥P")
    let c = Shortcut(mods: ["ctrl"], key: "p", action: "c", desc: "C", symbol: "⌃P")
    let off = Shortcut(mods: ["cmd", "alt"], key: "p", action: "d", desc: "D", symbol: "⌘⌥P", available: false)
    let conflicts = ShortcutCatalog.conflicts([a, b, c, off])
    XCTAssertEqual(conflicts.count, 1)
    XCTAssertEqual(conflicts["cmd+alt+p"]?.map(\.action), ["a", "b"])
  }

  func testWorkflowNamesFromCaseLabels() {
    let script = """
    case "$workflow" in
      antigravity)
        binary="x"
        ;;
      ghostty|terminal)
        open -a Ghostty
        ;;
      lmstudio-status)
        ;;
      *)
        ;;
    esac
    """
    XCTAssertEqual(LauncherCatalog.workflows(script: script), ["antigravity", "ghostty", "lmstudio-status"])
    XCTAssertEqual(LauncherCatalog.title("lmstudio-status"), "LM Studio Status")
    XCTAssertEqual(LauncherCatalog.title("afs-repo"), "AFS Repo")
  }

  func testRepoWorkflowScript() throws {
    let url = BaristaPaths().config("scripts/open_local_workflow.sh")
    guard let text = try? String(contentsOf: url, encoding: .utf8) else { throw XCTSkip("no workflow script") }
    let names = LauncherCatalog.workflows(script: text)
    XCTAssertTrue(names.contains("ghostty"))
    XCTAssertTrue(names.contains("barista-repo"))
  }
}

@MainActor
final class UndoTests: XCTestCase {
  func testTokenEditIsOneUndoStepAndRedoes() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("barista-undo-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appendingPathComponent("state.json")
    try #"{"appearance": {"blur_radius": 30}}"#.write(to: url, atomically: true, encoding: .utf8)
    let store = ConfigStore(name: "state.json", file: JSONFileStore(url: url, backupDirectory: dir))
    store.autosaveEnabled = false
    var started: [String] = []
    store.onUndoStep = { started.append($0) }

    // A slider drag: several values in a row coalesce into one step.
    for blur in [35.0, 40, 45] {
      store.apply(StyleToken.blur.patches(.number(blur), state: store.root), undo: "Blur", group: "blur")
    }
    XCTAssertEqual(started, ["Blur"])
    XCTAssertEqual(store.undoSteps.count, 1)
    XCTAssertEqual(store.value("appearance.popup_blur_radius"), .int(30))

    XCTAssertEqual(store.undo(), "Blur")
    XCTAssertEqual(store.value("appearance.blur_radius"), .int(30))
    XCTAssertNil(store.value("appearance.popup_blur_radius"), "a member the edit added is removed again")
    XCTAssertEqual(store.redo(), "Blur")
    XCTAssertEqual(store.value("appearance.blur_radius"), .int(45))
    XCTAssertTrue(store.saveNow())
  }
}
