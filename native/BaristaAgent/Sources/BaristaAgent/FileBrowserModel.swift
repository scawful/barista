import Foundation
import UniformTypeIdentifiers

/// Smart virtual views backed by `FileMetadataStore`.
enum BrowserSmartView: String, CaseIterable, Identifiable, Equatable, Codable {
  case starred
  case recent
  case annotated

  var id: String { rawValue }

  var title: String {
    switch self {
    case .starred: return "Starred"
    case .recent: return "Recent"
    case .annotated: return "Annotated"
    }
  }

  var symbol: String {
    switch self {
    case .starred: return "star.fill"
    case .recent: return "clock.arrow.circlepath"
    case .annotated: return "note.text"
    }
  }
}

/// What a browser tab shows: a filesystem folder or a built-in virtual surface.
enum TabDestination: Equatable, Hashable {
  case folder(URL)
  case hub
  case infra
  case afs
  case studio
  case smart(BrowserSmartView)

  var folderURL: URL? {
    if case .folder(let url) = self { return url }
    return nil
  }

  var symbol: String {
    switch self {
    case .folder(let url): return FinderFavorites.symbol(for: url)
    case .hub: return "sparkles"
    case .infra: return "cpu"
    case .afs: return "square.stack.3d.up"
    case .studio: return "camera.aperture"
    case .smart(let view): return view.symbol
    }
  }

  var defaultTitle: String {
    switch self {
    case .folder(let url): return DisplayNames.name(of: url)
    case .hub: return "Agent Hub"
    case .infra: return "Infra & Trainings"
    case .afs: return "AFS Explorer"
    case .studio: return "AI Media Studio"
    case .smart(let view): return view.title
    }
  }

  var isVirtual: Bool {
    switch self {
    case .folder: return false
    case .hub, .infra, .afs, .studio, .smart: return true
    }
  }

  fileprivate var normalized: TabDestination {
    switch self {
    case .folder(let url): return .folder(url.standardizedFileURL)
    case .hub, .infra, .afs, .studio, .smart: return self
    }
  }

  static func == (lhs: TabDestination, rhs: TabDestination) -> Bool {
    switch (lhs, rhs) {
    case (.folder(let a), .folder(let b)):
      return a.standardizedFileURL.path == b.standardizedFileURL.path
    case (.hub, .hub), (.infra, .infra), (.afs, .afs), (.studio, .studio):
      return true
    case (.smart(let a), .smart(let b)):
      return a == b
    default:
      return false
    }
  }

  func hash(into hasher: inout Hasher) {
    switch self {
    case .folder(let url):
      hasher.combine(0)
      hasher.combine(url.standardizedFileURL.path)
    case .hub:
      hasher.combine(1)
    case .infra:
      hasher.combine(2)
    case .smart(let view):
      hasher.combine(3)
      hasher.combine(view)
    case .afs:
      hasher.combine(4)
    case .studio:
      hasher.combine(5)
    }
  }
}

/// One tab's place and its back/forward history.
struct BrowserTab: Identifiable, Equatable {
  static let historyLimit = 100

  let id: UUID
  private(set) var history: [URL]
  private(set) var position = 0
  private(set) var destinationHistory: [TabDestination]
  private(set) var destinationPosition = 0
  var isPinned = false
  var customTitle: String?
  var savedSelection: Set<URL> = []
  var savedKindFilter: BrowserKindFilter = .all
  private let fallbackFolder: URL

  init(_ location: URL, id: UUID = UUID(), isPinned: Bool = false, customTitle: String? = nil) {
    let standardized = location.standardizedFileURL
    self.id = id
    self.fallbackFolder = standardized
    self.history = [standardized]
    self.position = 0
    self.destinationHistory = [.folder(standardized)]
    self.destinationPosition = 0
    self.isPinned = isPinned
    self.customTitle = customTitle?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
  }

  init(
    destination: TabDestination,
    fallbackFolder: URL = FileManager.default.homeDirectoryForCurrentUser,
    id: UUID = UUID(),
    isPinned: Bool = false,
    customTitle: String? = nil
  ) {
    let normalizedDestination = destination.normalized
    let baseFolder = (normalizedDestination.folderURL ?? fallbackFolder).standardizedFileURL
    self.id = id
    self.fallbackFolder = baseFolder
    self.history = [baseFolder]
    self.position = 0
    self.destinationHistory = [normalizedDestination]
    self.destinationPosition = 0
    self.isPinned = isPinned
    self.customTitle = customTitle?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
  }

  var destination: TabDestination { destinationHistory[destinationPosition] }
  var location: URL { history[position] }
  var canNavigateBack: Bool { destinationPosition > 0 }
  var canNavigateForward: Bool { destinationPosition < destinationHistory.count - 1 }
  var canGoBack: Bool { canNavigateBack }
  var canGoForward: Bool { canNavigateForward }
  /// The enclosing folder, nil at the root or on virtual destinations.
  var parent: URL? {
    guard let folder = destination.folderURL else { return nil }
    return folder.path == "/" ? nil : folder.deletingLastPathComponent()
  }

