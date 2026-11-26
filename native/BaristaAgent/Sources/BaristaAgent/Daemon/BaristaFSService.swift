import BaristaCore
import Foundation
import UniformTypeIdentifiers

public struct BaristaFSConfig: Sendable {
  public var home: String
  public var baristaRoot: String
  public var shownFile: URL
  public var explicitRoots: [FSRoot]?
  public var readOnlySources: Set<String>

  public init(
    home: String,
    baristaRoot: String,
    shownFile: URL,
    explicitRoots: [FSRoot]? = nil,
    readOnlySources: Set<String> = ["readonly"]
  ) {
    self.home = home
    self.baristaRoot = baristaRoot
    self.shownFile = shownFile
    self.explicitRoots = explicitRoots
    self.readOnlySources = readOnlySources
  }

  public static func fromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment) -> BaristaFSConfig {
    let fm = FileManager.default
    let home = (env["BARISTA_AGENTS_HOME"].flatMap { $0.isEmpty ? nil : $0 })
      ?? fm.homeDirectoryForCurrentUser.path
    let baristaRoot = (env["BARISTA_ROOT"].flatMap { $0.isEmpty ? nil : $0 })
      ?? "\(home)/src/lab/barista"
    let shownPath = (env["BARISTA_SHOWN_FILE"].flatMap { $0.isEmpty ? nil : $0 })
      ?? "\(home)/.local/state/barista/shown.json"
    return BaristaFSConfig(
      home: home,
      baristaRoot: baristaRoot,
      shownFile: URL(fileURLWithPath: (shownPath as NSString).expandingTildeInPath)
    )
  }
}

public enum BaristaFSError: Error, LocalizedError {
  case notFound(String)
  case forbidden(String)
  case invalidInput(String)
  case conflict(String)

  public var errorDescription: String? {
    switch self {
    case .notFound(let m): return m
    case .forbidden(let m): return m
    case .invalidInput(let m): return m
    case .conflict(let m): return m
    }
  }
}

public final class BaristaFSService {
  public let config: BaristaFSConfig
  public var onMutation: (@Sendable (String, String?) -> Void)?
  private let fm = FileManager.default

  public init(config: BaristaFSConfig = .fromEnvironment()) {
    self.config = config
  }

  public func roots() -> [FSRoot] {
    if let explicit = config.explicitRoots {
      return explicit.compactMap { item -> FSRoot? in
        let resolved = resolvePathString(item.path)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: resolved, isDirectory: &isDir), isDir.boolValue else { return nil }
        return FSRoot(name: item.name, path: resolved, icon: item.icon, source: item.source)
      }
    }

    var result: [FSRoot] = []
    var seen: Set<String> = []

    func appendRoot(name: String, path: String, icon: String, source: String) {
      let resolved = resolvePathString(path)
      guard !seen.contains(resolved) else { return }
      var isDir: ObjCBool = false
      guard fm.fileExists(atPath: resolved, isDirectory: &isDir), isDir.boolValue else { return }
      seen.insert(resolved)
      result.append(FSRoot(name: name, path: resolved, icon: icon, source: source))
    }

    appendRoot(name: "src", path: "\(config.home)/src", icon: "chevron.left.forwardslash.chevron.right", source: "default")
    appendRoot(name: "Context", path: "\(config.home)/.context", icon: "brain.head.profile", source: "default")
    appendRoot(name: "Downloads", path: "\(config.home)/Downloads", icon: "arrow.down.circle", source: "default")
    appendRoot(name: "Barista State", path: "\(config.home)/.local/state/barista", icon: "tray.full", source: "default")

