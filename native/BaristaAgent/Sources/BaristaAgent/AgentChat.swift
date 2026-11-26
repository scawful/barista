import AppKit
import BaristaCore
import SwiftUI

/// Agent Chat: one Mac window to read and steer every agent session.
///
/// It talks to Pocket Hub (`barista-agent serve`, port 55270) through the
/// same `BaristaClient` the iPhone app uses, so the phone and the Mac see the
/// same sessions, AFS messages, chats and review queue. Live updates come
/// from the hub's SSE stream (`/api/events`), with a slow poll as backup.
///
/// Open it with `barista-agent chat`, `barista-files://agents`, or
/// File > Agent Chat (⌥⌘J).

// MARK: - Connection

enum AgentChatConnection {
  static let stateDir = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".local/state/barista")

  /// Loopback config: the window runs on the hub's own Mac.
  static func config() -> BaristaConnectionConfig {
    let token = (try? String(contentsOf: stateDir.appendingPathComponent("pocket_hub.token"), encoding: .utf8))?
      .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return BaristaConnectionConfig(host: "127.0.0.1", fallbackIP: "127.0.0.1", port: port(), token: token)
  }

  /// The port in `pocket_hub.url`, else the default.
  static func port() -> Int {
    if let text = try? String(contentsOf: stateDir.appendingPathComponent("pocket_hub.url"), encoding: .utf8),
       let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)), let port = url.port {
      return port
    }
    return BaristaConnectionConfig.defaultPort
  }
}

// MARK: - Providers

/// How a provider looks in the list: name, symbol, color.
struct AgentProviderStyle {
  let key: String
  let name: String
  let symbol: String
  let color: Color

  static func of(_ app: String) -> AgentProviderStyle {
    let key = app.lowercased()
    switch key {
    case let k where k.hasPrefix("claude"):
      return .init(key: "claude", name: "Claude", symbol: "sparkle", color: Color(red: 0.85, green: 0.47, blue: 0.34))
    case let k where k.hasPrefix("codex"):
      return .init(key: "codex", name: "Codex", symbol: "terminal.fill", color: Color(red: 0.25, green: 0.62, blue: 0.52))
    case let k where k.hasPrefix("agy"), let k where k.hasPrefix("antigravity"):
      return .init(key: "agy", name: "Antigravity", symbol: "arrow.up.circle.fill", color: Color(red: 0.26, green: 0.52, blue: 0.96))
    case let k where k.hasPrefix("gemini"):
      return .init(key: "gemini", name: "Gemini", symbol: "diamond.fill", color: Color(red: 0.40, green: 0.45, blue: 0.95))
    case let k where k.hasPrefix("cursor"):
      return .init(key: "cursor", name: "Cursor", symbol: "cursorarrow.rays", color: Color(red: 0.55, green: 0.55, blue: 0.62))
    case let k where k.hasPrefix("local"), let k where k.hasPrefix("lm"), let k where k.hasPrefix("ollama"):
      return .init(key: "local", name: "Local", symbol: "desktopcomputer", color: Color(red: 0.55, green: 0.42, blue: 0.80))
    case "scawful", "user", "you":
      return .init(key: "you", name: "You", symbol: "person.fill", color: .accentColor)
    default:
      return .init(key: key, name: app.isEmpty ? "Agent" : app.capitalized, symbol: "cpu", color: .gray)
    }
  }

  /// Filter chips, in order.
  static let filters: [(key: String, name: String)] = [
    ("", "All"), ("claude", "Claude"), ("codex", "Codex"), ("agy", "Antigravity"), ("gemini", "Gemini"), ("cursor", "Cursor"), ("local", "Local"),
  ]
}

// MARK: - Selection

enum AgentChatItem: Hashable {
  case session(String)
  case channel(String)
  case chat(String)
}

/// How a message to a session travels.
enum SteerRoute: String, CaseIterable, Identifiable {
  case direct, afs, dispatch
  var id: String { rawValue }
  var label: String {
    switch self {
    case .direct: return "Direct"
    case .afs: return "AFS bus"
    case .dispatch: return "New run"
    }
  }
  var help: String {
    switch self {
    case .direct: return "Resume this agy conversation with your message (agy -r)"
    case .afs: return "Post to the AFS message bus and ring the session"
    case .dispatch: return "Start a new run with this message"
    }
  }
  var symbol: String {
    switch self {
    case .direct: return "arrow.uturn.forward"
    case .afs: return "tray.and.arrow.up"
    case .dispatch: return "plus.bubble"
    }
  }
}

