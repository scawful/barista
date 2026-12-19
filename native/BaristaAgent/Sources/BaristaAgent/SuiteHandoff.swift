import AppKit
import AVFoundation
import Foundation
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Suite App Handoffs (Crate, Prism, Kino)

enum SuiteHandoff {
  static var isRunningTests: Bool { NSClassFromString("XCTestCase") != nil }

  static let crateBundleID = "dev.scawful.crate"
  static let prismBundleID = "dev.scawful.prism"
  static let kinoBundleID = "dev.scawful.kino"
  static let hubBundleID = "dev.barista.files"

  static var crateAppURL: URL? {
    guard !isRunningTests else { return nil }
    let fm = FileManager.default
    let home = fm.homeDirectoryForCurrentUser
    for cand in [
      home.appendingPathComponent("Applications/Crate.app"),
      URL(fileURLWithPath: "/Applications/Crate.app"),
    ] where fm.fileExists(atPath: cand.path) {
      return cand
    }
    return NSWorkspace.shared.urlForApplication(withBundleIdentifier: crateBundleID)
  }

  static var prismAppURL: URL? {
    guard !isRunningTests else { return nil }
    let fm = FileManager.default
    let home = fm.homeDirectoryForCurrentUser
    for cand in [
      home.appendingPathComponent("Applications/Prism.app"),
      URL(fileURLWithPath: "/Applications/Prism.app"),
      home.appendingPathComponent("Applications/Barista View.app"),
      URL(fileURLWithPath: "/Applications/Barista View.app"),
    ] where fm.fileExists(atPath: cand.path) {
      return cand
    }
    return NSWorkspace.shared.urlForApplication(withBundleIdentifier: prismBundleID)
      ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "dev.barista.view")
  }

  static var kinoAppURL: URL? {
    guard !isRunningTests else { return nil }
    let fm = FileManager.default
    let home = fm.homeDirectoryForCurrentUser
    for cand in [
      home.appendingPathComponent("Applications/Kino.app"),
      URL(fileURLWithPath: "/Applications/Kino.app"),
    ] where fm.fileExists(atPath: cand.path) {
      return cand
    }
    return NSWorkspace.shared.urlForApplication(withBundleIdentifier: kinoBundleID)
  }

  static func requestURL(scheme: String, action: String, query: [(String, String?)] = []) -> URL {
    var components = URLComponents()
    components.scheme = scheme
    components.host = action
    let items = query.compactMap { name, value in value.map { URLQueryItem(name: name, value: $0) } }
    components.queryItems = items.isEmpty ? nil : items
    return components.url!
  }

  private static func writeManifest(_ urls: [URL]) -> String? {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("barista-prism-manifests", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = dir.appendingPathComponent("\(UUID().uuidString).txt")
    let payload = urls.map { $0.standardizedFileURL.path }.joined(separator: "\n") + "\n"
    do {
      try Data(payload.utf8).write(to: file, options: .atomic)
      return file.path
    } catch {
      return nil
    }
  }

  private static func launch(_ request: URL, app: URL) {
    let cfg = NSWorkspace.OpenConfiguration()
    cfg.activates = true
    NSWorkspace.shared.open([request], withApplicationAt: app, configuration: cfg) { _, error in
      if let error { DockStore.log("\(app.lastPathComponent): \(error.localizedDescription)") }
    }
  }

  @discardableResult
  static func openInCrate(_ url: URL, newWindow: Bool = false, reveal: Bool = false,
                          note: String? = nil, from: String? = nil) -> Bool {
    guard let app = crateAppURL else {
      var isDir: ObjCBool = false
      if !reveal, FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
        NSWorkspace.shared.open(url)
      } else {
        NSWorkspace.shared.activateFileViewerSelecting([url])
      }
      return false
    }
    let action: String
    if note != nil || from != nil {
      action = "show"
    } else if reveal {
      action = "reveal"
    } else {
      action = "browse"
    }
    let req = requestURL(scheme: "crate", action: action, query: [
      ("path", url.standardizedFileURL.path),
      ("new", newWindow ? "1" : nil),
      ("note", note),
      ("from", from),
    ])
    launch(req, app: app)
    return true
  }

  static func launchCrate() {
    if let app = crateAppURL {
      let cfg = NSWorkspace.OpenConfiguration()
      cfg.activates = true
      NSWorkspace.shared.openApplication(at: app, configuration: cfg)
    } else {
      NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser)
    }
  }

  @discardableResult
  static func openInPrism(_ urls: [URL]) -> Bool {
    let readable = urls.map(\.standardizedFileURL).filter { ViewerKind.readable($0) != nil }
    guard !readable.isEmpty else { return false }
    guard let app = prismAppURL else {
      readable.forEach { NSWorkspace.shared.open($0) }
      return false
    }
    if readable.count == 1 {
      launch(requestURL(scheme: "prism", action: "open", query: [("path", readable[0].path)]), app: app)
      return true
    }
    guard let manifest = writeManifest(readable) else { return false }
    launch(requestURL(scheme: "prism", action: "open", query: [("manifest", manifest)]), app: app)
    return true
  }

  @discardableResult
  static func openGalleryInPrism(_ folder: URL, focus: URL? = nil) -> Bool {
    guard let app = prismAppURL else { return false }
    launch(requestURL(scheme: "prism", action: "gallery", query: [
      ("path", folder.standardizedFileURL.path),
      ("focus", focus?.standardizedFileURL.path),
    ]), app: app)
    return true
  }

  @discardableResult
  static func openCollectionInPrism(_ name: String) -> Bool {
    guard let app = prismAppURL else { return false }
    launch(requestURL(scheme: "prism", action: "collection", query: [("name", name)]), app: app)
    return true
  }

  @discardableResult
  static func openEnhanceInPrism(_ file: URL) -> Bool {
    guard let app = prismAppURL else { return false }
    launch(requestURL(scheme: "prism", action: "enhance", query: [("path", file.standardizedFileURL.path)]), app: app)
    return true
  }

  static func launchPrism() {
    if let app = prismAppURL {
      let cfg = NSWorkspace.OpenConfiguration()
      cfg.activates = true
      NSWorkspace.shared.openApplication(at: app, configuration: cfg)
    }
  }

  static func openInKino(_ urls: [URL] = []) {
    guard let app = kinoAppURL else { return }
    let valid = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
    let cfg = NSWorkspace.OpenConfiguration()
    cfg.activates = true
    if valid.isEmpty {
      NSWorkspace.shared.openApplication(at: app, configuration: cfg)
    } else {
      NSWorkspace.shared.open(valid, withApplicationAt: app, configuration: cfg)
    }
  }
}