  /// Going somewhere new drops the forward history, as in a browser.
  mutating func go(to url: URL) {
    navigate(to: .folder(url.standardizedFileURL))
  }

  mutating func back() { navigateBack() }
  mutating func forward() { navigateForward() }

  mutating func navigate(to dest: TabDestination) {
    let normalized = dest.normalized
    guard normalized != destination else { return }
    destinationHistory = Array(destinationHistory.prefix(destinationPosition + 1)) + [normalized]
    if destinationHistory.count > Self.historyLimit {
      destinationHistory.removeFirst(destinationHistory.count - Self.historyLimit)
    }
    destinationPosition = destinationHistory.count - 1
    syncFolderHistory()
  }

  mutating func navigateBack() {
    guard canNavigateBack else { return }
    destinationPosition -= 1
    syncFolderHistory()
  }

  mutating func navigateForward() {
    guard canNavigateForward else { return }
    destinationPosition += 1
    syncFolderHistory()
  }

  private mutating func syncFolderHistory() {
    let folders = destinationHistory.compactMap(\.folderURL)
    if folders.isEmpty {
      history = [fallbackFolder]
      position = 0
    } else {
      history = folders
      let countUpToPosition = destinationHistory[...destinationPosition].reduce(0) { count, entry in
        count + (entry.folderURL != nil ? 1 : 0)
      }
      position = max(0, countUpToPosition - 1)
    }
  }
}

/// A browser window's tabs. They live inside the one window, so the tiling
/// window manager sees a single window however many tabs are open; native
/// macOS tabs are separate windows to yabai, which is what breaks Finder.
struct BrowserTabs: Equatable {
  static let recentlyClosedLimit = 20

  private(set) var tabs: [BrowserTab]
  private(set) var selectedID: UUID
  private(set) var recentlyClosed: [BrowserTab] = []

  init(_ location: URL) {
    let tab = BrowserTab(location)
    tabs = [tab]
    selectedID = tab.id
  }

  init(destination: TabDestination, fallbackFolder: URL = FileManager.default.homeDirectoryForCurrentUser) {
    let tab = BrowserTab(destination: destination, fallbackFolder: fallbackFolder)
    tabs = [tab]
    selectedID = tab.id
  }

  init(tabs initialTabs: [BrowserTab], selectedID: UUID? = nil) {
    let source = initialTabs.isEmpty ? [BrowserTab(FileManager.default.homeDirectoryForCurrentUser)] : initialTabs
    let pinned = source.filter(\.isPinned)
    let unpinned = source.filter { !$0.isPinned }
    let ordered = pinned + unpinned
    self.tabs = ordered
    if let selectedID, ordered.contains(where: { $0.id == selectedID }) {
      self.selectedID = selectedID
    } else {
      self.selectedID = ordered[0].id
    }
  }

  var selected: BrowserTab {
    get { tabs.first { $0.id == selectedID } ?? tabs[0] }
    set {
      guard let index = tabs.firstIndex(where: { $0.id == newValue.id }) else { return }
      tabs[index] = newValue
    }
  }

  private var firstUnpinnedIndex: Int {
    tabs.firstIndex(where: { !$0.isPinned }) ?? tabs.count
  }

  /// Opens a folder tab right after the selected one (never before pinned tabs).
  @discardableResult
  mutating func open(_ location: URL, select: Bool = true) -> UUID {
    open(.folder(location), select: select)
  }

  /// Opens a destination tab: virtual tabs insert right after pinned tabs;
  /// unpinned folder tabs insert right after the selected tab (after all pinned tabs).
  @discardableResult
  mutating func open(_ destination: TabDestination, select: Bool = true) -> UUID {
    let tab = BrowserTab(destination: destination, fallbackFolder: selected.location)
    let insertAt: Int
    if destination.isVirtual {
      insertAt = firstUnpinnedIndex
    } else {
      let afterSelected = (tabs.firstIndex { $0.id == selectedID } ?? tabs.count - 1) + 1
      insertAt = max(afterSelected, firstUnpinnedIndex)
    }
    tabs.insert(tab, at: min(insertAt, tabs.count))
    if select { selectedID = tab.id }
    return tab.id
  }

  /// Returns false for the last tab or for a pinned tab unless `force` is true.
  mutating func close(_ id: UUID, force: Bool = false) -> Bool {
    guard tabs.count > 1, let index = tabs.firstIndex(where: { $0.id == id }) else { return false }
    let tab = tabs[index]
    if tab.isPinned && !force { return false }
    tabs.remove(at: index)
    recordClosed(tab)
    if selectedID == id { selectedID = tabs[min(index, tabs.count - 1)].id }
    return true
  }

  @discardableResult
  mutating func reopenClosedTab() -> UUID? {
    guard !recentlyClosed.isEmpty else { return nil }
    return reopenClosedTab(at: recentlyClosed.count - 1)
  }

