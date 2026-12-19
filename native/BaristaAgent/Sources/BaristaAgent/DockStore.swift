import AppKit
import Combine
import SwiftUI
import notify

struct DockTile: Identifiable, Equatable {
  enum Section { case pinned, running, recent, others, minimized, system, trash }

  let id: String
  let item: DockItem
  /// The app, file, or folder on disk, or the link for URL tiles.
  let url: URL?
  let section: Section
  let pid: pid_t?
  var pids: [pid_t] = []
  let isActive: Bool
  let isHidden: Bool
  /// A group's members; empty for every other kind.
  var children: [DockTile] = []
  /// A subgroup's title without the words it shares with its parent's.
  var shortName: String?
  /// Finder's name for `url`, looked up once when the tile is made: views
  /// read `name` every frame, and Launch Services takes milliseconds per app.
  var fileName: String?
  /// The group holding this tile, for members drawn in an open group.
  var parentGroup: String?
  /// The minimized window a `.minimized` tile restores.
  var window: YabaiWindow?

  var isRunning: Bool { pid != nil || children.contains(where: \.isRunning) }

  /// Group titles are unique across the dock, so a subgroup is often named
  /// after its parent ("Oracle Tools" in "Oracle of Secrets"); it shows as "Tools".
  static func shortTitle(_ title: String, under parent: String) -> String? {
    let words = title.split(separator: " ")
    let shared = zip(words, parent.split(separator: " ")).prefix { $0.lowercased() == $1.lowercased() }.count
    guard shared > 0, shared < words.count else { return nil }
    return words.dropFirst(shared).joined(separator: " ")
  }

  /// Members of this group and of its subgroups, depth first.
  var descendants: [DockTile] { children.flatMap { [$0] + $0.descendants } }

  /// Members drawn in the group's grid and inline; hidden ones wait for Show Hidden or a search.
  var visibleChildren: [DockTile] { children.filter { $0.item.hidden != true } }

  /// This tile is the app, or a group holding it at any depth.
  func contains(app bundleID: String) -> Bool {
    item.bundleID == bundleID || children.contains { $0.contains(app: bundleID) }
  }

  var isSpacer: Bool { item.kind == .spacer }

  var name: String {
    if item.kind == .spacer { return "" }
    if let shortName { return shortName }
    if let title = item.title, !title.isEmpty { return title }
    if item.kind == .shelf { return "Shelf" }
    if item.kind == .controls { return "Controls" }
    if let fileName { return fileName }
    if let url, url.isFileURL { return FileManager.default.displayName(atPath: url.path) }
    return item.command ?? item.url ?? ""
  }

  /// The top-level list holding this tile; nil for group members.
  var list: DockConfig.List? {
    guard parentGroup == nil else { return nil }
    switch section {
    case .pinned: return .pinned
    case .others: return .others
    case .system: return .system
    case .running, .recent, .minimized, .trash: return nil
    }
  }

  /// What dragging this tile reorders: its list, its open group's members, or
  /// an unpinned running/recent app dragged into the pinned list.
  var dragScope: DockScene.Scope? {
    if let parentGroup { return .group(parentGroup) }
    if let list { return .list(list) }
    if section == .running { return .ephemeral(removable: false) }
    if section == .recent { return .ephemeral(removable: true) }
    return nil
  }

  var acceptsDrops: Bool {
    if section == .minimized { return false }
    return section == .trash || [.app, .folder, .action, .group, .shelf].contains(item.kind)
  }

  /// Quitting Finder from a dock leaves no way to get it back from the dock.
  var canQuit: Bool { pid != nil && item.bundleID != "com.apple.finder" }
}

/// Pins live in Barista's own `dock.json`, copied from the native Dock the
/// first time, so editing them never touches the native Dock. Running apps
/// that are not pinned follow the pins in launch order, like the native Dock.
final class DockStore: ObservableObject {
  @Published private(set) var pinned: [DockTile] = []
  @Published private(set) var running: [DockTile] = []
  /// Recently closed unpinned regular apps (up to 3, like macOS Dock's recents section).
  @Published private(set) var recent: [DockTile] = []
  @Published private(set) var others: [DockTile] = []
  @Published private(set) var system: [DockTile] = []
  /// Minimized windows of running apps, oldest first.
  @Published private(set) var minimized: [DockTile] = []
  @Published private(set) var trash: DockTile?
  @Published private(set) var settings = DockSettings()
  @Published private(set) var theme = DockTheme.system
  @Published private(set) var configError: String?
  @Published private(set) var trashFull = false
  @Published private(set) var trashCount = 0
  @Published private(set) var windowsByPID: [pid_t: [YabaiWindow]] = [:]
  @Published private(set) var spaces: [YabaiSpace] = []
  /// Agent sessions, re-read whenever the bar's agents widget rewrites them.
  @Published private(set) var agents = AgentSnapshot()
  @Published private(set) var attention = AgentAttention()
  /// Native macOS app notification badges read via LaunchServices (`lsappinfo`), by bundle ID.
  @Published private(set) var nativeBadges: [String: String] = [:]
  /// Questions the attention card set aside, by session ID.
  @Published private var setAside: [String: String] = [:]
  /// Groups drawn open because one of their apps is frontmost or their space is.
  @Published private(set) var expanded: Set<String> = []
  /// Barista's float/tile default for new windows, by app name.
  @Published private(set) var windowDefaults: [String: String] = [:]
  /// Barista's stacking level for every window of an app, by app name.
  @Published private(set) var windowLevels: [String: String] = [:]

  let configURL: URL
  let actions = ActionRunner()
  let shelf = Shelf()
  private var config = DockConfig()
  private var configStamp: DockConfigFile.Stamp?
  private var firstLoad = true
  private var themeStamp: String?
  private var agentStamp: Date?
  private var resolvedURLs: [String: URL] = [:]
  /// Finder names by path; cleared with `resolvedURLs` when the config reloads.
  private var fileNames: [String: String] = [:]
  private var images: [String: TileImage] = [:]
  /// Tiles whose icons `warmImages` has yet to draw, last first.
  private var unwarmed: [DockTile] = []
  private var observers: [NSObjectProtocol] = []
  /// Observations don't retain what they watch, so each keeps its app alive.
  private var policyWatches: [pid_t: (app: NSRunningApplication, watch: NSKeyValueObservation)] = [:]
  private let passive: Bool
  private var cancellables: Set<AnyCancellable> = []
  private var agentTimer: Timer?
  /// Callers waiting on the feed rewrite under way; nil when none runs.
  private var agentWaiters: [() -> Void]?
  private let windowQueue = DispatchQueue(label: "dev.barista.agent.windows", qos: .userInitiated)
  private var sizeRulesSyncedAt = Date.distantPast
  private var windowsToken: Int32 = 0
  private var recentItems: [DockItem] = []
  private var nativeBadgeQueue = DispatchQueue(label: "dev.barista.agent.native-badges", qos: .utility)
  private var nativeBadgesRefreshing = false
  private static let recentAppsKey = "BaristaDockRecentApps"
  private static let maxRecentApps = 3
  private static let trashURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")

