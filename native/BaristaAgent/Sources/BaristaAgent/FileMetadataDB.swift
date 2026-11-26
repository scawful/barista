import Combine
import Foundation

/// Persisted metadata for a file or folder path: star, note, color tag, and visit frecency.
struct FileMetadataRecord: Equatable {
  var path: String
  var starred: Bool
  var note: String
  var colorTag: String
  var visitCount: Int
  var lastOpenedAt: Double
  var updatedAt: Double
}

/// Persisted snapshot of one browser tab for session restore.
struct SavedTabRecord: Equatable {
  var kind: String
  var path: String
  var pinned: Bool
  var customTitle: String
  var selected: Bool
}

/// SQLite-backed store for starred files, inline notes, color tags, visit frecency, and saved tabs.
final class FileMetadataStore: ObservableObject {
  static let shared = FileMetadataStore()

  static var defaultDatabasePath: String {
    let env = ProcessInfo.processInfo.environment
    let stateBase = env["XDG_STATE_HOME"].flatMap { $0.isEmpty ? nil : $0 }
      ?? (NSHomeDirectory() + "/.local/state")
    return URL(fileURLWithPath: stateBase, isDirectory: true)
      .appendingPathComponent("barista/files_metadata.sqlite").path
  }

  @Published private(set) var records: [String: FileMetadataRecord] = [:]

  private let dbPath: String
  private let db: BaristaSQLite?
  private let dbQueue = DispatchQueue(label: "dev.barista.files.metadata-db", qos: .utility)
  private let stateLock = NSLock()
  private var cache: [String: FileMetadataRecord] = [:]

  init(path: String? = nil) {
    let resolvedPath = path ?? Self.defaultDatabasePath
    self.dbPath = resolvedPath

    let parentURL = URL(fileURLWithPath: resolvedPath).deletingLastPathComponent()
    try? FileManager.default.createDirectory(at: parentURL, withIntermediateDirectories: true)

    var opened: BaristaSQLite?
    var loaded: [String: FileMetadataRecord] = [:]
    do {
      let sqlite = try BaristaSQLite.openReadWrite(path: resolvedPath, create: true)
      _ = try sqlite.execute("PRAGMA journal_mode=WAL")
      _ = try sqlite.execute("PRAGMA synchronous=NORMAL")
      try Self.createTables(on: sqlite)
      loaded = try Self.loadAllRecords(from: sqlite)
      opened = sqlite
    } catch {
      DockStore.log("FileMetadataStore: \(error.localizedDescription)")
    }

    self.db = opened
    self.cache = loaded
    self.records = loaded
  }

  static func normalize(_ url: URL) -> String {
    URL(fileURLWithPath: url.standardizedFileURL.path).standardizedFileURL.path
  }

  private static func createTables(on db: BaristaSQLite) throws {
    _ = try db.execute("""
      CREATE TABLE IF NOT EXISTS file_meta (
        path TEXT PRIMARY KEY,
        starred INTEGER NOT NULL DEFAULT 0,
        note TEXT NOT NULL DEFAULT '',
        color_tag TEXT NOT NULL DEFAULT '',
        visit_count INTEGER NOT NULL DEFAULT 0,
        last_opened_at REAL NOT NULL DEFAULT 0,
        updated_at REAL NOT NULL DEFAULT 0
      )
      """)
    _ = try db.execute("CREATE INDEX IF NOT EXISTS idx_file_meta_starred ON file_meta (starred)")
    _ = try db.execute("CREATE INDEX IF NOT EXISTS idx_file_meta_last_opened ON file_meta (last_opened_at DESC)")
    _ = try db.execute("CREATE INDEX IF NOT EXISTS idx_file_meta_visit_count ON file_meta (visit_count DESC)")

    _ = try db.execute("""
      CREATE TABLE IF NOT EXISTS saved_tabs (
        position INTEGER PRIMARY KEY,
        kind TEXT NOT NULL,
        path TEXT NOT NULL DEFAULT '',
        pinned INTEGER NOT NULL DEFAULT 0,
        custom_title TEXT NOT NULL DEFAULT '',
        selected INTEGER NOT NULL DEFAULT 0
      )
      """)
  }

