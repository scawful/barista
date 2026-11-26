import Foundation
import XCTest
@testable import BaristaControlPanelCore

final class CatalogTests: XCTestCase {
  func testThemeParse() {
    let text = """
    -- Mocha Coffee Theme
    -- Medium browns
    return {
      bar = {
        bg = 0xF06F4E37  -- Classic mocha
      },
      clock = 0x80CDAF95,
      LATTE = "0xFFCDAF95",            -- Mocha latte
      WHITE = "0xFFF5E6D3",
      BG_PRI_COLR = "0xEE4A3426",
      -- COMMENTED = "0xFF000000",
      ALPHA = "0xFF111111",
    }
    """
    let theme = ThemeCatalog.parse(text, name: "mocha", url: URL(fileURLWithPath: "/tmp/mocha.lua"))
    XCTAssertEqual(theme.title, "Mocha Coffee Theme")
    XCTAssertEqual(theme.barBackground?.hex, "0xF06F4E37")
    XCTAssertEqual(theme.palette.map(\.name), ["LATTE", "WHITE", "BG_PRI_COLR", "ALPHA"])
    XCTAssertEqual(theme.swatches.map(\.name), ["BG_PRI_COLR", "WHITE", "ALPHA", "LATTE"])
  }

  func testInlineBarBlock() {
    let theme = ThemeCatalog.parse("return {\n  bar = { bg = \"0xFF101010\" },\n  WHITE = 0xFFFFFFFF,\n}",
                                   name: "x", url: URL(fileURLWithPath: "/tmp/x.lua"))
    XCTAssertEqual(theme.barBackground?.hex, "0xFF101010")
    XCTAssertEqual(theme.palette.map(\.name), ["WHITE"])
  }

  func testRepoThemesParse() throws {
    let dir = BaristaPaths().config("themes")
    let themes = ThemeCatalog.themes(in: dir)
    guard !themes.isEmpty else { throw XCTSkip("No themes directory") }
    for theme in themes {
      XCTAssertNotNil(theme.barBackground, "\(theme.name) has bar.bg")
      XCTAssertNotNil(theme.color("WHITE"), "\(theme.name) has WHITE")
    }
  }

  func testShortcutParseAnyFieldOrder() {
    let text = """
    shortcuts.global = {
      -- Barista UI
      {
        mods = {"cmd", "alt"},
        key = "p",
        action = "open_control_panel",
        desc = "Open Barista",
        symbol = "⌘⌥P"
      },
      -- Yabai Controls
      {
        mods = {"ctrl"},
        key = "0x2C",
        action = "toggle_layout",
        desc = "Toggle Layout",
        requires = "window_manager",
        symbol = "⌃/",
      },
    }
    """
    let list = ShortcutCatalog.parse(lua: text)
    XCTAssertEqual(list.map(\.action), ["open_control_panel", "toggle_layout"])
    XCTAssertEqual(list[0].mods, ["cmd", "alt"])
    XCTAssertEqual(list[0].section, "Barista UI")
    XCTAssertEqual(list[1].section, "Yabai Controls")
    XCTAssertEqual(list[1].requires, "window_manager")
    XCTAssertEqual(list[1].symbol, "⌃/")
  }

  func testSkhdExport() {
    let shortcut = Shortcut(mods: ["cmd", "alt"], key: "p", action: "open", desc: "Open Barista", symbol: "⌘⌥P",
                            command: "'/x/open.sh' '--tab' 'home'")
    let unavailable = Shortcut(mods: ["ctrl"], key: "1", action: "f", desc: "F", symbol: "⌃1", command: "y",
                               available: false)
    let text = ShortcutCatalog.skhdConfig([shortcut, unavailable])
    XCTAssertTrue(text.contains("# Open Barista - ⌘⌥P\ncmd + alt - p : '/x/open.sh' '--tab' 'home'"))
    XCTAssertFalse(text.contains("ctrl - 1"))
  }

  func testRepoShortcutsParse() throws {
    let file = BaristaPaths().config("modules/shortcuts.lua")
    guard let text = try? String(contentsOf: file, encoding: .utf8) else { throw XCTSkip("No shortcuts.lua") }
    let list = ShortcutCatalog.parse(lua: text)
    XCTAssertGreaterThanOrEqual(list.count, 20)
    XCTAssertTrue(list.contains { $0.action == "open_control_panel" })
  }

  func testRGBA() {
    XCTAssertEqual(RGBA(hex: "0xC021162F")?.hex, "0xC021162F")
    XCTAssertEqual(RGBA(hex: "#21162F")?.hex, "0xFF21162F")
    XCTAssertEqual(RGBA(hex: "c021162f")?.alpha, 0xC0)
    XCTAssertNil(RGBA(hex: "0x123"))
    XCTAssertEqual(RGBA(json: .double(4_280_100_000, integer: true))?.hex, "0xFF1D24A0")
    XCTAssertEqual(RGBA(hex: "0xFF000000")!.withOpacity(0.5).hex, "0x80000000")
  }

  func testLaunchAgentDecode() {
    let output = """
    [
      {"label": "com.a", "plist": "/x/com.a.plist", "pid": 123, "running": true, "status": 0},
      {"label": "com.b", "plist": "/x/com.b.plist", "pid": null, "running": false, "status": null}
    ]
    """
    let agents = LaunchAgent.decode(output)
    XCTAssertEqual(agents.map(\.label), ["com.a", "com.b"])
    XCTAssertEqual(agents[0].pid, 123)
    XCTAssertEqual(agents[0].stateText, "Running · pid 123")
    XCTAssertEqual(agents[1].stateText, "Not loaded")
  }

  func testPathsRespectEnvironment() {
    let paths = BaristaPaths(environment: ["BARISTA_CONFIG_DIR": "/tmp/cfg", "XDG_STATE_HOME": "/tmp/st",
                                           "BARISTA_DOCK_CONFIG": "/tmp/dock.json"])
    XCTAssertEqual(paths.stateURL.path, "/tmp/cfg/state.json")
    XCTAssertEqual(paths.backupDir.path, "/tmp/st/barista/control-panel-backups")
    XCTAssertEqual(paths.dockURL.path, "/tmp/dock.json")
    let state = try! JSONParser.parse(#"{"paths": {"scripts_dir": "~/s", "code_dir": ""}}"#).value
    XCTAssertEqual(paths.scriptsDir(state: state).path, NSHomeDirectory() + "/s")
    XCTAssertEqual(paths.codeDir(state: state).path, NSHomeDirectory() + "/src")
  }
}
