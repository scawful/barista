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
/// `view` hands media/Markdown to Prism, `browse` hands folders to Crate.
enum OpenRequest: String, CaseIterable {
  case view, browse, open

  var notification: Notification.Name { Notification.Name("dev.barista.agent.\(rawValue)") }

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
    WindowMenu.sizes = { [weak self] in self?.store.settings.windowSizes ?? [:] }
    WindowMenu.setSize = { [weak self] app, size in self?.store.setWindowSize(app: app, size: size) }
    NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
    ) { [weak self] _ in self?.dock.screenParametersChanged() }
    // Add to Shelf from Crate.app or Barista Hub.
    DistributedNotificationCenter.default().addObserver(forName: shelfRequest, object: nil, queue: .main) { [weak self] note in
      guard let object = note.object as? String else { return }
      let urls = object.split(separator: "\n").map(String.init).filter { $0.hasPrefix("/") }
        .map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
      if !urls.isEmpty { self?.store.shelf.add(urls) }
    }
    // Pin apps, folders, or files to Barista Dock from Crate.app or CLI.
    DistributedNotificationCenter.default().addObserver(forName: dockPinRequest, object: nil, queue: .main) { [weak self] note in
      guard let self, let object = note.object as? String else { return }
      let urls = object.split(separator: "\n").map(String.init).filter { $0.hasPrefix("/") }
        .map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
      guard !urls.isEmpty else { return }
      let apps = urls.filter { $0.pathExtension == "app" }
      let others = urls.filter { $0.pathExtension != "app" }
      if !apps.isEmpty { self.store.add(apps, to: .pinned, at: nil) }
      if !others.isEmpty { self.store.add(others, to: .others, at: nil) }
    }
    for request in OpenRequest.allCases {
      DistributedNotificationCenter.default().addObserver(forName: request.notification, object: nil,
                                                          queue: .main) { note in
        guard let object = note.object as? String else { return }
        let paths = object.split(separator: "\n").map(String.init)
        if request == .view, paths.count > 1 {
          _ = SuiteHandoff.openInPrism(paths.filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0).standardizedFileURL })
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
      var isDir: ObjCBool = false
      if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
        _ = SuiteHandoff.openGalleryInPrism(url)
      } else {
        _ = SuiteHandoff.openGalleryInPrism(url.deletingLastPathComponent(), focus: url)
      }
    }
    DistributedNotificationCenter.default().addObserver(forName: collectionRequest, object: nil, queue: .main) { note in
      guard let name = note.object as? String else { return }
      _ = SuiteHandoff.openCollectionInPrism(name)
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
    DistributedNotificationCenter.default().addObserver(forName: dockRevealRequest, object: nil, queue: .main) { [weak self] _ in
      self?.dock.reveal()
    }
    DistributedNotificationCenter.default().addObserver(forName: dockSettingsRequest, object: nil, queue: .main) { _ in
      SettingsWindowController.shared.show(tab: .dock)
    }
    dock.start()
  }
}

/// `barista-agent group TITLE` opens that group's callout; its object is the title.
let groupRequest = Notification.Name("dev.barista.agent.group")
/// `barista-agent gallery PATH` opens a folder's media gallery in Prism.
let galleryRequest = Notification.Name("dev.barista.agent.gallery")
/// `barista-agent collection NAME` opens a media collection in Prism.
let collectionRequest = Notification.Name("dev.barista.agent.collection")
/// `barista-agent new-window APP` presses APP's own New Window item.
let newWindowRequest = Notification.Name("dev.barista.agent.new-window")
/// `barista-agent menus` toggles keyboard navigation of the bar's menus.
let menusRequest = Notification.Name("dev.barista.agent.menus")
/// `barista-agent media <action>` forwarded to Prism.app via DistributedNotificationCenter.
let mediaFleetRequest = Notification.Name("dev.barista.agent.media")
/// `barista-agent dock-reveal` reveals the Barista Dock immediately on the active screen.
let dockRevealRequest = Notification.Name("dev.barista.agent.dock-reveal")
/// `barista-agent dock-settings` opens the Dock tab of Barista Settings.
let dockSettingsRequest = Notification.Name("dev.barista.agent.dock-settings")
/// Add to Shelf notification sent by Crate.app or Barista Hub.
let shelfRequest = Notification.Name("dev.barista.agent.shelf")
/// Pin to Barista Dock notification sent by Crate.app or CLI (`barista-agent pin`).
let dockPinRequest = Notification.Name("dev.barista.agent.dock.pin")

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

/// `barista-agent show PATH [--note TEXT] [--from NAME]` records in ShownItems and reveals in Crate.
func showRequest(_ arguments: [String]) -> (path: String, note: String?, from: String?)? {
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
  return (absolute, note, from)
}

