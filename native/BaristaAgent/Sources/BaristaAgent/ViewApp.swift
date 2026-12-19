import AppKit
import Foundation

/// Barista View as a standalone macOS app (`Barista View.app`, bundle `dev.barista.view`).
/// Runs completely separate from `Barista Files.app` and `barista-agent` so ⌘Q in
/// Barista View closes only your media/viewer windows (never your file browser or Dock),
/// has its own bespoke app icon, ⌘Tab entry, menu bar, and OS document associations
/// for images, videos (including MKV/WebM/AVI), and Markdown.
///
/// Requests are `barista-view://` URLs:
/// - `open?path=P` (or repeated `path=` items, or `manifest=FILE` for large batches)
/// - `gallery?path=FOLDER[&focus=FILE]`
/// - `collection?name=NAME[&mode=gallery|tiles|one|free][&layout=...]`
/// - `batch?manifest=FILE[&title=TEXT][&mode=...][&layout=...]`
/// - `media?action=play-all|pause-all|toggle-play-all|mute-all|unmute-all|toggle-mute-all|combine|combine-gallery`
/// - `enhance?path=FILE`
enum ViewApp {
  static let bundleID = "dev.barista.view"
  static let scheme = "barista-view"

  /// This process was launched from `Barista View.app`.
  static let isStandalone = Bundle.main.bundleIdentifier == bundleID

  /// True inside XCTest so unit tests run viewer logic in-process instead of
  /// launching the installed app bundle.
  static var isRunningTests: Bool { NSClassFromString("XCTestCase") != nil }

