import AppKit

/// Hands control back to the native Dock. The script restores the Dock's
/// settings before unloading this agent's LaunchAgent, which ends this process.
func useNativeDock() {
  let script = ProcessInfo.processInfo.environment["BARISTA_AGENT_SCRIPT"]
    ?? NSHomeDirectory() + "/.config/sketchybar/scripts/barista_agent.sh"
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/bin/bash")
  process.arguments = [script, "dock", "native"]
  try? process.run()
}

/// `barista-agent view|browse|open PATH` from a shell reaches the running
/// agent as a distributed notification whose object is the absolute path;
/// `view` with several paths sends them a line each and tiles the pictures
/// and movies among them in one window.
enum OpenRequest: String, CaseIterable {
  case view, browse, open

  var notification: Notification.Name { Notification.Name("dev.barista.agent.\(rawValue)") }

  /// Any process in the session can post these, so a request never runs code:
  /// folders browse, Markdown and images view, `open` hands other documents to
  /// their default app, and anything else is revealed in Finder. `browse` on a
  /// file shows it selected in its folder, like `open -R`.
  func route(_ path: String) -> LinkRoute {
    guard path.hasPrefix("/") else { return .ignore }
    let route = LinkRoute.local(URL(fileURLWithPath: path).standardizedFileURL)
    switch (self, route) {
    case (.browse, .browse), (.view, _): return route
    case (.browse, .view(let file)), (.browse, .reveal(let file)): return .browse(file)
    case (.browse, _): return .ignore
    case (.open, .reveal(let file)): return LinkRoute.runsCode(file) ? route : .external(file)
    case (.open, _): return route
    }
  }
}

final class AgentDelegate: NSObject, NSApplicationDelegate {
  static private(set) var shared: AgentDelegate?
  let store = DockStore()
  private lazy var dock = DockController(store: store, onUseNativeDock: useNativeDock)
  private let menus = BarMenuNavigator()

  override init() {
    super.init()
    Self.shared = self
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    NSWindow.allowsAutomaticWindowTabbing = false
    AgentWindows.installEditMenu()
    ViewerPreferences.shared.bind(to: store)
    PerformanceController.shared.start()
    WindowMenu.sizes = { [weak self] in self?.store.settings.windowSizes ?? [:] }
    WindowMenu.setSize = { [weak self] app, size in self?.store.setWindowSize(app: app, size: size) }
    NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
    ) { [weak self] _ in self?.dock.hide() }
    NotificationCenter.default.addObserver(forName: .browserAddToShelf, object: nil, queue: .main) { [weak self] note in
      if let urls = note.object as? [URL] { self?.store.shelf.add(urls) }
    }
    // Add to Shelf from Barista Files.app.
    DistributedNotificationCenter.default().addObserver(forName: shelfRequest, object: nil, queue: .main) { [weak self] note in
      guard let object = note.object as? String else { return }
      let urls = object.split(separator: "\n").map(String.init).filter { $0.hasPrefix("/") }
        .map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
      if !urls.isEmpty { self?.store.shelf.add(urls) }
    }
    for request in OpenRequest.allCases {
      DistributedNotificationCenter.default().addObserver(forName: request.notification, object: nil,
                                                          queue: .main) { note in
        guard let object = note.object as? String else { return }
        let paths = object.split(separator: "\n").map(String.init)
        if request == .view, paths.count > 1 {
          ViewerController.shared.open(paths.filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0).standardizedFileURL })
        } else {
          request.route(object).perform()
        }
      }
    }
    DistributedNotificationCenter.default().addObserver(forName: groupRequest, object: nil, queue: .main) { [weak self] note in
      if let title = note.object as? String { self?.dock.openGroup(titled: title) }
    }
    DistributedNotificationCenter.default().addObserver(forName: galleryRequest, object: nil, queue: .main) { note in
      guard let path = note.object as? String, path.hasPrefix("/"), FileManager.default.fileExists(atPath: path) else {
        return
      }
      let url = URL(fileURLWithPath: path).standardizedFileURL
      if !ViewerController.shared.openGallery(url) {
        ViewerController.shared.openGallery(url.deletingLastPathComponent(), focus: url)
      }
    }
    DistributedNotificationCenter.default().addObserver(forName: collectionRequest, object: nil, queue: .main) { note in
      guard let name = note.object as? String else { return }
      if !ViewerController.shared.openCollection(name) { DockStore.log("collection: no collection named \(name)") }
    }
    DistributedNotificationCenter.default().addObserver(forName: newWindowRequest, object: nil, queue: .main) { [weak self] note in
      guard let name = note.object as? String else { return }
      let app = NSWorkspace.shared.runningApplications.first { $0.localizedName == name || $0.bundleIdentifier == name }
        ?? pid_t(name).flatMap(NSRunningApplication.init(processIdentifier:))
      guard let app else { return DockStore.log("new window: no running app named \(name)") }
      self?.store.newWindow(app)
    }
    DistributedNotificationCenter.default().addObserver(forName: menusRequest, object: nil, queue: .main) { [weak self] _ in
      self?.menus.toggle()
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
    BrowserController.shared.dockPlaces = { [weak self] in
      guard let self else { return [] }
      return (self.store.pinned + self.store.others).flatMap { [$0] + $0.descendants }
        .filter { $0.item.kind == .folder }
        .compactMap { tile in tile.url.map { (tile.name, $0) } }
    }
    dock.start()
  }
}