enum KinoHandoff {
  static func open(_ urls: [URL] = []) { SuiteHandoff.openInKino(urls) }
}

// MARK: - ViewerKind Classification (for Popover, Links & Handoffs)

enum ViewerKind: Equatable {
  case markdown, image, video

  var isMedia: Bool { self != .markdown }

  private static let playable = Set(AVURLAsset.audiovisualTypes().map(\.rawValue))
  private static let imageExts: Set<String> = [
    "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "avif",
    "tiff", "tif", "bmp", "ico", "icns", "svg", "jxl", "psd", "tga",
  ]
  private static let videoExts: Set<String> = [
    "mp4", "mov", "m4v", "mkv", "webm", "avi", "flv", "wmv",
    "ts", "m2ts", "mts", "ogv", "mpg", "mpeg", "mxf", "3gp",
  ]

  static func of(_ url: URL) -> ViewerKind? {
    let ext = url.pathExtension.lowercased()
    if ext == "md" || ext == "markdown" || ext == "mdown" || ext == "mkd" { return .markdown }
    if imageExts.contains(ext) { return .image }
    if videoExts.contains(ext) { return .video }
    guard let type = UTType(filenameExtension: ext) else { return nil }
    if type.conforms(to: .image) { return .image }
    if type.conforms(to: .movie) || type.conforms(to: .video) || playable.contains(type.identifier) { return .video }
    return nil
  }

  static func readable(_ url: URL) -> ViewerKind? {
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else { return nil }
    return of(url)
  }
}

// MARK: - Lightweight CLI, Editor & File Listing Helpers for Hub / Popover / AFS

enum Tool {
  private static let searchPaths = [
    "/opt/homebrew/bin",
    "/usr/local/bin",
    "/usr/bin",
    "/bin",
    NSHomeDirectory() + "/.local/bin",
  ]

  static func find(_ name: String) -> String? {
    let fm = FileManager.default
    let pathDirs = (ProcessInfo.processInfo.environment["PATH"] ?? "")
      .split(separator: ":").map(String.init)
    for dir in pathDirs + searchPaths where !dir.isEmpty {
      let full = dir.hasSuffix("/") ? dir + name : dir + "/" + name
      if fm.isExecutableFile(atPath: full) { return full }
    }
    return nil
  }