  /// The installed `Prism.app` (preferred) or legacy `Barista View.app`, which Barista Files and the dock agent forward media to.
  static var installedURL: URL? {
    guard !isRunningTests else { return nil }
    let fm = FileManager.default
    let home = NSHomeDirectory()
    for candidate in [
      URL(fileURLWithPath: home + "/Applications/Prism.app"),
      URL(fileURLWithPath: "/Applications/Prism.app"),
    ] where fm.fileExists(atPath: candidate.path) {
      return candidate
    }
    if let prism = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "dev.scawful.prism") {
      return prism
    }
    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
      return url
    }
    let homeApp = URL(fileURLWithPath: home + "/Applications/Barista View.app")
    return fm.fileExists(atPath: homeApp.path) ? homeApp : nil
  }

  /// Writes a temporary UTF-8 newline-delimited manifest for large file batches so
  /// URL length limits never truncate a 100-item selection.
  private static func writeManifest(_ urls: [URL]) -> String? {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("barista-view-manifests", isDirectory: true)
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

  static func request(_ action: String, _ query: [(String, String?)] = []) -> URL {
    var components = URLComponents()
    components.scheme = scheme
    components.host = action
    let items = query.compactMap { name, value in value.map { URLQueryItem(name: name, value: $0) } }
    components.queryItems = items.isEmpty ? nil : items
    return components.url!
  }

  /// Sends a `barista-view://` URL to `Barista View.app`, launching it if needed.
  /// Returns `false` when already inside `Barista View.app` or when it is not installed.
  @discardableResult
  static func forward(_ requestURL: URL) -> Bool {
    guard !isStandalone, let app = installedURL else { return false }
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = true
    NSWorkspace.shared.open([requestURL], withApplicationAt: app, configuration: configuration) { _, error in
      if let error { DockStore.log("Barista View: \(error.localizedDescription)") }
    }
    return true
  }

  @discardableResult
  static func forwardOpen(_ urls: [URL]) -> Bool {
    guard !isStandalone, !urls.isEmpty, installedURL != nil else { return false }
    if urls.count == 1 {
      return forward(request("open", [("path", urls[0].standardizedFileURL.path)]))
    }
    guard let manifest = writeManifest(urls) else { return false }
    return forward(request("open", [("manifest", manifest)]))
  }

  @discardableResult
  static func forwardGallery(_ folder: URL, focus: URL? = nil) -> Bool {
    guard !isStandalone, installedURL != nil else { return false }
    return forward(request("gallery", [
      ("path", folder.standardizedFileURL.path),
      ("focus", focus?.standardizedFileURL.path),
    ]))
  }

  @discardableResult
  static func forwardBatch(_ urls: [URL], title: String, mode: ViewMode, layout: GalleryLayout) -> Bool {
    guard !isStandalone, !urls.isEmpty, installedURL != nil, let manifest = writeManifest(urls) else { return false }
    return forward(request("batch", [
      ("manifest", manifest),
      ("title", title),
      ("mode", mode.rawValue),
      ("layout", layout.rawValue),
    ]))
  }

  @discardableResult
  static func forwardCollection(_ name: String, mode: ViewMode? = nil, layout: GalleryLayout? = nil) -> Bool {
    guard !isStandalone, installedURL != nil else { return false }
    return forward(request("collection", [
      ("name", name),
      ("mode", mode?.rawValue),
      ("layout", layout?.rawValue),
    ]))
  }

  @discardableResult
  static func forwardEnhance(_ file: URL) -> Bool {
    guard !isStandalone, installedURL != nil else { return false }
    return forward(request("enhance", [("path", file.standardizedFileURL.path)]))
  }

  @discardableResult
  static func forwardStudio() -> Bool {
    guard !isStandalone, installedURL != nil else { return false }
    return forward(request("studio"))
  }

  enum Request: Equatable {
    case open([URL])
    case gallery(URL, focus: URL?)
    case batch([URL], title: String, mode: ViewMode, layout: GalleryLayout)
    case collection(String, mode: ViewMode?, layout: GalleryLayout?)
    case media(String)
    case enhance(URL)
    case studio

    init?(_ url: URL) {
      guard url.scheme == ViewApp.scheme,
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
      var query: [String: String] = [:]
      var paths: [String] = []
      for item in components.queryItems ?? [] {
        if item.name == "path", let val = item.value, !val.isEmpty {
          paths.append(val)
        }
        if let val = item.value { query[item.name] = val }
      }
      func resolvePath(_ raw: String?) -> URL? {
        guard let raw, !raw.isEmpty else { return nil }
        let expanded = (raw as NSString).expandingTildeInPath
        return expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded).standardizedFileURL : nil
      }
      func readManifest(_ raw: String?) -> [URL] {
        guard let file = resolvePath(raw),
              let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        defer {
          if file.path.contains("barista-view-manifests") {
            try? FileManager.default.removeItem(at: file)
          }
        }
        return text.split(separator: "\n")
          .map(String.init)
          .compactMap { resolvePath($0) }
      }

      switch components.host {
      case "open":
        var files = paths.compactMap { resolvePath($0) }
        if let manifest = query["manifest"] {
          files.append(contentsOf: readManifest(manifest))
        }
        guard !files.isEmpty else { return nil }
        self = .open(files)
      case "gallery":
        guard let folder = resolvePath(query["path"]) else { return nil }
        self = .gallery(folder, focus: resolvePath(query["focus"]))
      case "batch":
        var files = paths.compactMap { resolvePath($0) }
        if let manifest = query["manifest"] {
          files.append(contentsOf: readManifest(manifest))
        }
        guard !files.isEmpty else { return nil }
        let title = query["title"].flatMap { $0.isEmpty ? nil : $0 } ?? "Selection"
        let mode = query["mode"].flatMap(ViewMode.init(rawValue:)) ?? .gallery
        let layout = query["layout"].flatMap(GalleryLayout.init(rawValue:)) ?? .justified
        self = .batch(files, title: title, mode: mode, layout: layout)
      case "collection":
        guard let name = query["name"], !name.isEmpty else { return nil }
        let mode = query["mode"].flatMap(ViewMode.init(rawValue:))
        let layout = query["layout"].flatMap(GalleryLayout.init(rawValue:))
        self = .collection(name, mode: mode, layout: layout)
      case "media":
        guard let action = query["action"], !action.isEmpty else { return nil }
        self = .media(action)
      case "enhance":
        guard let file = resolvePath(query["path"]) else { return nil }
        self = .enhance(file)
      case "studio":
        self = .studio
      default:
        return nil
      }
    }
  }

  static func handle(_ url: URL) {
    if url.isFileURL {
      let std = url.standardizedFileURL
      var isDir: ObjCBool = false
      if FileManager.default.fileExists(atPath: std.path, isDirectory: &isDir), isDir.boolValue {
        _ = ViewerController.shared.openGallery(std)
      } else {
        _ = ViewerController.shared.open(std)
      }
      return
    }
    switch Request(url) {
    case .open(let urls)?:
      _ = ViewerController.shared.open(urls)
    case .gallery(let folder, let focus)?:
      if !ViewerController.shared.openGallery(folder, focus: focus) {
        _ = ViewerController.shared.openGallery(folder.deletingLastPathComponent(), focus: folder)
      }
    case .batch(let urls, let title, let mode, let layout)?:
      _ = ViewerController.shared.openBatch(urls, title: title, mode: mode, layout: layout)
    case .collection(let name, let mode, let layout)?:
      _ = ViewerController.shared.openCollection(name, mode: mode, layout: layout)
    case .media(let action)?:
      performMediaAction(action)
    case .enhance(let file)?:
      _ = ViewerController.shared.openAndEnhance(file)
    case .studio?:
      ViewerController.shared.openAIStudio()
    case nil:
      DockStore.log("Barista View: ignored \(url.absoluteString)")
    }
  }

  static func performMediaAction(_ action: String) {
    switch action {
    case "play-all": ViewerController.shared.playAllOpen()
    case "pause-all": ViewerController.shared.pauseAllOpen()
    case "toggle-play-all": ViewerController.shared.togglePlayPauseAll()
    case "mute-all": ViewerController.shared.muteAllOpen()
    case "unmute-all": ViewerController.shared.unmuteAllOpen()
    case "toggle-mute-all": ViewerController.shared.toggleMuteAll()
    case "combine", "combine-tiles": _ = ViewerController.shared.combineOpenWindows(mode: .tiles)
    case "combine-gallery": _ = ViewerController.shared.combineOpenWindows(mode: .gallery)
    default: break
    }
  }
}

