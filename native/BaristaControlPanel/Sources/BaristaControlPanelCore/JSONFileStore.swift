import Foundation

/// One edit to a JSON file: a member set or removed by key path, or the whole document.
public enum JSONPatch: Equatable {
  case set(path: [String], value: JSONValue?)
  case replaceRoot(JSONValue)

  var path: [String]? {
    if case let .set(path, _) = self { return path }
    return nil
  }
}

public enum JSONFileError: Error, CustomStringConvertible {
  case unreadable(URL, JSONParseError)
  case notAnObject(URL)
  case noBackup

  public var description: String {
    switch self {
    case let .unreadable(url, error): return "\(url.lastPathComponent) is not valid JSON: \(error)"
    case let .notAnObject(url): return "\(url.lastPathComponent) does not hold a JSON object"
    case .noBackup: return "No backup from this session to revert to"
    }
  }
}

/// Reads and writes one JSON file without losing anything the panel does
/// not edit: members keep their order, numbers keep their literal text, and
/// the writer's formatting is kept.
///
/// A save rereads the file and applies only the panel's patches, so writes
/// that other tools made since the panel read it survive. The first save of
/// a session copies the file to a timestamped backup; later saves in the
/// same session do not, so Revert returns to the file as the session found it.
public final class JSONFileStore {
  public let url: URL
  public let backupDirectory: URL
  public var maxBackups = 20

  public private(set) var sessionBackupURL: URL?
  public private(set) var style = JSONStyle.standard

  public init(url: URL, backupDirectory: URL) {
    self.url = url
    self.backupDirectory = backupDirectory
  }

  /// Writes go to the symlink's target so a linked file stays linked.
  public var resolvedURL: URL { url.resolvingSymlinksInPath() }

  public var exists: Bool { FileManager.default.fileExists(atPath: resolvedURL.path) }

  public func modificationDate() -> Date? {
    (try? FileManager.default.attributesOfItem(atPath: resolvedURL.path))?[.modificationDate] as? Date
  }

  /// The document on disk, or an empty object when the file does not exist yet.
  public func read() throws -> JSONValue {
    guard let data = try? Data(contentsOf: resolvedURL) else { return .emptyObject }
    let parsed: (value: JSONValue, style: JSONStyle)
    do {
      parsed = try JSONParser.parse(data)
    } catch let error as JSONParseError {
      throw JSONFileError.unreadable(url, error)
    }
    guard case .object = parsed.value else { throw JSONFileError.notAnObject(url) }
    style = parsed.style
    return parsed.value
  }

  /// Rereads the file, applies `patches` in order, and writes the result when
  /// it differs. Returns the document now on disk and whether it was written.
  @discardableResult
  public func apply(_ patches: [JSONPatch]) throws -> (root: JSONValue, wrote: Bool) {
    let original = try read()
    var root = original
    for patch in patches {
      switch patch {
      case let .set(path, value): try root.set(value, at: path)
      case let .replaceRoot(value): root = value
      }
    }
    guard root != original else { return (root, false) }
    try write(root)
    return (root, true)
  }

  /// Writes `root` in the file's style, atomically, after the session's backup.
  public func write(_ root: JSONValue) throws {
    let target = resolvedURL
    try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    try backupIfNeeded()
    try JSONSerializer.data(root, style: style).write(to: target, options: .atomic)
  }

  /// Puts the file back the way the session's first save found it.
  public func restoreSessionBackup() throws {
    guard let backup = sessionBackupURL else { throw JSONFileError.noBackup }
    let data = try Data(contentsOf: backup)
    try data.write(to: resolvedURL, options: .atomic)
  }

  /// Forgets the session backup (it stays on disk), so the next save starts a new session.
  public func startNewSession() {
    sessionBackupURL = nil
  }

  private func backupIfNeeded() throws {
    guard sessionBackupURL == nil, exists else { return }
    let fm = FileManager.default
    try fm.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    let stamp = formatter.string(from: Date())
    let name = url.lastPathComponent
    var destination = backupDirectory.appendingPathComponent("\(name).\(stamp).bak")
    var counter = 2
    while fm.fileExists(atPath: destination.path) {
      destination = backupDirectory.appendingPathComponent("\(name).\(stamp)-\(counter).bak")
      counter += 1
    }
    try fm.copyItem(at: resolvedURL, to: destination)
    sessionBackupURL = destination
    pruneBackups(named: name)
  }

  /// Keeps the newest `maxBackups` backups of this file.
  private func pruneBackups(named name: String) {
    let fm = FileManager.default
    guard let files = try? fm.contentsOfDirectory(at: backupDirectory, includingPropertiesForKeys: nil) else { return }
    let backups = files
      .filter { $0.lastPathComponent.hasPrefix(name + ".") && $0.pathExtension == "bak" }
      .sorted { $0.lastPathComponent > $1.lastPathComponent }
    for stale in backups.dropFirst(maxBackups) where stale != sessionBackupURL {
      try? fm.removeItem(at: stale)
    }
  }

  public func backups() -> [URL] {
    let name = url.lastPathComponent
    let files = (try? FileManager.default.contentsOfDirectory(at: backupDirectory, includingPropertiesForKeys: nil)) ?? []
    return files
      .filter { $0.lastPathComponent.hasPrefix(name + ".") && $0.pathExtension == "bak" }
      .sorted { $0.lastPathComponent > $1.lastPathComponent }
  }
}