  @discardableResult
  mutating func reopenClosedTab(at index: Int) -> UUID? {
    guard recentlyClosed.indices.contains(index) else { return nil }
    var tab = recentlyClosed.remove(at: index)
    if tabs.contains(where: { $0.id == tab.id }) {
      tab = BrowserTab(
        destination: tab.destination,
        fallbackFolder: tab.location,
        isPinned: tab.isPinned,
        customTitle: tab.customTitle
      )
    }
    let insertAt: Int
    if tab.isPinned {
      insertAt = firstUnpinnedIndex
    } else {
      let afterSelected = (tabs.firstIndex { $0.id == selectedID } ?? tabs.count - 1) + 1
      insertAt = max(afterSelected, firstUnpinnedIndex)
    }
    tabs.insert(tab, at: min(insertAt, tabs.count))
    selectedID = tab.id
    return tab.id
  }

  mutating func togglePin(_ id: UUID) {
    guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
    var tab = tabs.remove(at: index)
    tab.isPinned.toggle()
    let target = firstUnpinnedIndex
    tabs.insert(tab, at: target)
  }

  mutating func rename(_ id: UUID, title: String?) {
    guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
    let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines)
    tabs[index].customTitle = (trimmed?.isEmpty == false) ? trimmed : nil
  }

  mutating func select(_ id: UUID) {
    if tabs.contains(where: { $0.id == id }) { selectedID = id }
  }

  /// The next (+1) or previous (-1) tab, wrapping around.
  mutating func selectNeighbor(_ offset: Int) {
    guard let index = tabs.firstIndex(where: { $0.id == selectedID }) else { return }
    selectedID = tabs[((index + offset) % tabs.count + tabs.count) % tabs.count].id
  }

  mutating func move(_ id: UUID, to destination: Int) {
    guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
    let tab = tabs.remove(at: index)
    let lowerBound = tab.isPinned ? 0 : firstUnpinnedIndex
    let upperBound = tab.isPinned ? firstUnpinnedIndex : tabs.count
    tabs.insert(tab, at: max(lowerBound, min(destination, upperBound)))
  }

  /// Moves one tab next to `target` without changing selection.
  mutating func move(_ id: UUID, before targetID: UUID) {
    guard id != targetID,
          let from = tabs.firstIndex(where: { $0.id == id }),
          let target = tabs.firstIndex(where: { $0.id == targetID })
    else { return }
    let tab = tabs[from]
    guard tab.isPinned == tabs[target].isPinned else { return }
    tabs.remove(at: from)
    tabs.insert(tab, at: min(target, tabs.count))
  }

  /// Duplicates `id` right after it and returns the new tab's ID.
  @discardableResult
  mutating func duplicate(_ id: UUID) -> UUID {
    let source = tabs.first { $0.id == id } ?? selected
    let copy = BrowserTab(
      destination: source.destination,
      fallbackFolder: source.location,
      isPinned: false,
      customTitle: source.customTitle
    )
    let afterSource = (tabs.firstIndex { $0.id == source.id } ?? tabs.count - 1) + 1
    let insertAt = max(afterSource, firstUnpinnedIndex)
    tabs.insert(copy, at: min(insertAt, tabs.count))
    selectedID = copy.id
    return copy.id
  }

  mutating func closeOthers(keeping id: UUID) -> Bool {
    guard tabs.count > 1, tabs.contains(where: { $0.id == id }) else { return false }
    let removed = tabs.filter { $0.id != id && !$0.isPinned }
    guard !removed.isEmpty else { return false }
    removed.forEach { recordClosed($0) }
    tabs.removeAll { $0.id != id && !$0.isPinned }
    if !tabs.contains(where: { $0.id == selectedID }) {
      selectedID = id
    }
    return true
  }

  mutating func closeRight(of id: UUID) -> Bool {
    guard tabs.count > 1,
          let index = tabs.firstIndex(where: { $0.id == id }),
          index + 1 < tabs.count
    else { return false }
    let removed = tabs[(index + 1)...].filter { !$0.isPinned }
    guard !removed.isEmpty else { return false }
    removed.forEach { recordClosed($0) }
    var kept = Array(tabs[...index])
    kept.append(contentsOf: tabs[(index + 1)...].filter(\.isPinned))
    tabs = kept
    if !tabs.contains(where: { $0.id == selectedID }) {
      selectedID = id
    }
    return true
  }

  func displayTitle(for tab: BrowserTab) -> String {
    if let custom = tab.customTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
      return custom
    }
    switch tab.destination {
    case .hub, .infra, .afs, .studio, .smart:
      return tab.destination.defaultTitle
    case .folder(let url):
      let base = DisplayNames.name(of: url)
      let key = base.lowercased()
      var matchingCount = 0
      for openTab in tabs {
        if let custom = openTab.customTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
          continue
        }
        if case .folder(let otherURL) = openTab.destination,
           DisplayNames.name(of: otherURL).lowercased() == key {
          matchingCount += 1
          if matchingCount >= 2 { break }
        }
      }
      if matchingCount >= 2 && url.path != "/" {
        let parentName = DisplayNames.name(of: url.deletingLastPathComponent())
        return "\(base) — \(parentName)"
      }
      return base
    }
  }

  private mutating func recordClosed(_ tab: BrowserTab) {
    recentlyClosed.append(tab)
    if recentlyClosed.count > Self.recentlyClosedLimit {
      recentlyClosed.removeFirst(recentlyClosed.count - Self.recentlyClosedLimit)
    }
  }

  mutating func go(to url: URL) { selected.go(to: url) }
  mutating func back() { selected.back() }
  mutating func forward() { selected.forward() }
  mutating func navigate(to destination: TabDestination) { selected.navigate(to: destination) }
  mutating func navigateBack() { selected.navigateBack() }
  mutating func navigateForward() { selected.navigateForward() }
}

