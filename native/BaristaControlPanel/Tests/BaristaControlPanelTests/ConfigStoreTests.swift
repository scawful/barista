import Foundation
import XCTest
@testable import BaristaControlPanelCore

@MainActor
final class ConfigStoreTests: XCTestCase {
  private var directory: URL!
  private var fileURL: URL!
  private var backupDir: URL!

  override func setUp() async throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("barista-panel-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    fileURL = directory.appendingPathComponent("state.json")
    backupDir = directory.appendingPathComponent("backups")
  }

  override func tearDown() async throws {
    try? FileManager.default.removeItem(at: directory)
  }

  /// Written like NSJSONSerialization: " : " separators, 2-space indent, escaped slashes.
  private let original = """
  {
    "_version" : 2,
    "unknown_future_key" : {
      "nested" : [
        1,
        2.50,
        "\\/path"
      ]
    },
    "appearance" : {
      "bar_height" : 28,
      "theme" : "mocha",
      "widget_scale" : 1.0
    },
    "widget_colors" : [

    ],
    "widgets" : {
      "clock" : true
    }
  }
  """

  private func makeStore() -> ConfigStore {
    let store = ConfigStore(name: "state.json", file: JSONFileStore(url: fileURL, backupDirectory: backupDir))
    store.autosaveEnabled = false
    return store
  }

  private func disk() throws -> String {
    try String(contentsOf: fileURL, encoding: .utf8)
  }

  func testSaveIsLosslessAndKeepsStyle() throws {
    try original.write(to: fileURL, atomically: true, encoding: .utf8)
    let store = makeStore()
    store.set("appearance.bar_height", .double(32, integer: true))
    XCTAssertTrue(store.hasPendingChanges)
    XCTAssertTrue(store.saveNow())
    let expected = original.replacingOccurrences(of: "\"bar_height\" : 28", with: "\"bar_height\" : 32")
    XCTAssertEqual(try disk(), expected)
    XCTAssertFalse(store.hasPendingChanges)
  }

  func testNewKeysAppendAndEmptyArrayBecomesObject() throws {
    try original.write(to: fileURL, atomically: true, encoding: .utf8)
    let store = makeStore()
    store.set("widget_colors.clock", .string("0xFFA6E3A1"))
    store.set("appearance.blur_radius", .int(30))
    XCTAssertTrue(store.saveNow())
    let reread = try JSONParser.parse(try disk()).value
    XCTAssertEqual(reread.objectValue?.keys, ["_version", "unknown_future_key", "appearance", "widget_colors", "widgets"])
    XCTAssertEqual(reread[["appearance"]]?.objectValue?.keys, ["bar_height", "theme", "widget_scale", "blur_radius"])
    XCTAssertEqual(reread[["widget_colors", "clock"]]?.stringValue, "0xFFA6E3A1")
    XCTAssertEqual(reread[["unknown_future_key", "nested"]]?.arrayValue?.count, 3)
    XCTAssertTrue(try disk().contains("2.50"), "number literal kept")
  }

  func testOneBackupPerSessionAndRevert() throws {
    try original.write(to: fileURL, atomically: true, encoding: .utf8)
    let store = makeStore()
    var outcomes: [ConfigStore.SaveOutcome] = []
    store.onSaved = { outcomes.append($0) }

    store.set("appearance.theme", .string("nord"))
    XCTAssertTrue(store.saveNow())
    store.set("appearance.theme", .string("dracula"))
    XCTAssertTrue(store.saveNow())

    let backups = store.file.backups()
    XCTAssertEqual(backups.count, 1)
    XCTAssertEqual(try String(contentsOf: backups[0], encoding: .utf8), original)
    XCTAssertNotNil(outcomes.first?.newBackup)
    XCTAssertNil(outcomes.last?.newBackup)
    XCTAssertTrue(outcomes.allSatisfy(\.reloadRequested))
    XCTAssertTrue(store.canRevert)

    try store.revertToSessionBackup()
    XCTAssertEqual(try disk(), original)
    XCTAssertEqual(store.string("appearance.theme"), "mocha")
  }

  func testUnchangedValueDoesNotWrite() throws {
    try original.write(to: fileURL, atomically: true, encoding: .utf8)
    let store = makeStore()
    store.set("appearance.theme", .string("mocha"))
    XCTAssertFalse(store.hasPendingChanges)
    store.set("appearance.bar_height", .number(JSONNumber(literal: "28.0")))
    XCTAssertFalse(store.hasPendingChanges, "28.0 equals 28")
    XCTAssertTrue(store.saveNow())
    XCTAssertTrue(store.file.backups().isEmpty)
  }

  func testSaveMergesWithOtherWriters() throws {
    try original.write(to: fileURL, atomically: true, encoding: .utf8)
    let store = makeStore()
    store.set("widgets.battery", .bool(false))
    // Another tool (the bar's Lua, a Python script) writes while the edit is queued.
    let external = original.replacingOccurrences(of: "\"theme\" : \"mocha\"", with: "\"theme\" : \"nord\"")
    try external.write(to: fileURL, atomically: true, encoding: .utf8)
    XCTAssertTrue(store.saveNow())
    let reread = try JSONParser.parse(try disk()).value
    XCTAssertEqual(reread[["appearance", "theme"]]?.stringValue, "nord")
    XCTAssertEqual(reread[["widgets", "battery"]]?.boolValue, false)
  }