/// `barista-agent group TITLE` opens that group's callout; its object is the title.
let groupRequest = Notification.Name("dev.barista.agent.group")
/// `barista-agent gallery PATH` shows a folder's pictures and movies as
/// thumbnails, or a file's folder with that file chosen; its object is the
/// absolute path.
let galleryRequest = Notification.Name("dev.barista.agent.gallery")
/// `barista-agent collection NAME` shows a collection the way it was last
/// shown; its object is the name. Favorites is made when first asked for.
let collectionRequest = Notification.Name("dev.barista.agent.collection")
/// `barista-agent new-window APP` presses APP's own New Window item; its
/// object is the app's name, bundle identifier, or pid.
let newWindowRequest = Notification.Name("dev.barista.agent.new-window")
/// `barista-agent menus` starts moving through the bar's menus with the
/// arrow keys, or ends it; it carries no object.
let menusRequest = Notification.Name("dev.barista.agent.menus")
/// `barista-agent media {play-all|pause-all|toggle-play-all|mute-all|unmute-all|toggle-mute-all|combine|combine-gallery}`
let mediaFleetRequest = Notification.Name("dev.barista.agent.media")

/// Hands a request to the running agent.
func post(_ name: Notification.Name, _ object: String) {
  let me = ProcessInfo.processInfo.processIdentifier
  guard NSWorkspace.shared.runningApplications.contains(where: {
    $0.localizedName == "barista-agent" && $0.processIdentifier != me
  }) else {
    FileHandle.standardError.write(Data("barista-agent is not running; start it with barista_agent.sh dock barista\n".utf8))
    exit(1)
  }
  DistributedNotificationCenter.default().postNotificationName(name, object: object, userInfo: nil,
                                                               deliverImmediately: true)
}

/// `barista-agent show PATH [--note TEXT] [--from NAME]`: opens PATH in
/// Barista Files for the user with a note, and lists it in the hub's Shown
/// to You. Agents call it (or `open 'barista-files://show?path=…'`) to put
/// something in front of the user.
func showRequest(_ arguments: [String]) -> URL? {
  var path: String?
  var note: String?
  var from: String?
  var rest = arguments[...]
  while let word = rest.popFirst() {
    switch word {
    case "--note": note = rest.popFirst()
    case "--from": from = rest.popFirst()
    default: if path == nil { path = word } else { return nil }
    }
  }
  guard let path else { return nil }
  let here = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
  let absolute = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, relativeTo: here).standardizedFileURL.path
  return FilesApp.request("show", [("path", absolute), ("note", note), ("from", from)])
}

/// Opens a Barista Files request with LaunchServices, which starts the app if needed.
func openFilesRequest(_ url: URL) {
  guard FilesApp.installedURL != nil else {
    FileHandle.standardError.write(Data("Barista Files.app is not installed; run: barista_agent.sh build\n".utf8))
    exit(1)
  }
  NSWorkspace.shared.open(url)
}

