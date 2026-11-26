import XCTest
@testable import barista_agent

final class FileBrowserModelTests: XCTestCase {
  private let root = URL(fileURLWithPath: "/tmp/root")

  func testHistoryDropsForwardEntriesWhenGoingSomewhereNew() {
    var tab = BrowserTab(root)
    tab.go(to: root.appendingPathComponent("a"))
    tab.go(to: root.appendingPathComponent("a/b"))
    tab.back()
    tab.back()
    XCTAssertEqual(tab.location, root)
    XCTAssertTrue(tab.canGoForward)
    tab.go(to: root.appendingPathComponent("c"))
    XCTAssertFalse(tab.canGoForward)
    XCTAssertEqual(tab.history.map(\.lastPathComponent), ["root", "c"])
    tab.go(to: root.appendingPathComponent("c"))
    XCTAssertEqual(tab.history.count, 2, "going to the current place is not a step")
    XCTAssertEqual(BrowserTab(URL(fileURLWithPath: "/")).parent, nil)
    XCTAssertEqual(tab.parent?.path, "/tmp/root")
  }

  func testTabsOpenAfterTheSelectedOneAndCloseToANeighbor() {
    var tabs = BrowserTabs(root)
    let first = tabs.selectedID
    let third = tabs.open(root.appendingPathComponent("3"))
    tabs.select(first)
    let second = tabs.open(root.appendingPathComponent("2"))
    XCTAssertEqual(tabs.tabs.map(\.id), [first, second, third])

    tabs.selectNeighbor(1)
    XCTAssertEqual(tabs.selectedID, third)
    tabs.selectNeighbor(1)
    XCTAssertEqual(tabs.selectedID, first, "wraps around")

    tabs.select(second)
    XCTAssertTrue(tabs.close(second))
    XCTAssertEqual(tabs.selectedID, third)
    tabs.move(third, to: 0)
    XCTAssertEqual(tabs.tabs.map(\.id), [third, first])
    XCTAssertTrue(tabs.close(third))
    XCTAssertFalse(tabs.close(first), "the last tab closes the window instead")

    tabs.go(to: root.appendingPathComponent("x"))
    XCTAssertEqual(tabs.selected.location.lastPathComponent, "x")
    tabs.back()
    XCTAssertEqual(tabs.selected.location, root)
  }

  func testListingSortsFoldersFirstAndFilters() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("barista-browser-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder.appendingPathComponent("zeta"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try Data(count: 10).write(to: folder.appendingPathComponent("file10.txt"))
    try Data(count: 300).write(to: folder.appendingPathComponent("file2.txt"))
    try Data().write(to: folder.appendingPathComponent(".hidden"))

    let entries = try XCTUnwrap(FileListing.load(folder))
    XCTAssertFalse(entries.contains { $0.name == ".hidden" })
    XCTAssertEqual(FileListing.sorted(entries, by: .name).map(\.name), ["zeta", "file2.txt", "file10.txt"])
    XCTAssertEqual(FileListing.sorted(entries, by: .size, ascending: false).map(\.name),
                   ["file2.txt", "file10.txt", "zeta"])
    XCTAssertNil(entries.first { $0.name == "zeta" }?.size)
    XCTAssertEqual(FileListing.filtered(entries, query: " FILE1 ").map(\.name), ["file10.txt"])
    XCTAssertEqual(try XCTUnwrap(FileListing.load(folder, hidden: true)).count, 4)
    XCTAssertNil(FileListing.load(folder.appendingPathComponent("missing")))
  }

  func testSearchEndsWhenTheShownFolderChanges() {
    let state = BrowserState(location: root)
    let first = state.tabs.selectedID
    state.newTab(at: root.appendingPathComponent("a"))
    let second = state.tabs.selectedID
    state.query = "x"
    state.select(tab: first)
    XCTAssertEqual(state.query, "")
    state.query = "x"
    state.selectNeighborTab(1)
    XCTAssertEqual(state.query, "")
    state.go(to: root.appendingPathComponent("a/b"))
    state.query = "x"
    state.back()
    XCTAssertEqual(state.query, "")
    state.query = "x"
    state.forward()
    XCTAssertEqual(state.query, "")
    state.query = "x"
    state.closeTab(first)
    XCTAssertEqual(state.query, "x", "closing another tab keeps this tab's search")
    state.newTab(at: root)
    state.query = "x"
    state.closeTab(state.tabs.selectedID)
    XCTAssertEqual(state.tabs.selectedID, second)
    XCTAssertEqual(state.query, "")
  }

