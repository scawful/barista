import Foundation

/// How a folder is drawn. A field left out falls through to the next
/// source: Barista's choice for the folder, then Finder's `.DS_Store` (when enabled),
/// then Barista's user defaults, then `.fallback`.
struct FolderView: Codable, Equatable {
  var layout: BrowserLayout?
  var sortKey: FileSortKey?
  var ascending: Bool?
  var iconSize: Double?
  var foldersFirst: Bool?
  var kindFilter: BrowserKindFilter?
  var showHidden: Bool?

  /// Up to Finder's largest; the steps grow with the icons, so ⌥⌘= crosses
  /// the range in a dozen presses.
  static let iconSizes: [Double] = [32, 48, 64, 80, 96, 128, 160, 192, 256, 320, 384, 512]
  static let fallback = FolderView(
    layout: .list,
    sortKey: .name,
    ascending: true,
    iconSize: 80,
    foldersFirst: true,
    kindFilter: .all,
    showHidden: false
  )

  /// Icons come in steps, so a few sizes are drawn and cached, not one per
  /// slider position.
  static func iconSize(_ points: Double) -> Double {
    iconSizes[iconStep(of: points)]
  }

  /// The size `steps` sizes bigger (or smaller, when negative) than `points`.
  static func iconSize(_ points: Double, steppedBy steps: Int) -> Double {
    iconSizes[min(max(iconStep(of: points) + steps, 0), iconSizes.count - 1)]
  }

  /// The index of the size nearest `points`.
  static func iconStep(of points: Double) -> Int {
    iconSizes.indices.min { abs(iconSizes[$0] - points) < abs(iconSizes[$1] - points) } ?? 0
  }

  /// `self`, with what it leaves out taken from `other`.
  func filled(from other: FolderView) -> FolderView {
    FolderView(
      layout: layout ?? other.layout,
      sortKey: sortKey ?? other.sortKey,
      ascending: ascending ?? other.ascending,
      iconSize: iconSize ?? other.iconSize,
      foldersFirst: foldersFirst ?? other.foldersFirst,
      kindFilter: kindFilter ?? other.kindFilter,
      showHidden: showHidden ?? other.showHidden
    )
  }

  /// What Finder recorded for a folder in `.DS_Store`: its view style, icon/list
  /// sorting & sizing, text size, grid spacing, calculate-all-sizes, and sidebar hints.
  struct Finder: Equatable {
    var layout: BrowserLayout?
    var icons = FolderView()
    var list = FolderView()
    var textSize: Double?
    var gridSpacing: Double?
    var calculateAllSizes: Bool?
    var showPreviewHint: Bool?
    var hasDSStoreData: Bool = false

    private struct CachedEntry {
      let ownMtime: Date?
      let parentMtime: Date?
      let value: Finder
    }

    private static let cacheLock = NSLock()
    private static var cache: [String: CachedEntry] = [:]

    init(records: [String: DSStore.Value]) {
      hasDSStoreData = !records.isEmpty
      if case .type(let style) = records["vstl"] {
        switch style {
        case "icnv", "Flwv": layout = .icons
        case "glyv": layout = .gallery
        case "Nlsv": layout = .list
        case "clmv": layout = .columns
        default: break
        }
      }
      if let icon = DSStore.plist(records["icvp"]) {
        if let arrange = icon["arrangeBy"] as? String, let key = Self.sortKey(arrange) {
          icons.sortKey = key
          icons.ascending = key.ascendsByDefault
        }
        if let size = icon["iconSize"] as? Double { icons.iconSize = FolderView.iconSize(size) }
        else if let sizeNum = icon["iconSize"] as? NSNumber { icons.iconSize = FolderView.iconSize(sizeNum.doubleValue) }
        if let ts = (icon["textSize"] as? NSNumber)?.doubleValue, ts >= 10 && ts <= 18 { textSize = ts }
        if let gs = (icon["gridSpacing"] as? NSNumber)?.doubleValue { gridSpacing = gs }
      }
      if let listed = DSStore.plist(records["lsvP"] ?? records["lsvp"]) {
        if let column = listed["sortColumn"] as? String, let key = Self.sortKey(column) {
          list.sortKey = key
          list.ascending = Self.column(column, in: listed)?["ascending"] as? Bool ?? key.ascendsByDefault
        }
        if let calc = listed["calculateAllSizes"] as? Bool { calculateAllSizes = calc }
        if textSize == nil, let ts = (listed["textSize"] as? NSNumber)?.doubleValue, ts >= 10 && ts <= 18 {
          textSize = ts
        }
      }
      if let bwsp = DSStore.plist(records["bwsp"]) {
        if let preview = bwsp["ShowPreviewPane"] as? Bool { showPreviewHint = preview }
      }
    }

    /// Fast mtime-cached `.DS_Store` lookup. Avoids re-parsing binary B-trees on revisits.
    static func readCached(_ folder: URL) -> Finder {
      let std = folder.standardizedFileURL
      let path = std.path
      let fm = FileManager.default
      let ownStore = std.appendingPathComponent(".DS_Store").path
      let parentStore = path == "/" ? nil : std.deletingLastPathComponent().appendingPathComponent(".DS_Store").path
      let ownMtime = (try? fm.attributesOfItem(atPath: ownStore))?[.modificationDate] as? Date
      let parentMtime = parentStore.flatMap { (try? fm.attributesOfItem(atPath: $0))?[.modificationDate] as? Date }

      if let hit = cacheLock.withLock({ cache[path] }),
         hit.ownMtime == ownMtime && hit.parentMtime == parentMtime {
        return hit.value
      }
      let fresh = read(std)
      cacheLock.withLock {
        if cache.count > 1000 { cache.removeAll(keepingCapacity: true) }
        cache[path] = CachedEntry(ownMtime: ownMtime, parentMtime: parentMtime, value: fresh)
      }
      return fresh
    }