func openHubRequest(_ url: URL) {
  if HubApp.installedURL != nil {
    NSWorkspace.shared.open(url)
    return
  }
  // Fall back to launching Hub in-process when the standalone bundle is absent.
  let app = NSApplication.shared
  app.setActivationPolicy(.regular)
  AgentWindows.installMainMenu()
  DispatchQueue.main.async {
    MainActor.assumeIsolated {
      let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
      switch (comps?.host ?? "").lowercased() {
      case "infra": BaristaHubController.shared.showInfra()
      case "afs": BaristaHubController.shared.showAFS()
      case "agents", "chat":
        AgentChatController.inProcess = true
        AgentChatController.shared.show()
      default: BaristaHubController.shared.showHub()
      }
    }
  }
  app.run()
}

let arguments = Array(CommandLine.arguments.dropFirst())
if HubApp.isStandalone {
  OverlayScrollers.install()
  let app = NSApplication.shared
  let delegate = HubAppDelegate()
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
  if command == OpenRequest.view.rawValue, SuiteHandoff.openInPrism(urls) {
    RunLoop.main.run(until: Date().addingTimeInterval(0.25))
    exit(0)
  }
  if command == OpenRequest.browse.rawValue, let first = urls.first, SuiteHandoff.openInCrate(first) {
    RunLoop.main.run(until: Date().addingTimeInterval(0.25))
    exit(0)
  }
  post(OpenRequest(rawValue: command)!.notification, urls.map(\.path).joined(separator: "\n"))
case "group" where arguments.count == 2:
  post(groupRequest, arguments[1])
case "gallery" where arguments.count == 2:
  let here = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
  let target = URL(fileURLWithPath: arguments[1], relativeTo: here).standardizedFileURL
  var isDir: ObjCBool = false
  let ok = FileManager.default.fileExists(atPath: target.path, isDirectory: &isDir) && isDir.boolValue
    ? SuiteHandoff.openGalleryInPrism(target)
    : SuiteHandoff.openGalleryInPrism(target.deletingLastPathComponent(), focus: target)
  if ok {
    RunLoop.main.run(until: Date().addingTimeInterval(0.25))
    exit(0)
  }
  post(galleryRequest, target.path)
case "collection" where arguments.count == 2:
  if SuiteHandoff.openCollectionInPrism(arguments[1]) {
    RunLoop.main.run(until: Date().addingTimeInterval(0.25))
    exit(0)
  }
  post(collectionRequest, arguments[1])
case "enhance" where arguments.count == 2:
  let here = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
  let target = URL(fileURLWithPath: arguments[1], relativeTo: here).standardizedFileURL
  if SuiteHandoff.openEnhanceInPrism(target) {
    RunLoop.main.run(until: Date().addingTimeInterval(0.25))
    exit(0)
  }
  post(OpenRequest.view.notification, target.path)
case "new-window" where arguments.count == 2:
  post(newWindowRequest, arguments[1])
case "menus" where arguments.count == 1:
  post(menusRequest, "")
case "dock-reveal" where arguments.count == 1:
  post(dockRevealRequest, "")
case "dock-settings" where arguments.count == 1:
  post(dockSettingsRequest, "")
case "pin" where arguments.count >= 2:
  let here = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
  let paths = arguments.dropFirst().map {
    URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, relativeTo: here).standardizedFileURL.path
  }
  post(dockPinRequest, paths.joined(separator: "\n"))
case "shelf" where arguments.count >= 2:
  let here = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
  let paths = arguments.dropFirst().map {
    URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, relativeTo: here).standardizedFileURL.path
  }
  post(shelfRequest, paths.joined(separator: "\n"))
case "media" where arguments.count == 2:
  DistributedNotificationCenter.default().postNotificationName(
    mediaFleetRequest, object: arguments[1], userInfo: nil, deliverImmediately: true)
  RunLoop.main.run(until: Date().addingTimeInterval(0.15))
case "show" where showRequest(Array(arguments.dropFirst())) != nil:
  let req = showRequest(Array(arguments.dropFirst()))!
  _ = try? ShownItems.record(path: req.path, note: req.note, from: req.from)
  _ = SuiteHandoff.openInCrate(URL(fileURLWithPath: req.path), reveal: true, note: req.note, from: req.from)
  RunLoop.main.run(until: Date().addingTimeInterval(0.25))
case "hub" where arguments.count == 1:
  openHubRequest(HubApp.request("hub"))
case "infra" where arguments.count == 1:
  openHubRequest(HubApp.request("infra"))
case "afs" where arguments.count == 1:
  openHubRequest(HubApp.request("afs"))
case "chat" where arguments.count == 1:
  openHubRequest(HubApp.request("agents"))
case "chat" where arguments.count == 2 && arguments[1] == "--here":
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
    + "| hub-json | sessions | dispatch | view PATH [PATH ...] | gallery PATH | collection NAME | enhance PATH "
    + "| media ACTION | browse PATH | open PATH | show PATH [--note TEXT] [--from NAME] | pin PATH [PATH ...] "
    + "| shelf PATH [PATH ...] | hub | infra | afs | chat [--here] | group TITLE | new-window APP | menus\n").utf8))
  exit(2)
}