  func testSymlinkedFoldersBrowseAndPackagesDoNot() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("barista-browser-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder.appendingPathComponent("real"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: folder.appendingPathComponent("Tool.app/Contents"),
                                            withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try Data().write(to: folder.appendingPathComponent("note.txt"))
    try FileManager.default.createSymbolicLink(atPath: folder.appendingPathComponent("linked").path,
                                               withDestinationPath: "real")
    try FileManager.default.createSymbolicLink(atPath: folder.appendingPathComponent("note-link").path,
                                               withDestinationPath: "note.txt")

    let entries = try XCTUnwrap(FileListing.load(folder))
    let folders = Set(entries.filter(\.isFolder).map(\.name))
    XCTAssertEqual(folders, ["real", "linked"])
  }

  func testFolderSizeCountsEverythingAndStopsWhenCancelled() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("barista-size-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder.appendingPathComponent("sub"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try Data(count: 100).write(to: folder.appendingPathComponent("a.bin"))
    try Data(count: 20).write(to: folder.appendingPathComponent("sub/.hidden"))
    let loose = folder.appendingPathComponent("sub/b.txt")
    try Data(count: 3).write(to: loose)

    let measured = try XCTUnwrap(FolderSize.measure([folder]) { false })
    XCTAssertEqual(measured.bytes, 123)
    XCTAssertEqual(measured.items, 4, "a.bin, sub, and both files in it")
    let selection = try XCTUnwrap(FolderSize.measure([loose, folder.appendingPathComponent("a.bin")]) { false })
    XCTAssertEqual(selection.bytes, 103)
    XCTAssertEqual(selection.items, 2)
    XCTAssertNil(FolderSize.measure([folder]) { true })

    XCTAssertEqual(FileInfo.permissions(0o755, isFolder: true), "drwxr-xr-x")
    XCTAssertEqual(FileInfo.permissions(0o640, isFolder: false), "-rw-r-----")
    XCTAssertTrue(loose.isWithin(folder))
    XCTAssertTrue(folder.isWithin(folder))
    XCTAssertFalse(folder.appendingPathComponent("../barista-size-other").isWithin(folder))
  }

  func testNamesCountUpAsFinderDoes() {
    let taken: Set = ["a copy.txt", "a copy 2.txt", "untitled folder"]
    XCTAssertEqual(FileOperations.available("a copy", ext: "txt", exists: taken.contains), "a copy 3.txt")
    XCTAssertEqual(FileOperations.available("b copy", ext: "txt", exists: taken.contains), "b copy.txt")
    XCTAssertEqual(FileOperations.available("untitled folder", ext: "", exists: taken.contains), "untitled folder 2")
  }

  func testFileOperationsKeepBothAndRefuseClashes() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("barista-ops-\(UUID().uuidString)")
    let inner = folder.appendingPathComponent("lib.d/inner")
    try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let note = folder.appendingPathComponent("note.txt")
    try Data("x".utf8).write(to: note)

    XCTAssertEqual(try FileOperations.duplicate(note).lastPathComponent, "note copy.txt")
    XCTAssertEqual(try FileOperations.duplicate(note).lastPathComponent, "note copy 2.txt")
    XCTAssertEqual(try FileOperations.duplicate(folder.appendingPathComponent("lib.d")).lastPathComponent,
                   "lib.d copy", "a folder's dot is part of its name")
    XCTAssertEqual(try FileOperations.makeFolder(in: folder).lastPathComponent, "untitled folder")
    XCTAssertEqual(try FileOperations.makeFolder(in: folder).lastPathComponent, "untitled folder 2")

