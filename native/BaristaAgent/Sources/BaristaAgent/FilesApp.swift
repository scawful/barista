import AppKit

/// Barista Files as an app of its own. The same binary, installed again as
/// `Barista Files.app` (bundle `dev.barista.files`), runs only the file
/// browser: its own name and icon in the Dock, ⌘Tab, the menu bar, and
/// yabai, apart from Finder and from the dock agent. While it is installed,
/// the agent hands every browse request to it.
///
/// Requests are `barista-files://` URLs, so anything can send one with
/// `open`, agents included:
/// - `browse?path=P[&new=1]` opens a folder (a file opens its folder with it selected)
/// - `show?path=P[&note=TEXT][&from=NAME]` shows the user a file or folder
///   with a note, and lists it under Shown to You in the hub
/// - `hub` opens the agent hub
/// - `agents` opens Agent Chat (sessions, messages and review in one window)
/// - `infra` opens Infra & Trainings
/// - `afs` opens AFS Explorer
enum FilesApp {
  static let bundleID = "dev.barista.files"
  static let scheme = "barista-files"

  /// This process was launched from Barista Files.app.
  static let isStandalone = Bundle.main.bundleIdentifier == bundleID

  /// The installed app, which the agent forwards to.
  static var installedURL: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) }

  /// A request URL; nil values are left out.
  static func request(_ action: String, _ query: [(String, String?)] = []) -> URL {
    var components = URLComponents()
    components.scheme = scheme
    components.host = action
    let items = query.compactMap { name, value in value.map { URLQueryItem(name: name, value: $0) } }
    components.queryItems = items.isEmpty ? nil : items
    return components.url!
  }

  /// In the agent: sends `request` to Barista Files.app, launching it;
  /// false when it isn't installed, so the agent opens its own window.
  @discardableResult
  static func forward(_ request: URL) -> Bool {
    guard !isStandalone, let app = installedURL else { return false }
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = true
    NSWorkspace.shared.open([request], withApplicationAt: app, configuration: configuration) { _, error in
      if let error { DockStore.log("Barista Files: \(error.localizedDescription)") }
    }
    return true
  }

  /// What a request URL asks for, parsed; `nil` for anything else.
  enum Request: Equatable {
    case browse(URL, newWindow: Bool)
    case show(URL, note: String?, from: String?)
    case hub
    case agents
    case infra
    case afs
    case studio

    init?(_ url: URL) {
      guard url.scheme == FilesApp.scheme,
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
      var query: [String: String] = [:]
      for item in components.queryItems ?? [] { query[item.name] = item.value }
      let path = query["path"].map { ($0 as NSString).expandingTildeInPath }
      let file = path.flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0).standardizedFileURL : nil }
      switch components.host {
      case "browse":
        guard let file else { return nil }
        self = .browse(file, newWindow: query["new"] == "1")
      case "show":
        guard let file else { return nil }
        self = .show(file, note: query["note"].flatMap { $0.isEmpty ? nil : $0 },
                     from: query["from"].flatMap { $0.isEmpty ? nil : $0 })
      case "hub":
        self = .hub
      case "agents":
        self = .agents
      case "infra":
        self = .infra
      case "afs":
        self = .afs
      case "studio":
        self = .studio
      default:
        return nil
      }
    }
  }

  /// A URL handed to the app: a file or folder browses; a request does what it says.
  static func handle(_ url: URL) {
    if url.isFileURL {
      BrowserController.shared.open(url.standardizedFileURL)
      return
    }
    switch Request(url) {
    case .browse(let file, let newWindow)?:
      BrowserController.shared.open(file, newWindow: newWindow)
    case .show(let file, let note, let from)?:
      BrowserController.shared.show(file, note: note, from: from)
    case .hub?:
      BrowserController.shared.showHub()
    case .agents?:
      Task { @MainActor in AgentChatController.shared.show() }
    case .infra?:
      BrowserController.shared.showInfra()
    case .afs?:
      BrowserController.shared.showAFS()
    case .studio?:
      BrowserController.shared.showStudio()
    case nil:
      DockStore.log("Barista Files: ignored \(url.absoluteString)")
    }
  }

  /// The dock's folder tiles, read from `dock.json`, for the sidebar.
  static func dockFolders() -> [(name: String, url: URL)] {
    guard let data = try? Data(contentsOf: DockConfigFile.url),
          let config = try? DockConfigFile.decode(data) else { return [] }
    func folders(_ items: [DockItem]) -> [(name: String, url: URL)] {
      items.flatMap { item -> [(name: String, url: URL)] in
        var found = folders(item.items ?? [])
        if item.kind == .folder, let path = item.path {
          let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
          found.insert((item.title ?? DisplayNames.name(of: url), url), at: 0)
        }
        return found
      }
    }
    return folders(config.pinned + config.others)
  }
}

/// The app delegate when running as Barista Files.app: a regular app that
/// keeps running with no windows, as Finder does, and reopens at Home.
final class FilesAppDelegate: NSObject, NSApplicationDelegate {
  static weak var shared: FilesAppDelegate?
  let dockSettingsStore = DockStore(passive: true)
  private var openedOnLaunch = false
  private var activeObserver: NSObjectProtocol?

  func applicationWillFinishLaunching(_ notification: Notification) {
    Self.shared = self
    AgentWindows.standalone = true
    NSWindow.allowsAutomaticWindowTabbing = false
    AgentWindows.installMainMenu()
    BrowserController.shared.installMenusIfNeeded()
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
    BrowserController.shared.dockPlaces = { FilesApp.dockFolders() }
    // The shelf lives in the dock agent; Add to Shelf reaches it from here.
    NotificationCenter.default.addObserver(forName: .browserAddToShelf, object: nil, queue: .main) { note in
      guard let urls = note.object as? [URL] else { return }
      DistributedNotificationCenter.default().postNotificationName(
        shelfRequest, object: urls.map(\.path).joined(separator: "\n"), userInfo: nil, deliverImmediately: true)
    }
    DistributedNotificationCenter.default().addObserver(forName: mediaFleetRequest, object: nil, queue: .main) { note in
      guard let action = note.object as? String else { return }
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
    // Warm yabai rules & open initial window immediately if no URL opened us on launch.
    Yabai.ensureSettingsRuleAsync()
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
      guard let self, !self.openedOnLaunch, !NSApp.windows.contains(where: { $0.isVisible && $0.styleMask.contains(.titled) })
      else { return }
      BrowserController.shared.show()
    }
  }

  func application(_ application: NSApplication, open urls: [URL]) {
    openedOnLaunch = true
    urls.forEach(FilesApp.handle)
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
    if !hasVisibleWindows { BrowserController.shared.show() }
    return true
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

  func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
    let menu = NSMenu()
    menu.addItem(withTitle: "New Window", action: #selector(MenuHandler.newWindow), keyEquivalent: "").target = MenuHandler.shared
    menu.addItem(withTitle: "Agent Hub", action: #selector(MenuHandler.openHub), keyEquivalent: "").target = MenuHandler.shared
    menu.addItem(withTitle: "Agent Chat", action: #selector(MenuHandler.openAgentChat), keyEquivalent: "").target = MenuHandler.shared
    return menu
  }
}

/// `Add to Shelf` from Barista Files.app; its object is the paths, a line each.
let shelfRequest = Notification.Name("dev.barista.agent.shelf")