// MARK: - Views and preferences

/// The window's views, switched from the toolbar or with ⌘1 to ⌘4.
enum AgentChatMode: String, CaseIterable, Identifiable {
  case chat, board, review, fleet
  var id: String { rawValue }
  var title: String { rawValue.capitalized }
  var number: Int { (Self.allCases.firstIndex(of: self) ?? 0) + 1 }
  var symbol: String {
    switch self {
    case .chat: return "bubble.left.and.bubble.right"
    case .board: return "rectangle.split.3x1"
    case .review: return "checkmark.seal"
    case .fleet: return "gauge.with.dots.needle.33percent"
    }
  }
}

/// How the board splits sessions into columns.
enum BoardGrouping: String, CaseIterable, Identifiable {
  case status, provider, project
  var id: String { rawValue }
  var title: String { rawValue.capitalized }
}

/// Agent Chat's `BaristaDefaults.shared` keys. Zoom and sidebar text size are
/// `SidebarPreferences`, shared with Barista Files.
enum AgentChatKeys {
  static let mode = "BaristaAgentChatMode"
  static let hiddenProviders = "BaristaAgentChatHiddenProviders"
  static let idleDays = "BaristaAgentChatIdleDays"
  static let showNotes = "BaristaAgentChatShowNotes"
  static let preferDirect = "BaristaAgentChatPreferDirect"
  static let showSidebar = "BaristaAgentChatShowSidebar"
  static let showInspector = "BaristaAgentChatShowInspector"
  static let sidebarWidth = "BaristaAgentChatSidebarWidth"
  static let inspectorWidth = "BaristaAgentChatInspectorWidth"
  static let reviewListWidth = "BaristaAgentChatReviewListWidth"
  static let boardGrouping = "BaristaAgentChatBoardGrouping"
  static let toggledSections = "BaristaAgentChatToggledSections"

  /// Idle sessions older than this many days stay out of the lists; 0 shows all.
  static let idleChoices = [1, 3, 7, 30, 0]
  static let defaultIdleDays = 7

  static func idleDays(_ store: UserDefaults = BaristaDefaults.shared) -> Int {
    guard store.object(forKey: idleDays) != nil else { return defaultIdleDays }
    let value = store.integer(forKey: idleDays)
    return idleChoices.contains(value) ? value : defaultIdleDays
  }

  static func hiddenProviders(_ store: UserDefaults = BaristaDefaults.shared) -> Set<String> {
    Set((store.string(forKey: hiddenProviders) ?? "").split(separator: "\n").map(String.init))
  }

  static func preferDirect(_ store: UserDefaults = BaristaDefaults.shared) -> Bool {
    store.object(forKey: preferDirect) == nil ? true : store.bool(forKey: preferDirect)
  }
}

/// One board column.
struct BoardColumn: Identifiable {
  let id: String
  let title: String
  /// Provider key for a provider column; its avatar heads the column.
  var app: String = ""
  var tint: Color = .secondary
  let items: [AgentSessionEntry]
}

// MARK: - Model

@MainActor
final class AgentChatModel: ObservableObject {
  let client = BaristaClient(configProvider: { AgentChatConnection.config() })

  @Published var snapshot: PocketSnapshotEnvelope?
  @Published var threads: [ChatThreadEntry] = []
  @Published var selection: AgentChatItem?
  @Published var providerFilter = ""
  @Published var search = ""
  @Published var connected = false
  @Published var connectionError: String?
  @Published var loading = false

  @Published var transcript: [SessionTranscriptLine] = []
  @Published var runLog = ""
  @Published var thread: ChatThreadEntry?
  @Published var detailLoading = false
  @Published var detailError: String?
  @Published var sending = false
  /// The last action's result, shown in the status bar for a few seconds.
  @Published var banner: String? {
    didSet {
      bannerTask?.cancel()
      guard banner != nil else { return }
      bannerTask = Task { [weak self] in
        try? await Task.sleep(nanoseconds: 6_000_000_000)
        guard !Task.isCancelled else { return }
        self?.banner = nil
      }
    }
  }

  @Published var mode: AgentChatMode {
    didSet { store.set(mode.rawValue, forKey: AgentChatKeys.mode) }
  }
  /// `review:<id>` or `handoff:<id>` in the Review view.
  @Published var reviewSelection: String?
  /// Bumped by ⌘F; the search field takes focus.
  @Published var searchFocusRequest = 0