    XCTAssertThrowsError(try FileOperations.rename(note, to: "note copy.txt")) {
      XCTAssertEqual($0 as? FileOperationError, .nameTaken("note copy.txt"))
    }
    XCTAssertThrowsError(try FileOperations.rename(note, to: "a/b")) {
      XCTAssertEqual($0 as? FileOperationError, .invalidName("a/b"))
    }
    let shouted = try FileOperations.rename(note, to: "NOTE.txt")
    XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).contains("NOTE.txt"),
                  "a case-only rename changes the name on disk")
    XCTAssertEqual(try FileOperations.rename(shouted, to: " plan.md ").lastPathComponent, "plan.md")

    XCTAssertThrowsError(try FileOperations.place(folder.appendingPathComponent("lib.d"), in: inner, move: false)) {
      XCTAssertEqual($0 as? FileOperationError, .intoItself("lib.d"))
    }
    let placed = try FileOperations.place(folder.appendingPathComponent("plan.md"),
                                          in: folder.appendingPathComponent("lib.d"), move: true)
    XCTAssertEqual(placed.lastPathComponent, "plan.md")
    XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("plan.md").path))

    XCTAssertNil(FileOperations.repoRoot(of: inner))
    try Data("gitdir: elsewhere".utf8).write(to: folder.appendingPathComponent(".git"))
    XCTAssertEqual(FileOperations.repoRoot(of: inner)?.path, folder.standardizedFileURL.path,
                   "a worktree's .git file marks the root too")
  }

  func testMakeAliasNamesAsFinderDoesAndResolves() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("barista-alias-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder.appendingPathComponent("Maps"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let note = folder.appendingPathComponent("note.txt")
    try Data("x".utf8).write(to: note)

    let alias = try FileOperations.makeAlias(note)
    XCTAssertEqual(alias.lastPathComponent, "note.txt alias")
    XCTAssertEqual(try FileOperations.makeAlias(note).lastPathComponent, "note.txt alias 2")
    XCTAssertEqual(try alias.resourceValues(forKeys: [.isAliasFileKey]).isAliasFile, true)
    XCTAssertEqual(FileOperations.aliasTarget(alias)?.resolvingSymlinksInPath().path,
                   note.resolvingSymlinksInPath().path)
    let maps = try FileOperations.makeAlias(folder.appendingPathComponent("Maps"))
    XCTAssertEqual(FileOperations.aliasTarget(maps)?.lastPathComponent, "Maps", "a folder's alias opens the folder")

    let link = folder.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: note)
    XCTAssertNil(FileOperations.aliasTarget(link), "a symlink is no alias, though the key says so")
    XCTAssertNil(FileOperations.aliasTarget(note))
  }

  func testPuttingBackFromTheTrashKeepsWhatTookTheNameSince() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("barista-restore-\(UUID().uuidString)")
    let trash = folder.appendingPathComponent("Trash")
    try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let original = folder.appendingPathComponent("shot.png")
    let trashed = trash.appendingPathComponent("shot 5.12.03 PM.png")
    try Data("old".utf8).write(to: trashed)

    XCTAssertEqual(try FileOperations.restore(trashed, to: original).lastPathComponent, "shot.png")
    try Data("again".utf8).write(to: trashed)
    XCTAssertEqual(try FileOperations.restore(trashed, to: original).lastPathComponent, "shot 2.png",
                   "a new file took the name, so both stay")
    XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "old")
  }

  func testCompressNamesArchivesAsFinderDoes() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("barista-zip-\(UUID().uuidString)")
    let inner = folder.appendingPathComponent("lib.d")
    try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let note = folder.appendingPathComponent("note.txt")
    let dash = folder.appendingPathComponent("-dash.txt")
    try Data("x".utf8).write(to: note)
    try Data("y".utf8).write(to: dash)

    XCTAssertEqual(try FileOperations.compress([note]).lastPathComponent, "note.txt.zip")
    XCTAssertEqual(try FileOperations.compress([note]).lastPathComponent, "note.txt 2.zip")
    let archive = try FileOperations.compress([note, dash, inner])
    XCTAssertEqual(archive.lastPathComponent, "Archive.zip")
    XCTAssertGreaterThan(try archive.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0, 0)
    XCTAssertThrowsError(try FileOperations.compress([note, inner.appendingPathComponent("x")])) {
      XCTAssertEqual($0 as? FileOperationError, .mixedFolders)
    }
  }

  func testNewFolderStartsNamingAndARenameCommitsOnce() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("barista-rename-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let state = BrowserState(location: folder)
    state.newFolder()
    let made = try XCTUnwrap(state.renaming)
    XCTAssertEqual(made.lastPathComponent, "untitled folder")

    state.commitRename(made, to: "Assets")
    state.commitRename(made, to: "Twice")
    XCTAssertNil(state.renaming)
    XCTAssertNil(state.problem)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["Assets"])

    state.beginRename(folder.appendingPathComponent("Assets"))
    state.commitRename(folder.appendingPathComponent("Assets"), to: "")
    XCTAssertNotNil(state.problem, "an empty name is refused, not applied")
  }

  func testEnhancedTabOperationsReorderDuplicateAndClose() {
    var tabs = BrowserTabs(URL(fileURLWithPath: "/a"))
    let id1 = tabs.selectedID
    let id2 = tabs.open(URL(fileURLWithPath: "/b"))
    let id3 = tabs.open(URL(fileURLWithPath: "/c"))
    XCTAssertEqual(tabs.tabs.count, 3)

    tabs.move(id3, before: id1)
    XCTAssertEqual(tabs.tabs.map(\.location.path), ["/c", "/a", "/b"])

    let dupID = tabs.duplicate(id2)
    XCTAssertEqual(tabs.tabs.count, 4)
    XCTAssertEqual(tabs.selectedID, dupID)

    XCTAssertTrue(tabs.closeRight(of: id1))
    XCTAssertEqual(tabs.tabs.map(\.location.path), ["/c", "/a"])

    XCTAssertTrue(tabs.closeOthers(keeping: id3))
    XCTAssertEqual(tabs.tabs.map(\.location.path), ["/c"])
    XCTAssertFalse(tabs.closeOthers(keeping: id3), "single remaining tab cannot close others")
  }

  func testICloudPlaceholderParsingAndFileDeduplicator() async throws {
    XCTAssertEqual(ICloudSupport.evictedName(for: ".Report.pdf.icloud"), "Report.pdf")
    XCTAssertNil(ICloudSupport.evictedName(for: ".DS_Store"))
    XCTAssertNil(ICloudSupport.evictedName(for: "normal.txt"))

    let fakeHome = FileManager.default.temporaryDirectory.appendingPathComponent("barista-icloud-\(UUID().uuidString)")
    let docs = fakeHome.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
    let realDesktop = fakeHome.appendingPathComponent("Desktop")
    let cloudDownloads = docs.appendingPathComponent("Downloads")
    let ignoredAppContainer = fakeHome.appendingPathComponent("Library/Mobile Documents/com~apple~Preview/Documents")
    try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: realDesktop, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: cloudDownloads, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: ignoredAppContainer, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: docs.appendingPathComponent("Desktop"), withDestinationURL: realDesktop)
    defer { try? FileManager.default.removeItem(at: fakeHome) }

    let iCloudPlaces = ICloudSupport.places(home: fakeHome)
    XCTAssertEqual(iCloudPlaces.map(\.name), ["iCloud Drive", "Desktop", "Downloads"])
    XCTAssertEqual(iCloudPlaces[1].url.path, realDesktop.resolvingSymlinksInPath().standardizedFileURL.path,
                   "symlinks resolve to real native filesystem paths")
    XCTAssertFalse(iCloudPlaces.contains { $0.name.contains("Preview") }, "third-party app containers are skipped")

    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("barista-dedupe-\(UUID().uuidString)")
    let sub = folder.appendingPathComponent("Nested")
    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }

    let a1 = folder.appendingPathComponent("photo.bin")
    let a2 = sub.appendingPathComponent("photo_copy.bin")
    let uniqueSameSize = folder.appendingPathComponent("other.bin")
    let ignoredDir = folder.appendingPathComponent("node_modules")
    try FileManager.default.createDirectory(at: ignoredDir, withIntermediateDirectories: true)
    try Data("identical-payload-123456".utf8).write(to: a1)
    try Data("identical-payload-123456".utf8).write(to: a2)
    try Data("identical-payload-123456".utf8).write(to: ignoredDir.appendingPathComponent("ignored.bin"))
    try FileManager.default.linkItem(at: a1, to: sub.appendingPathComponent("photo_hardlink.bin"))
    try Data("different-payload-123456".utf8).write(to: uniqueSameSize)

    var groups = await FileDeduplicator.scan(folder: folder, recursive: true, includeHidden: false)
    XCTAssertEqual(groups.count, 1)
    XCTAssertEqual(groups[0].items.count, 2, "hardlinks and node_modules are skipped")
    XCTAssertEqual(groups[0].keptCount, 1, "at least one copy is always preserved")

    FileDeduplicator.applyKeepRule(.shallowest, to: &groups)
    let kept = groups[0].items.first { !$0.markedForTrash }
    XCTAssertEqual(kept?.url.lastPathComponent, "photo.bin")
  }

  func testMultiSelectionDragTransferAndOptionCopyDrop() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("barista-multidrag-\(UUID().uuidString)")
    let dest = root.appendingPathComponent("Dest")
    try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let a = root.appendingPathComponent("a.txt")
    let b = root.appendingPathComponent("b.txt")
    let c = root.appendingPathComponent("c.txt")
    for url in [a, b, c] { try Data("hi".utf8).write(to: url) }
    let entries = [a, b, c].map { FileListing.entry($0) }

    let batch = DragTransfer.begin(for: a, selection: [a.standardizedFileURL, b.standardizedFileURL], in: entries)
    XCTAssertEqual(batch.count, 2)
    XCTAssertEqual(DragTransfer.resolve(loaded: [a.standardizedFileURL]).count, 2)

    let single = DragTransfer.begin(for: c, selection: [a.standardizedFileURL, b.standardizedFileURL], in: entries)
    XCTAssertEqual(single, [c])

    let state = BrowserState(location: root)
    state.receive([a, b], into: root, copy: true)
    let deadline = Date().addingTimeInterval(3)
    while (!FileManager.default.fileExists(atPath: root.appendingPathComponent("a copy.txt").path)
           || !FileManager.default.fileExists(atPath: root.appendingPathComponent("b copy.txt").path))
            && Date() < deadline {
      RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("a copy.txt").path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("b copy.txt").path))

    state.receive([a, b], into: dest, copy: true)
    let deadline2 = Date().addingTimeInterval(3)
    while (!FileManager.default.fileExists(atPath: dest.appendingPathComponent("a.txt").path)
           || !FileManager.default.fileExists(atPath: dest.appendingPathComponent("b.txt").path))
            && Date() < deadline2 {
      RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: dest.appendingPathComponent("a.txt").path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: dest.appendingPathComponent("b.txt").path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: a.path), "copy mode leaves originals intact")
  }

  func testBrowserKindFilterMatchesAllCategoriesAndCombinesWithQuery() {
    let entries = [
      FileEntry(url: root.appendingPathComponent("Sources"), name: "Sources", isFolder: true, modified: .distantPast, kind: "Folder"),
      FileEntry(url: root.appendingPathComponent("hero.png"), name: "hero.png", isFolder: false, modified: .distantPast, kind: "PNG image"),
      FileEntry(url: root.appendingPathComponent("diagram.svg"), name: "diagram.svg", isFolder: false, modified: .distantPast, kind: "SVG"),
      FileEntry(url: root.appendingPathComponent(".snap.jpg.icloud"), name: "snap.jpg", isFolder: false, modified: .distantPast, kind: "JPEG image", isEvictedICloud: true),
      FileEntry(url: root.appendingPathComponent("demo.mp4"), name: "demo.mp4", isFolder: false, modified: .distantPast, kind: "MPEG-4 movie"),
      FileEntry(url: root.appendingPathComponent("capture.mkv"), name: "capture.mkv", isFolder: false, modified: .distantPast, kind: "Matroska Video"),
      FileEntry(url: root.appendingPathComponent("Browser.swift"), name: "Browser.swift", isFolder: false, modified: .distantPast, kind: "Swift source"),
      FileEntry(url: root.appendingPathComponent("sram.asm"), name: "sram.asm", isFolder: false, modified: .distantPast, kind: "Assembly"),
      FileEntry(url: root.appendingPathComponent("Makefile"), name: "Makefile", isFolder: false, modified: .distantPast, kind: "Document"),
      FileEntry(url: root.appendingPathComponent("notes.md"), name: "notes.md", isFolder: false, modified: .distantPast, kind: "Markdown"),
      FileEntry(url: root.appendingPathComponent("spec.pdf"), name: "spec.pdf", isFolder: false, modified: .distantPast, kind: "PDF Document"),
      FileEntry(url: root.appendingPathComponent("README"), name: "README", isFolder: false, modified: .distantPast, kind: "Document"),
      FileEntry(url: root.appendingPathComponent("data.bin"), name: "data.bin", isFolder: false, modified: .distantPast, kind: "Binary"),
    ]

    XCTAssertEqual(FileListing.filtered(entries, query: "", kind: .all).count, entries.count)
    XCTAssertEqual(FileListing.filtered(entries, query: "", kind: .folders).map(\.name), ["Sources"])
    XCTAssertEqual(FileListing.filtered(entries, query: "", kind: .images).map(\.name),
                   ["hero.png", "diagram.svg", "snap.jpg"])
    XCTAssertEqual(FileListing.filtered(entries, query: "", kind: .video).map(\.name),
                   ["demo.mp4", "capture.mkv"])
    XCTAssertEqual(FileListing.filtered(entries, query: "", kind: .code).map(\.name),
                   ["Browser.swift", "sram.asm", "Makefile"])
    XCTAssertEqual(FileListing.filtered(entries, query: "", kind: .docs).map(\.name),
                   ["notes.md", "spec.pdf", "README"])
    XCTAssertEqual(FileListing.filtered(entries, query: "sram", kind: .code).map(\.name), ["sram.asm"])
    XCTAssertEqual(FileListing.filtered(entries, query: "sram", kind: .docs), [])
  }

  func testBrowserStateKindFilterFiltersInMemoryAlongsideQuery() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("barista-kind-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder.appendingPathComponent("Assets"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    for name in ["shot.png", "clip.mov", "main.swift", "guide.md"] {
      try Data("x".utf8).write(to: folder.appendingPathComponent(name))
    }

    let state = BrowserState(location: folder)
    state.reload()
    let deadline = Date().addingTimeInterval(5)
    while state.shown.count < 5 && Date() < deadline {
      RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
    XCTAssertEqual(state.shown.count, 5)

    state.kindFilter = .images
    XCTAssertEqual(state.shown.map(\.name), ["shot.png"])
    state.kindFilter = .video
    XCTAssertEqual(state.shown.map(\.name), ["clip.mov"])
    state.kindFilter = .code
    XCTAssertEqual(state.shown.map(\.name), ["main.swift"])
    state.kindFilter = .docs
    XCTAssertEqual(state.shown.map(\.name), ["guide.md"])
    state.kindFilter = .folders
    XCTAssertEqual(state.shown.map(\.name), ["Assets"])

    state.kindFilter = .all
    state.query = "g"
    XCTAssertEqual(Set(state.shown.map(\.name)), ["shot.png", "guide.md"])
    state.kindFilter = .docs
    XCTAssertEqual(state.shown.map(\.name), ["guide.md"])
  }

  func testPinnedTabsReopenAndDisambiguatedTitles() {
    let srcA = URL(fileURLWithPath: "/tmp/alpha/Src")
    let srcB = URL(fileURLWithPath: "/tmp/beta/src")
    let docs = URL(fileURLWithPath: "/tmp/gamma/Docs")
    let extra = URL(fileURLWithPath: "/tmp/delta/Build")

    var tabs = BrowserTabs(srcA)
    let idA = tabs.selectedID
    let idB = tabs.open(srcB)
    let idDocs = tabs.open(docs)

    XCTAssertEqual(tabs.displayTitle(for: tabs.tabs[0]), "Src — alpha")
    XCTAssertEqual(tabs.displayTitle(for: tabs.tabs[1]), "src — beta")
    XCTAssertEqual(tabs.displayTitle(for: tabs.tabs[2]), "Docs")

    tabs.togglePin(idDocs)
    XCTAssertEqual(tabs.tabs.map(\.id), [idDocs, idA, idB], "pinned tab moves to front")
    XCTAssertTrue(tabs.tabs[0].isPinned)

    XCTAssertFalse(tabs.close(idDocs), "pinned tab refuses close unless forced")
    XCTAssertTrue(tabs.recentlyClosed.isEmpty)

    tabs.select(idDocs)
    let idExtra = tabs.open(extra)
    XCTAssertEqual(tabs.tabs.map(\.id), [idDocs, idExtra, idA, idB], "unpinned folder tab inserts after pinned tabs")

    tabs.rename(idB, title: "  Beta Source  ")
    XCTAssertEqual(tabs.displayTitle(for: tabs.tabs.first { $0.id == idB }!), "Beta Source")
    XCTAssertEqual(tabs.displayTitle(for: tabs.tabs.first { $0.id == idA }!), "Src",
                   "custom title resolves collision for the remaining unnamed folder")

    tabs.rename(idB, title: "   ")
    XCTAssertEqual(tabs.displayTitle(for: tabs.tabs.first { $0.id == idA }!), "Src — alpha")

    XCTAssertTrue(tabs.closeRight(of: idExtra))
    XCTAssertEqual(tabs.tabs.map(\.id), [idDocs, idExtra])
    XCTAssertEqual(tabs.recentlyClosed.count, 2)
    XCTAssertFalse(tabs.closeRight(of: idExtra), "nothing left to close to the right")

    let reopened = tabs.reopenClosedTab()
    XCTAssertNotNil(reopened)
    XCTAssertEqual(tabs.selectedID, reopened)
    XCTAssertEqual(tabs.recentlyClosed.count, 1)

    let reopenedOlder = tabs.reopenClosedTab(at: 0)
    XCTAssertNotNil(reopenedOlder)
    XCTAssertTrue(tabs.recentlyClosed.isEmpty)
    XCTAssertNil(tabs.reopenClosedTab())

    XCTAssertTrue(tabs.closeOthers(keeping: idExtra))
    XCTAssertEqual(Set(tabs.tabs.map(\.id)), [idDocs, idExtra], "closeOthers preserves pinned tabs")
    XCTAssertFalse(tabs.closeOthers(keeping: idExtra), "returns false when only pinned + kept remain")

    XCTAssertTrue(tabs.close(idDocs, force: true), "forced close removes pinned tab")
    XCTAssertEqual(tabs.tabs.map(\.id), [idExtra])
  }

  func testVirtualTabNavigationHistory() {
    var tab = BrowserTab(root)
    XCTAssertEqual(tab.destination, .folder(root))
    XCTAssertFalse(tab.destination.isVirtual)
    XCTAssertFalse(tab.canNavigateBack)

    tab.navigate(to: .hub)
    XCTAssertEqual(tab.destination, .hub)
    XCTAssertTrue(tab.destination.isVirtual)
    XCTAssertNil(tab.parent)
    XCTAssertTrue(tab.canNavigateBack)
    XCTAssertTrue(tab.canGoBack)

    tab.navigate(to: .smart(.starred))
    XCTAssertEqual(tab.destination, .smart(.starred))
    XCTAssertEqual(tab.destination.defaultTitle, "Starred")

    let sub = root.appendingPathComponent("sub")
    tab.navigate(to: .folder(sub))
    XCTAssertEqual(tab.destination, .folder(sub))
    XCTAssertEqual(tab.location.path, sub.standardizedFileURL.path)
    XCTAssertEqual(tab.parent?.path, root.standardizedFileURL.path)

    tab.navigateBack()
    XCTAssertEqual(tab.destination, .smart(.starred))
    XCTAssertTrue(tab.canNavigateForward)

    tab.navigateBack()
    XCTAssertEqual(tab.destination, .hub)

    tab.navigateBack()
    XCTAssertEqual(tab.destination, .folder(root))
    XCTAssertEqual(tab.location, root)
    XCTAssertFalse(tab.canNavigateBack)

    tab.navigateForward()
    XCTAssertEqual(tab.destination, .hub)

    tab.navigate(to: .infra)
    XCTAssertEqual(tab.destination, .infra)
    XCTAssertEqual(tab.destination.defaultTitle, "Infra & Trainings")
    XCTAssertFalse(tab.canNavigateForward, "navigating to a new destination drops forward history")

    var tabs = BrowserTabs(root)
    let rootID = tabs.selectedID
    tabs.togglePin(rootID)
    let hubID = tabs.open(.hub)
    XCTAssertEqual(tabs.tabs.map(\.id), [rootID, hubID])
    XCTAssertEqual(tabs.displayTitle(for: tabs.selected), "Agent Hub")

    let dupHubID = tabs.duplicate(hubID)
    XCTAssertEqual(tabs.tabs.first { $0.id == dupHubID }?.destination, .hub)
  }
}