/// App delegate when running as standalone `Barista View.app`.
/// Completely independent lifecycle & ⌘Q from `Barista Files.app` and `barista-agent`.
final class ViewAppDelegate: NSObject, NSApplicationDelegate {
  static weak var shared: ViewAppDelegate?
  let dockSettingsStore = DockStore(passive: true)
  private var openedOnLaunch = false
  private var activeObserver: NSObjectProtocol?

  func applicationWillFinishLaunching(_ notification: Notification) {
    Self.shared = self
    AgentWindows.standalone = true
    NSWindow.allowsAutomaticWindowTabbing = false
    AgentWindows.installMainMenu()
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    Self.shared = self
    ViewerPreferences.shared.bind(to: dockSettingsStore)
    PerformanceController.shared.start()
    WindowMenu.sizes = { [weak self] in self?.dockSettingsStore.settings.windowSizes ?? [:] }
    WindowMenu.setSize = { [weak self] app, size in self?.dockSettingsStore.setWindowSize(app: app, size: size) }
    activeObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in
      guard let self else { return }
      self.dockSettingsStore.reloadConfigOnly()
      PerformanceController.shared.refreshActivity()
    }
    DistributedNotificationCenter.default().addObserver(forName: mediaFleetRequest, object: nil, queue: .main) { note in
      guard let action = note.object as? String else { return }
      ViewApp.performMediaAction(action)
    }
    // Pre-warm yabai rules & external_bar off the main thread so first window opens instantaneously.
    Yabai.ensureViewerRuleAsync()
    ViewerController.refreshBarSettingAsync()
    // Keep Barista View cleanly decoupled: do not auto-open a Favorites window on cold/background launch.
  }

  func application(_ application: NSApplication, open urls: [URL]) {
    openedOnLaunch = true
    let fileURLs = urls.filter(\.isFileURL)
    let customURLs = urls.filter { !$0.isFileURL }
    if fileURLs.count > 1 {
      let allFolders = fileURLs.allSatisfy {
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: $0.path, isDirectory: &d) && d.boolValue
      }
      if allFolders {
        fileURLs.forEach { _ = ViewerController.shared.openGallery($0) }
      } else {
        _ = ViewerController.shared.open(fileURLs)
      }
    } else if let only = fileURLs.first {
      ViewApp.handle(only)
    }
    customURLs.forEach(ViewApp.handle)
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
    if !hasVisibleWindows {
      // Explicit Dock click on Barista View with no windows: open native media picker cleanly instead of unwanted Favorites sprawl.
      MenuHandler.shared.openMediaPanel()
    }
    return true
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

  func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
    let menu = NSMenu()
    let openFiles = NSMenuItem(title: "Open Media…", action: #selector(MenuHandler.openMediaPanel), keyEquivalent: "")
    openFiles.target = MenuHandler.shared
    menu.addItem(openFiles)
    let openFav = NSMenuItem(title: "Open Favorites Gallery", action: #selector(MenuHandler.openFavoritesGallery), keyEquivalent: "")
    openFav.target = MenuHandler.shared
    menu.addItem(openFav)
    menu.addItem(.separator())
    let playAll = NSMenuItem(title: "Play All Open Videos", action: #selector(MenuHandler.playAllVideos), keyEquivalent: "")
    playAll.target = MenuHandler.shared
    menu.addItem(playAll)
    let pauseAll = NSMenuItem(title: "Pause All Open Videos", action: #selector(MenuHandler.pauseAllVideos), keyEquivalent: "")
    pauseAll.target = MenuHandler.shared
    menu.addItem(pauseAll)
    let muteAll = NSMenuItem(title: "Toggle Mute All Open", action: #selector(MenuHandler.toggleMuteAllVideos), keyEquivalent: "")
    muteAll.target = MenuHandler.shared
    menu.addItem(muteAll)
    let combine = NSMenuItem(title: "Combine Open Windows", action: #selector(MenuHandler.combineWindowsAsTiles), keyEquivalent: "")
    combine.target = MenuHandler.shared
    menu.addItem(combine)
    menu.addItem(.separator())
    let openBaristaFiles = NSMenuItem(title: "Open Barista Files", action: #selector(MenuHandler.launchBaristaFiles), keyEquivalent: "")
    openBaristaFiles.target = MenuHandler.shared
    menu.addItem(openBaristaFiles)
    return menu
  }
}