  static func output(_ executable: String, _ arguments: [String]) -> String? {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: executable)
    proc.arguments = arguments
    let pipe = Pipe()
    proc.standardOutput = pipe
    proc.standardError = FileHandle.nullDevice
    do {
      try proc.run()
    } catch {
      return nil
    }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    proc.waitUntilExit()
    guard proc.terminationStatus == 0 else { return nil }
    return String(data: data, encoding: .utf8)
  }
}

enum Editor {
  static func edit(_ url: URL) {
    if let cursor = PopoverController.editors.first(where: { $0.name == "Cursor" })?.app {
      NSWorkspace.shared.open([url], withApplicationAt: cursor, configuration: NSWorkspace.OpenConfiguration())
    } else {
      NSWorkspace.shared.open(url)
    }
  }
}

struct FileEntry: Identifiable, Hashable {
  let url: URL
  let name: String
  let isFolder: Bool
  let size: Int64?
  let modified: Date
  var id: URL { url }
}

enum FileListing {
  static func load(_ folder: URL, hidden: Bool) -> [FileEntry]? {
    let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .fileSizeKey, .contentModificationDateKey]
    let options: FileManager.DirectoryEnumerationOptions = hidden ? [] : [.skipsHiddenFiles]
    guard let urls = try? FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: keys, options: options
    ) else { return nil }
    return urls.compactMap { url -> FileEntry? in
      let vals = try? url.resourceValues(forKeys: Set(keys))
      let isDir = (vals?.isDirectory ?? false) && !(vals?.isPackage ?? false)
      return FileEntry(
        url: url.standardizedFileURL,
        name: url.lastPathComponent,
        isFolder: isDir,
        size: isDir ? nil : vals?.fileSize.map(Int64.init),
        modified: vals?.contentModificationDate ?? .distantPast
      )
    }.sorted {
      if $0.isFolder != $1.isFolder { return $0.isFolder }
      return $0.name.localizedStandardCompare($1.name) == .orderedAscending
    }
  }
}

struct FileIcon: View {
  let url: URL
  let points: CGFloat
  var modified: Date? = nil

  var body: some View {
    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
      .resizable()
      .interpolation(.high)
      .frame(width: points, height: points)
  }
}

enum PreviewContent: Equatable {
  case document([MarkdownBlock])
  case text(String, note: String?, spans: [SyntaxSpan] = [])
  case image(NSImage)
  case details
}

enum Preview {
  static let textLimit = 256 * 1024
  static let documentLimit = 200_000

  static func load(_ url: URL) -> PreviewContent {
    if ViewerKind.of(url) == .markdown {
      return .document(Markdown.parse(readUTF8(url, limit: documentLimit)))
    }
    if ViewerKind.of(url) == .image, let image = NSImage(contentsOf: url) {
      return .image(image)
    }
    guard let data = readBytes(url, limit: textLimit),
          !data.prefix(8192).contains(0),
          let text = String(data: data, encoding: .utf8), !text.isEmpty else {
      return .details
    }
    let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? data.count
    let note = size > data.count ? "Showing first \(ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))" : nil
    let spans = Syntax.of(url)?.spans(text) ?? []
    return .text(text, note: note, spans: spans)
  }

  private static func readBytes(_ url: URL, limit: Int) -> Data? {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? handle.close() }
    return try? handle.read(upToCount: limit)
  }

  private static func readUTF8(_ url: URL, limit: Int) -> String {
    guard let data = readBytes(url, limit: limit) else { return "" }
    return String(data: data, encoding: .utf8) ?? ""
  }
}

// MARK: - Lightweight File Operations & Modal Prompt for Dock Stack Popovers

enum FileOperations {
  static func makeFolder(in folder: URL, named rawName: String) throws -> URL {
    let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
    let base = trimmed.isEmpty ? "untitled folder" : trimmed
    let target = uniqueURL(in: folder, name: base)
    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
    return target
  }

  static func duplicate(_ url: URL) throws -> URL {
    let ext = url.pathExtension
    let stem = ext.isEmpty ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
    let copyName = ext.isEmpty ? "\(stem) copy" : "\(stem) copy.\(ext)"
    let target = uniqueURL(in: url.deletingLastPathComponent(), name: copyName)
    try FileManager.default.copyItem(at: url, to: target)
    return target
  }

  static func place(_ url: URL, in folder: URL, move: Bool) throws -> URL {
    let target = uniqueURL(in: folder, name: url.lastPathComponent)
    if move {
      try FileManager.default.moveItem(at: url, to: target)
    } else {
      try FileManager.default.copyItem(at: url, to: target)
    }
    return target
  }