  init(passive: Bool = false, configURL: URL = DockConfigFile.url) {
    self.passive = passive
    self.configURL = configURL
    if passive {
      loadConfig()
      return
    }
    let center = NSWorkspace.shared.notificationCenter
    loadRecentItems()
    let names: [Notification.Name] = [
      NSWorkspace.didLaunchApplicationNotification,
      NSWorkspace.didHideApplicationNotification,
      NSWorkspace.didUnhideApplicationNotification,
    ]
    observers = names.map { name in
      center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        self?.refresh()
      }
    }
    observers.append(center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification,
                                        object: nil, queue: .main) { [weak self] note in
      if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
        self?.recordRecentTermination(of: app)
      }
      self?.refresh()
    })
    observers.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                        object: nil, queue: .main) { [weak self] note in
      let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
      if let id = app?.bundleIdentifier { self?.attention.clear(app: id) }
      self?.refresh()
    })
    observers.append(center.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                        object: nil, queue: .main) { [weak self] _ in
      self?.refreshSpaces()
    })
    for child in [actions.objectWillChange, shelf.objectWillChange] {
      child.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
    }
    objectWillChange.sink { [weak self] _ in self?.looks.removeAll(keepingCapacity: true) }.store(in: &cancellables)
    // A build or a prune changes what the group info rows report.
    actions.onFinish = { [weak self] _ in
      guard let self else { return }
      self.actions.expireInfos()
      self.actions.refreshInfos(self.commands(\.infoCommand))
      self.actions.refreshMenus(self.commands(\.menuCommand))
    }
    // Sessions and native badges update while the dock runs; a stat + lightweight badge check every few seconds.
    agentTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
      self?.loadAgents()
      self?.refreshNativeBadges()
    }
    agentTimer?.tolerance = 2
    // yabai's minimize signals post this; see `Yabai.ensureWindowSignals`.
    notify_register_dispatch(Yabai.windowsNotification, &windowsToken, .main) { [weak self] _ in
      self?.loadWindows()
    }
    reload()
    loadWindows()
    refreshSpaces()
    syncSizeRules()
  }

  /// Every section left to right; the Trash closes the dock.
  var sections: [[DockTile]] {
    [pinned, running, recent, others, minimized, system + (trash.map { [$0] } ?? [])]
  }

  /// Every drawable tile by ID, including the members of open groups. The
  /// dock reads it every frame, so `refresh` builds it when the tiles change.
  private(set) var tilesByID: [String: DockTile] = [:]

  private func indexTiles() {
    var tiles: [String: DockTile] = [:]
    for tile in sections.joined() {
      tiles[tile.id] = tiles[tile.id] ?? tile
      if expanded.contains(tile.id) {
        for child in tile.visibleChildren { tiles[child.id] = tiles[child.id] ?? child }
      }
    }
    tilesByID = tiles
  }

  /// Runs on every reveal; rereads the config and theme only when their files changed.
  func reload() {
    loadConfig()
    loadTheme()
    refreshTrash()
    loadAgents()
    refreshNativeBadges()
    shelf.load(maxAge: settings.shelfDays * 86400)
    refresh()
    actions.refreshBadges(commands(\.badgeCommand))
    actions.refreshInfos(commands(\.infoCommand))
    actions.refreshMenus(commands(\.menuCommand))
    warmImages()
  }

  /// Drawing every workspace icon takes a few hundred milliseconds, which the
  /// first reveal would otherwise spend at once. Icons are drawn here a few
  /// milliseconds at a time, outside menu tracking and drags.
  /// Members go before their groups, whose grids would otherwise draw them in one turn.
  private func warmImages() {
    let idle = unwarmed.isEmpty
    unwarmed = sections.joined().flatMap { $0.descendants.reversed() + [$0] }.reversed()
    if idle { warmNextImages() }
  }

  private func warmNextImages() {
    let start = CFAbsoluteTimeGetCurrent()
    while !unwarmed.isEmpty, CFAbsoluteTimeGetCurrent() - start < 0.008 {
      _ = image(for: unwarmed.removeLast())
    }
    guard !unwarmed.isEmpty else { return }
    RunLoop.main.perform(inModes: [.default]) { [weak self] in self?.warmNextImages() }
  }

  /// What a tile's face shows besides its size and place.
  struct Look {
    let image: TileImage
    let badge: String?
    let badgeColor: Color
    let finished: Bool
    let state: ActionRunner.State?
  }

  /// Every tile's look on every frame of a reveal or a magnification sweep
  /// costs a few tenths of a millisecond; each is kept until the store next changes.
  private var looks: [String: Look] = [:]

  func look(for tile: DockTile) -> Look {
    if let cached = looks[tile.id] { return cached }
    let badge = badgeText(for: tile)
    let look = Look(image: image(for: tile), badge: badge,
                    badgeColor: badge == nil ? .clear : badgeColor(for: tile),
                    finished: badge == nil && hasFinished(tile), state: actionState(for: tile))
    looks[tile.id] = look
    return look
  }

  /// A tile's badge: its badge command's output, the shelf's item count,
  /// how many agent sessions wait on you (summed over a group's apps), or
  /// the native macOS app notification badge (`lsappinfo StatusLabel`).
  func badgeText(for tile: DockTile) -> String? {
    if let text = actions.badges[tile.id] { return text }
    if tile.item.kind == .shelf { return shelf.entries.isEmpty ? nil : "\(shelf.entries.count)" }
    let count = waiting(on: tile)
    if count > 0 { return "\(count)" }
    return nativeBadge(for: tile)
  }

  /// Red when the badge counts waiting agent sessions or macOS app notifications.
  func badgeColor(for tile: DockTile) -> Color {
    if actions.badges[tile.id] != nil || tile.item.kind == .shelf { return theme.accent }
    if waiting(on: tile) > 0 || nativeBadge(for: tile) != nil { return theme.failure }
    return theme.accent
  }

  /// Native macOS notification badge for an app tile (or rolled up over a group's apps).
  func nativeBadge(for tile: DockTile) -> String? {
    guard settings.showNativeBadges, tile.section != .minimized else { return nil }
    if tile.item.kind == .group {
      let badges = tile.descendants.compactMap { child -> String? in
        guard child.item.kind == .app, let id = child.item.bundleID else { return nil }
        return nativeBadges[id]
      }
      guard !badges.isEmpty else { return nil }
      let numericTotal = badges.compactMap(Int.init).reduce(0, +)
      if numericTotal > 0 { return "\(numericTotal)" }
      return badges.first
    }
    guard tile.item.kind == .app, let id = tile.item.bundleID else { return nil }
    return nativeBadges[id]
  }

  /// Agent sessions in this app, or in this group's apps, that wait on you.
  func waiting(on tile: DockTile) -> Int {
    if tile.section == .minimized { return 0 }
    if tile.item.kind == .group { return tile.children.reduce(0) { $0 + waiting(on: $1) } }
    return tile.item.bundleID.flatMap { agents.needs[$0] } ?? 0
  }

  /// An agent session in this app, or in one of this group's apps, finished.
  func hasFinished(_ tile: DockTile) -> Bool {
    if tile.section == .minimized { return false }
    if tile.item.kind == .group { return tile.children.contains(where: hasFinished) }
    return tile.item.bundleID.map(attention.apps.contains) ?? false
  }

  /// Sessions waiting on you that the attention card offers, oldest feed
  /// order first; Later or Open sets a question aside until it changes.
  var waitingSessions: [AgentSession] {
    agents.sessions.filter { !$0.needs.isEmpty && setAside[$0.id] != $0.needs }
  }

  func setAside(_ session: AgentSession) {
    setAside[session.id] = session.needs
  }

  /// Clears a finished session's mark without bringing it forward.
  func markSeen(_ session: AgentSession) {
    attention.clear(session: session.id)
  }

  /// Sessions shown in a group's callout: those of its apps, the ones waiting
  /// on you first (the feed already lists them first).
  func sessions(in group: DockTile) -> [AgentSession] {
    let apps = Set(group.descendants.compactMap(\.item.bundleID))
    return agents.sessions.filter { apps.contains($0.app) }
  }

  func info(in group: DockTile) -> [InfoRow] {
    actions.infos[group.id] ?? []
  }

  /// A click on an info row. Returns true when it opened something, so the
  /// callout can close; runs keep it open to show their progress.
  func activate(_ row: InfoRow, in group: DockTile) -> Bool {
    if let title = row.action, !title.isEmpty {
      guard let member = group.descendants.first(where: { $0.name == title }) else {
        NSSound.beep()
        return false
      }
      open(member)
      return member.item.kind != .action
    }
    if let command = row.run, !command.isEmpty {
      start(rowID(row, in: group), item: DockItem(kind: .action, title: row.title, command: command), title: row.title)
      return false
    }
    guard let target = row.open, !target.isEmpty else { return false }
    if target.contains("://"), let url = URL(string: target) {
      NSWorkspace.shared.open(url)
    } else {
      PopoverController.open(URL(fileURLWithPath: (target as NSString).expandingTildeInPath))
    }
    return true
  }

  /// The run a row shows: the member it names, or its own command's.
  func runID(for row: InfoRow, in group: DockTile) -> String? {
    if let title = row.action, let member = group.descendants.first(where: { $0.name == title }) {
      return member.id
    }
    return (row.run ?? "").isEmpty ? nil : rowID(row, in: group)
  }

  func actionState(for row: InfoRow, in group: DockTile) -> ActionRunner.State? {
    runID(for: row, in: group).flatMap { actions.states[$0] }
  }

  /// What a tile's status ring shows: its own run, else its menu entries',
  /// else (for a group) its members'. Running wins over failed over passed.
  func actionState(for tile: DockTile) -> ActionRunner.State? {
    var states = [actions.states[tile.id]]
    states += Self.menuActions(menuEntries(for: tile)).map { actions.states[menuID($0, of: tile)] }
    states += tile.children.map { actionState(for: $0) }
    let known = states.compactMap { $0 }
    if let active = known.first(where: \.isActive) { return active }
    if let failed = known.first(where: { if case .failed = $0 { return true } else { return false } }) {
      return failed
    }
    return known.first
  }

  /// A tile's extra right-click entries: its `menu`, then its `menu_command`'s.
  func menuEntries(for tile: DockTile) -> [DockItem] {
    (tile.item.menu ?? []) + (actions.menus[tile.id] ?? [])
  }

  func menuID(_ entry: DockItem, of tile: DockTile) -> String {
    tile.id + "/" + (entry.title ?? entry.command ?? "")
  }

  /// A right-click entry: runs it, or shows the output of its last failure.
  func runMenuEntry(_ entry: DockItem, of tile: DockTile) {
    start(menuID(entry, of: tile), item: entry, title: entry.title ?? tile.name)
  }

  /// Every action in a menu, through its submenus.
  static func menuActions(_ entries: [DockItem]) -> [DockItem] {
    entries.flatMap { $0.kind == .group ? menuActions($0.items ?? []) : [$0] }
  }

  func focus(_ session: AgentSession) {
    attention.clear(session: session.id)
    guard !session.focus.isEmpty else { return }
    launch("/bin/zsh", ["-lc", session.focus])
  }

  func refresh() {
    let apps = NSWorkspace.shared.runningApplications
    watchPolicies(of: apps)
    var unclaimed: [String: NSRunningApplication] = [:]
    var pidsByKey: [String: [pid_t]] = [:]
    var keysByPath: [String: String] = [:]
    var launchOrder: [String] = []
    let me = ProcessInfo.processInfo.processIdentifier
    // The agent itself turns regular while a Files or viewer window is open.
    for app in apps where app.activationPolicy == .regular && !app.isTerminated && app.processIdentifier != me {
      guard let key = app.bundleIdentifier ?? app.bundleURL?.path else { continue }
      pidsByKey[key, default: []].append(app.processIdentifier)
      if let existing = unclaimed[key] {
        if app.isActive && !existing.isActive { unclaimed[key] = app }
        continue
      }
      unclaimed[key] = app
      if let path = app.bundleURL?.path { keysByPath[path] = key }
      launchOrder.append(key)
    }
    func claim(_ item: DockItem) -> (app: NSRunningApplication?, pids: [pid_t]) {
      guard item.kind == .app else { return (nil, []) }
      if let id = item.bundleID, let app = unclaimed.removeValue(forKey: id) {
        return (app, pidsByKey[id] ?? [app.processIdentifier])
      }
      if let path = item.expandedPath, let key = keysByPath[path],
         let app = unclaimed.removeValue(forKey: key) {
        return (app, pidsByKey[key] ?? [app.processIdentifier])
      }
      return (nil, [])
    }

    func tiles(_ items: [DockItem], section: DockTile.Section, in parent: DockTile? = nil) -> [DockTile] {
      items.map { item in
        let claimed = claim(item)
        var tile = self.tile(for: item, section: section, app: claimed.app, pids: claimed.pids)
        if item.kind == .group {
          if let parent { tile.shortName = DockTile.shortTitle(tile.name, under: parent.name) }
          let children = tiles(item.items ?? [], section: section, in: tile)
          tile = DockTile(id: tile.id, item: item, url: nil, section: section, pid: nil,
                          isActive: children.contains(where: \.isActive), isHidden: false, children: children,
                          shortName: tile.shortName)
        }
        tile.parentGroup = parent?.id
        return tile
      }
    }
    let pinned = tiles(config.pinned, section: .pinned)
    let others = tiles(config.others, section: .others)
    let system = tiles(config.system, section: .system)
    let running = !settings.showRunning ? [] : launchOrder.compactMap { key -> DockTile? in
      guard let app = unclaimed[key], let url = app.bundleURL else { return nil }
      let item = DockItem(kind: .app, path: DockConfigFile.tilde(url.path), bundleID: app.bundleIdentifier)
      return tile(for: item, section: .running, app: app, pids: pidsByKey[key] ?? [app.processIdentifier])
    }
    let knownKeys = Set((pinned + running + others + system).flatMap { [$0.id] + $0.descendants.map(\.id) })
    let recent: [DockTile] = !settings.showRecentApps ? [] : recentItems.compactMap { item in
      guard !knownKeys.contains(item.key),
            let url = resolvedURL(for: item),
            FileManager.default.fileExists(atPath: url.path)
      else { return nil }
      return tile(for: item, section: .recent, app: nil)
    }
    let trash = !settings.showTrash ? nil : DockTile(
      id: "trash", item: DockItem(kind: .folder, path: "~/.Trash", title: "Trash"),
      url: Self.trashURL, section: .trash, pid: nil, isActive: false, isHidden: false)
    let minimized = !settings.showMinimized ? [] : minimizedTiles(apps: apps, me: me)

    let space = spaces.first(where: \.hasFocus)
    let expanded = Set((pinned + others + system).filter { group in
      guard group.item.kind == .group, group.item.expand != false, !group.visibleChildren.isEmpty else { return false }
      if settings.expandActiveGroup, group.isActive { return true }
      return space?.matches(group.item.spaces ?? []) ?? false
    }.map(\.id))

    let changed = pinned != self.pinned || running != self.running || recent != self.recent
      || others != self.others || minimized != self.minimized || system != self.system
      || trash != self.trash || expanded != self.expanded
    if pinned != self.pinned { self.pinned = pinned }
    if running != self.running { self.running = running }
    if recent != self.recent { self.recent = recent }
    if others != self.others { self.others = others }
    if minimized != self.minimized { self.minimized = minimized }
    if system != self.system { self.system = system }
    if trash != self.trash { self.trash = trash }
    if expanded != self.expanded { self.expanded = expanded }
    if changed { indexTiles() }
  }

  /// A tile for each minimized window, in the order the windows were
  /// minimized: tiles already shown keep their places and new ones follow,
  /// by yabai's window id, which grows as windows open.
  private func minimizedTiles(apps: [NSRunningApplication], me: pid_t) -> [DockTile] {
    let appsByPID = Dictionary(apps.map { ($0.processIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
    let windows = windowsByPID.values.joined().filter { $0.isMinimized }
    let shown = Dictionary(minimized.enumerated().compactMap { index, tile in tile.window.map { ($0.id, index) } },
                           uniquingKeysWith: { first, _ in first })
    let ordered = windows.sorted { a, b in
      switch (shown[a.id], shown[b.id]) {
      case let (x?, y?): return x < y
      case (_?, nil): return true
      case (nil, _?): return false
      case (nil, nil): return a.id < b.id
      }
    }
    return ordered.compactMap { window -> DockTile? in
      let own = window.pid == me
      guard let app = appsByPID[window.pid], own || app.activationPolicy == .regular else { return nil }
      // The agent is a bare executable: its Hub and settings windows get symbols.
      let icon = !own ? nil
        : window.title.hasSuffix(BaristaHubController.titleSuffix) ? "sf:sparkles" : "sf:gearshape"
      let path = own ? nil : app.bundleURL.map { DockConfigFile.tilde($0.path) }
      let item = DockItem(kind: .app, path: path, bundleID: own ? nil : app.bundleIdentifier,
                          title: window.title.isEmpty ? window.app : window.title, icon: icon)
      var tile = DockTile(id: "window:\(window.id)", item: item, url: own ? nil : app.bundleURL,
                          section: .minimized, pid: nil, isActive: false, isHidden: false)
      tile.window = window
      return tile
    }
  }

  /// Closing the last window of a menu bar app (LM Studio, Docker) turns it
  /// into an accessory without quitting, and no workspace notification says so.
  private func watchPolicies(of apps: [NSRunningApplication]) {
    let pids = Set(apps.map(\.processIdentifier))
    for (pid, entry) in policyWatches where !pids.contains(pid) {
      // Before the app goes: a watched object must not outlive its observation.
      entry.watch.invalidate()
      policyWatches[pid] = nil
    }
    for app in apps where policyWatches[app.processIdentifier] == nil && app.bundleURL != nil {
      let watch = app.observe(\.activationPolicy) { [weak self] _, _ in
        DispatchQueue.main.async { self?.refresh() }
      }
      policyWatches[app.processIdentifier] = (app, watch)
    }
  }

  /// One yabai query per reveal; the context menu reads the cached result.
  func refreshWindows() {
    loadWindows()
    refreshSpaces()
    syncSizeRules()
  }

  /// Rebuilds the tiles only when the minimized windows changed.
  private func loadWindows() {
    windowQueue.async { [weak self] in
      guard let windows = Yabai.query("windows", as: [YabaiWindow].self) else { return }
      let grouped = Dictionary(grouping: windows.filter { $0.subrole == "AXStandardWindow" }, by: \.pid)
      DispatchQueue.main.async {
        guard let self, grouped != self.windowsByPID else { return }
        let before = self.minimizedWindows
        self.windowsByPID = grouped
        if self.minimizedWindows != before { self.refresh() }
      }
    }
  }

  private var minimizedWindows: [YabaiWindow] {
    windowsByPID.values.joined().filter(\.isMinimized).sorted { $0.id < $1.id }
  }

  /// Spaces for the Move to Space menu and for groups that open on a space.
  func refreshSpaces() {
    windowQueue.async { [weak self] in
      guard let spaces = Yabai.query("spaces", as: [YabaiSpace].self) else { return }
      DispatchQueue.main.async {
        guard let self, spaces != self.spaces else { return }
        self.spaces = spaces
        self.refresh()
      }
    }
  }

  /// Called for every tile on every frame, so icons are cached as single
  /// bitmaps at the largest size the dock draws them. Workspace icons hold
  /// many representations and would otherwise be redrawn at each new
  /// magnified size.
  func image(for tile: DockTile) -> TileImage {
    let key = imageKey(for: tile)
    if let cached = images[key] { return cached }
    let image: TileImage
    if tile.section == .trash {
      let name = trashFull ? NSImage.trashFullName : NSImage.trashEmptyName
      image = .image(NSImage(named: name) ?? NSWorkspace.shared.icon(forFile: Self.trashURL.path))
    } else if tile.section == .minimized {
      let base = TileImage.custom(tile.item.icon) ?? defaultImage(for: tile)
      if case .image(let appIcon) = base {
        let card = TileImage.minimizedWindow(appIcon: appIcon, pixels: iconPixels)
        if images.count > 256 { images.removeAll() }
        images[key] = card
        return card
      }
      image = base
    } else if tile.item.kind == .folder, tile.item.displayAs == .stack,
              (tile.item.icon ?? "").isEmpty, let url = tile.url,
              let entries = StackContents.loadDetailed(url, sort: StackSort(tile.item.sort ?? .added)),
              !entries.isEmpty,
              let stacked = TileImage.stack(icons: entries.prefix(3).map(\.icon), pixels: iconPixels) {
      if images.count > 256 { images.removeAll() }
      images[key] = stacked
      return stacked
    } else if let custom = TileImage.custom(tile.item.icon) {
      image = custom
    } else if tile.item.kind == .group {
      image = .group(tile.visibleChildren.prefix(4).map(self.image(for:)))
    } else {
      image = defaultImage(for: tile)
    }
    var result = image.rasterized(pixels: iconPixels)
    if case .image(let drawn) = result, let symbol = tile.item.borrowedIconBadge {
      result = .badged(drawn, symbol: symbol)
    }
    if images.count > 256 { images.removeAll() }
    images[key] = result
    return result
  }

  /// Groups in the dock and their subgroups, for "Add to Group" menus.
  var groups: [DockTile] {
    (pinned + others + system).flatMap { [$0] + $0.descendants }.filter { $0.item.kind == .group }
  }

  func group(id: String) -> DockTile? { groups.first { $0.id == id } }

  /// "Oracle › Tools" for a subgroup; a top-level group's own name.
  func path(of group: DockTile) -> String {
    guard let parent = group.parentGroup.flatMap(self.group(id:)) else { return group.name }
    return path(of: parent) + " › " + group.name
  }

  // MARK: Actions

  /// Opens a tile's target with macOS Dock modifier parity:
  /// - ⌘-click on an app/file/folder reveals it in Finder
  /// - ⌥-click on an app hides the current frontmost app first
  /// - ⌥⌘-click on an app hides all other apps
  /// - Clicking a running app whose windows are all minimized restores its first window.
  func open(_ tile: DockTile) {
    if let window = tile.window {
      focus(window)
      return
    }
    let flags = NSEvent.modifierFlags.intersection([.command, .option])
    if flags == .command, tile.section != .trash, tile.url?.isFileURL == true {
      reveal(tile)
      return
    }
    switch tile.item.kind {
    case .app:
      guard let url = tile.url else { return }
      if let id = tile.item.bundleID { attention.clear(app: id) }
      if flags == [.command, .option] {
        hideOthers(except: tile)
      } else if flags == .option,
                let front = NSWorkspace.shared.frontmostApplication,
                front.processIdentifier != tile.pid,
                front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
        front.hide()
      }
      if let running = runningApplication(tile) {
        if running.isHidden { running.unhide() }
        let appWindows = windows(of: tile)
        if !appWindows.isEmpty, appWindows.allSatisfy(\.isMinimized), let firstMin = appWindows.first {
          focus(firstMin)
          return
        }
      }
      let configuration = NSWorkspace.OpenConfiguration()
      configuration.activates = true
      NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    case .file:
      if let url = tile.url { PopoverController.open(url) }
    // The Trash stays Finder's: reading it takes Full Disk Access.
    case .folder where tile.section != .trash && settings.filesBrowser == "barista"
      && !NSEvent.modifierFlags.contains(.option):
      if let url = tile.url { _ = SuiteHandoff.openInCrate(url) }
    case .folder, .url:
      if let url = tile.url { NSWorkspace.shared.open(url) }
    case .action:
      start(tile.id, item: tile.item, title: tile.name)
    case .group, .shelf, .controls, .spacer:
      break
    }
  }

  /// A running action beeps, a failed one shows its output, others run.
  private func start(_ id: String, item: DockItem, title: String) {
    switch actions.states[id] {
    case .running?, .stopping?: NSSound.beep()
    case .failed?: actions.showOutput(id)
    default: actions.run(id, item: item, title: title)
    }
  }

  private func rowID(_ row: InfoRow, in group: DockTile) -> String {
    group.id + "/run:" + (row.run ?? "")
  }

  /// Files dropped from Finder: the Trash recycles them, apps open them,
  /// folders copy or move them (you choose), and actions receive their paths
  /// as arguments.
  func drop(_ urls: [URL], on tile: DockTile) {
    guard !urls.isEmpty else { return }
    if tile.section == .trash {
      NSWorkspace.shared.recycle(urls) { [weak self] recycled, error in
        if let error { Self.log("could not move \(urls.map(\.path)) to the Trash: \(error)") }
        guard !recycled.isEmpty else { return }
        DispatchQueue.main.async {
          self?.trashFull = true
          self?.refreshTrash()
        }
      }
      return
    }
    switch tile.item.kind {
    case .app:
      if urls.allSatisfy({ $0.pathExtension == "app" }) {
        let list = tile.list ?? .pinned
        let index = tile.list == nil ? nil : config[list].firstIndex { $0.key == tile.id }
        add(urls, to: list, at: index)
      } else if let app = tile.url {
        NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
      }
    case .folder:
      guard let folder = tile.url else { return }
      Self.askTransfer(urls, into: folder)
    case .action:
      actions.run(tile, arguments: urls.map(\.path))
    case .group:
      let items = urls.map(DockItem.init(droppedURL:))
      edit { config in items.forEach { config.add($0, toGroup: tile.id) } }
    case .shelf:
      shelf.add(urls)
    case .file, .url, .controls, .spacer:
      break
    }
  }

  /// What a member dragged inside a group callout carries, before its ID.
  static let memberDragPrefix = "barista-dock-member:"

  /// Text dropped on the shelf becomes a snippet; elsewhere it is ignored.
  func drop(text: String, on tile: DockTile) {
    if tile.item.kind == .shelf, !text.hasPrefix(Self.memberDragPrefix) { shelf.add(text: text) }
  }

  func add(_ urls: [URL], to list: DockConfig.List, at index: Int?) {
    edit { $0.insert(urls.map(DockItem.init(droppedURL:)), at: index, in: list) }
  }

  func addToGroup(_ tile: DockTile, group: DockTile) {
    edit { $0.add(tile.item, toGroup: group.id) }
  }

  func newGroup(with tile: DockTile) {
    guard let title = Self.prompt("New Group", message: "Name the group for \(tile.name).", value: "") else { return }
    edit { config in
      if !config.makeGroup(title: title, with: tile.item) { NSSound.beep() }
    }
  }

  func takeOut(_ tile: DockTile, from group: DockTile) {
    edit { $0.takeOut(tile.id, fromGroup: group.id) }
  }

  func setHidden(_ tile: DockTile, _ hidden: Bool) {
    edit { $0.setHidden(tile.id, hidden) }
  }

  func ungroup(_ group: DockTile) {
    edit { $0.ungroup(group.id) }
  }

  func rename(_ group: DockTile) {
    let current = group.item.title ?? group.name
    guard let title = Self.prompt("Rename Group", message: "Group names are unique across the dock.", value: current),
          title != current else { return }
    edit { config in
      if !config.renameGroup(group.id, to: title) { NSSound.beep() }
    }
  }

  /// Whether the dock holds a shelf or controls tile; a removed one can be added back.
  func has(_ kind: DockItem.Kind) -> Bool {
    (pinned + others + system).contains { $0.item.kind == kind }
  }

  func addToSystem(_ kind: DockItem.Kind) {
    edit { $0.insert([DockItem(kind: kind)], at: kind == .shelf ? 0 : nil, in: .system) }
  }

  func keepInDock(_ tile: DockTile) {
    edit { $0.insert([tile.item], at: nil, in: .pinned) }
  }

  func remove(_ tile: DockTile) {
    if tile.section == .recent {
      removeRecent(tile)
      return
    }
    edit { $0.remove(key: tile.id) }
  }

  /// `index` counts what the dock draws: for a member, its group's visible members.
  /// Dragging a running or recent app into the pinned zone pins it at `index`.
  func move(_ tile: DockTile, to index: Int) {
    if let group = tile.parentGroup.flatMap(group(id:)) {
      let rest = group.visibleChildren.map(\.id).filter { $0 != tile.id }
      edit { $0.place(tile.id, before: index < rest.count ? rest[index] : nil, inGroup: group.id) }
      return
    }
    if tile.section == .running || tile.section == .recent {
      recentItems.removeAll { $0.key == tile.id }
      saveRecentItems()
      edit { $0.insert([tile.item], at: index, in: .pinned) }
      return
    }
    guard let list = tile.list else { return }
    edit { $0.move(key: tile.id, to: index, in: list) }
  }

  /// A member dropped on another in the group's callout: onto a subgroup it
  /// moves in; onto anything else it takes that member's place.
  func drop(member id: String, on target: DockTile, in group: DockTile) {
    guard id != target.id, let member = group.children.first(where: { $0.id == id }) else { return }
    if target.item.kind == .group {
      addToGroup(member, group: target)
      return
    }
    let ids = group.children.map(\.id)
    guard let from = ids.firstIndex(of: id), let to = ids.firstIndex(of: target.id) else { return }
    let before = from < to ? (to + 1 < ids.count ? ids[to + 1] : nil) : target.id
    edit { $0.place(id, before: before, inGroup: group.id) }
  }

  /// Opens a window in the tile's app, launching it when it isn't running.
  func newWindow(_ tile: DockTile) {
    guard let app = runningApplication(tile) else { return open(tile) }
    newWindow(app)
  }

  /// Opens a window the way the app's own New Window item does; the agent
  /// itself opens a Crate window at Home.
  func newWindow(_ app: NSRunningApplication) {
    if app.processIdentifier == ProcessInfo.processInfo.processIdentifier || app.bundleIdentifier == HubApp.bundleID {
      _ = SuiteHandoff.openInCrate(FileManager.default.homeDirectoryForCurrentUser, newWindow: true)
      return
    }
    NewWindow.open(app)
  }

  func hide(_ tile: DockTile) { runningApplication(tile)?.hide() }
  func unhide(_ tile: DockTile) { runningApplication(tile)?.unhide() }
  func hideOthers(except tile: DockTile) {
    let keepPIDs = Set(tile.pids.isEmpty ? (tile.pid.map { [$0] } ?? []) : tile.pids)
    let me = ProcessInfo.processInfo.processIdentifier
    for app in NSWorkspace.shared.runningApplications
    where app.activationPolicy == .regular && !app.isTerminated && app.processIdentifier != me
      && !keepPIDs.contains(app.processIdentifier) {
      app.hide()
    }
  }
  func quit(_ tile: DockTile) { runningApplication(tile)?.terminate() }
  func forceQuit(_ tile: DockTile) { runningApplication(tile)?.forceTerminate() }

  func setFolderSort(_ tile: DockTile, sort: DockItem.Sort) {
    edit { $0.setFolderSort(tile.id, to: sort) }
  }

  func setFolderViewMode(_ tile: DockTile, mode: DockItem.ViewMode) {
    edit { $0.setFolderViewMode(tile.id, to: mode) }
  }

  func setFolderDisplayAs(_ tile: DockTile, mode: DockItem.DisplayAs) {
    edit { $0.setFolderDisplayAs(tile.id, to: mode) }
  }

  func addSpacer(small: Bool = false) {
    edit { $0.insert([DockItem.spacer(small: small)], at: nil, in: .pinned) }
  }

  func toggleSpacerSize(_ tile: DockTile) {
    edit { $0.toggleSpacerSize(tile.id) }
  }

  /// Adds or removes an application from macOS Login Items via System Events
  /// (only invoked on explicit user click in Options → Login Items).
  func setOpenAtLogin(_ tile: DockTile, enabled: Bool) {
    guard let url = tile.url, url.isFileURL else { return }
    let escapedPath = url.path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    let escapedName = tile.name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    let script: String
    if enabled {
      script = """
      tell application "System Events"
        if not (exists (login items whose path is "\(escapedPath)")) then
          make login item at end with properties {path:"\(escapedPath)", hidden:false}
        end if
      end tell
      """
    } else {
      script = """
      tell application "System Events"
        delete (every login item whose path is "\(escapedPath)" or name is "\(escapedName)")
      end tell
      """
    }
    launch("/usr/bin/osascript", ["-e", script])
  }

  func openLoginItemsSettings() {
    if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
      NSWorkspace.shared.open(url)
    }
  }

  /// Restores every minimized window belonging to the same app as `window`.
  func restoreAllMinimized(for window: YabaiWindow) {
    let matches = minimized.compactMap(\.window).filter { $0.pid == window.pid }
    guard !matches.isEmpty else { return }
    if window.pid == ProcessInfo.processInfo.processIdentifier {
      for win in matches {
        NSApp.window(withWindowNumber: win.id)?.deminiaturize(nil)
      }
      NSApp.activate(ignoringOtherApps: true)
      loadWindows()
      return
    }
    windowQueue.async { [weak self] in
      for win in matches {
        Yabai.run(["window", "--deminimize", String(win.id)])
      }
      if let last = matches.last {
        Yabai.run(["window", "--focus", String(last.id)])
      }
      DispatchQueue.main.async { self?.loadWindows() }
    }
  }

  /// Activates the app and triggers macOS App Exposé ("Show All Windows").
  func showAllWindows(of tile: DockTile) {
    guard let app = runningApplication(tile) else { return }
    app.unhide()
    app.activate()
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
      typealias CoreDockSendFn = @convention(c) (CFString, UnsafeMutableRawPointer?) -> Void
      if let handle = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY),
         let sym = dlsym(handle, "CoreDockSendNotification") {
        let send = unsafeBitCast(sym, to: CoreDockSendFn.self)
        send("com.apple.expose.front.awake" as CFString, nil)
      }
    }
  }

  /// Non-destructively imports any new apps or folders pinned in macOS's native Dock.
  @discardableResult
  func syncFromNativeDock() -> Int {
    let native = DockConfigFile.seedFromNativeDock()
    var imported = 0
    edit { config in
      imported = config.mergeFromNativeDock(native)
    }
    return imported
  }

  /// Replaces pinned apps and stacks with macOS's current native Dock layout while keeping settings and system tiles.
  func replaceFromNativeDock() {
    let native = DockConfigFile.seedFromNativeDock()
    edit { config in
      config.pinned = native.pinned
      config.others = native.others
      config.dedupe()
    }
  }

  func removeRecent(_ tile: DockTile) {
    recentItems.removeAll { $0.key == tile.id }
    saveRecentItems()
    refresh()
  }

  func clearRecents() {
    recentItems.removeAll()
    saveRecentItems()
    refresh()
  }

  static var dockLaunchAgentURL: URL {
    let env = ProcessInfo.processInfo.environment
    if let override = env["BARISTA_AGENT_PLIST"], !override.isEmpty {
      return URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
    }
    return FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/LaunchAgents/dev.barista.agent.plist")
  }

  static var isBaristaDockEnabled: Bool {
    FileManager.default.fileExists(atPath: dockLaunchAgentURL.path)
  }

  static func setBaristaDockEnabled(_ enabled: Bool, onExit: (() -> Void)? = nil) {
    let script = ProcessInfo.processInfo.environment["BARISTA_AGENT_SCRIPT"]
      ?? NSHomeDirectory() + "/.config/sketchybar/scripts/barista_agent.sh"
    launch("/bin/bash", [script, "dock", enabled ? "barista" : "native"], onExit: onExit)
  }

  func reveal(_ tile: DockTile) {
    if let url = tile.url, url.isFileURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
  }

  /// Restores a minimized window first: yabai can't focus one in the Dock.
  /// The agent's own windows go through AppKit, since yabai would wait on
  /// this process's main thread to answer Accessibility.
  func focus(_ window: YabaiWindow) {
    if window.pid == ProcessInfo.processInfo.processIdentifier {
      guard let own = NSApp.window(withWindowNumber: window.id) else { return }
      own.deminiaturize(nil)
      own.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
      loadWindows()
      return
    }
    windowQueue.async { [weak self] in
      if window.isMinimized { Yabai.run(["window", "--deminimize", String(window.id)]) }
      Yabai.run(["window", "--focus", String(window.id)])
      DispatchQueue.main.async { self?.loadWindows() }
    }
  }

  // MARK: Windows

  func windows(of tile: DockTile) -> [YabaiWindow] {
    let ids = tile.pids.isEmpty ? (tile.pid.map { [$0] } ?? []) : tile.pids
    return ids.flatMap { windowsByPID[$0] ?? [] }
  }

  /// The window that single-window actions apply to: the focused one, else
  /// the first one on screen.
  func primaryWindow(of tile: DockTile) -> YabaiWindow? {
    let windows = windows(of: tile)
    return windows.first(where: \.hasFocus) ?? windows.first { !$0.isMinimized } ?? windows.first
  }

  var focusedSpace: YabaiSpace? { spaces.first(where: \.hasFocus) }

  func close(_ window: YabaiWindow) {
    if window.pid == ProcessInfo.processInfo.processIdentifier {
      NSApp.window(withWindowNumber: window.id)?.close()
      loadWindows()
    } else {
      windowAction("window-close", on: window)
    }
  }

  /// A `yabai_control.sh` window action (`window-center`, `window-toggle-float`, ...).
  func windowAction(_ action: String, on window: YabaiWindow) {
    Yabai.control([([action], window)]) { [weak self] in self?.refreshWindows() }
  }

  func move(_ tile: DockTile, toSpace index: Int) {
    let steps = windows(of: tile).filter { $0.space != index }.map { (["window-space", String(index)], Optional($0)) }
    guard !steps.isEmpty else { return }
    Yabai.control(steps) { [weak self] in self?.refreshWindows() }
  }

  func gatherWindows(_ tile: DockTile) {
    guard let space = focusedSpace else { return }
    move(tile, toSpace: space.index)
  }

  /// The name yabai and Barista's saved state know the app by.
  private func appName(_ tile: DockTile) -> String? {
    windows(of: tile).first?.app ?? runningApplication(tile)?.localizedName
  }

  /// Barista's app default for new windows: `float`, `tile`, or `unset`.
  func setWindowDefault(_ tile: DockTile, mode: String) {
    guard let app = appName(tile) else { return }
    let arguments = mode == "unset" ? ["app-default", "unset", app] : ["app-default", "set", app, mode]
    Yabai.control([(arguments, nil)]) { [weak self] in
      self?.themeStamp = nil
      self?.loadTheme()
    }
  }

  func windowDefault(_ tile: DockTile) -> String? {
    appName(tile).flatMap { windowDefaults[$0] }
  }

  /// Where every window of the app stacks: `normal`, `raised`, `top`, or
  /// `unset` to hand stacking back to the yabai rules. Open windows move too.
  func setWindowLevel(_ tile: DockTile, level: String) {
    guard let app = appName(tile) else { return }
    let arguments = level == "unset" ? ["app-level", "unset", app] : ["app-level", "set", app, level]
    Yabai.control([(arguments, nil)]) { [weak self] in
      self?.themeStamp = nil
      self?.loadTheme()
    }
  }

  func windowLevel(_ tile: DockTile) -> String? {
    appName(tile).flatMap { windowLevels[$0] }
  }

  /// The size the app's new windows take when they float; nil leaves it to the app.
  func setWindowSize(_ tile: DockTile, size: WindowSize?) {
    guard let app = appName(tile) else { return }
    setWindowSize(app: app, size: size)
  }

  func setWindowSize(app: String, size: WindowSize?) {
    updateSettings { $0.windowSizes[app] = size?.rawValue }
  }

  func windowSize(_ tile: DockTile) -> WindowSize? {
    appName(tile).flatMap { settings.windowSizes[$0] }.flatMap(WindowSize.init(rawValue:))
  }

  /// On a change, and at most once a minute while the dock is used, since a
  /// yabai restart forgets the rules and the signals.
  private func syncSizeRules(force: Bool = false) {
    guard force || -sizeRulesSyncedAt.timeIntervalSinceNow > 60 else { return }
    sizeRulesSyncedAt = Date()
    let sizes = settings.windowSizes
    windowQueue.async {
      Yabai.syncSizeRules(sizes)
      Yabai.ensureWindowSignals()
    }
  }

  func editConfig() {
    launch("/usr/bin/open", ["-t", configURL.path])
  }

  func emptyTrash() {
    let alert = NSAlert()
    alert.messageText = "Empty the Trash?"
    alert.informativeText = "Items in the Trash are deleted immediately. You can't undo this."
    alert.alertStyle = .warning
    alert.addButton(withTitle: "Empty Trash")
    alert.addButton(withTitle: "Cancel")
    guard Self.runModal(alert) == .alertFirstButtonReturn else { return }
    launch("/usr/bin/osascript", ["-e", "tell application \"Finder\" to empty trash"]) { [weak self] in
      self?.trashFull = false
      self?.trashCount = 0
      self?.refreshTrash()
    }
  }

  // MARK: Private

  /// The agent has to be active to show an alert; hand focus back afterwards.
  private static func runModal(_ alert: NSAlert) -> NSApplication.ModalResponse {
    let previous = NSWorkspace.shared.frontmostApplication
    NSApp.activate(ignoringOtherApps: true)
    defer { previous?.activate() }
    return alert.runModal()
  }

  private static func prompt(_ title: String, message: String, value: String) -> String? {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = message
    alert.addButton(withTitle: "OK")
    alert.addButton(withTitle: "Cancel")
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
    field.stringValue = value
    alert.accessoryView = field
    alert.window.initialFirstResponder = field
    guard runModal(alert) == .alertFirstButtonReturn else { return nil }
    let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? nil : text
  }

  private func loadConfig() {
    defer { firstLoad = false }
    let url = configURL.resolvingSymlinksInPath()
    do {
      let stamp: DockConfigFile.Stamp
      do {
        stamp = try DockConfigFile.Stamp(url)
      } catch CocoaError.fileReadNoSuchFile where firstLoad {
        try DockConfigFile.createIfMissing(at: url)
        stamp = try DockConfigFile.Stamp(url)
      }
      guard configError != nil || stamp != configStamp else { return }
      config = try DockConfigFile.decode(Data(contentsOf: url))
      configStamp = stamp
      configError = nil
      applySettings()
    } catch {
      reportConfigError(error)
    }
  }

  private func reportConfigError(_ error: Error) {
    let message: String
    if error is DecodingError {
      message = "Correct the JSON in \(configURL.lastPathComponent) and try again."
    } else {
      message = error.localizedDescription
    }
    let warning = "Dock changes paused. \(message)"
    guard configError != warning else { return }
    configError = warning
    Self.log("\(configURL.path): \(error)")
  }

  private func applySettings() {
    resolvedURLs = [:]
    fileNames = [:]
    let sizesChanged = config.settings.windowSizes != settings.windowSizes
    if config.settings != settings { settings = config.settings }
    if sizesChanged { syncSizeRules(force: true) }
  }

  /// A magnified icon's side in pixels on a 2x display.
  private var iconPixels: Int {
    Int((settings.iconSize * max(1, settings.magnification) * 2).rounded(.up))
  }

  /// Everything that changes a tile's picture.
  private func imageKey(for tile: DockTile) -> String {
    if tile.section == .trash { return "trash|\(trashFull)|\(iconPixels)" }
    // An app's minimized windows share one picture.
    if tile.section == .minimized { return "window-card|\(tile.item.icon ?? "")|\(tile.url?.path ?? "")|\(iconPixels)" }
    if tile.item.kind == .shelf { return "shelf|\(shelf.entries.isEmpty)|\(tile.item.icon ?? "")|\(iconPixels)" }
    if tile.item.kind == .folder, tile.item.displayAs == .stack,
       (tile.item.icon ?? "").isEmpty, let url = tile.url {
      let stamp = DockConfigFile.modificationDate(url)?.timeIntervalSince1970 ?? 0
      return "stack|\(tile.id)|\(tile.item.sort?.rawValue ?? "added")|\(stamp)|\(iconPixels)"
    }
    if tile.item.kind == .group, (tile.item.icon ?? "").isEmpty {
      return "group|" + tile.visibleChildren.prefix(4).map(imageKey(for:)).joined(separator: ",")
    }
    return "\(tile.id)|\(tile.item.icon ?? "")|\(tile.url?.path ?? "")|\(iconPixels)"
  }

  func reloadConfigOnly() {
    loadConfig()
  }

  func updateSettings(_ change: (inout DockSettings) -> Void) {
    edit { config in
      change(&config.settings)
      config.settings = config.settings.clamped
    }
  }

  /// A passive Files window and the Dock can both edit this file. Read a
  /// fresh copy for every change and publish only after it is safely saved.
  private func edit(_ change: (inout DockConfig) -> Void) {
    do {
      config = try DockConfigFile.update(configURL, change)
      configStamp = nil
      if configError != nil { configError = nil }
      applySettings()
      if !passive { refresh() }
    } catch {
      reportConfigError(error)
    }
  }

  private func loadTheme() {
    let stamp = DockConfigFile.modificationDate(BaristaAppearance.stateURL)?.timeIntervalSince1970 ?? 0
    let key = "\(settings.theme)|\(stamp)"
    guard key != themeStamp else { return }
    themeStamp = key
    let theme = DockTheme.named(settings.theme, appearance: BaristaAppearance.load())
    if theme != self.theme { self.theme = theme }
    let defaults = BaristaAppearance.windowDefaults()
    if defaults != windowDefaults { windowDefaults = defaults }
    let levels = BaristaAppearance.windowLevels()
    if levels != windowLevels { windowLevels = levels }
  }

  /// `~/.Trash` is unreadable without Full Disk Access; the last known state stays then.
  private func refreshTrash() {
    guard let names = try? FileManager.default.contentsOfDirectory(atPath: Self.trashURL.path) else { return }
    let count = names.filter { $0 != ".DS_Store" }.count
    let full = count > 0
    if full != trashFull { trashFull = full }
    if count != trashCount { trashCount = count }
  }

  private func tile(for item: DockItem, section: DockTile.Section, app: NSRunningApplication?,
                    pids: [pid_t] = []) -> DockTile {
    let url = resolvedURL(for: item)
    let resolvedPIDs = !pids.isEmpty ? pids : (app.map { [$0.processIdentifier] } ?? [])
    var tile = DockTile(id: item.key, item: item, url: url, section: section,
                        pid: app?.processIdentifier, pids: resolvedPIDs,
                        isActive: app?.isActive ?? false, isHidden: app?.isHidden ?? false)
    if (item.title ?? "").isEmpty, let url, url.isFileURL {
      tile.fileName = fileNames[url.path] ?? {
        let name = FileManager.default.displayName(atPath: url.path)
        fileNames[url.path] = name
        return name
      }()
    }
    return tile
  }

  /// Apps that moved since they were pinned are found again by bundle id.
  private func resolvedURL(for item: DockItem) -> URL? {
    switch item.kind {
    case .url: return item.url.flatMap(URL.init(string:))
    case .action, .group, .shelf, .controls, .spacer: return nil
    case .app, .folder, .file:
      if let cached = resolvedURLs[item.key] { return cached }
      var url = item.expandedPath.map { URL(fileURLWithPath: $0) }
      if item.kind == .app, !(url.map { FileManager.default.fileExists(atPath: $0.path) } ?? false),
         let id = item.bundleID {
        url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) ?? url
      }
      resolvedURLs[item.key] = url
      return url
    }
  }

  private func defaultImage(for tile: DockTile) -> TileImage {
    switch tile.item.kind {
    case .action: return .symbol("terminal")
    case .url: return .symbol("globe")
    case .group: return .symbol("square.grid.2x2")
    case .shelf: return .symbol(shelf.entries.isEmpty ? "tray" : "tray.full")
    case .controls: return .symbol("switch.2")
    case .spacer: return .symbol("ellipsis")
    case .app, .folder, .file: return .image(NSWorkspace.shared.icon(forFile: tile.url?.path ?? "/"))
    }
  }

  /// A plain folder: no icon of its own (an `icon` or a package's), so its
  /// callout lists it in a row instead of a big cell.
  func isPlainFolder(_ tile: DockTile) -> Bool {
    guard tile.item.kind == .folder, tile.item.icon?.isEmpty ?? true else { return false }
    return (try? tile.url?.resourceValues(forKeys: [.isPackageKey]))??.isPackage != true
  }

  private func runningApplication(_ tile: DockTile) -> NSRunningApplication? {
    tile.pid.flatMap(NSRunningApplication.init(processIdentifier:))
  }

  /// Shown tiles' (and their members', at any depth) commands by tile ID.
  private func commands(_ field: KeyPath<DockItem, String?>) -> [String: String] {
    var commands: [String: String] = [:]
    for tile in sections.joined() {
      for tile in [tile] + tile.descendants {
        if let command = tile.item[keyPath: field], !command.isEmpty { commands[tile.id] = command }
      }
    }
    return commands
  }

  private func loadAgents() {
    let stamp = DockConfigFile.modificationDate(AgentFeed.url)
    // A feed that stopped updating ages out without ever changing on disk.
    let expired = agents != AgentSnapshot()
      && Date().timeIntervalSince(stamp ?? .distantPast) >= AgentFeed.staleAfter
    guard stamp != agentStamp || expired else { return }
    agentStamp = stamp
    let snapshot = AgentFeed.load()
    var attention = self.attention
    attention.update(snapshot.sessions, frontmost: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
    if snapshot != agents { agents = snapshot }
    if attention != self.attention { self.attention = attention }
    let asking = Dictionary(snapshot.sessions.map { ($0.id, $0.needs) }, uniquingKeysWith: { first, _ in first })
    let kept = setAside.filter { asking[$0.key] == $0.value }
    if kept != setAside { setAside = kept }
  }

  /// Rewrites the agent feed and reads it, so the attention card asks only
  /// what is still open: the bar's rewrite lags up to 30 s, longer while the
  /// bar is not drawn. A feed written in the last few seconds is read as it
  /// is. `done` runs on the main queue, also when the script fails or hangs.
  func refreshAgents(_ done: @escaping () -> Void) {
    if agentWaiters != nil {
      agentWaiters?.append(done)
      return
    }
    if let stamp = DockConfigFile.modificationDate(AgentFeed.url), Date().timeIntervalSince(stamp) < 3 {
      loadAgents()
      done()
      return
    }
    agentWaiters = [done]
    let envScript = ProcessInfo.processInfo.environment["BARISTA_AGENT_SESSIONS_SCRIPT"]
    if envScript == nil || envScript!.isEmpty {
      DispatchQueue.global(qos: .utility).async { [weak self] in
        do {
          try BaristaSessions().writeBadges()
        } catch {
          Self.log("native agent sessions failed: \(error)")
        }
        DispatchQueue.main.async { self?.agentsRefreshed() }
      }
      return
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: AgentFeed.script)
    process.arguments = ["badges"]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.terminationHandler = { [weak self] _ in
      DispatchQueue.main.async { self?.agentsRefreshed() }
    }
    do {
      try process.run()
      // The scan takes a quarter second; one that hangs must not hold the card for good.
      DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
        if process.isRunning { process.terminate() }
      }
    } catch {
      Self.log("could not run \(AgentFeed.script): \(error)")
      agentsRefreshed()
    }
  }

  private func agentsRefreshed() {
    loadAgents()
    let waiters = agentWaiters ?? []
    agentWaiters = nil
    waiters.forEach { $0() }
  }

  /// A drop on a folder asks, at the pointer, whether to copy or move.
  private static func askTransfer(_ urls: [URL], into folder: URL) {
    let what = urls.count == 1 ? "“\(urls[0].lastPathComponent)”" : "\(urls.count) Items"
    let place = FileManager.default.displayName(atPath: folder.path)
    let menu = NSMenu()
    menu.autoenablesItems = false
    for (title, move) in [("Copy \(what) to \(place)", false), ("Move \(what) to \(place)", true)] {
      menu.addItem(MenuChoice.item(title) {
        DispatchQueue.global(qos: .userInitiated).async { transfer(urls, into: folder, move: move) }
      })
    }
    menu.addItem(.separator())
    menu.addItem(MenuChoice.item("Cancel") {})
    // After the drag session ends; the menu tracks its own loop.
    DispatchQueue.main.async { menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil) }
  }

  static func transfer(_ urls: [URL], into folder: URL, move: Bool) {
    var failed = false
    for url in urls where url.deletingLastPathComponent().standardizedFileURL != folder.standardizedFileURL {
      do {
        _ = try FileOperations.place(url, in: folder, move: move)
      } catch {
        failed = true
        log("could not \(move ? "move" : "copy") \(url.path) into \(folder.path): \(error)")
      }
    }
    // The menu that asked is gone; without a sound the drop just did nothing.
    if failed { DispatchQueue.main.async { NSSound.beep() } }
  }

  /// Parses chained `lsappinfo info -only CFBundleIdentifier -only StatusLabel -app <id>` output.
  nonisolated static func parseStatusLabels(_ output: String) -> [String: String] {
    var badges: [String: String] = [:]
    var currentBundle: String?
    for rawLine in output.split(whereSeparator: \.isNewline) {
      let line = rawLine.trimmingCharacters(in: .whitespaces)
      if line.hasPrefix("\"CFBundleIdentifier\"=") {
        let rest = line.dropFirst("\"CFBundleIdentifier\"=".count).trimmingCharacters(in: .whitespaces)
        if rest.hasPrefix("\""), rest.hasSuffix("\""), rest.count >= 2 {
          currentBundle = String(rest.dropFirst().dropLast())
        } else {
          currentBundle = nil
        }
      } else if line.hasPrefix("\"StatusLabel\"="), let bundle = currentBundle {
        // Matches `"StatusLabel"={ "label"="35" }`
        if let marker = line.range(of: "\"label\"=\"") {
          let tail = line[marker.upperBound...]
          if let endQuote = tail.firstIndex(of: "\"") {
            let value = String(tail[..<endQuote]).trimmingCharacters(in: .whitespaces)
            if !value.isEmpty { badges[bundle] = value }
          }
        }
        currentBundle = nil
      }
    }
    return badges
  }

  /// Queries native macOS app Dock badges (`StatusLabel`) in a single non-blocking `lsappinfo` call.
  func refreshNativeBadges() {
    guard !passive else { return }
    guard settings.showNativeBadges else {
      if !nativeBadges.isEmpty { nativeBadges = [:] }
      return
    }
    guard !nativeBadgesRefreshing else { return }
    let bundleIDs = Array(Set(
      NSWorkspace.shared.runningApplications
        .filter { $0.activationPolicy == .regular && !$0.isTerminated }
        .compactMap(\.bundleIdentifier)
    )).sorted()
    guard !bundleIDs.isEmpty else {
      if !nativeBadges.isEmpty { nativeBadges = [:] }
      return
    }
    nativeBadgesRefreshing = true
    var args: [String] = []
    args.reserveCapacity(bundleIDs.count * 7)
    for id in bundleIDs {
      args += ["info", "-only", "CFBundleIdentifier", "-only", "StatusLabel", "-app", id]
    }
    nativeBadgeQueue.async { [weak self] in
      let output = Tool.output("/usr/bin/lsappinfo", args) ?? ""
      let parsed = Self.parseStatusLabels(output)
      DispatchQueue.main.async {
        guard let self else { return }
        self.nativeBadgesRefreshing = false
        if parsed != self.nativeBadges { self.nativeBadges = parsed }
      }
    }
  }

  private func loadRecentItems() {
    guard let data = BaristaDefaults.shared.data(forKey: Self.recentAppsKey),
          let decoded = try? JSONDecoder().decode([DockItem].self, from: data)
    else { return }
    recentItems = Array(decoded.prefix(Self.maxRecentApps))
  }

  private func saveRecentItems() {
    if let data = try? JSONEncoder().encode(recentItems) {
      BaristaDefaults.shared.set(data, forKey: Self.recentAppsKey)
    }
  }

  private func recordRecentTermination(of app: NSRunningApplication) {
    guard app.activationPolicy == .regular,
          let bundleURL = app.bundleURL,
          let bundleID = app.bundleIdentifier,
          bundleID != "com.apple.finder",
          app.processIdentifier != ProcessInfo.processInfo.processIdentifier
    else { return }
    let pinnedKeys = Set((config.pinned + config.others + config.system).flatMap(\.allKeys))
    let item = DockItem(kind: .app, path: DockConfigFile.tilde(bundleURL.path), bundleID: bundleID)
    guard !pinnedKeys.contains(item.key) else { return }
    recentItems.removeAll { $0.key == item.key }
    recentItems.insert(item, at: 0)
    if recentItems.count > Self.maxRecentApps {
      recentItems = Array(recentItems.prefix(Self.maxRecentApps))
    }
    saveRecentItems()
  }

  static func log(_ message: String) {
    FileHandle.standardError.write(Data("barista-agent: \(message)\n".utf8))
  }
}