  private let store: UserDefaults
  private var streamTask: Task<Void, Never>?
  private var pollTask: Task<Void, Never>?
  private var pendingRefresh: Task<Void, Never>?
  private var bannerTask: Task<Void, Never>?

  init(store: UserDefaults = BaristaDefaults.shared) {
    self.store = store
    mode = AgentChatMode(rawValue: store.string(forKey: AgentChatKeys.mode) ?? "") ?? .chat
  }

  var configured: Bool { AgentChatConnection.config().isConfigured }

  // MARK: Lifecycle

  func start() {
    guard streamTask == nil else { return }
    Task { await refresh(force: true) }
    let client = self.client
    let sink: @Sendable (BaristaSSEEvent) async -> Void = { [weak self] event in
      await self?.eventArrived(event)
    }
    streamTask = Task {
      while !Task.isCancelled {
        await client.streamEvents(onEvent: sink)
        try? await Task.sleep(nanoseconds: 5_000_000_000)
      }
    }
    pollTask = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: 20_000_000_000)
        await self?.refresh()
      }
    }
  }

  func stop() {
    streamTask?.cancel()
    pollTask?.cancel()
    streamTask = nil
    pollTask = nil
  }

  private func eventArrived(_ event: BaristaSSEEvent) {
    pendingRefresh?.cancel()
    pendingRefresh = Task { [weak self] in
      try? await Task.sleep(nanoseconds: 400_000_000)
      guard !Task.isCancelled else { return }
      await self?.refresh(force: true)
      await self?.loadDetail(quiet: true)
    }
  }

  func refresh(force: Bool = false) async {
    loading = true
    defer { loading = false }
    do {
      snapshot = try await client.snapshot(force: force)
      connected = true
      connectionError = nil
    } catch {
      connected = false
      connectionError = error.localizedDescription
      return
    }
    if let response = try? await client.chatThreads() { threads = response.threads }
    if selection == nil, let first = needsYou.first ?? working.first {
      select(.session(first.id))
    }
  }

  // MARK: Derived lists

  var sessions: [AgentSessionEntry] { snapshot?.report.agents ?? [] }
  var runs: [ManagedRunEntry] { snapshot?.report.runs ?? [] }
  var reviews: [ReviewEntry] { snapshot?.report.review ?? [] }
  var messages: [AFSMessageEntry] { snapshot?.messages ?? [] }

  var handoffs: [HandoffEntry] { (snapshot?.report.handoffs ?? []).filter(\.isOpen) }
  var tokenReport: TokenReportEntry? { snapshot?.report.tokens }

  private func matches(_ agent: AgentSessionEntry) -> Bool {
    let key = AgentProviderStyle.of(agent.app).key
    if !providerFilter.isEmpty, key != providerFilter { return false }
    if providerFilter.isEmpty, AgentChatKeys.hiddenProviders(store).contains(key) { return false }
    let query = search.trimmingCharacters(in: .whitespaces).lowercased()
    if query.isEmpty { return true }
    return [agent.displayTitle, agent.cwd, agent.app, agent.needs].contains { $0.lowercased().contains(query) }
  }

  private func sorted(_ list: [AgentSessionEntry]) -> [AgentSessionEntry] {
    list.sorted { (HubTime.parse($0.updated) ?? .distantPast) > (HubTime.parse($1.updated) ?? .distantPast) }
  }

  nonisolated static func needsAttention(_ agent: AgentSessionEntry) -> Bool {
    let status = agent.status.lowercased()
    return !agent.needs.isEmpty || status.contains("wait") || status.contains("need") || status.contains("block")
  }

  var needsYou: [AgentSessionEntry] { sorted(sessions.filter { Self.needsAttention($0) && matches($0) }) }
  var working: [AgentSessionEntry] {
    sorted(sessions.filter { !Self.needsAttention($0) && $0.status.lowercased() == "working" && matches($0) })
  }
  var idle: [AgentSessionEntry] {
    let days = AgentChatKeys.idleDays(store)
    let cutoff = Date().addingTimeInterval(-Double(days) * 86_400)
    return sorted(sessions.filter {
      !Self.needsAttention($0) && $0.status.lowercased() != "working" && matches($0)
        && (days == 0 || (HubTime.parse($0.updated) ?? .distantPast) >= cutoff)
    })
  }

  /// Sessions the lists show, after the filter, search, and idle cutoff.
  var visibleSessions: [AgentSessionEntry] { needsYou + working + idle }

  /// The board's columns for `grouping`; empty columns are left out except
  /// the three status columns, which always show.
  func boardColumns(_ grouping: BoardGrouping) -> [BoardColumn] {
    switch grouping {
    case .status:
      return [
        BoardColumn(id: "needs", title: "Needs you", tint: .orange, items: needsYou),
        BoardColumn(id: "working", title: "Working", tint: .green, items: working),
        BoardColumn(id: "idle", title: "Idle", items: idle),
      ]
    case .provider:
      let groups = Dictionary(grouping: visibleSessions) { AgentProviderStyle.of($0.app).key }
      return groups.keys
        .sorted { (groups[$0]?.count ?? 0, $1) > (groups[$1]?.count ?? 0, $0) }
        .map { key in
          let style = AgentProviderStyle.of(key)
          return BoardColumn(id: key, title: style.name, app: key, tint: style.color, items: groups[key] ?? [])
        }
    case .project:
      let groups = Dictionary(grouping: visibleSessions) { $0.folderName.isEmpty ? "Other" : $0.folderName }
      let latest = groups.mapValues { list in list.compactMap { HubTime.parse($0.updated) }.max() ?? .distantPast }
      return groups.keys
        .sorted { (latest[$0] ?? .distantPast, $1) > (latest[$1] ?? .distantPast, $0) }
        .map { BoardColumn(id: $0, title: $0, items: groups[$0] ?? []) }
    }
  }

  /// Today's and this week's token totals for a provider key.
  func tokens(for key: String) -> (today: Double, week: Double) {
    let rows = (tokenReport?.byApp ?? []).filter { AgentProviderStyle.of($0.app).key == key }
    return (rows.map(\.today.total).reduce(0, +), rows.map(\.week.total).reduce(0, +))
  }

  /// Message channels: everything, then one per agent that has written, newest first.
  var channels: [(id: String, title: String, unread: Int)] {
    var unread: [String: Int] = [:]
    var latest: [String: String] = [:]
    for message in messages where !isMine(message) {
      unread[message.fromAgent, default: 0] += message.acked ? 0 : 1
      latest[message.fromAgent] = max(latest[message.fromAgent] ?? "", message.timestamp)
    }
    let all = messages.filter { !$0.acked && !isMine($0) }.count
    let rest = unread.keys.sorted { (latest[$0] ?? "") > (latest[$1] ?? "") }
      .map { (id: $0, title: $0, unread: unread[$0] ?? 0) }
    return [(id: "all", title: "All agents", unread: all)] + rest
  }

  func isMine(_ message: AFSMessageEntry) -> Bool {
    ["scawful", "user", "barista", "barista-ios", "barista-mac"].contains(message.fromAgent.lowercased())
  }

  func channelMessages(_ channel: String) -> [AFSMessageEntry] {
    let list = channel == "all" ? messages : messages.filter {
      $0.fromAgent == channel || $0.toRaw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.contains(channel)
    }
    return list.sorted { $0.timestamp < $1.timestamp }
  }

  func session(_ id: String) -> AgentSessionEntry? { sessions.first { $0.id == id } }
  func run(_ id: String) -> ManagedRunEntry? { runs.first { $0.runID == id } }

  var unreadCount: Int { channels.first?.unread ?? 0 }

  // MARK: Detail

  /// Shows `item` in the Chat view.
  func open(_ item: AgentChatItem) {
    mode = .chat
    select(item)
  }

  func openConversation(_ agent: AgentSessionEntry) { open(.session(agent.id)) }

  func select(_ item: AgentChatItem?) {
    guard item != selection else { return }
    selection = item
    transcript = []
    runLog = ""
    thread = nil
    detailError = nil
    banner = nil
    Task { await loadDetail() }
  }

  func loadDetail(quiet: Bool = false) async {
    guard let selection else { return }
    if !quiet { detailLoading = true }
    defer { detailLoading = false }
    do {
      switch selection {
      case .session(let id):
        guard let agent = session(id) else { return }
        if agent.isManaged {
          runLog = try await client.tailRun(agent.runID, lines: 200).output
        } else if !agent.path.isEmpty {
          transcript = try await client.sessionTail(path: agent.path, app: agent.app, lines: 120).lines
        }
      case .channel:
        if let response = try? await client.afsMessages(limit: 120), var snap = snapshot {
          snap.messages = response.messages
          snapshot = snap
        }
      case .chat(let id):
        thread = try await client.chatThread(id: id).thread
      }
      detailError = nil
    } catch {
      if !quiet { detailError = error.localizedDescription }
    }
  }

  // MARK: Actions

  func defaultRoute(for agent: AgentSessionEntry) -> SteerRoute {
    if agent.isManaged { return .dispatch }
    return canDirect(agent) && AgentChatKeys.preferDirect(store) ? .direct : .afs
  }

  func canDirect(_ agent: AgentSessionEntry) -> Bool {
    !agent.isManaged && AgentProviderStyle.of(agent.app).key == "agy" && !agent.sessionID.isEmpty
  }

  /// Sends `text` to whatever is selected. True when it went out.
  func send(_ text: String, route: SteerRoute) async -> Bool {
    let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !clean.isEmpty, let selection else { return false }
    sending = true
    defer { sending = false }
    do {
      switch selection {
      case .session(let id):
        guard let agent = session(id) else { return false }
        if agent.isManaged, run(agent.runID)?.status.lowercased() == "running", !agent.tmux.isEmpty {
          let result = try await client.replyRun(agent.runID, message: clean)
          banner = result.ok ? "Replied to \(agent.runID)" : "Reply failed for \(agent.runID)"
        } else {
          let result = try await client.steer(
            target: agent.app.isEmpty ? agent.name : agent.app,
            app: agent.app, sessionID: agent.sessionID, runID: agent.runID, project: agent.cwd,
            message: clean, mode: agent.isManaged ? "dispatch" : route.rawValue, ring: true)
          banner = result.detail.isEmpty ? "Sent to \(AgentProviderStyle.of(agent.app).name)" : result.detail
        }
      case .channel(let channel):
        let result = try await client.sendAFSMessage(to: channel, text: clean, ring: true)
        banner = result.detail.isEmpty ? "Posted to \(channel)" : result.detail
      case .chat(let id):
        thread = try await client.chatThread(id: id).thread
        thread = try await client.sendChatMessage(threadID: id, text: clean).thread ?? thread
      }
      await refresh(force: true)
      await loadDetail(quiet: true)
      return true
    } catch {
      banner = error.localizedDescription
      return false
    }
  }

  func ack(_ message: AFSMessageEntry) async {
    try? await client.ackAFSMessage(id: message.id, project: message.project)
    await refresh(force: true)
  }

  func decide(_ review: ReviewEntry, approve: Bool) async {
    do {
      try await client.decideApproval(requestID: review.requestID, decision: approve ? "approve" : "reject",
                                      because: approve ? "Approved in Agent Chat" : "Rejected in Agent Chat")
      banner = approve ? "Approved \(review.title)" : "Rejected \(review.title)"
    } catch {
      banner = error.localizedDescription
    }
    await refresh(force: true)
  }

  func stopRun(_ agent: AgentSessionEntry) async {
    guard agent.isManaged else { return }
    await stopRun(id: agent.runID)
  }

  func stopRun(id: String) async {
    guard !id.isEmpty else { return }
    do {
      let result = try await client.stopRun(id)
      banner = result.ok ? "Stopped \(id)" : "Stop failed for \(id)"
    } catch {
      banner = error.localizedDescription
    }
    await refresh(force: true)
  }

  /// Brings the session's own app forward (`barista-agent sessions focus`).
  func focus(_ agent: AgentSessionEntry) {
    let target = agent.focus.isEmpty ? agent.id : agent.focus
    let process = Process()
    process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
    process.arguments = ["sessions", "focus", target]
    try? process.run()
  }

  /// Shows a folder or file in Barista Files: in this window's app when it is
  /// Barista Files, else through Files.app, else in Finder.
  func showInFiles(_ path: String, note: String? = nil) {
    guard !path.isEmpty else { return }
    let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
    var isFolder: ObjCBool = false
    let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder)
    guard exists else {
      banner = "Not on this Mac: \(Self.shortPath(path))"
      return
    }
    if FilesApp.isStandalone {
      if isFolder.boolValue {
        BrowserController.shared.open(url)
      } else {
        BrowserController.shared.show(url, note: note, from: "Agent Chat")
      }
      return
    }
    let request = isFolder.boolValue
      ? FilesApp.request("browse", [("path", url.path)])
      : FilesApp.request("show", [("path", url.path), ("note", note), ("from", "Agent Chat")])
    if !FilesApp.forward(request) {
      NSWorkspace.shared.activateFileViewerSelecting([url])
    }
  }

  func copy(_ text: String) {
    guard !text.isEmpty else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    banner = "Copied \(text.count > 40 ? String(text.prefix(40)) + "…" : text)"
  }

  nonisolated static func shortPath(_ path: String) -> String {
    (path as NSString).abbreviatingWithTildeInPath
  }

  /// Starts Pocket Hub through its LaunchAgent.
  func startHub() {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    process.arguments = ["kickstart", "gui/\(getuid())/dev.barista.pocket-hub"]
    try? process.run()
    Task {
      try? await Task.sleep(nanoseconds: 1_500_000_000)
      await refresh(force: true)
    }
  }
}