private extension String {
  var nilIfEmpty: String? { isEmpty ? nil : self }
}

struct FileEntry: Identifiable, Equatable {
  let url: URL
  let name: String
  /// A folder you browse into; packages such as apps open instead.
  let isFolder: Bool
  let modified: Date
  var created = Date.distantPast
  /// When it was put in this folder, as Finder's Date Added.
  var added = Date.distantPast
  /// Nil for folders, whose size means walking them, until Calculate All
  /// Sizes measures them.
  var size: Int64?
  let kind: String
  /// A contents search's first match in the file: its line number and text.
  var line: Int?
  var match: String?
  /// Its place in Finder's name order among the rows it was listed with.
  var nameOrder: Int?
  var tags: [FinderTag] = []
  var isEvictedICloud = false
  var isInICloud = false
  var id: URL { url }
}

enum FileSortKey: String, CaseIterable, Identifiable, Codable {
  case name, modified, created, added, size, kind

  var id: Self { self }

  var title: String {
    switch self {
    case .name: return "Name"
    case .modified: return "Date Modified"
    case .created: return "Date Created"
    case .added: return "Date Added"
    case .size: return "Size"
    case .kind: return "Kind"
    }
  }

  /// Finder's direction when it arranges by this: newest and largest first.
  var ascendsByDefault: Bool { self == .name || self == .kind }
}

/// How a browser draws its folder, as Finder's View menu offers.
enum BrowserLayout: String, CaseIterable, Identifiable, Codable {
  case list, icons, columns, gallery

  /// The layout picked last before folders had views of their own; the
  /// default until View → Use as Defaults sets one.
  static let defaultsKey = "BaristaFilesLayout"

  var id: Self { self }

  var title: String {
    switch self {
    case .list: return "as List"
    case .icons: return "as Icons"
    case .columns: return "as Columns"
    case .gallery: return "as Gallery"
    }
  }

  var symbol: String {
    switch self {
    case .list: return "list.bullet"
    case .icons: return "square.grid.2x2"
    case .columns: return "rectangle.split.3x1"
    case .gallery: return "squares.below.rectangle"
    }
  }

  /// Whether the icon size (slider, ⌥⌘- and ⌥⌘+, pinch) applies.
  var showsIcons: Bool { self == .icons }

  /// The view picker's tooltip; a workspace's board takes ⌥⌘0, ahead of the
  /// layouts as its segment is.
  static func pickerHelp(board: Bool) -> String {
    (board ? "Board (⌥⌘0), list" : "List") + ", icons, columns, or gallery (⌥⌘1, ⌥⌘2, ⌥⌘3, ⌥⌘4)"
  }

  /// The folders drawn as columns before `location`'s own: its enclosing
  /// folders from Home, or from the volume root outside Home.
  static func columnFolders(for location: URL, home: URL) -> [URL] {
    let location = location.standardizedFileURL
    let start = location.isWithin(home) ? home.standardizedFileURL : URL(fileURLWithPath: "/")
    var folders: [URL] = []
    var folder = location
    while folder.path != start.path && folder.path != "/" {
      folder.deleteLastPathComponent()
      folders.insert(URL(fileURLWithPath: folder.path), at: 0)
    }
    return folders
  }

  /// The icon an arrow key moves to in a grid `columns` wide: left and right
  /// step, up and down move a row, and down from a short last row's row
  /// above lands on the last icon, as in Finder. The first press picks the
  /// first icon.
  static func step(from index: Int?, count: Int, columns: Int, keyCode: UInt16) -> Int? {
    guard count > 0 else { return nil }
    guard let index else { return 0 }
    let columns = max(1, columns)
    let next: Int
    switch keyCode {
    case 123: next = index - 1
    case 124: next = index + 1
    case 125: next = index / columns < (count - 1) / columns ? min(index + columns, count - 1) : index
    case 126: next = index - columns
    default: return index
    }
    return (0..<count).contains(next) ? next : index
  }
}

/// Instant in-memory filter pills shown in the View/Browse Bar.
enum BrowserKindFilter: String, CaseIterable, Identifiable, Codable {
  case all, images, video, code, docs, folders

  var id: Self { self }