    let dockFile = "\(config.home)/.config/barista/dock.json"
    if let data = try? Data(contentsOf: URL(fileURLWithPath: dockFile)),
       let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
       let items = obj["items"] as? [[String: Any]] {
      for item in items {
        guard let rawPath = item["path"] as? String else { continue }
        let expanded = (rawPath as NSString).expandingTildeInPath
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: expanded, isDirectory: &isDir), isDir.boolValue else { continue }
        let label = (item["label"] as? String) ?? URL(fileURLWithPath: expanded).lastPathComponent
        appendRoot(name: label, path: expanded, icon: "folder", source: "dock")
      }
    }

    return result
  }

  public func resolveConfinedPath(_ rawPath: String, requireWritable: Bool = false) throws -> URL {
    let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      throw BaristaFSError.invalidInput("Path cannot be empty")
    }
    let expanded = (trimmed as NSString).expandingTildeInPath
    let candidate = resolveSymlinkAware(URL(fileURLWithPath: expanded))
    let candidatePath = candidate.path

    let allowed = roots()
    for root in allowed {
      if requireWritable && config.readOnlySources.contains(root.source) { continue }
      let rootPath = root.path
      if candidatePath == rootPath || candidatePath.hasPrefix(rootPath.hasSuffix("/") ? rootPath : rootPath + "/") {
        return candidate
      }
    }

    if !requireWritable {
      let shownPaths = Set(ShownItems.load(config.shownFile).map { resolvePathString($0.path) })
      if shownPaths.contains(candidatePath) {
        return candidate
      }
    }

    throw BaristaFSError.forbidden("Path is outside allowed roots: \(trimmed)")
  }

  public func list(
    path rawPath: String? = nil,
    hidden: Bool = false,
    sort: String = "name",
    kind: String = "all"
  ) throws -> FSListResponse {
    let currentRoots = roots()
    let targetURL: URL
    if let rawPath, !rawPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      targetURL = try resolveConfinedPath(rawPath, requireWritable: false)
    } else if let first = currentRoots.first {
      targetURL = URL(fileURLWithPath: first.path)
    } else {
      throw BaristaFSError.notFound("No accessible roots")
    }

    var isDir: ObjCBool = false
    guard fm.fileExists(atPath: targetURL.path, isDirectory: &isDir) else {
      throw BaristaFSError.notFound("Directory not found: \(targetURL.path)")
    }
    guard isDir.boolValue else {
      throw BaristaFSError.invalidInput("Not a directory: \(targetURL.path)")
    }

    let keys: [URLResourceKey] = [
      .isDirectoryKey,
      .fileSizeKey,
      .contentModificationDateKey,
      .isHiddenKey,
    ]
    let children = try fm.contentsOfDirectory(
      at: targetURL,
      includingPropertiesForKeys: keys,
      options: hidden ? [] : [.skipsHiddenFiles]
    )

    var entries: [FSEntry] = []
    entries.reserveCapacity(children.count)
    for url in children {
      let entry = makeEntry(for: url)
      if kind != "all" && !kind.isEmpty {
        if entry.isDir {
          if kind != "folder" { continue }
        } else if entry.kind != kind {
          continue
        }
      }
      entries.append(entry)
    }

    entries.sort { (lhs: FSEntry, rhs: FSEntry) -> Bool in
      if lhs.isDir != rhs.isDir {
        return lhs.isDir && !rhs.isDir
      }
      switch sort {
      case "modified", "date":
        return lhs.modified > rhs.modified
      case "size":
        return lhs.size > rhs.size
      case "kind":
        if lhs.kind != rhs.kind { return lhs.kind < rhs.kind }
        return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
      default:
        return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
      }
    }

    let breadcrumbs = buildBreadcrumbs(for: targetURL.path, roots: currentRoots)
    let matchedRoot = matchingRoot(for: targetURL.path, roots: currentRoots)
    let parentPath: String
    if let matchedRoot, targetURL.path == matchedRoot.path {
      parentPath = matchedRoot.path
    } else {
      parentPath = targetURL.deletingLastPathComponent().path
    }

    return FSListResponse(
      ok: true,
      path: targetURL.path,
      parent: parentPath,
      breadcrumbs: breadcrumbs,
      truncated: false,
      entries: entries
    )
  }

  public func search(query rawQuery: String, rootPath: String? = nil, limit: Int = 80) throws -> FSSearchResponse {
    let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !query.isEmpty else {
      return FSSearchResponse(ok: true, query: "", entries: [], timedOut: false)
    }

    let searchRoots: [URL]
    if let rootPath, !rootPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      let resolved = try resolveConfinedPath(rootPath, requireWritable: false)
      searchRoots = [resolved]
    } else {
      searchRoots = roots().map { URL(fileURLWithPath: $0.path) }
    }

    let deadline = Date().addingTimeInterval(1.5)
    let skipDirs: Set<String> = [".git", "node_modules", ".build", "DerivedData", "__pycache__", ".venv", "agy-sdk-venv"]
    var hits: [FSEntry] = []
    var timedOut = false

    for root in searchRoots {
      var queue: [URL] = [root]
      var queueIndex = 0
      while queueIndex < queue.count {
        if Date() >= deadline {
          timedOut = true
          break
        }
        if hits.count >= limit {
          break
        }
        let dir = queue[queueIndex]
        queueIndex += 1
        guard let items = try? fm.contentsOfDirectory(
          at: dir,
          includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
          options: [.skipsHiddenFiles]
        ) else { continue }
        for item in items {
          let name = item.lastPathComponent
          let vals = try? item.resourceValues(forKeys: [.isDirectoryKey])
          let isDir = vals?.isDirectory == true
          if isDir && skipDirs.contains(name) { continue }
          if name.lowercased().contains(query) {
            hits.append(makeEntry(for: item))
            if hits.count >= limit { break }
          }
          if isDir {
            queue.append(item)
          }
        }
      }
      if timedOut || hits.count >= limit { break }
    }

    return FSSearchResponse(ok: true, query: rawQuery, entries: hits, timedOut: timedOut)
  }

  public func saveUpload(
    directoryPath: String,
    filename rawFilename: String,
    data: Data,
    overwrite: Bool = false
  ) throws -> FSUploadResponse {
    let dirURL = try resolveConfinedPath(directoryPath, requireWritable: true)
    var isDir: ObjCBool = false
    guard fm.fileExists(atPath: dirURL.path, isDirectory: &isDir), isDir.boolValue else {
      throw BaristaFSError.notFound("Target directory not found: \(directoryPath)")
    }

    let cleanName = try sanitizeSingleComponent(rawFilename)
    var destURL = dirURL.appendingPathComponent(cleanName)
    if !overwrite && fm.fileExists(atPath: destURL.path) {
      let ext = destURL.pathExtension
      let stem = destURL.deletingPathExtension().lastPathComponent
      for idx in 1...999 {
        let candidateName = ext.isEmpty ? "\(stem)-\(idx)" : "\(stem)-\(idx).\(ext)"
        let candidate = dirURL.appendingPathComponent(candidateName)
        if !fm.fileExists(atPath: candidate.path) {
          destURL = candidate
          break
        }
      }
    }

    try data.write(to: destURL, options: .atomic)
    onMutation?("fs_changed", destURL.path)
    return FSUploadResponse(ok: true, path: destURL.path, name: destURL.lastPathComponent, size: data.count)
  }

  public func mkdir(parentPath: String, name rawName: String) throws -> FSEntry {
    let parentURL = try resolveConfinedPath(parentPath, requireWritable: true)
    let clean = try sanitizeSingleComponent(rawName)
    let targetURL = parentURL.appendingPathComponent(clean)
    if fm.fileExists(atPath: targetURL.path) {
      throw BaristaFSError.conflict("Already exists: \(clean)")
    }
    try fm.createDirectory(at: targetURL, withIntermediateDirectories: false)
    onMutation?("fs_changed", targetURL.path)
    return makeEntry(for: targetURL)
  }

  public func rename(path rawPath: String, newName rawNewName: String) throws -> FSEntry {
    let srcURL = try resolveConfinedPath(rawPath, requireWritable: true)
    if roots().contains(where: { $0.path == srcURL.path }) {
      throw BaristaFSError.forbidden("Cannot rename a root directory")
    }
    guard fm.fileExists(atPath: srcURL.path) else {
      throw BaristaFSError.notFound("Source not found: \(rawPath)")
    }
    let clean = try sanitizeSingleComponent(rawNewName)
    let dstURL = srcURL.deletingLastPathComponent().appendingPathComponent(clean)
    if fm.fileExists(atPath: dstURL.path) {
      throw BaristaFSError.conflict("Destination already exists: \(clean)")
    }
    try fm.moveItem(at: srcURL, to: dstURL)
    onMutation?("fs_changed", dstURL.path)
    return makeEntry(for: dstURL)
  }

  public func trash(path rawPath: String) throws {
    let targetURL = try resolveConfinedPath(rawPath, requireWritable: true)
    if roots().contains(where: { $0.path == targetURL.path }) {
      throw BaristaFSError.forbidden("Cannot trash a root directory")
    }
    guard fm.fileExists(atPath: targetURL.path) else {
      throw BaristaFSError.notFound("Item not found: \(rawPath)")
    }
    do {
      try fm.trashItem(at: targetURL, resultingItemURL: nil)
    } catch {
      let trashDir = URL(fileURLWithPath: config.home).appendingPathComponent(".Trash")
      try fm.createDirectory(at: trashDir, withIntermediateDirectories: true)
      let fallbackDst = trashDir.appendingPathComponent("\(Int(Date().timeIntervalSince1970))-\(targetURL.lastPathComponent)")
      try fm.moveItem(at: targetURL, to: fallbackDst)
    }
    onMutation?("fs_changed", targetURL.path)
  }

  public func showOnMac(path rawPath: String, note: String?, from: String?, openViewer: Bool = false) throws -> ShownEntry {
    let targetURL = try resolveConfinedPath(rawPath, requireWritable: false)
    guard fm.fileExists(atPath: targetURL.path) else {
      throw BaristaFSError.notFound("File not found: \(rawPath)")
    }
    let item = try ShownItems.record(path: targetURL.path, note: note, from: from, file: config.shownFile)
    if openViewer {
      let proc = Process()
      proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
      proc.arguments = [targetURL.path]
      try? proc.run()
    }
    onMutation?("shown_updated", targetURL.path)
    return ShownEntry(
      id: item.id,
      path: item.path,
      name: URL(fileURLWithPath: item.path).lastPathComponent,
      note: item.note,
      from: item.from,
      time: item.time.map { Self.isoFormatter.string(from: $0) } ?? ""
    )
  }

  public func dismissShown(id: String) {
    let store = ShownItems(url: config.shownFile)
    store.remove(id)
    onMutation?("shown_updated", nil)
  }

  public func shownList() -> [ShownEntry] {
    ShownItems.load(config.shownFile).map { item in
      ShownEntry(
        id: item.id,
        path: item.path,
        name: URL(fileURLWithPath: item.path).lastPathComponent,
        note: item.note,
        from: item.from,
        time: item.time.map { Self.isoFormatter.string(from: $0) } ?? ""
      )
    }
  }

  public static func mimeType(for url: URL) -> String {
    let ext = url.pathExtension.lowercased()
    if ext == "md" || ext == "markdown" { return "text/markdown; charset=utf-8" }
    if ext == "json" || ext == "jsonl" { return "application/json; charset=utf-8" }
    if ext == "swift" || ext == "py" || ext == "ts" || ext == "js" || ext == "lua" || ext == "sh" || ext == "yml" || ext == "yaml" || ext == "txt" || ext == "log" {
      return "text/plain; charset=utf-8"
    }
    if let ut = UTType(filenameExtension: ext), let mime = ut.preferredMIMEType {
      return mime
    }
    return "application/octet-stream"
  }

  // MARK: - Helpers

  private func sanitizeSingleComponent(_ raw: String) throws -> String {
    let stripped = raw.replacingOccurrences(of: "\0", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    let name = URL(fileURLWithPath: stripped).lastPathComponent
    guard !name.isEmpty, name != ".", name != "..", !stripped.contains("/") else {
      throw BaristaFSError.invalidInput("Invalid file or folder name: \(raw)")
    }
    return name
  }

  private func resolvePathString(_ raw: String) -> String {
    let expanded = (raw as NSString).expandingTildeInPath
    return resolveSymlinkAware(URL(fileURLWithPath: expanded)).path
  }

  private func resolveSymlinkAware(_ url: URL) -> URL {
    let std = url.standardizedFileURL
    if fm.fileExists(atPath: std.path) {
      return std.resolvingSymlinksInPath().standardizedFileURL
    }
    var tail: [String] = []
    var cursor = std
    while !fm.fileExists(atPath: cursor.path) && cursor.path != "/" {
      tail.insert(cursor.lastPathComponent, at: 0)
      cursor = cursor.deletingLastPathComponent()
    }
    var resolved = cursor.resolvingSymlinksInPath().standardizedFileURL
    for comp in tail {
      resolved.appendPathComponent(comp)
    }
    return resolved.standardizedFileURL
  }

  private func makeEntry(for url: URL) -> FSEntry {
    let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .isHiddenKey])
    let isDir = vals?.isDirectory == true
    let size = isDir ? 0 : Int64(vals?.fileSize ?? 0)
    let mod = vals?.contentModificationDate ?? Date.distantPast
    let kind = classifyKind(url: url, isDirectory: isDir)
    let hidden = vals?.isHidden == true || url.lastPathComponent.hasPrefix(".")
    return FSEntry(
      name: url.lastPathComponent,
      path: url.path,
      isDir: isDir,
      size: size,
      modified: Self.isoFormatter.string(from: mod),
      kind: kind,
      ext: url.pathExtension.lowercased(),
      isHidden: hidden
    )
  }

  private func classifyKind(url: URL, isDirectory: Bool) -> String {
    if isDirectory { return "folder" }
    let ext = url.pathExtension.lowercased()
    switch ext {
    case "png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "bmp", "svg", "ico":
      return "images"
    case "mp4", "mov", "m4v", "webm", "mkv", "avi":
      return "video"
    case "mp3", "m4a", "wav", "aac", "flac", "ogg":
      return "audio"
    case "md", "markdown", "pdf", "txt", "rtf", "org", "doc", "docx":
      return "docs"
    case "zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "dmg":
      return "archive"
    case "swift", "py", "js", "ts", "tsx", "jsx", "lua", "sh", "zsh", "bash", "c", "cpp", "h", "hpp", "rs", "go", "json", "yaml", "yml", "toml", "xml", "html", "css", "sql", "asm":
      return "code"
    default:
      return "other"
    }
  }

  private func matchingRoot(for path: String, roots: [FSRoot]) -> FSRoot? {
    roots
      .filter { path == $0.path || path.hasPrefix($0.path + "/") }
      .max { $0.path.count < $1.path.count }
  }

  private func buildBreadcrumbs(for path: String, roots: [FSRoot]) -> [FSBreadcrumb] {
    guard let root = matchingRoot(for: path, roots: roots) else {
      return [FSBreadcrumb(name: URL(fileURLWithPath: path).lastPathComponent, path: path)]
    }
    var crumbs = [FSBreadcrumb(name: root.name, path: root.path)]
    if path == root.path { return crumbs }
    let rel = String(path.dropFirst(root.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    var acc = root.path
    for part in rel.split(separator: "/") {
      acc += "/" + part
      crumbs.append(FSBreadcrumb(name: String(part), path: acc))
    }
    return crumbs
  }

  private static let isoFormatter: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    return f
  }()
}