    /// Finder keeps most folders' settings in the parent's `.DS_Store` under
    /// the folder's name, and some (a volume's top, `/Applications`) in the
    /// folder's own under `.`. Blocking: a network folder's file comes over
    /// the wire.
    static func read(_ folder: URL) -> Finder {
      let folder = folder.standardizedFileURL
      func records(in store: URL, named name: String) -> [String: DSStore.Value] {
        let file = store.appendingPathComponent(".DS_Store")
        return (try? Data(contentsOf: file, options: .mappedIfSafe)).flatMap { DSStore.records(in: $0, named: name) } ?? [:]
      }
      var found = records(in: folder, named: ".")
      if folder.path != "/" {
        found.merge(records(in: folder.deletingLastPathComponent(), named: folder.lastPathComponent)) { own, _ in own }
      }
      return Finder(records: found)
    }

    private static func sortKey(_ finder: String) -> FileSortKey? {
      switch finder {
      case "name": return .name
      case "dateModified": return .modified
      case "dateCreated": return .created
      case "dateAdded": return .added
      case "size": return .size
      case "kind": return .kind
      default: return nil
      }
    }

    /// `lsvp` keys its columns by name; `lsvP` lists them with an identifier.
    private static func column(_ name: String, in settings: [String: Any]) -> [String: Any]? {
      if let columns = settings["columns"] as? [String: Any] { return columns[name] as? [String: Any] }
      let columns = settings["columns"] as? [[String: Any]] ?? []
      return columns.first { $0["identifier"] as? String == name }
    }
  }
}

/// Barista's own view choices, by folder, in its defaults. Finder's
/// `.DS_Store` is read, never written. Main thread only.
final class FolderViews {
  static let shared = FolderViews(BaristaDefaults.shared)
  private static let savedKey = "BaristaFilesFolderViews"
  private static let defaultsKey = "BaristaFilesDefaultView"

  private struct Saved: Codable {
    let path: String
    let view: FolderView
  }

  private let store: UserDefaults
  private let limit: Int
  private var views: [String: FolderView] = [:]
  /// Least recently changed first.
  private var order: [String] = []

  init(_ store: UserDefaults = BaristaDefaults.shared, limit: Int = 2000) {
    self.store = store
    self.limit = limit
    let saved = store.data(forKey: Self.savedKey).flatMap { try? JSONDecoder().decode([Saved].self, from: $0) } ?? []
    for entry in saved {
      views[entry.path] = entry.view
      order.append(entry.path)
    }
  }

  private static func key(_ folder: URL) -> String { folder.standardizedFileURL.path }

  var overrideCount: Int { views.count }

  func saved(for folder: URL) -> FolderView? { views[Self.key(folder)] }

  func update(_ folder: URL, _ change: (inout FolderView) -> Void) {
    let key = Self.key(folder)
    var view = views[key] ?? FolderView()
    change(&view)
    views[key] = view
    order.removeAll { $0 == key }
    order.append(key)
    while order.count > limit { views[order.removeFirst()] = nil }
    persist()
  }

  /// Clears Barista's per-folder override so `folder` inherits Finder `.DS_Store` / defaults cleanly.
  func reset(for folder: URL) {
    let key = Self.key(folder)
    views.removeValue(forKey: key)
    order.removeAll { $0 == key }
    persist()
  }

  func resetAll() {
    views.removeAll()
    order.removeAll()
    persist()
  }

  private func persist() {
    let saved = order.compactMap { path in views[path].map { Saved(path: path, view: $0) } }
    store.set(try? JSONEncoder().encode(saved), forKey: Self.savedKey)
  }

  /// View → Use as Defaults: new windows, and folders without a choice of
  /// their own. Until then, the last layout picked before folders had views.
  var defaults: FolderView {
    get {
      let set = store.data(forKey: Self.defaultsKey).flatMap { try? JSONDecoder().decode(FolderView.self, from: $0) }
      let legacy = FolderView(layout: store.string(forKey: BrowserLayout.defaultsKey).flatMap(BrowserLayout.init))
      return (set ?? legacy).filled(from: .fallback)
    }
    set { store.set(try? JSONEncoder().encode(newValue), forKey: Self.defaultsKey) }
  }

  /// `folder`'s view in a window showing `current` (nil for a new window).
  /// Priority: Barista per-folder choice → Finder `.DS_Store` (if enabled) → Barista defaults.
  func view(
    for folder: URL,
    current: BrowserLayout?,
    finder: FolderView.Finder?,
    inheritDSStore: Bool = true
  ) -> FolderView {
    let own = saved(for: folder) ?? FolderView()
    let defaults = self.defaults
    let effectiveFinder = inheritDSStore ? finder : nil
    let layout = current == .columns ? .columns : own.layout ?? effectiveFinder?.layout ?? current ?? defaults.layout ?? .list
    var recorded = FolderView()
    if let effectiveFinder {
      recorded = layout == .list ? effectiveFinder.list : layout == .icons ? effectiveFinder.icons : FolderView()
      recorded.iconSize = effectiveFinder.icons.iconSize
    }
    var view = own.filled(from: recorded).filled(from: defaults)
    view.layout = layout
    return view
  }
}