  var title: String {
    switch self {
    case .all: return "All"
    case .images: return "Images"
    case .video: return "Video"
    case .code: return "Code"
    case .docs: return "Docs"
    case .folders: return "Folders"
    }
  }

  var symbol: String {
    switch self {
    case .all: return "square.grid.2x2"
    case .images: return "photo"
    case .video: return "film"
    case .code: return "chevron.left.forwardslash.chevron.right"
    case .docs: return "doc.text"
    case .folders: return "folder"
    }
  }

  func matches(_ entry: FileEntry) -> Bool {
    switch self {
    case .all:
      return true
    case .folders:
      return entry.isFolder
    case .images:
      guard !entry.isFolder else { return false }
      return Self.isImage(Self.effectiveURL(for: entry))
    case .video:
      guard !entry.isFolder else { return false }
      return Self.isVideo(Self.effectiveURL(for: entry))
    case .code:
      guard !entry.isFolder else { return false }
      return Self.isCode(Self.effectiveURL(for: entry))
    case .docs:
      guard !entry.isFolder else { return false }
      return Self.isDoc(Self.effectiveURL(for: entry))
    }
  }

  private static func effectiveURL(for entry: FileEntry) -> URL {
    entry.isEvictedICloud ? ICloudSupport.resolvedURL(forEvictedPlaceholder: entry.url) : entry.url
  }

  private static let imageExtensions: Set<String> = [
    "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tiff", "tif", "bmp", "svg",
    "ico", "icns", "raw", "dng", "cr2", "nef", "arw", "avif", "jxl", "psd", "tga",
  ]
  private static let videoExtensions: Set<String> = [
    "mp4", "mov", "m4v", "mkv", "webm", "avi", "flv", "wmv", "mpg", "mpeg", "ts", "3gp", "ogv",
  ]
  private static let codeExtensions: Set<String> = [
    "html", "htm", "xml", "xhtml", "sql", "php", "dart", "scala", "ex", "exs", "erl", "hrl",
    "hs", "lhs", "ml", "mli", "fs", "fsx", "jl", "nix", "tf", "hcl", "proto", "graphql", "gql",
    "vue", "svelte", "astro", "gradle", "groovy", "kts", "podspec", "plist", "xcconfig",
    "entitlements", "diff", "patch", "ini", "cfg", "v", "sv", "vhd", "vhdl", "glsl", "metal",
    "wgsl", "sol", "nim", "cr", "hx", "cljs", "edn", "rkt", "awk", "sed", "ps1", "bat", "cmd",
  ]
  private static let docExtensions: Set<String> = [
    "md", "markdown", "mdown", "mkd", "org", "txt", "text", "rtf", "rtfd", "pdf", "doc", "docx",
    "pages", "odt", "ott", "epub", "tex", "latex", "rst", "adoc", "asciidoc", "csv", "tsv",
    "xls", "xlsx", "numbers", "ods", "ppt", "pptx", "key", "odp", "log", "man", "nfo",
  ]
  private static let docFilenames: Set<String> = [
    "readme", "license", "copying", "authors", "contributors", "changelog", "history", "todo", "notes", "notice",
  ]

  private static func isImage(_ url: URL) -> Bool {
    let ext = url.pathExtension.lowercased()
    guard !ext.isEmpty else { return false }
    if imageExtensions.contains(ext) { return true }
    return UTType(filenameExtension: ext)?.conforms(to: .image) == true
  }

  private static func isVideo(_ url: URL) -> Bool {
    let ext = url.pathExtension.lowercased()
    guard !ext.isEmpty else { return false }
    if videoExtensions.contains(ext) { return true }
    guard let type = UTType(filenameExtension: ext) else { return false }
    return type.conforms(to: .movie) || type.conforms(to: .video)
  }

  private static func isCode(_ url: URL) -> Bool {
    if Syntax.of(url) != nil { return true }
    let ext = url.pathExtension.lowercased()
    guard !ext.isEmpty else { return false }
    if codeExtensions.contains(ext) { return true }
    return UTType(filenameExtension: ext)?.conforms(to: .sourceCode) == true
  }

  private static func isDoc(_ url: URL) -> Bool {
    guard !isImage(url), !isVideo(url), !isCode(url) else { return false }
    let ext = url.pathExtension.lowercased()
    if ext.isEmpty {
      return docFilenames.contains(url.lastPathComponent.lowercased())
    }
    if docExtensions.contains(ext) { return true }
    guard let type = UTType(filenameExtension: ext) else { return false }
    return type.conforms(to: .pdf) || type.conforms(to: .rtf) || type.conforms(to: .rtfd)
      || type.conforms(to: .spreadsheet) || type.conforms(to: .presentation)
      || type.conforms(to: .plainText)
  }
}

enum FileListing {
  /// Not the localized type description: asked per file, it costs more than
  /// every other key together, and files with one extension share it.
  private static let keys: [URLResourceKey] = [.localizedNameKey, .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey,
                                               .contentModificationDateKey, .creationDateKey, .addedToDirectoryDateKey,
                                               .fileSizeKey, .isExecutableKey]
  private static let kindLock = NSLock()
  private static var kinds: [String: String] = [:]

