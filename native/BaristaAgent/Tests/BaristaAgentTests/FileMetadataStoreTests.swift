import XCTest
@testable import barista_agent

final class FileMetadataStoreTests: XCTestCase {
  private var tmpDir: URL!

  override func setUpWithError() throws {
    tmpDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("barista-meta-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    if let tmpDir {
      try? FileManager.default.removeItem(at: tmpDir)
    }
  }

  func testSQLiteCreationStarsNotesTagsFrecencyAndTabPersistence() {
    let dbPath = tmpDir.appendingPathComponent("nested/files_metadata.sqlite").path
    let store = FileMetadataStore(path: dbPath)
    XCTAssertTrue(FileManager.default.fileExists(atPath: dbPath))

    let fileA = tmpDir.appendingPathComponent("alpha.md").standardizedFileURL
    let fileATrailing = URL(fileURLWithPath: fileA.path + "/")
    let fileB = tmpDir.appendingPathComponent("beta.swift").standardizedFileURL
    let fileC = tmpDir.appendingPathComponent("gamma.asm").standardizedFileURL

    XCTAssertFalse(store.isStarred(fileA))
    store.toggleStar(fileATrailing)
    XCTAssertTrue(store.isStarred(fileA), "path normalization matches trailing slashes")
    XCTAssertEqual(store.starredURLs.map(\.path), [fileA.path])

    store.toggleStar(fileA)
    XCTAssertFalse(store.isStarred(fileA))
    store.setStarred(true, for: fileA)
    XCTAssertTrue(store.isStarred(fileA))

    store.setNote("Verify bank 06 hook", for: fileA)
    XCTAssertEqual(store.note(for: fileA), "Verify bank 06 hook")
    store.setColorTag("lavender", for: fileB)
    XCTAssertEqual(store.colorTag(for: fileB), "lavender")
    XCTAssertEqual(Set(store.annotatedURLs.map(\.path)), [fileA.path, fileB.path])

    let now = Date(timeIntervalSince1970: 1_750_000_000)
    store.recordVisit(fileB, now: now.addingTimeInterval(-14 * 86_400))
    for i in 0..<5 {
      store.recordVisit(fileC, now: now.addingTimeInterval(Double(-60 + i)))
    }
    store.recordVisit(fileA, now: now.addingTimeInterval(-2 * 86_400))

    let recent = store.recentURLs(limit: 10)
    XCTAssertEqual(recent.map(\.path), [fileC.path, fileA.path, fileB.path])

    let candidates = store.frecencyCandidates(limit: 10, now: now)
    XCTAssertEqual(candidates.count, 3)
    let weightA = candidates.first { $0.url.path == fileA.path }?.weight ?? 0
    let weightB = candidates.first { $0.url.path == fileB.path }?.weight ?? 0
    let weightC = candidates.first { $0.url.path == fileC.path }?.weight ?? 0
    XCTAssertGreaterThan(weightA, weightB, "starred item gets boost over stale single visit")
    XCTAssertGreaterThan(weightC, weightB, "multiple recent visits outrank stale visit")

    let savedTabs = [
      SavedTabRecord(kind: "hub", path: "", pinned: true, customTitle: "Hub", selected: false),
      SavedTabRecord(kind: "folder", path: fileA.path, pinned: false, customTitle: "Notes", selected: true),
      SavedTabRecord(kind: "smart", path: "starred", pinned: false, customTitle: "", selected: false),
    ]
    store.saveTabs(savedTabs)
    store.flush()

    let reloaded = FileMetadataStore(path: dbPath)
    XCTAssertTrue(reloaded.isStarred(fileA))
    XCTAssertEqual(reloaded.note(for: fileA), "Verify bank 06 hook")
    XCTAssertEqual(reloaded.colorTag(for: fileB), "lavender")
    XCTAssertEqual(reloaded.records[fileC.path]?.visitCount, 5)
    XCTAssertEqual(reloaded.starredURLs.map(\.path), [fileA.path])
    XCTAssertEqual(Set(reloaded.annotatedURLs.map(\.path)), [fileA.path, fileB.path])
    XCTAssertEqual(reloaded.recentURLs(limit: 10).map(\.path), [fileC.path, fileA.path, fileB.path])
    XCTAssertEqual(reloaded.loadSavedTabs(), savedTabs)

    let replacedTabs = [
      SavedTabRecord(kind: "infra", path: "", pinned: true, customTitle: "", selected: true),
    ]
    reloaded.saveTabs(replacedTabs)
    XCTAssertEqual(reloaded.loadSavedTabs(), replacedTabs)
  }
}
