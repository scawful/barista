import AppKit
import SwiftUI
import XCTest
@testable import barista_agent

final class DockConfigTests: XCTestCase {
  @MainActor
  func testFilesAndDockMergePreferencesAndKeepUnknownMetadata() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    let json = #"""
    {"settings":{"extra":"keep"},"pinned":[{"kind":"group","title":"Lab","extra":true}],"future":42}
    """#
    try Data(json.utf8).write(to: file)
    let files = DockStore(passive: true, configURL: file)
    let dock = DockStore(passive: true, configURL: file)
    dock.updateSettings { $0.viewerLoopsMovies = false }
    files.updateSettings {
      $0.viewerZoomStep = "large"
      $0.viewerResizeWindowOnZoom = false
    }
    dock.reloadConfigOnly()
    XCTAssertEqual(dock.settings.viewerZoomStep, "large")
    XCTAssertFalse(dock.settings.viewerLoopsMovies)
    XCTAssertFalse(dock.settings.viewerResizeWindowOnZoom)
    let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    XCTAssertEqual(object["future"] as? Int, 42)
    XCTAssertEqual((object["settings"] as? [String: Any])?["extra"] as? String, "keep")
    XCTAssertEqual((object["pinned"] as? [[String: Any]])?.first?["extra"] as? Bool, true)
  }

  @MainActor
  func testFailedSavesKeepBothDiskAndLastPublishedPreferenceUntilRetry() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    let original = Data("{}".utf8)
    try original.write(to: file)
    let store = DockStore(passive: true, configURL: file)
    let winner = Data(#"{"settings":{"viewer_scroll_zoom":"fine"}}"#.utf8)
    store.updateSettings { settings in
      settings.viewerScrollZoom = "off"
      do {
        try winner.write(to: file, options: .atomic)
      } catch {
        XCTFail("Could not simulate a competing settings write: \(error)")
      }
    }
    XCTAssertEqual(try Data(contentsOf: file), winner)
    XCTAssertNotNil(store.configError)
    XCTAssertEqual(store.settings.viewerScrollZoom, "normal")
    store.reloadConfigOnly()
    XCTAssertNil(store.configError)
    XCTAssertEqual(store.settings.viewerScrollZoom, "fine")
    let invalid = Data("{...".utf8)
    try invalid.write(to: file)
    store.updateSettings { $0.viewerScrollZoom = "off" }
    XCTAssertEqual(try Data(contentsOf: file), invalid)
    XCTAssertNotNil(store.configError)
    XCTAssertEqual(store.settings.viewerScrollZoom, "fine")
    try FileManager.default.removeItem(at: file)
    store.reloadConfigOnly()
    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    try winner.write(to: file)
    store.updateSettings { $0.viewerScrollZoom = "off" }
    XCTAssertNil(store.configError)
    XCTAssertEqual(store.settings.viewerScrollZoom, "off")
    XCTAssertEqual(try DockConfigFile.decode(Data(contentsOf: file)).settings.viewerScrollZoom, "off")
  }

  func testStaleGroupDragKeepsCurrentItemsAndPreventsCycles() {
    let stale = DockItem(kind: .file, path: "/tmp/report")
    var recent = stale
    recent.icon = "sf:book"
    let group = DockItem(kind: .group, title: "Lab", items: [])
    var config = DockConfig()
    config.pinned = [recent, group]
    config.add(stale, toGroup: group.key)
    XCTAssertEqual(config.pinned.first?.items, [recent])
    XCTAssertTrue(config.makeGroup(title: "Work", with: stale))
    XCTAssertEqual(config.pinned.first?.items?.first?.items, [recent])
    let before = config
    config.add(group, toGroup: "group:Work")
    XCTAssertEqual(config, before)
  }

  func testRasterizedIconsFillTheirBitmap() throws {
    let source = NSImage(size: NSSize(width: 10, height: 10), flipped: false) { rect in
      NSColor.red.setFill()
      rect.fill()
      return true
    }
    guard case .image(let image) = TileImage.image(source).rasterized(pixels: 100),
          let rep = image.representations.first as? NSBitmapImageRep
    else { return XCTFail("expected a bitmap") }
    XCTAssertEqual(image.size, NSSize(width: 50, height: 50))
    XCTAssertEqual(rep.pixelsWide, 100)
    for (x, y) in [(2, 2), (97, 2), (2, 97), (97, 97), (50, 50)] {
      XCTAssertEqual(rep.colorAt(x: x, y: y)?.alphaComponent ?? 0, 1, accuracy: 0.01, "pixel \(x),\(y)")
    }
  }

  func testNativeDockTilesBecomeItems() {
    let tiles: [[String: Any]] = [
      ["tile-type": "file-tile", "tile-data": [
        "bundle-identifier": "com.apple.Safari",
        "file-data": ["_CFURLString": "file:///Applications/Safari.app/"],
      ]],
      ["tile-type": "directory-tile", "tile-data": [
        "file-data": ["_CFURLString": "file:///Users/me/Downloads/"],
      ]],
      ["tile-type": "url-tile", "tile-data": [
        "label": "Docs",
        "url": ["_CFURLString": "https://example.com"],
      ]],
      ["tile-type": "spacer-tile", "tile-data": [:]],
    ]
    let items = DockConfigFile.items(fromNativeTiles: tiles)
    XCTAssertEqual(items, [
      DockItem(kind: .app, path: "/Applications/Safari.app", bundleID: "com.apple.Safari"),
      DockItem(kind: .folder, path: "/Users/me/Downloads"),
      DockItem(kind: .url, title: "Docs", url: "https://example.com"),
    ])
  }

  func testPartialConfigGetsDefaultsAndClamps() throws {
    let json = #"{"settings": {"icon_size": 400, "magnification": 0.5}, "pinned": [{"kind": "action", "title": "Hi", "command": "echo hi"}]}"#
    let config = try DockConfigFile.decode(Data(json.utf8))
    XCTAssertEqual(config.settings.iconSize, 96)
    XCTAssertEqual(config.settings.magnification, 1)
    XCTAssertEqual(config.settings.hideDelay, DockSettings().hideDelay)
    XCTAssertEqual(config.settings.filesBrowser, "barista", "the Finder tile opens Barista Files by default")
    XCTAssertEqual(config.pinned.first?.command, "echo hi")
    XCTAssertEqual(config.others, [])
    let finder = try DockConfigFile.decode(Data(#"{"settings": {"files_browser": "finder"}}"#.utf8))
    XCTAssertEqual(finder.settings.filesBrowser, "finder")
  }

  func testShelfAndControlsMoveToTheSystemListOnce() throws {
    let json = #"{"pinned": [{"kind": "controls"}], "others": [{"kind": "folder", "path": "~/src"}, {"kind": "shelf"}]}"#
    var config = try DockConfigFile.decode(Data(json.utf8))
    XCTAssertEqual(config.system.map(\.kind), [.controls, .shelf])
    XCTAssertEqual(config.pinned, [])
    XCTAssertEqual(config.others.map(\.kind), [.folder])

    // Once the config names a system list, it is kept as written.
    config.others.append(DockItem(kind: .shelf))
    config.system.removeAll { $0.kind == .shelf }
    let again = try DockConfigFile.decode(DockConfigFile.encode(config))
    XCTAssertEqual(again.others.map(\.kind), [.folder, .shelf])
    XCTAssertEqual(again.system.map(\.kind), [.controls])
  }

  func testRoundTripKeepsSnakeCaseKeys() throws {
    var config = DockConfig()
    config.pinned = [DockItem(kind: .app, path: "/Applications/Safari.app", bundleID: "com.apple.Safari")]
    let data = try DockConfigFile.encode(config)
    let text = String(decoding: data, as: UTF8.self)
    XCTAssertTrue(text.contains("\"bundle_id\" : \"com.apple.Safari\""))
    XCTAssertTrue(text.contains("\"icon_size\""))
    XCTAssertEqual(try DockConfigFile.decode(data), config)
  }

  func testEditsKeepItemsUniqueAndOrdered() {
    let a = DockItem(kind: .app, bundleID: "a")
    let b = DockItem(kind: .app, bundleID: "b")
    let c = DockItem(kind: .app, bundleID: "c")
    var config = DockConfig(pinned: [a, b])
    config.insert([b, c], at: 0, in: .pinned)
    XCTAssertEqual(config.pinned.map(\.key), ["c", "a", "b"])
    config.move(key: "c", to: 2, in: .pinned)
    XCTAssertEqual(config.pinned.map(\.key), ["a", "b", "c"])
    config.remove(key: "b")
    XCTAssertEqual(config.pinned.map(\.key), ["a", "c"])

    config.others = [a]
    config.dedupe()
    XCTAssertEqual(config.others, [])
  }

  func testDedupeKeepsSameTitledActionsWithDifferentCommands() {
    let oracle = DockItem(kind: .action, title: "Build", command: "make oracle")
    let yaze = DockItem(kind: .action, title: "Build", command: "make yaze")
    var config = DockConfig(pinned: [
      DockItem(kind: .group, title: "Oracle", items: [oracle]),
      DockItem(kind: .group, title: "Yaze", items: [yaze, oracle]),
    ])
    config.dedupe()
    XCTAssertEqual(config.pinned[0].items, [oracle])
    XCTAssertEqual(config.pinned[1].items, [yaze])
    let logs = [oracle.key, yaze.key, yaze.key + "/Clean"].map(ActionRunner.slug)
    XCTAssertTrue(logs.allSatisfy { $0.hasPrefix("Build-") && $0.count == 14 }, "\(logs)")
    XCTAssertEqual(Set(logs).count, 3, "each action, and each menu entry on one, has its own log")
    XCTAssertEqual(ActionRunner.slug(yaze.key), logs[1], "the same in every run")
  }

  func testGroupsWrapMoveAndUnwrapMembers() {
    let a = DockItem(kind: .app, bundleID: "a")
    let b = DockItem(kind: .app, bundleID: "b")
    let c = DockItem(kind: .app, bundleID: "c")
    var config = DockConfig(pinned: [a, b, c])

    XCTAssertTrue(config.makeGroup(title: "AI", with: b))
    XCTAssertFalse(config.makeGroup(title: "AI", with: c))
    XCTAssertEqual(config.pinned.map(\.key), ["a", "group:AI", "c"])

    config.add(c, toGroup: "group:AI")
    config.add(a, toGroup: "group:Missing")
    XCTAssertEqual(config.pinned.map(\.key), ["a", "group:AI"])
    XCTAssertEqual(config.groups.first?.items?.map(\.key), ["b", "c"])

    config.insert([c], at: nil, in: .others)
    XCTAssertEqual(config.others, [], "group members count as already in the dock")

    config.takeOut("b", fromGroup: "group:AI")
    XCTAssertEqual(config.pinned.map(\.key), ["a", "group:AI", "b"])

    XCTAssertTrue(config.renameGroup("group:AI", to: "Agents"))
    config.ungroup("group:Agents")
    XCTAssertEqual(config.pinned.map(\.key), ["a", "c", "b"])
  }

  func testRemovingAMemberAndDedupeInsideGroups() throws {
    let json = #"""
    {"pinned": [
      {"kind": "app", "bundle_id": "a"},
      {"kind": "group", "title": "G", "items": [
        {"kind": "app", "bundle_id": "a"},
        {"kind": "app", "bundle_id": "b"},
        {"kind": "group", "title": "Nested", "items": []}
      ]}
    ]}
    """#
    var config = try DockConfigFile.decode(Data(json.utf8))
    XCTAssertEqual(config.groups.first?.items?.map(\.key), ["b", "group:Nested"], "subgroups stay")
    config.remove(key: "b")
    XCTAssertEqual(config.groups.first?.items?.map(\.key), ["group:Nested"])
  }

  func testSubgroupsNestMoveAndHideMembers() throws {
    let json = #"""
    {"pinned": [
      {"kind": "group", "title": "Oracle", "items": [
        {"kind": "app", "bundle_id": "mesen"},
        {"kind": "group", "title": "Tools", "items": [
          {"kind": "action", "title": "z3dk", "command": "z3dk"},
          {"kind": "group", "title": "Oracle", "items": []}
        ]}
      ]},
      {"kind": "group", "title": "Studio", "items": [{"kind": "app", "bundle_id": "logic"}]},
      {"kind": "app", "bundle_id": "z3dk-app"}
    ]}
    """#
    var config = try DockConfigFile.decode(Data(json.utf8))
    XCTAssertEqual(config.groups.map(\.key), ["group:Oracle", "group:Tools", "group:Studio"],
                   "a subgroup reusing a group's title is dropped")
    XCTAssertFalse(config.renameGroup("group:Studio", to: "Tools"), "titles are unique across subgroups")

    config.add(DockItem(kind: .app, bundleID: "z3dk-app"), toGroup: "group:Tools")
    XCTAssertEqual(config.pinned.map(\.key), ["group:Oracle", "group:Studio"])
    XCTAssertEqual(config.groups[1].items?.map(\.key), ["action:z3dk\tz3dk", "z3dk-app"])
    config.insert([DockItem(kind: .app, bundleID: "z3dk-app")], at: nil, in: .others)
    XCTAssertEqual(config.others, [], "subgroup members count as already in the dock")

    let tools = config.groups[1]
    config.add(tools, toGroup: "group:Tools")
    XCTAssertEqual(config.groups.map(\.key), ["group:Oracle", "group:Tools", "group:Studio"],
                   "a group can't move into itself")
    config.add(config.groups[0], toGroup: "group:Tools")
    XCTAssertEqual(config.pinned.map(\.key), ["group:Oracle", "group:Studio"], "nor into its own subgroup")

    XCTAssertTrue(config.makeGroup(title: "Emulators", with: DockItem(kind: .app, bundleID: "mesen")))
    XCTAssertEqual(config.pinned[0].items?.map(\.key), ["group:Emulators", "group:Tools"],
                   "grouping a member makes a subgroup in its place")

    config.setHidden("z3dk-app", true)
    XCTAssertEqual(config.groups.first { $0.key == "group:Tools" }?.items?.last?.hidden, true)
    let again = try DockConfigFile.decode(DockConfigFile.encode(config))
    XCTAssertEqual(again, config)
    config.setHidden("z3dk-app", false)
    XCTAssertNil(config.groups.first { $0.key == "group:Tools" }?.items?.last?.hidden)

    config.place("z3dk-app", before: "action:z3dk\tz3dk", inGroup: "group:Tools")
    XCTAssertEqual(config.groups[2].items?.map(\.key), ["z3dk-app", "action:z3dk\tz3dk"])
    config.place("z3dk-app", before: nil, inGroup: "group:Tools")
    XCTAssertEqual(config.groups[2].items?.map(\.key), ["action:z3dk\tz3dk", "z3dk-app"])

    config.takeOut("z3dk-app", fromGroup: "group:Tools")
    XCTAssertEqual(config.pinned[0].items?.map(\.key), ["group:Emulators", "group:Tools", "z3dk-app"],
                   "taking out of a subgroup lands in its parent")
    config.ungroup("group:Emulators")
    XCTAssertEqual(config.pinned[0].items?.map(\.key), ["mesen", "group:Tools", "z3dk-app"])
    config.remove(key: "group:Tools")
    XCTAssertEqual(config.pinned[0].items?.map(\.key), ["mesen", "z3dk-app"])
  }

  func testGroupTilesReachMembersAtAnyDepth() {
    func tile(_ item: DockItem, pid: pid_t? = nil, children: [DockTile] = []) -> DockTile {
      DockTile(id: item.key, item: item, url: nil, section: .pinned, pid: pid, isActive: false, isHidden: false,
               children: children)
    }
    var hidden = DockItem(kind: .app, bundleID: "logic")
    hidden.hidden = true
    let tools = tile(DockItem(kind: .group, title: "Tools"), children: [tile(hidden, pid: 42)])
    let group = tile(DockItem(kind: .group, title: "Studio"),
                     children: [tile(DockItem(kind: .app, bundleID: "spotify")), tools])
    XCTAssertEqual(group.descendants.map(\.id), ["spotify", "group:Tools", "logic"])
    XCTAssertEqual(tools.visibleChildren, [])
    XCTAssertEqual(group.visibleChildren.map(\.id), ["spotify", "group:Tools"])
    XCTAssertTrue(group.isRunning, "a running app two levels down counts")
    XCTAssertTrue(group.contains(app: "logic"))
    XCTAssertFalse(group.contains(app: "music"))

    XCTAssertEqual(DockTile.shortTitle("Oracle Tools", under: "Oracle of Secrets"), "Tools")
    XCTAssertEqual(DockTile.shortTitle("studio desk", under: "Studio"), "desk")
    XCTAssertNil(DockTile.shortTitle("Studio", under: "Studio Gear"), "never down to nothing")
    XCTAssertNil(DockTile.shortTitle("Emulators", under: "Oracle of Secrets"))
  }

  func testDroppedWebLinksBecomeURLTiles() {
    let link = DockItem(droppedURL: URL(string: "https://github.com/scawful/barista")!)
    XCTAssertEqual(link.kind, .url)
    XCTAssertEqual(link.title, "github.com")
    XCTAssertEqual(DockItem(droppedURL: URL(fileURLWithPath: "/Applications/Safari.app")).kind, .app)
  }

  func testFoldersAndFilesWearingAnAppIconGetAKindMark() {
    func item(_ kind: DockItem.Kind, icon: String?) -> DockItem {
      var item = DockItem(kind: kind, path: "/tmp/x")
      item.icon = icon
      return item
    }
    XCTAssertEqual(item(.folder, icon: "/Applications/yaze.app").borrowedIconBadge, "folder.fill")
    XCTAssertEqual(item(.file, icon: "/Applications/yaze.app").borrowedIconBadge, "doc.fill")
    XCTAssertNil(item(.folder, icon: "sf:folder").borrowedIconBadge, "symbols already read as icons")
    XCTAssertNil(item(.folder, icon: nil).borrowedIconBadge)
    XCTAssertNil(item(.app, icon: "/Applications/yaze.app").borrowedIconBadge)
  }

  func testAgentFeedIgnoresStaleAndEmptyCounts() {
    let now = Date(timeIntervalSince1970: 10_000)
    let fresh = #"""
    {"updated": 9900, "needs": {"com.openai.codex": 1, "com.anthropic.claudefordesktop": 0},
     "sessions": [
       {"id": "codex:a", "app": "com.openai.codex", "title": "Oracle", "detail": "now", "working": false,
        "needs": "Which ROM should I test?",
        "color": "0xffa6e3a1", "focus": "agent_sessions.py focus app:com.openai.codex"},
       {"id": "codex:b", "app": "com.openai.codex", "title": "Docs", "detail": "now", "working": true},
       {"id": "gemini:1", "app": "", "title": "gemini 1"}
     ],
     "usage": {"com.openai.codex": "88% wk"}}
    """#
    let snapshot = AgentFeed.decode(Data(fresh.utf8), now: now)
    XCTAssertEqual(snapshot.needs, ["com.openai.codex": 1])
    XCTAssertEqual(snapshot.sessions.map(\.id), ["codex:a", "codex:b"], "sessions without an app have no tile")
    XCTAssertEqual(snapshot.sessions.map(\.needs), ["Which ROM should I test?", ""])
    XCTAssertEqual(snapshot.sessions.last?.working, true)
    XCTAssertEqual(snapshot.usage, ["com.openai.codex": "88% wk"])
    let stale = #"{"updated": 1000, "needs": {"com.openai.codex": 2}}"#
    XCTAssertEqual(AgentFeed.decode(Data(stale.utf8), now: now), AgentSnapshot())
    XCTAssertEqual(AgentFeed.decode(Data("not json".utf8), now: now), AgentSnapshot())
  }

  func testAgentAttentionMarksSessionsThatStopWorking() {
    func session(_ id: String, app: String = "codex", working: Bool, needs: String = "") -> AgentSession {
      AgentSession(id: id, app: app, title: id, detail: "", working: working, needs: needs, color: nil, focus: "")
    }
    var attention = AgentAttention()
    attention.update([session("q", working: true)], frontmost: nil)
    attention.update([session("q", working: false, needs: "Approve the plan?")], frontmost: nil)
    XCTAssertTrue(attention.finished.isEmpty, "a session that stopped to ask needs you; it did not finish")
    attention.update([session("a", working: false)], frontmost: nil)
    XCTAssertTrue(attention.finished.isEmpty, "a session first seen idle did not just finish")

    attention.update([session("a", working: true), session("b", app: "claude", working: true)], frontmost: nil)
    attention.update([session("a", working: false), session("b", app: "claude", working: false)], frontmost: "claude")
    XCTAssertEqual(attention.finished, ["a": "codex"], "the frontmost app's sessions are already in view")
    XCTAssertEqual(attention.apps, ["codex"])

    attention.update([session("a", working: true)], frontmost: nil)
    XCTAssertTrue(attention.finished.isEmpty, "working again clears it")
    attention.update([session("a", working: false)], frontmost: nil)
    attention.clear(app: "codex")
    XCTAssertTrue(attention.finished.isEmpty)
    attention.update([session("a", working: true)], frontmost: nil)
    attention.update([], frontmost: nil)
    XCTAssertTrue(attention.finished.isEmpty, "a closed session needs no look")
  }

  func testNewItemFieldsRoundTrip() throws {
    let json = #"""
    {"settings": {"shelf_days": 0, "expand_active_group": false},
     "pinned": [
      {"kind": "group", "title": "Oracle", "spaces": ["4", "rom"], "expand": false,
       "info_command": "oracle-status", "items": [
        {"kind": "action", "title": "Build", "command": "make", "notify": true, "badge_command": "echo 3"},
        {"kind": "action", "title": "Shell", "command": "z3dk paths", "terminal": true,
         "menu": [
          {"kind": "action", "title": "Verify", "command": "verify", "notify": true},
          {"kind": "group", "title": "Sessions", "items": [
            {"kind": "action", "title": "Maku", "command": "session maku"},
            {"kind": "action", "title": "D6", "command": "session d6"}
          ]}
         ]}
      ]}
     ],
     "others": [{"kind": "folder", "path": "~/src", "sort": "name"}, {"kind": "shelf"}]}
    """#
    let config = try DockConfigFile.decode(Data(json.utf8))
    XCTAssertEqual(config.settings.shelfDays, 0.1, "shelf_days is clamped")
    XCTAssertFalse(config.settings.expandActiveGroup)
    XCTAssertEqual(config.pinned.first?.spaces, ["4", "rom"])
    XCTAssertEqual(config.pinned.first?.expand, false)
    XCTAssertEqual(config.pinned.first?.items?.first?.badgeCommand, "echo 3")
    XCTAssertEqual(config.pinned.first?.items?.first?.notify, true)
    XCTAssertEqual(config.pinned.first?.infoCommand, "oracle-status")
    XCTAssertNil(config.pinned.first?.items?.first?.terminal)
    XCTAssertEqual(config.pinned.first?.items?.last?.terminal, true)
    let menu = config.pinned.first?.items?.last?.menu ?? []
    XCTAssertEqual(DockStore.menuActions(menu).map(\.title), ["Verify", "Maku", "D6"],
                   "submenus flatten so the tile's ring covers every entry")
    XCTAssertEqual(menu.first?.notify, true)
    XCTAssertEqual(config.others.map(\.key), ["folder:\(NSHomeDirectory())/src"])
    XCTAssertEqual(config.system.map(\.key), ["shelf"])
    XCTAssertEqual(config.others.first?.sort, .name)
    let again = try DockConfigFile.decode(DockConfigFile.encode(config))
    XCTAssertEqual(again, config)
  }

  func testBadgeTextTakesTheFirstLine() {
    XCTAssertEqual(ActionRunner.badgeText("\n  12 \nmore"), "12")
    XCTAssertNil(ActionRunner.badgeText("0\n"))
    XCTAssertNil(ActionRunner.badgeText("   \n"))
    XCTAssertNil(ActionRunner.badgeText(nil))
    XCTAssertEqual(ActionRunner.badgeText("a very long badge"), "a very l")
    XCTAssertEqual(ActionRunner.slug("action:Build ROM"), "Build-ROM")
    XCTAssertEqual(ActionRunner.slug("ca.mesen.oos/Maku (3 crystals)"), "ca-mesen-oos-Maku-3-crystals")
    XCTAssertEqual(ActionRunner.slug(String(repeating: "a b ", count: 60)).count, 80)
  }

  func testInfoRowsDecodeFromARowsObject() {
    let rows = InfoRow.decode(#"""
    {"rows": [
      {"title": "ROM 169", "detail": "missing", "tone": "warn", "open": "~/Roms", "action": "Build ROM"},
      {"title": "Prune", "run": "prune"},
      {"title": "master"},
      {"title": ""}
    ]}
    """#)
    XCTAssertEqual(rows.map(\.title), ["ROM 169", "Prune", "master"], "rows without a title are dropped")
    XCTAssertEqual(rows.first?.tone, .warn)
    XCTAssertEqual(rows.first?.open, "~/Roms")
    XCTAssertEqual(rows.first?.action, "Build ROM")
    XCTAssertEqual(rows.map(\.isClickable), [true, true, false])
    XCTAssertEqual(rows[1].run, "prune")
    XCTAssertNil(rows.last?.tone)
    XCTAssertEqual(InfoRow.decode("not json"), [])
    XCTAssertEqual(InfoRow.decode(#"{"rows": [{"title": "x", "tone": "loud"}, {"detail": "y"}]}"#),
                   [InfoRow(title: "x")], "an unknown tone reads as none; a missing title drops the row")
    XCTAssertEqual(InfoRow.decode(nil), [])
  }

  func testShelfPrunesOldAndMissingEntriesNewestFirst() {
    let now = Date(timeIntervalSince1970: 100_000)
    let entries = [
      Shelf.Entry(path: "/old", added: now.addingTimeInterval(-90_000)),
      Shelf.Entry(path: "/gone", added: now.addingTimeInterval(-10)),
      Shelf.Entry(path: "/a", added: now.addingTimeInterval(-500)),
      Shelf.Entry(path: "/b", added: now.addingTimeInterval(-5)),
    ]
    let kept = Shelf.pruned(entries, now: now, maxAge: 86_400) { $0 != "/gone" }
    XCTAssertEqual(kept.map(\.path), ["/b", "/a"])
  }

  func testYabaiSpacesMatchByIndexOrLabel() {
    let space = YabaiSpace(index: 4, label: "rom", display: 1, hasFocus: true)
    XCTAssertTrue(space.matches(["4"]))
    XCTAssertTrue(space.matches(["rom"]))
    XCTAssertFalse(space.matches(["2", ""]))
    XCTAssertFalse(YabaiSpace(index: 2, label: "", display: 1, hasFocus: false).matches([""]))
  }

  func testDefaultWindowSizesBecomeYabaiGridRules() throws {
    let json = #"{"settings": {"window_sizes": {"Ghostty": "medium", "Mail": "huge"}}}"#
    let settings = try DockConfigFile.decode(Data(json.utf8)).settings.clamped
    XCTAssertEqual(settings.windowSizes, ["Ghostty": "medium"], "an unknown size is dropped")

    let fresh = Yabai.sizeRuleChanges(["Ghostty": "medium", "barista-agent": "small", "Barista Files": "large"],
                                      existing: ["other-rule"])
    XCTAssertEqual(fresh.remove, [], "rules Barista didn't make stay")
    XCTAssertEqual(fresh.add, [
      ["rule", "--add", "label=barista-size-barista-agent-small", "app=^barista-agent$",
       "title=— Barista Hub$", "manage=off", "grid=4:4:1:1:2:2"],
      ["rule", "--add", "label=barista-size-barista-files-large", "app=^Barista Files$",
       "title=— Barista Hub$", "manage=off", "grid=10:10:1:1:8:8"],
      ["rule", "--add", "label=barista-size-ghostty-medium", "app=^Ghostty$", "grid=6:6:1:1:4:4"],
    ])

    let changed = Yabai.sizeRuleChanges(["Ghostty": "large"],
                                        existing: ["barista-size-ghostty-medium", "barista-size-barista-agent-small"])
    XCTAssertEqual(changed.remove, ["barista-size-barista-agent-small", "barista-size-ghostty-medium"])
    XCTAssertEqual(changed.add.map { $0[2] }, ["label=barista-size-ghostty-large"])
    XCTAssertTrue(Yabai.sizeRuleChanges(["Ghostty": "large"], existing: ["barista-size-ghostty-large"]).add.isEmpty)

    XCTAssertEqual(WindowLevel(subLayer: "above"), .top)
    XCTAssertEqual(WindowLevel(subLayer: "below"), .normal)
  }

  func testBaristaColorsParse() {
    let color = DockTheme.color("0xC021162F").map(NSColor.init)
    XCTAssertEqual(Double(color?.alphaComponent ?? 0), 192.0 / 255, accuracy: 0.001)
    XCTAssertEqual(Double(color?.redComponent ?? 0), 0x21 / 255.0, accuracy: 0.001)
    XCTAssertNil(DockTheme.color("purple"))
    XCTAssertNil(DockTheme.color(nil))
  }

  func testNativeDockParitySettingsDefaultsAndRoundTrip() throws {
    let legacyJSON = #"{"settings":{"icon_size":52,"magnification":1.35}}"#
    let decoded = try JSONDecoder().decode(DockConfig.self, from: Data(legacyJSON.utf8))
    XCTAssertTrue(decoded.settings.autoHide)
    XCTAssertTrue(decoded.settings.showRecentApps)
    XCTAssertTrue(decoded.settings.showNativeBadges)
    XCTAssertTrue(decoded.settings.showHoverLabels)

    var updated = decoded
    updated.settings.autoHide = false
    updated.settings.showRecentApps = false
    updated.settings.showNativeBadges = false
    updated.settings.showHoverLabels = false

    let data = try JSONEncoder().encode(updated)
    let roundTripped = try JSONDecoder().decode(DockConfig.self, from: data)
    XCTAssertFalse(roundTripped.settings.autoHide)
    XCTAssertFalse(roundTripped.settings.showRecentApps)
    XCTAssertFalse(roundTripped.settings.showNativeBadges)
    XCTAssertFalse(roundTripped.settings.showHoverLabels)
  }

  func testMergeFromNativeDockImportsMissingTilesWithoutDuplicates() {
    var config = DockConfig(
      pinned: [
        DockItem(kind: .app, path: "/Applications/Safari.app", bundleID: "com.apple.Safari"),
        DockItem(kind: .group, title: "Dev", items: [
          DockItem(kind: .app, path: "/System/Applications/Utilities/Terminal.app", bundleID: "com.apple.Terminal"),
        ]),
      ],
      others: [
        DockItem(kind: .folder, path: "~/Downloads"),
      ]
    )
    let native = DockConfig(
      pinned: [
        DockItem(kind: .app, path: "/System/Library/CoreServices/Finder.app", bundleID: "com.apple.finder"),
        DockItem(kind: .app, path: "/Applications/Safari.app", bundleID: "com.apple.Safari"),
        DockItem(kind: .app, path: "/System/Applications/Utilities/Terminal.app", bundleID: "com.apple.Terminal"),
        DockItem(kind: .app, path: "/System/Applications/Notes.app", bundleID: "com.apple.Notes"),
      ],
      others: [
        DockItem(kind: .folder, path: "~/Downloads"),
        DockItem(kind: .folder, path: "~/Documents"),
      ]
    )

    let added = config.mergeFromNativeDock(native)
    XCTAssertEqual(added, 3)
    XCTAssertEqual(config.pinned.count, 4)
    XCTAssertTrue(config.pinned.contains { $0.bundleID == "com.apple.finder" })
    XCTAssertTrue(config.pinned.contains { $0.bundleID == "com.apple.Notes" })
    XCTAssertEqual(config.others.count, 2)
    XCTAssertTrue(config.others.contains { $0.path == "~/Documents" })

    config.setFolderSort(config.others[0].key, to: DockItem.Sort.name)
    XCTAssertEqual(config.others.first?.sort, DockItem.Sort.name)
  }

  func testParseStatusLabelsExtractsNativeBadges() {
    let sample = """
    "CFBundleIdentifier"="com.apple.MobileSMS"
    "StatusLabel"={ "label"="12" }
    "CFBundleIdentifier"="com.apple.Safari"
    "StatusLabel"=[ NULL ]
    "CFBundleIdentifier"="com.tinyspeck.slackmacgap"
    "StatusLabel"={ "label"="•" }
    "CFBundleIdentifier"="com.apple.mail"
    "StatusLabel"={ "label"="" }
    "CFBundleIdentifier"="com.hnc.Discord"
    "StatusLabel"={ "label"="3+" }
    """
    let parsed = DockStore.parseStatusLabels(sample)
    XCTAssertEqual(parsed, [
      "com.apple.MobileSMS": "12",
      "com.tinyspeck.slackmacgap": "•",
      "com.hnc.Discord": "3+",
    ])
  }

  func testFolderViewModeAndFollowActiveDisplayRoundTrip() throws {
    var config = DockConfig(others: [DockItem(kind: .folder, path: "~/Downloads")])
    XCTAssertTrue(config.settings.followActiveDisplay)
    XCTAssertTrue(config.settings.scrollToOpen)
    config.settings.followActiveDisplay = false
    config.settings.scrollToOpen = false
    config.setFolderViewMode(config.others[0].key, to: .fan)
    XCTAssertEqual(config.others[0].viewMode, .fan)

    let data = try JSONEncoder().encode(config)
    let roundTripped = try JSONDecoder().decode(DockConfig.self, from: data)
    XCTAssertFalse(roundTripped.settings.followActiveDisplay)
    XCTAssertFalse(roundTripped.settings.scrollToOpen)
    XCTAssertEqual(roundTripped.others[0].viewMode, .fan)

    var browsing = FolderBrowsing(compactList: false, viewMode: .automatic)
    XCTAssertEqual(browsing.resolvedViewMode(itemCount: 6), .fan)
    XCTAssertEqual(browsing.resolvedViewMode(itemCount: 18), .grid)
    browsing.viewMode = .list
    XCTAssertEqual(browsing.resolvedViewMode(itemCount: 3), .list)
  }

  func testFolderDisplayAsAndNativeDirectoryTileSync() throws {
    var config = DockConfig(others: [DockItem(kind: .folder, path: "~/Downloads")])
    XCTAssertNil(config.others[0].displayAs)
    config.setFolderDisplayAs(config.others[0].key, to: .stack)
    XCTAssertEqual(config.others[0].displayAs, .stack)

    let data = try JSONEncoder().encode(config)
    let roundTripped = try JSONDecoder().decode(DockConfig.self, from: data)
    XCTAssertEqual(roundTripped.others[0].displayAs, .stack)

    let nativeTiles: [[String: Any]] = [
      [
        "tile-type": "directory-tile",
        "tile-data": [
          "file-data": ["_CFURLString": "file:///Users/test/Downloads/"],
          "displayas": 0,
          "showas": 1,
          "arrangement": 2,
        ],
      ],
      [
        "tile-type": "directory-tile",
        "tile-data": [
          "file-data": ["_CFURLString": "file:///Users/test/Documents/"],
          "displayas": 1,
          "showas": 3,
          "arrangement": 1,
        ],
      ],
    ]
    let parsed = DockConfigFile.items(fromNativeTiles: nativeTiles)
    XCTAssertEqual(parsed.count, 2)
    XCTAssertEqual(parsed[0].displayAs, .stack)
    XCTAssertEqual(parsed[0].viewMode, .fan)
    XCTAssertEqual(parsed[0].sort, .added)
    XCTAssertEqual(parsed[1].displayAs, .folder)
    XCTAssertEqual(parsed[1].viewMode, .list)
    XCTAssertEqual(parsed[1].sort, .name)
  }

  func testStackAndMinimizedWindowTileArtworkRendering() {
    let sample = NSImage(size: NSSize(width: 64, height: 64))
    let stacked = TileImage.stack(icons: [sample, sample, sample], pixels: 128)
    guard case .image(let stackImage)? = stacked else {
      XCTFail("expected rasterized stack image")
      return
    }
    XCTAssertEqual(stackImage.size, NSSize(width: 64, height: 64))
    XCTAssertNil(TileImage.stack(icons: [], pixels: 128))

    let card = TileImage.minimizedWindow(appIcon: sample, pixels: 128)
    guard case .image(let cardImage) = card else {
      XCTFail("expected rasterized minimized window card image")
      return
    }
    XCTAssertEqual(cardImage.size, NSSize(width: 64, height: 64))
  }

  func testSpacerTilesRoundTripToggleAndNativeSync() throws {
    let full = DockItem.spacer(small: false, id: "s1")
    let small = DockItem.spacer(small: true, id: "s2")
    var config = DockConfig(pinned: [full, small])
    XCTAssertEqual(config.pinned.count, 2)
    XCTAssertNil(config.pinned[0].small)
    XCTAssertEqual(config.pinned[1].small, true)

    config.toggleSpacerSize(full.key)
    config.toggleSpacerSize(small.key)
    XCTAssertEqual(config.pinned[0].small, true)
    XCTAssertNil(config.pinned[1].small)

    let data = try JSONEncoder().encode(config)
    let roundTripped = try JSONDecoder().decode(DockConfig.self, from: data)
    XCTAssertEqual(roundTripped.pinned.count, 2)
    XCTAssertEqual(roundTripped.pinned[0].kind, .spacer)
    XCTAssertEqual(roundTripped.pinned[0].small, true)
    XCTAssertNil(roundTripped.pinned[1].small)

    let nativeTiles: [[String: Any]] = [
      ["tile-type": "spacer-tile", "GUID": 1001],
      ["tile-type": "small-spacer-tile", "GUID": 1002],
    ]
    let parsed = DockConfigFile.items(fromNativeTiles: nativeTiles)
    XCTAssertEqual(parsed.count, 2)
    XCTAssertEqual(parsed[0].kind, .spacer)
    XCTAssertEqual(parsed[0].key, "spacer:native-1001")
    XCTAssertNil(parsed[0].small)
    XCTAssertEqual(parsed[1].kind, .spacer)
    XCTAssertEqual(parsed[1].key, "spacer:native-1002")
    XCTAssertEqual(parsed[1].small, true)

    // Re-merging identical native spacers should be idempotent via GUID keys.
    var merged = DockConfig(pinned: parsed)
    XCTAssertEqual(merged.mergeFromNativeDock(DockConfig(pinned: parsed)), 0)
    XCTAssertEqual(merged.pinned.count, 2)
  }
}