  /// Finder's Kind, looked up once per extension.
  static func kind(of url: URL, isFolder: Bool, isExecutable: Bool) -> String {
    if isFolder { return "Folder" }
    let ext = url.pathExtension.lowercased()
    if ext.isEmpty { return isExecutable ? "Unix Executable File" : "Document" }
    if let kind = kindLock.withLock({ kinds[ext] }) { return kind }
    let kind = UTType(filenameExtension: ext)?.localizedDescription ?? "Document"
    kindLock.withLock { kinds[ext] = kind }
    return kind
  }

  /// Nil when the folder cannot be read (missing, or privacy access denied).
  /// Surface evicted `.icloud` placeholders inside iCloud folders even when
  /// hidden files are off so remote files remain discoverable & downloadable.
  static func load(_ folder: URL, hidden: Bool = false) -> [FileEntry]? {
    if FolderVaultStore.shared.isPathLocked(folder) { return nil }
    let iCloud = ICloudSupport.isUbiquitous(folder)
    let options: FileManager.DirectoryEnumerationOptions = (hidden || iCloud) ? [] : [.skipsHiddenFiles]
    guard var urls = try? FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: keys, options: options)
    else { return nil }
    if !hidden && iCloud {
      urls = urls.filter { url in
        let name = url.lastPathComponent
        return !name.hasPrefix(".") || ICloudSupport.evictedName(for: name) != nil
      }
    }
    return ranked(urls.map { entry($0) })
  }

  /// `entries` with their `nameOrder`, worked out once off the main thread.
  /// Finder's name comparison is most of a sort's cost, and the rows sort
  /// again on every filter keystroke and every folder size measured.
  static func ranked(_ entries: [FileEntry]) -> [FileEntry] {
    let order = entries.indices.sorted { entries[$0].name.localizedStandardCompare(entries[$1].name) == .orderedAscending }
    var ranked = entries
    for (rank, index) in order.enumerated() { ranked[index].nameOrder = rank }
    return ranked
  }

  /// `url` as a row, under its localized name unless `name` is given.
  static func entry(_ url: URL, name: String? = nil) -> FileEntry {
    let evicted = ICloudSupport.evictedName(for: url.lastPathComponent)
    let values = try? url.resourceValues(forKeys: Set(keys + [.ubiquitousItemDownloadingStatusKey]))
    // Resource values describe a symlink itself; its target decides whether it browses.
    let target = values?.isSymbolicLink == true
      ? try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
      : values
    let isFolder = evicted == nil && target?.isDirectory == true && target?.isPackage != true
    let typeURL = evicted != nil ? ICloudSupport.resolvedURL(forEvictedPlaceholder: url) : url
    let notDownloaded = evicted != nil || values?.ubiquitousItemDownloadingStatus == .notDownloaded
    return FileEntry(url: url, name: name ?? evicted ?? values?.localizedName ?? url.lastPathComponent,
                     isFolder: isFolder,
                     modified: values?.contentModificationDate ?? .distantPast,
                     created: values?.creationDate ?? .distantPast,
                     added: values?.addedToDirectoryDate ?? .distantPast,
                     size: isFolder ? nil : values?.fileSize.map(Int64.init),
                     kind: kind(of: typeURL, isFolder: isFolder, isExecutable: values?.isExecutable == true),
                     tags: FinderTags.read(url),
                     isEvictedICloud: notDownloaded,
                     isInICloud: ICloudSupport.isUbiquitous(url))
  }

  /// Folders come first for a name sort, as in Finder; ties fall back to name.
  /// Sorts positions by plain numbers taken out first: rows are big structs
  /// that cost retains to move, and string keys cost a hash per comparison.
  static func sorted(_ entries: [FileEntry], by key: FileSortKey, ascending: Bool = true, foldersFirst: Bool = true) -> [FileEntry] {
    let names = (entries.allSatisfy { $0.nameOrder != nil } ? entries : ranked(entries)).map { $0.nameOrder ?? 0 }
    let value: [Double]
    switch key {
    case .name: value = names.map(Double.init)
    case .modified: value = entries.map { $0.modified.timeIntervalSinceReferenceDate }
    case .created: value = entries.map { $0.created.timeIntervalSinceReferenceDate }
    case .added: value = entries.map { $0.added.timeIntervalSinceReferenceDate }
    case .size: value = entries.map { Double($0.size ?? -1) }
    case .kind:
      // Few kinds, however many rows: each compared once here, not per pair.
      let kinds = Dictionary(uniqueKeysWithValues: Set(entries.map(\.kind))
        .sorted { $0.localizedStandardCompare($1) == .orderedAscending }.enumerated().map { ($1, Double($0)) })
      value = entries.map { kinds[$0.kind] ?? 0 }
    }
    let groupFolders = foldersFirst || key == .name
    let folders = groupFolders ? entries.map(\.isFolder) : []
    let order = entries.indices.sorted { a, b in
      if groupFolders, folders[a] != folders[b] { return folders[a] }
      if value[a] != value[b] { return ascending ? value[a] < value[b] : value[a] > value[b] }
      return names[a] < names[b]
    }
    return order.map { entries[$0] }
  }

  static func filtered(_ entries: [FileEntry], query: String, kind: BrowserKindFilter = .all) -> [FileEntry] {
    let byKind = kind == .all ? entries : entries.filter { kind.matches($0) }
    let query = query.trimmingCharacters(in: .whitespaces)
    guard !query.isEmpty else { return byKind }
    return byKind.filter { $0.name.localizedCaseInsensitiveContains(query) }
  }
}