  static func downloadICloud(_ urls: [URL]) throws {
    for url in urls {
      try FileManager.default.startDownloadingUbiquitousItem(at: url)
    }
  }

  private static func uniqueURL(in folder: URL, name: String) -> URL {
    let fm = FileManager.default
    var candidate = folder.appendingPathComponent(name)
    if !fm.fileExists(atPath: candidate.path) { return candidate }
    let ext = candidate.pathExtension
    let stem = ext.isEmpty ? name : (name as NSString).deletingPathExtension
    for n in 2...999 {
      let next = ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"
      candidate = folder.appendingPathComponent(next)
      if !fm.fileExists(atPath: candidate.path) { return candidate }
    }
    return folder.appendingPathComponent("\(stem)-\(UUID().uuidString.prefix(6))")
  }
}

enum CollectionPrompt {
  static func name(_ title: String, value: String) -> String? {
    let alert = NSAlert()
    alert.messageText = title
    alert.addButton(withTitle: "OK")
    alert.addButton(withTitle: "Cancel")
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
    field.stringValue = value
    alert.accessoryView = field
    alert.window.initialFirstResponder = field
    guard alert.runModal() == .alertFirstButtonReturn else { return nil }
    let trimmed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }
}

// MARK: - Shared Window / Pane Helpers & AFS Task Status Updates

enum OverlayScrollers {
  static func install() {
    guard let method = class_getClassMethod(NSScroller.self, #selector(getter: NSScroller.preferredScrollerStyle))
    else { return }
    let overlay: @convention(block) (AnyObject) -> Int = { _ in NSScroller.Style.overlay.rawValue }
    method_setImplementation(method, imp_implementationWithBlock(overlay))
  }
}

struct PaneHandle: View {
  @Binding var width: Double
  let range: ClosedRange<Double>
  let direction: Double
  @ObservedObject private var sidebarPrefs = SidebarPreferences.shared
  @State private var start: Double?
  @State private var hovering = false

  var body: some View {
    let active = hovering || start != nil
    let accent = sidebarPrefs.resolvedTheme.accent
    Rectangle()
      .fill(active ? accent.opacity(0.9) : Color(nsColor: .separatorColor))
      .frame(width: active ? 2 : 1)
      .shadow(color: active ? accent.opacity(0.45) : .clear, radius: 3)
      .overlay {
        Color.clear.frame(width: 8).contentShape(Rectangle())
          .onHover { inside in
            hovering = inside
            if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
          }
          .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { drag in
              let base = start ?? width
              start = base
              width = min(max(base + direction * drag.translation.width, range.lowerBound), range.upperBound)
              NSCursor.resizeLeftRight.set()
            }
            .onEnded { _ in start = nil })
      }
  }
}

struct WindowDragArea: NSViewRepresentable {
  func makeNSView(context: Context) -> NSView { DragView() }
  func updateNSView(_ nsView: NSView, context: Context) {}

  private final class DragView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func mouseDown(with event: NSEvent) {
      window?.performDrag(with: event)
    }
  }
}

enum AFSContext {
  static let statuses = ["pending", "in_progress", "done", "failed"]

  static func taskID(_ url: URL, _ object: [String: Any]) -> String? {
    guard let id = object["id"] as? String, url.lastPathComponent == "task-\(id).json",
          id.range(of: #"^[A-Za-z0-9][A-Za-z0-9_-]{0,127}$"#, options: .regularExpression) != nil
    else { return nil }
    return id
  }
}

enum AFSActions {
  enum Failure: LocalizedError, Equatable {
    case status(String)
    case notATask(String)

    var errorDescription: String? {
      switch self {
      case .status(let status): return "AFS tasks can't be “\(status)”."
      case .notATask(let name): return "“\(name)” isn't an AFS task file."
      }
    }
  }

  static func setStatus(_ item: URL, to status: String, now: Date = Date()) throws {
    guard AFSContext.statuses.contains(status) else { throw Failure.status(status) }
    let data = try Data(contentsOf: item)
    guard var object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          AFSContext.taskID(item, object) != nil
    else { throw Failure.notATask(item.lastPathComponent) }
    object["status"] = status
    object["updated_at"] = timestamp(now)
    let written = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    try written.write(to: item, options: .atomic)
  }

  static func timestamp(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "UTC")
    formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSSSSxxx"
    return formatter.string(from: date)
  }
}


