import AppKit
@testable import barista_agent
import XCTest

final class FilesAppTests: XCTestCase {
  func testRequestsRoundTripThroughTheirURLs() {
    let show = FilesApp.request("show", [("path", "/tmp/a b.md"), ("note", "Look at §2"), ("from", "Claude")])
    XCTAssertEqual(show.scheme, "barista-files")
    XCTAssertEqual(FilesApp.Request(show),
                   .show(URL(fileURLWithPath: "/tmp/a b.md"), note: "Look at §2", from: "Claude"))
    let browse = FilesApp.request("browse", [("path", "/tmp"), ("new", "1")])
    XCTAssertEqual(FilesApp.Request(browse), .browse(URL(fileURLWithPath: "/tmp"), newWindow: true))
    XCTAssertEqual(FilesApp.Request(FilesApp.request("browse", [("path", "/tmp"), ("new", nil)])),
                   .browse(URL(fileURLWithPath: "/tmp"), newWindow: false), "nil values are left out")
    XCTAssertEqual(FilesApp.Request(FilesApp.request("hub")), .hub)
    XCTAssertEqual(FilesApp.Request(FilesApp.request("infra")), .infra)
    XCTAssertEqual(FilesApp.Request(FilesApp.request("afs")), .afs)
    XCTAssertEqual(FilesApp.Request(FilesApp.request("agents")), .agents)
  }

  func testRequestsWithoutAnAbsolutePathOrKnownActionAreRefused() {
    XCTAssertNil(FilesApp.Request(URL(string: "barista-files://browse?path=relative/dir")!))
    XCTAssertNil(FilesApp.Request(URL(string: "barista-files://show")!))
    XCTAssertNil(FilesApp.Request(URL(string: "barista-files://run?path=/bin/sh")!))
    XCTAssertNil(FilesApp.Request(URL(string: "https://example.com/browse?path=/tmp")!))
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    XCTAssertEqual(FilesApp.Request(URL(string: "barista-files://browse?path=~/src")!),
                   .browse(URL(fileURLWithPath: home + "/src"), newWindow: false), "a tilde is the home folder")
    XCTAssertEqual(FilesApp.Request(URL(string: "barista-files://show?path=/tmp&note=&from=")!),
                   .show(URL(fileURLWithPath: "/tmp"), note: nil, from: nil), "empty notes are none")
  }

  func testDockFoldersFlattenGroupsAndExpandTildes() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    XCTAssertTrue(FilesApp.dockFolders().allSatisfy { $0.url.path.hasPrefix("/") })
  }

  func testBaristaDefaultsMigratesMissingKeysOnce() {
    let sourceName = "dev.barista.test.src.\(UUID().uuidString)"
    let destName = "dev.barista.test.dst.\(UUID().uuidString)"
    let src = UserDefaults(suiteName: sourceName)!
    let dst = UserDefaults(suiteName: destName)!
    src.set(true, forKey: "BaristaFilesShowSidebar")
    src.set("dark", forKey: "BaristaHubDismissed")
    dst.set(false, forKey: "BaristaFilesShowSidebar")

    BaristaDefaults.migrateIfNeeded(from: src, to: dst)
    XCTAssertFalse(dst.bool(forKey: "BaristaFilesShowSidebar"), "existing destination key is kept")
    XCTAssertEqual(dst.string(forKey: "BaristaHubDismissed"), "dark", "missing key is copied")
    src.removePersistentDomain(forName: sourceName)
    dst.removePersistentDomain(forName: destName)
  }
}

final class PastedContentTests: XCTestCase {
  private var folder: URL!

  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("paste-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: folder)
  }

  func testALoneWebAddressIsALinkAndAnythingElseText() {
    XCTAssertEqual(PastedContent.content(of: " https://example.com/a?b=1 \n"),
                   .link(URL(string: "https://example.com/a?b=1")!))
    XCTAssertEqual(PastedContent.content(of: "see https://example.com"), .text("see https://example.com"))
    XCTAssertEqual(PastedContent.content(of: "file:///etc/passwd"), .text("file:///etc/passwd"),
                   "only web links become .webloc files")
  }

  func testSavedFilesTakeFinderNumberingAndNeverOverwrite() throws {
    let now = Date(timeIntervalSince1970: 0)
    let first = try PastedContent.text("one").save(in: folder, name: "notes.txt", now: now)
    let second = try PastedContent.text("two").save(in: folder, name: "notes.txt", now: now)
    XCTAssertEqual(first.lastPathComponent, "notes.txt")
    XCTAssertEqual(second.lastPathComponent, "notes 2.txt")
    XCTAssertEqual(try String(contentsOf: first, encoding: .utf8), "one")
    let link = try PastedContent.link(URL(string: "https://example.com/x")!).save(in: folder, name: nil, now: now)
    XCTAssertEqual(link.pathExtension, "webloc")
    let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: link), format: nil) as? [String: String]
    XCTAssertEqual(plist?["URL"], "https://example.com/x")
  }

  func testSuggestedNamesLoseSlashesAndHiddenDots() {
    XCTAssertEqual(PastedContent.stem("a/b:c.png", fallback: "x"), "a-b-c")
    XCTAssertEqual(PastedContent.stem(".hidden", fallback: "x"), "x")
    XCTAssertEqual(PastedContent.stem(nil, fallback: "Pasted Image"), "Pasted Image")
  }

  func testATIFFPictureIsSavedAsPNG() throws {
    let image = NSImage(size: NSSize(width: 4, height: 4), flipped: false) { rect in
      NSColor.red.setFill()
      rect.fill()
      return true
    }
    let tiff = try XCTUnwrap(image.tiffRepresentation)
    let png = try XCTUnwrap(PastedContent.png(from: tiff))
    let saved = try PastedContent.image(png, ext: "png").save(in: folder, name: nil)
    XCTAssertEqual(saved.pathExtension, "png")
    XCTAssertTrue(saved.lastPathComponent.hasPrefix("Pasted Image "))
    XCTAssertEqual(Array(try Data(contentsOf: saved).prefix(4)), [0x89, 0x50, 0x4E, 0x47])
  }
}