/// The last listing of recent folders, shown at once when you come back to
/// one while it is read again. Main thread only.
struct ListingCache {
  static var shared = ListingCache()

  let limit: Int
  private var listings: [String: [FileEntry]] = [:]
  /// Least recently stored first.
  private var order: [String] = []

  init(limit: Int = 48) { self.limit = limit }

  private static func key(_ folder: URL, _ hidden: Bool) -> String {
    "\(hidden ? 1 : 0)|\(folder.standardizedFileURL.path)"
  }

  func entries(for folder: URL, hidden: Bool) -> [FileEntry]? { listings[Self.key(folder, hidden)] }

  mutating func store(_ entries: [FileEntry], for folder: URL, hidden: Bool) {
    let key = Self.key(folder, hidden)
    order.removeAll { $0 == key }
    order.append(key)
    listings[key] = entries
    while order.count > limit { listings[order.removeFirst()] = nil }
  }
}

enum FileOperationError: LocalizedError, Equatable {
  case invalidName(String)
  case nameTaken(String)
  case intoItself(String)
  case mixedFolders
  case compressFailed(String)

  var errorDescription: String? {
    switch self {
    case .invalidName(let name): return "“\(name)” can't be used as a name."
    case .nameTaken(let name): return "The name “\(name)” is already taken."
    case .intoItself(let name): return "“\(name)” can't be put inside itself."
    case .mixedFolders: return "Items from different folders can't go in one archive."
    case .compressFailed(let detail): return "The archive couldn't be made: \(detail)"
    }
  }
}

/// Finder's file operations, with Finder's names for what they make.
enum FileOperations {
  /// `stem` (plus `ext`) when free, else `stem 2`, `stem 3`, … as Finder
  /// names a second copy.
  static func available(_ stem: String, ext: String, exists: (String) -> Bool) -> String {
    func name(_ base: String) -> String { ext.isEmpty ? base : "\(base).\(ext)" }
    guard exists(name(stem)) else { return name(stem) }
    var number = 2
    while exists(name("\(stem) \(number)")) { number += 1 }
    return name("\(stem) \(number)")
  }

  /// A folder's name has no extension to keep apart; a package's does.
  /// `name` stands in for `url`'s own, as for a file the Trash renamed.
  private static func split(_ url: URL, name: String? = nil) -> (stem: String, ext: String) {
    let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
    let name = name ?? url.lastPathComponent
    if values?.isDirectory == true && values?.isPackage != true { return (name, "") }
    return ((name as NSString).deletingPathExtension, (name as NSString).pathExtension)
  }