let arguments = Array(CommandLine.arguments.dropFirst())
if FilesApp.isStandalone {
  // Barista Files.app: LaunchServices hands it folders and URLs, never words.
  OverlayScrollers.install()
  let app = NSApplication.shared
  let delegate = FilesAppDelegate()
  app.delegate = delegate
  app.setActivationPolicy(.regular)
  app.run()
}
if ViewApp.isStandalone {
  // Barista View.app: standalone media/image/video/AI-enhance viewer with its own ⌘Q & Dock icon.
  OverlayScrollers.install()
  let app = NSApplication.shared
  let delegate = ViewAppDelegate()
  app.delegate = delegate
  app.setActivationPolicy(.regular)
  app.run()
}
switch arguments.first {
case nil, "run":
  OverlayScrollers.install()
  let app = NSApplication.shared
  let delegate = AgentDelegate()
  app.delegate = delegate
  app.setActivationPolicy(.accessory)
  app.run()
case let command? where OpenRequest(rawValue: command) != nil && arguments.count == 2
  || command == OpenRequest.view.rawValue && arguments.count > 2:
  let here = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
  let urls = arguments.dropFirst().map { URL(fileURLWithPath: $0, relativeTo: here).standardizedFileURL }
  if command == OpenRequest.view.rawValue, ViewApp.installedURL != nil {
    let readable = urls.filter { ViewerKind.readable($0) != nil }
    if !readable.isEmpty, ViewApp.forwardOpen(readable) {
      // Wait briefly so LaunchServices delivers the open event cleanly before exit.
      RunLoop.main.run(until: Date().addingTimeInterval(0.25))
      exit(0)
    }
  }
  post(OpenRequest(rawValue: command)!.notification, urls.map(\.path).joined(separator: "\n"))
case "group" where arguments.count == 2:
  post(groupRequest, arguments[1])
case "gallery" where arguments.count == 2:
  let here = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
  let target = URL(fileURLWithPath: arguments[1], relativeTo: here).standardizedFileURL
  if ViewApp.installedURL != nil {
    var isDir: ObjCBool = false
    let ok = FileManager.default.fileExists(atPath: target.path, isDirectory: &isDir) && isDir.boolValue
      ? ViewApp.forwardGallery(target)
      : ViewApp.forwardGallery(target.deletingLastPathComponent(), focus: target)
    if ok {
      RunLoop.main.run(until: Date().addingTimeInterval(0.25))
      exit(0)
    }
  }
  post(galleryRequest, target.path)
case "collection" where arguments.count == 2:
  if ViewApp.installedURL != nil, ViewApp.forwardCollection(arguments[1]) {
    RunLoop.main.run(until: Date().addingTimeInterval(0.25))
    exit(0)
  }
  post(collectionRequest, arguments[1])
case "enhance" where arguments.count == 2:
  let here = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
  let target = URL(fileURLWithPath: arguments[1], relativeTo: here).standardizedFileURL
  if ViewApp.installedURL != nil, ViewApp.forwardEnhance(target) {
    RunLoop.main.run(until: Date().addingTimeInterval(0.25))
    exit(0)
  }
  post(OpenRequest.view.notification, target.path)
case "new-window" where arguments.count == 2:
  post(newWindowRequest, arguments[1])
case "menus" where arguments.count == 1:
  post(menusRequest, "")
case "media" where arguments.count == 2:
  DistributedNotificationCenter.default().postNotificationName(
    mediaFleetRequest, object: arguments[1], userInfo: nil, deliverImmediately: true)
  RunLoop.main.run(until: Date().addingTimeInterval(0.15))
case "show" where showRequest(Array(arguments.dropFirst())) != nil:
  openFilesRequest(showRequest(Array(arguments.dropFirst()))!)
case "hub" where arguments.count == 1:
  openFilesRequest(FilesApp.request("hub"))
case "chat" where arguments.count == 1:
  openFilesRequest(FilesApp.request("agents"))
case "chat" where arguments.count == 2 && arguments[1] == "--here":
  // Agent Chat in this process, without Barista Files.app (also for checking a build).
  let app = NSApplication.shared
  app.setActivationPolicy(.regular)
  AgentWindows.installMainMenu()
  DispatchQueue.main.async {
    MainActor.assumeIsolated {
      AgentChatController.inProcess = true
      AgentChatController.shared.show()
    }
  }
  app.run()
case "serve":
  exit(BaristaCLI.serve(Array(arguments.dropFirst())))
case "hub-json":
  exit(BaristaCLI.hubJSON(Array(arguments.dropFirst())))
case "sessions":
  exit(BaristaCLI.sessions(Array(arguments.dropFirst())))
case "dispatch":
  exit(BaristaCLI.dispatch(Array(arguments.dropFirst())))
default:
  FileHandle.standardError.write(Data(("usage: barista-agent [run] | serve [--port N] [--local-only] [--print-url] [--pair-uri] "
    + "| hub-json [--no-cache] [--limit N] | sessions {apply|json|badges|focus TARGET} "
    + "| dispatch {providers|projects|runs|dispatch|tail|reply|stop|handoff|approve|reject} "
    + "| {view|browse|open|gallery} PATH | view PATH... "
    + "| show PATH [--note TEXT] [--from NAME] | hub | chat [--here] | group TITLE | collection NAME | new-window APP | menus\n").utf8))
  exit(2)
}