// MARK: - Window

/// The Agent Chat window. Its chrome matches a Barista Files window: an empty
/// compact toolbar under a SwiftUI toolbar row, the shared UI zoom, and the
/// same panes and status bar (see `DESIGN.md`).
@MainActor
final class AgentChatController: NSObject, NSWindowDelegate {
  static let shared = AgentChatController()

  /// Set by `barista-agent chat --here`: open the window in this process
  /// instead of handing the request to Barista Files.app.
  static var inProcess = false

  nonisolated static let windowID = "BaristaAgentChat"

  /// True for the Agent Chat window; menus use it to route zoom.
  nonisolated static func owns(_ window: NSWindow) -> Bool {
    MainActor.assumeIsolated { window.identifier?.rawValue == windowID }
  }

  private var window: NSWindow?
  private var keyMonitor: Any?
  let model = AgentChatModel()

  func show() {
    if !Self.inProcess, FilesApp.forward(FilesApp.request("agents")) { return }
    if window == nil { window = makeWindow() }
    installKeys()
    model.start()
    NSApp.activate(ignoringOtherApps: true)
    window?.makeKeyAndOrderFront(nil)
  }

  private func makeWindow() -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    window.identifier = NSUserInterfaceItemIdentifier(Self.windowID)
    window.title = "Agent Chat"
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.tabbingMode = .disallowed
    // An empty toolbar makes the title bar 44 points, so the window buttons
    // center on the SwiftUI toolbar row, as in Barista Files.
    let toolbar = NSToolbar(identifier: Self.windowID)
    toolbar.allowsUserCustomization = false
    window.toolbar = toolbar
    window.toolbarStyle = .unifiedCompact
    window.titlebarSeparatorStyle = .none
    window.backgroundColor = .controlBackgroundColor
    window.minSize = NSSize(width: 640, height: 420)
    let host = NSHostingView(rootView: AgentChatView(model: model))
    host.sizingOptions = []
    window.contentView = host
    window.isReleasedWhenClosed = false
    window.delegate = self
    window.center()
    window.setFrameAutosaveName(Self.windowID)
    return window
  }

  /// The window's shortcuts. Zoom keys are the same as Barista Files'.
  private func installKeys() {
    guard keyMonitor == nil else { return }
    keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, let window = event.window, Self.owns(window) else { return event }
      return self.handle(event) ? nil : event
    }
  }

  private func handle(_ event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
    let key = (event.charactersIgnoringModifiers ?? "").lowercased()
    let prefs = SidebarPreferences.shared
    let store = BaristaDefaults.shared
    switch (flags, event.keyCode, key) {
    case (.command, _, "="), ([.command, .shift], _, "+"), ([.command, .shift], _, "="), (.command, 69, _):
      prefs.stepUIScale(1)
    case (.command, _, "-"), (.command, 78, _):
      prefs.stepUIScale(-1)
    case (.command, _, "0"), (.command, 82, _):
      prefs.resetUIScale()
    case (.command, _, _) where Int(key).map({ (1...AgentChatMode.allCases.count).contains($0) }) == true:
      model.mode = AgentChatMode.allCases[Int(key)! - 1]
    case ([.command, .option], _, "s"):
      store.set(!(store.object(forKey: AgentChatKeys.showSidebar) as? Bool ?? true), forKey: AgentChatKeys.showSidebar)
    case ([.command, .option], _, "i"):
      store.set(!(store.object(forKey: AgentChatKeys.showInspector) as? Bool ?? true), forKey: AgentChatKeys.showInspector)
    case (.command, _, "f"):
      model.searchFocusRequest += 1
    case (.command, _, "r"):
      Task { await model.refresh(force: true); await model.loadDetail(quiet: true) }
    default:
      return false
    }
    return true
  }

  func windowWillClose(_ notification: Notification) {
    model.stop()
    if Self.inProcess { NSApp.terminate(nil) }
  }
}