  private static func free(in folder: URL) -> (String) -> Bool {
    { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) }
  }

  static func makeFolder(in folder: URL, named name: String = "untitled folder") throws -> URL {
    let url = folder.appendingPathComponent(available(name, ext: "", exists: free(in: folder)))
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    return url
  }

  /// `name copy.ext` next to the original, then `name copy 2.ext`.
  static func duplicate(_ url: URL) throws -> URL {
    let folder = url.deletingLastPathComponent()
    let (stem, ext) = split(url)
    let copy = folder.appendingPathComponent(available("\(stem) copy", ext: ext, exists: free(in: folder)))
    try FileManager.default.copyItem(at: url, to: copy)
    return copy
  }

  /// Finder's Make Alias: `name alias` next to the original, then `name alias 2`.
  static func makeAlias(_ url: URL) throws -> URL {
    let folder = url.deletingLastPathComponent()
    let alias = folder.appendingPathComponent(available("\(url.lastPathComponent) alias", ext: "",
                                                        exists: free(in: folder)))
    let bookmark = try url.bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil,
                                        relativeTo: nil)
    try URL.writeBookmarkData(bookmark, to: alias)
    return alias
  }

  /// What a Finder alias points to; nil for anything else, symlinks included.
  static func aliasTarget(_ url: URL) -> URL? {
    let values = try? url.resourceValues(forKeys: [.isAliasFileKey, .isSymbolicLinkKey])
    guard values?.isAliasFile == true, values?.isSymbolicLink != true else { return nil }
    return try? URL(resolvingAliasFileAt: url, options: [.withoutUI])
  }

  static func downloadICloud(_ urls: [URL]) throws {
    for url in urls {
      try FileManager.default.startDownloadingUbiquitousItem(at: url)
    }
  }

  static func evictICloud(_ urls: [URL]) throws {
    for url in urls {
      try FileManager.default.evictUbiquitousItem(at: url)
    }
  }

  /// Copies or moves `url` into `folder`, keeping both when the name is taken.
  static func place(_ url: URL, in folder: URL, move: Bool) throws -> URL {
    if folder.isWithin(url) {
      throw FileOperationError.intoItself(url.lastPathComponent)
    }
    let (stem, ext) = split(url)
    let destination = folder.appendingPathComponent(available(stem, ext: ext, exists: free(in: folder)))
    if move {
      try FileManager.default.moveItem(at: url, to: destination)
    } else {
      try FileManager.default.copyItem(at: url, to: destination)
    }
    return destination
  }

  /// Puts a file back from the Trash at `original`, or beside it under the
  /// next free name when something has taken the name since.
  static func restore(_ trashed: URL, to original: URL) throws -> URL {
    let folder = original.deletingLastPathComponent()
    let (stem, ext) = split(trashed, name: original.lastPathComponent)
    let destination = folder.appendingPathComponent(available(stem, ext: ext, exists: free(in: folder)))
    try FileManager.default.moveItem(at: trashed, to: destination)
    return destination
  }

  /// Finder's Compress: one item zips to `name.zip` beside it, several from
  /// one folder to `Archive.zip`, each `… 2.zip` when the name is taken.
  static func compress(_ urls: [URL]) throws -> URL {
    guard let first = urls.first else { throw FileOperationError.compressFailed("nothing to compress") }
    let folder = first.deletingLastPathComponent().standardizedFileURL
    guard urls.allSatisfy({ $0.deletingLastPathComponent().standardizedFileURL == folder }) else {
      throw FileOperationError.mixedFolders
    }
    let stem = urls.count == 1 ? first.lastPathComponent : "Archive"
    let archive = folder.appendingPathComponent(available(stem, ext: "zip", exists: free(in: folder)))
    let zip = Process()
    if urls.count == 1 {
      // ditto keeps resource forks and extended attributes, as Finder does.
      zip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
      zip.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", first.path, archive.path]
    } else {
      // `./` keeps a name that starts with `-` from reading as an option.
      zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
      zip.currentDirectoryURL = folder
      zip.arguments = ["-q", "-r", "-y", archive.path] + urls.map { "./" + $0.lastPathComponent }
    }
    let errors = Pipe()
    zip.standardError = errors
    zip.standardOutput = FileHandle.nullDevice
    try zip.run()
    let detail = errors.fileHandleForReading.readDataToEndOfFile()
    zip.waitUntilExit()
    guard zip.terminationStatus == 0 else {
      try? FileManager.default.removeItem(at: archive)
      let message = String(decoding: detail, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
      throw FileOperationError.compressFailed(message.isEmpty ? "exit \(zip.terminationStatus)" : message)
    }
    return archive
  }

  /// What Finder selects when a rename begins: a file's name up to its
  /// extension, so typing keeps `.asm`; all of a folder's or a dotfile's.
  static func stem(_ name: String, isFolder: Bool) -> NSRange {
    let whole = NSRange(location: 0, length: (name as NSString).length)
    let ext = (name as NSString).pathExtension
    guard !isFolder, !ext.isEmpty else { return whole }
    let length = whole.length - (ext as NSString).length - 1
    return length > 0 ? NSRange(location: 0, length: length) : whole
  }

  static func rename(_ url: URL, to newName: String) throws -> URL {
    let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, !name.contains("/"), !name.contains(":"), name != ".", name != ".." else {
      throw FileOperationError.invalidName(newName)
    }
    guard name != url.lastPathComponent else { return url }
    let destination = url.deletingLastPathComponent().appendingPathComponent(name)
    if FileManager.default.fileExists(atPath: destination.path) {
      // On a case-insensitive volume a case-only rename finds the file itself.
      let key: Set<URLResourceKey> = [.fileResourceIdentifierKey]
      let mine = try? url.resourceValues(forKeys: key).fileResourceIdentifier
      let theirs = try? destination.resourceValues(forKeys: key).fileResourceIdentifier
      guard let mine, let theirs, mine.isEqual(theirs) else { throw FileOperationError.nameTaken(name) }
      guard Darwin.rename(url.path, destination.path) == 0 else {
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
      }
      return destination
    }
    try FileManager.default.moveItem(at: url, to: destination)
    return destination
  }

  /// The nearest enclosing folder with a `.git` (a folder, or a file in a
  /// worktree), for repo-relative paths.
  static func repoRoot(of url: URL) -> URL? {
    var folder = url.standardizedFileURL
    while folder.path != "/" {
      if FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) { return folder }
      folder.deleteLastPathComponent()
    }
    return nil
  }
}

extension URL {
  /// True for `folder` itself and anything under it.
  func isWithin(_ folder: URL) -> Bool {
    let path = standardizedFileURL.path, base = folder.standardizedFileURL.path
    return path == base || path.hasPrefix(base == "/" ? "/" : base + "/")
  }
}