  func testWriterStyleChangeIsFollowed() throws {
    try original.write(to: fileURL, atomically: true, encoding: .utf8)
    let store = makeStore()
    // A compact writer (Python json.dumps) replaced the file after the panel loaded it.
    try #"{"_version": 2, "widgets": {"clock": true}}"#.write(to: fileURL, atomically: true, encoding: .utf8)
    store.set("widgets.clock", .bool(false))
    XCTAssertTrue(store.saveNow())
    XCTAssertEqual(try disk(), #"{"_version": 2, "widgets": {"clock": false}}"#)
  }

  func testRemoveWhenEmptyAndOptionalInteger() throws {
    try original.write(to: fileURL, atomically: true, encoding: .utf8)
    let store = makeStore()
    store.text("appearance.theme", removeWhenEmpty: true).wrappedValue = " "
    store.optionalInteger("appearance.menu_item_height").wrappedValue = "24"
    XCTAssertTrue(store.saveNow())
    XCTAssertNil(store.value("appearance.theme"))
    XCTAssertEqual(store.value("appearance.menu_item_height"), .int(24))
    store.optionalInteger("appearance.menu_item_height").wrappedValue = ""
    XCTAssertTrue(store.saveNow())
    XCTAssertNil(store.value("appearance.menu_item_height"))
  }

  func testInvalidParentReportsErrorWithoutDroppingData() throws {
    try original.write(to: fileURL, atomically: true, encoding: .utf8)
    let store = makeStore()
    var errors: [String] = []
    store.onError = { errors.append($0) }
    store.set("_version.sub", .int(1))
    XCTAssertEqual(errors.count, 1)
    XCTAssertFalse(store.hasPendingChanges)
    XCTAssertEqual(store.value("_version"), .int(2))
  }

  func testMissingFileStartsEmptyAndIsCreated() throws {
    let store = makeStore()
    XCTAssertEqual(store.root, .emptyObject)
    store.set("settings.icon_size", .int(48))
    XCTAssertTrue(store.saveNow())
    XCTAssertEqual(try JSONParser.parse(try disk()).value[["settings", "icon_size"]], .int(48))
    XCTAssertTrue(store.file.backups().isEmpty, "nothing to back up")
  }

  func testBackupPruning() throws {
    try original.write(to: fileURL, atomically: true, encoding: .utf8)
    let file = JSONFileStore(url: fileURL, backupDirectory: backupDir)
    file.maxBackups = 3
    try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)
    for stamp in ["20200101-000000", "20200102-000000", "20200103-000000", "20200104-000000"] {
      try "{}".write(to: backupDir.appendingPathComponent("state.json.\(stamp).bak"), atomically: true, encoding: .utf8)
    }
    try file.write(try file.read())
    let names = file.backups().map(\.lastPathComponent)
    XCTAssertEqual(names.count, 3)
    XCTAssertFalse(names.contains("state.json.20200101-000000.bak"))
    XCTAssertTrue(names.contains(file.sessionBackupURL!.lastPathComponent))
  }

  func testSymlinkStaysLinked() throws {
    let target = directory.appendingPathComponent("real.json")
    try original.write(to: target, atomically: true, encoding: .utf8)
    try FileManager.default.createSymbolicLink(at: fileURL, withDestinationURL: target)
    let store = makeStore()
    store.set("widgets.clock", .bool(false))
    XCTAssertTrue(store.saveNow())
    let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
    XCTAssertEqual(attributes[.type] as? FileAttributeType, .typeSymbolicLink)
    XCTAssertTrue(try String(contentsOf: target, encoding: .utf8).contains("\"clock\" : false"))
  }

  func testColorBinding() throws {
    try original.write(to: fileURL, atomically: true, encoding: .utf8)
    let store = makeStore()
    let binding = store.color("appearance.bar_color", default: "0xC021162F")
    XCTAssertEqual(binding.wrappedValue.hex, "0xC021162F")
    binding.wrappedValue = RGBA(hex: "#80112233")!
    XCTAssertEqual(store.string("appearance.bar_color"), "0x80112233")
  }
}

/// Edits copies of the user's real files (never the originals): one changed
/// member must change only that member's text.
@MainActor
final class RealFileEditTests: XCTestCase {
  private func assertMinimalEdit(source: URL, path: String, file: StaticString = #filePath, line: UInt = #line) throws {
    guard let original = try? String(contentsOf: source, encoding: .utf8) else {
      throw XCTSkip("\(source.lastPathComponent) not present")
    }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("barista-real-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let copy = dir.appendingPathComponent(source.lastPathComponent)
    try original.write(to: copy, atomically: true, encoding: .utf8)

    let store = ConfigStore(name: copy.lastPathComponent,
                            file: JSONFileStore(url: copy, backupDirectory: dir.appendingPathComponent("backups")))
    store.autosaveEnabled = false
    let current = store.double(path, default: 10)
    store.set(path, .double(current + 1, integer: true))
    XCTAssertTrue(store.saveNow(), file: file, line: line)

    let saved = try String(contentsOf: copy, encoding: .utf8)
    let a = Array(original.utf8), b = Array(saved.utf8)
    var prefix = 0
    while prefix < min(a.count, b.count), a[prefix] == b[prefix] { prefix += 1 }
    var suffix = 0
    while suffix < min(a.count, b.count) - prefix, a[a.count - 1 - suffix] == b[b.count - 1 - suffix] { suffix += 1 }
    let changed = max(a.count, b.count) - prefix - suffix
    XCTAssertLessThanOrEqual(changed, 4, "only the number changed", file: file, line: line)
    XCTAssertEqual(store.file.backups().count, 1, file: file, line: line)
    XCTAssertEqual(try String(contentsOf: store.file.backups()[0], encoding: .utf8), original, file: file, line: line)
  }

  func testStateJSONCopy() throws {
    try assertMinimalEdit(source: BaristaPaths().stateURL, path: "appearance.bar_height")
  }

  func testDockJSONCopy() throws {
    try assertMinimalEdit(source: BaristaPaths().dockURL, path: "settings.icon_size")
  }
}