  private static func loadAllRecords(from db: BaristaSQLite) throws -> [String: FileMetadataRecord] {
    let rows = try db.query("""
      SELECT path, starred, note, color_tag, visit_count, last_opened_at, updated_at
      FROM file_meta
      """)
    var out: [String: FileMetadataRecord] = [:]
    out.reserveCapacity(rows.count)
    for row in rows {
      guard let rawPath = row["path"]?.stringValue, !rawPath.isEmpty else { continue }
      let path = URL(fileURLWithPath: rawPath).standardizedFileURL.path
      let record = FileMetadataRecord(
        path: path,
        starred: (row["starred"]?.intValue ?? 0) != 0,
        note: row["note"]?.stringValue ?? "",
        colorTag: row["color_tag"]?.stringValue ?? "",
        visitCount: row["visit_count"]?.intValue ?? 0,
        lastOpenedAt: row["last_opened_at"]?.doubleValue ?? 0,
        updatedAt: row["updated_at"]?.doubleValue ?? 0
      )
      out[path] = record
    }
    return out
  }

  // MARK: - Mutations

  func recordVisit(_ url: URL, now: Date = Date()) {
    let ts = now.timeIntervalSince1970
    mutate(url) { record in
      record.visitCount += 1
      record.lastOpenedAt = max(record.lastOpenedAt, ts)
      record.updatedAt = ts
    }
  }

  func toggleStar(_ url: URL) {
    let ts = Date().timeIntervalSince1970
    mutate(url) { record in
      record.starred.toggle()
      record.updatedAt = ts
    }
  }

  func setStarred(_ starred: Bool, for url: URL) {
    let ts = Date().timeIntervalSince1970
    mutate(url) { record in
      record.starred = starred
      record.updatedAt = ts
    }
  }

  func setNote(_ note: String, for url: URL) {
    let cleaned = note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : note
    let ts = Date().timeIntervalSince1970
    mutate(url) { record in
      record.note = cleaned
      record.updatedAt = ts
    }
  }

  func setColorTag(_ tag: String, for url: URL) {
    let cleaned = tag.trimmingCharacters(in: .whitespacesAndNewlines)
    let ts = Date().timeIntervalSince1970
    mutate(url) { record in
      record.colorTag = cleaned
      record.updatedAt = ts
    }
  }

  // MARK: - Reads

  func isStarred(_ url: URL) -> Bool {
    let path = Self.normalize(url)
    return stateLock.withLock { cache[path]?.starred ?? false }
  }

  func note(for url: URL) -> String {
    let path = Self.normalize(url)
    return stateLock.withLock { cache[path]?.note ?? "" }
  }

  func colorTag(for url: URL) -> String {
    let path = Self.normalize(url)
    return stateLock.withLock { cache[path]?.colorTag ?? "" }
  }

  var starredURLs: [URL] {
    let snapshot = stateLock.withLock { Array(cache.values) }
    return snapshot
      .filter(\.starred)
      .sorted { lhs, rhs in
        if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
        return lhs.path < rhs.path
      }
      .map { URL(fileURLWithPath: $0.path) }
  }

  func recentURLs(limit: Int = 40) -> [URL] {
    guard limit > 0 else { return [] }
    let snapshot = stateLock.withLock { Array(cache.values) }
    return snapshot
      .filter { $0.visitCount > 0 && $0.lastOpenedAt > 0 }
      .sorted { lhs, rhs in
        if lhs.lastOpenedAt != rhs.lastOpenedAt { return lhs.lastOpenedAt > rhs.lastOpenedAt }
        if lhs.visitCount != rhs.visitCount { return lhs.visitCount > rhs.visitCount }
        return lhs.path < rhs.path
      }
      .prefix(limit)
      .map { URL(fileURLWithPath: $0.path) }
  }

  var annotatedURLs: [URL] {
    let snapshot = stateLock.withLock { Array(cache.values) }
    return snapshot
      .filter { !$0.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !$0.colorTag.isEmpty }
      .sorted { lhs, rhs in
        if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
        return lhs.path < rhs.path
      }
      .map { URL(fileURLWithPath: $0.path) }
  }

  func frecencyCandidates(limit: Int = 80, now: Date = Date()) -> [JumpCandidate] {
    guard limit > 0 else { return [] }
    let snapshot = stateLock.withLock { Array(cache.values) }
    let nowSeconds = now.timeIntervalSince1970
    let scored: [(candidate: JumpCandidate, lastOpened: Double)] = snapshot.compactMap { record in
      guard record.visitCount > 0 || record.starred else { return nil }
      let decay: Double
      if record.lastOpenedAt <= 0 {
        decay = 0.25
      } else {
        let ageSeconds = max(0, nowSeconds - record.lastOpenedAt)
        decay = 4.0 / (1.0 + ageSeconds / 86_400.0)
      }
      let score = Double(record.visitCount) * decay + (record.starred ? 50.0 : 0.0)
      return (JumpCandidate(url: URL(fileURLWithPath: record.path), weight: score), record.lastOpenedAt)
    }
    return scored
      .sorted { lhs, rhs in
        if lhs.candidate.weight != rhs.candidate.weight { return lhs.candidate.weight > rhs.candidate.weight }
        if lhs.lastOpened != rhs.lastOpened { return lhs.lastOpened > rhs.lastOpened }
        return lhs.candidate.url.path < rhs.candidate.url.path
      }
      .prefix(limit)
      .map(\.candidate)
  }

  // MARK: - Saved Tabs

  func saveTabs(_ tabs: [SavedTabRecord]) {
    dbQueue.async { [weak self] in
      guard let self, let db = self.db else { return }
      do {
        _ = try db.execute("BEGIN IMMEDIATE")
        do {
          _ = try db.execute("DELETE FROM saved_tabs")
          for (position, tab) in tabs.enumerated() {
            _ = try db.execute(
              """
              INSERT INTO saved_tabs (position, kind, path, pinned, custom_title, selected)
              VALUES (?, ?, ?, ?, ?, ?)
              """,
              bindings: [
                .int(Int64(position)),
                .text(tab.kind),
                .text(tab.path),
                .int(tab.pinned ? 1 : 0),
                .text(tab.customTitle),
                .int(tab.selected ? 1 : 0),
              ]
            )
          }
          _ = try db.execute("COMMIT")
        } catch {
          _ = try? db.execute("ROLLBACK")
          throw error
        }
      } catch {
        DockStore.log("FileMetadataStore.saveTabs: \(error.localizedDescription)")
      }
    }
  }

  func loadSavedTabs() -> [SavedTabRecord] {
    dbQueue.sync {
      guard let db else { return [] }
      do {
        let rows = try db.query("""
          SELECT kind, path, pinned, custom_title, selected
          FROM saved_tabs
          ORDER BY position ASC
          """)
        return rows.compactMap { row in
          guard let kind = row["kind"]?.stringValue else { return nil }
          return SavedTabRecord(
            kind: kind,
            path: row["path"]?.stringValue ?? "",
            pinned: (row["pinned"]?.intValue ?? 0) != 0,
            customTitle: row["custom_title"]?.stringValue ?? "",
            selected: (row["selected"]?.intValue ?? 0) != 0
          )
        }
      } catch {
        DockStore.log("FileMetadataStore.loadSavedTabs: \(error.localizedDescription)")
        return []
      }
    }
  }

  func flush() {
    dbQueue.sync {}
  }

  func flushForTests() {
    flush()
  }

  // MARK: - Persistence Helpers

  private func mutate(_ url: URL, _ edit: (inout FileMetadataRecord) -> Void) {
    let path = Self.normalize(url)
    let result: (record: FileMetadataRecord?, snapshot: [String: FileMetadataRecord]) = stateLock.withLock {
      var record = cache[path] ?? FileMetadataRecord(
        path: path,
        starred: false,
        note: "",
        colorTag: "",
        visitCount: 0,
        lastOpenedAt: 0,
        updatedAt: 0
      )
      edit(&record)
      let isEmpty = !record.starred && record.note.isEmpty && record.colorTag.isEmpty && record.visitCount == 0
      if isEmpty {
        cache.removeValue(forKey: path)
        return (nil, cache)
      } else {
        cache[path] = record
        return (record, cache)
      }
    }

    if Thread.isMainThread {
      self.records = result.snapshot
    } else {
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        self.records = self.stateLock.withLock { self.cache }
      }
    }

    let recordToPersist = result.record
    dbQueue.async { [weak self] in
      guard let self, let db = self.db else { return }
      do {
        if let record = recordToPersist {
          _ = try db.execute(
            """
            INSERT INTO file_meta (path, starred, note, color_tag, visit_count, last_opened_at, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(path) DO UPDATE SET
              starred = excluded.starred,
              note = excluded.note,
              color_tag = excluded.color_tag,
              visit_count = excluded.visit_count,
              last_opened_at = excluded.last_opened_at,
              updated_at = excluded.updated_at
            """,
            bindings: [
              .text(record.path),
              .int(record.starred ? 1 : 0),
              .text(record.note),
              .text(record.colorTag),
              .int(Int64(record.visitCount)),
              .double(record.lastOpenedAt),
              .double(record.updatedAt),
            ]
          )
        } else {
          _ = try db.execute("DELETE FROM file_meta WHERE path = ?", bindings: [.text(path)])
        }
      } catch {
        DockStore.log("FileMetadataStore.persist: \(error.localizedDescription)")
      }
    }
  }
}
