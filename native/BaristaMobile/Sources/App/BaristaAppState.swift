import BaristaCore
import Combine
import Foundation
import SwiftUI

enum BaristaTab: String, Hashable {
  case hub, chat, agents, files, settings
}

enum BaristaConnectionState: Equatable {
  case idle
  case connecting
  case connected(host: String)
  case offline(String)
}

@MainActor
final class BaristaAppState: ObservableObject {
  @Published var config: BaristaConnectionConfig
  @Published var snapshot: PocketSnapshotEnvelope?
  @Published var roots: [FSRoot] = []
  @Published var afsMessages: [AFSMessageEntry] = []
  @Published var afsTargets: [String] = ["all", "agy", "claude", "codex", "cursor", "local"]
  @Published var afsExplorer: AFSExplorerResponse?
  @Published var afsExplorerLoading = false
  @Published var afsExplorerError: String?
  @Published var localModels: LocalModelsResponse?
  @Published var infraSnapshot: InfraSnapshotResponse?
  @Published var infraLoading = false
  @Published var chatThreads: [ChatThreadEntry] = []
  @Published var activeDirectChatID: String?
  @Published var loading = false
  @Published var connectionState: BaristaConnectionState = .idle
  @Published var discoveredMacHosts: [String] = []
  @Published var statusMessage: (text: String, isError: Bool)? {
    didSet {
      statusDismissTask?.cancel()
      statusDismissTask = nil
      guard let msg = statusMessage, !msg.isError else { return }
      let expectedText = msg.text
      statusDismissTask = Task { @MainActor [weak self] in
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        guard !Task.isCancelled,
              let self,
              let current = self.statusMessage,
              !current.isError,
              current.text == expectedText else { return }
        self.statusMessage = nil
      }
    }
  }
  @Published var selectedTab: BaristaTab = .hub
  @Published var showSettings = false
  @Published var showLocalModels = false
  @Published var showTokenomics = false
  @Published var showInfra = false
  @Published var showQRScanner = false
  @Published var dispatchPreset: DispatchDraft?
  @Published var previewURL: URL?
  @Published var activeFileViewer: FileViewerRequest?
  @Published var pendingChatPreset: ChatTargetPreset?

  let client: BaristaClient
  private let connectivityMonitor: BaristaConnectivityMonitor
  private var cancellables: Set<AnyCancellable> = []
  private var statusDismissTask: Task<Void, Never>?
  private var reconnectTask: Task<Void, Never>?
  private var reconnectIdentity: String = ""
  private var reconnectToken = UUID()
  private var reconnectDebounceTask: Task<Void, Never>?
  private var activeRefreshTask: Task<Void, Never>?
  private var activeRefreshIdentity: String = ""
  private var activeRefreshIsForced = false
  private var activeRefreshToken = UUID()
  private var localModelsRefreshTask: Task<Void, Never>?
  private var localModelsRefreshIdentity: String = ""
  private var infraRefreshTask: Task<Void, Never>?
  private var infraRefreshIdentity: String = ""
  private var infraRefreshIsForced = false
  private var infraRefreshToken = UUID()
  private var afsExplorerTask: Task<Void, Never>?
  private var afsExplorerIdentity: String = ""
  private var afsExplorerScope: String = "all"
  private var afsExplorerQuery: String = ""
  private var afsExplorerToken = UUID()
  private var lastExplorerScope: String = "all"
  private var lastExplorerQuery: String = ""

  struct FileViewerRequest: Identifiable, Equatable {
    let id = UUID()
    var path: String
    var siblingPaths: [String] = []
  }

  struct ChatTargetPreset: Identifiable, Equatable {
    let id = UUID()
    var target: String = "all"
    var sessionID: String = ""
    var project: String = ""
    var mode: String = "afs"
    var attachedFile: String = ""
    var prefillText: String = ""
  }

  struct DispatchDraft: Identifiable, Equatable {
    let id = UUID()
    var provider: String
    var cwd: String
    var files: [String]
    var initialPrompt: String

    init(provider: String = "auto", cwd: String = "", files: [String] = [], initialPrompt: String = "") {
      self.provider = provider
      self.cwd = cwd
      self.files = files
      self.initialPrompt = initialPrompt
    }
  }

  init() {
    let initial = BaristaSharedStore.loadConfig()
    let monitor = BaristaConnectivityMonitor()
    self.config = initial
    self.connectivityMonitor = monitor
    self.client = BaristaClient(configProvider: { BaristaSharedStore.loadConfig() })
    self.client.dynamicHostsProvider = { [weak monitor] in
      monitor?.currentHostsSnapshot ?? []
    }
    if !initial.isConfigured {
      self.selectedTab = .hub
      self.showSettings = true
    }

    monitor.$discoveredHosts
      .removeDuplicates()
      .sink { [weak self] hosts in
        guard let self, self.discoveredMacHosts != hosts else { return }
        self.discoveredMacHosts = hosts
      }
      .store(in: &cancellables)

    monitor.onNetworkOrDiscoveryChange = { [weak self] in
      self?.scheduleDebouncedReconnect()
    }
    monitor.start()
  }

  var connectionIdentity: String {
    "\(config.host)|\(config.lanHost)|\(config.fallbackIP)|\(config.port)|\(!config.token.isEmpty)"
  }

  var needsCount: Int {
    guard let report = snapshot?.report else { return 0 }
    let waitingAgents = report.agents.filter { !$0.needs.isEmpty || $0.status == "waiting" }.count
    return report.review.count + waitingAgents
  }

  var unackedChatCount: Int {
    afsMessages.filter { !$0.acked && $0.fromAgent.lowercased() != "scawful" }.count
  }

  var runsByID: [String: ManagedRunEntry] {
    Dictionary(uniqueKeysWithValues: (snapshot?.report.runs ?? []).map { ($0.runID, $0) })
  }

  func reloadConfig() {
    let loaded = BaristaSharedStore.loadConfig()
    if loaded != config {
      config = loaded
    }
    if !loaded.isConfigured {
      connectionState = .idle
      client.activeHost = nil
    }
  }

  func saveConfig(_ updated: BaristaConnectionConfig) {
    config = updated
    BaristaSharedStore.saveConfig(updated)
    if !updated.isConfigured {
      connectionState = .idle
      client.activeHost = nil
    }
  }

  private enum ModalSheet {
    case settings, models, tokenomics, qrScanner
  }

  private func dismissModalSheets() {
    showSettings = false
    showLocalModels = false
    showTokenomics = false
    showInfra = false
    showQRScanner = false
  }

  private func presentModalSheet(_ sheet: ModalSheet) {
    let needsDelay = (sheet != .settings && showSettings)
      || (sheet != .models && showLocalModels)
      || (sheet != .tokenomics && showTokenomics)
      || (sheet != .qrScanner && showQRScanner)
    if needsDelay {
      dismissModalSheets()
      Task { @MainActor [weak self] in
        try? await Task.sleep(nanoseconds: 250_000_000)
        guard let self else { return }
        switch sheet {
        case .settings: self.showSettings = true
        case .models: self.showLocalModels = true
        case .tokenomics: self.showTokenomics = true
        case .qrScanner: self.showQRScanner = true
        }
      }
    } else {
      switch sheet {
      case .settings: showSettings = true
      case .models: showLocalModels = true
      case .tokenomics: showTokenomics = true
      case .qrScanner: showQRScanner = true
      }
    }
  }

  func handleDeepLink(_ url: URL) {
    if let parsed = BaristaPairing.parse(uri: url.absoluteString) {
      let updated = BaristaSharedStore.applyPairing(parsed)
      config = updated
      dismissModalSheets()
      selectedTab = .hub
      statusMessage = ("Paired with \(updated.host)", false)
      Task { await reconnect(force: true) }
      return
    }
    guard url.scheme?.lowercased() == "barista" else { return }
    switch (url.host ?? "").lowercased() {
    case "hub":
      dismissModalSheets()
      selectedTab = .hub
    case "chat":
      dismissModalSheets()
      selectedTab = .chat
    case "afs":
      dismissModalSheets()
      openChat(target: "all")
    case "agents":
      dismissModalSheets()
      selectedTab = .agents
    case "files":
      dismissModalSheets()
      selectedTab = .files
    case "models":
      presentModalSheet(.models)
    case "tokenomics":
      presentModalSheet(.tokenomics)
    case "infra":
      dismissModalSheets()
      selectedTab = .hub
      showInfra = true
    case "settings":
      presentModalSheet(.settings)
    case "dispatch":
      dismissModalSheets()
      selectedTab = .agents
      openDispatch()
    default:
      break
    }
  }

  func openDispatch(provider: String? = nil, cwd: String? = nil, files: [String] = [], prompt: String = "") {
    let chosenProvider = provider ?? (config.defaultProvider.isEmpty ? "auto" : config.defaultProvider)
    let chosenCwd = cwd ?? (config.defaultProject.isEmpty ? (snapshot?.projects.first?.path ?? "") : config.defaultProject)
    dispatchPreset = DispatchDraft(provider: chosenProvider, cwd: chosenCwd, files: files, initialPrompt: prompt)
  }

  func openFile(path: String, siblings: [String] = []) {
    guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    activeFileViewer = FileViewerRequest(path: path, siblingPaths: siblings)
  }

  func openChat(
    target: String = "all",
    sessionID: String = "",
    project: String = "",
    mode: String = "afs",
    attachedFile: String = "",
    prefillText: String = ""
  ) {
    pendingChatPreset = ChatTargetPreset(
      target: target,
      sessionID: sessionID,
      project: project,
      mode: mode,
      attachedFile: attachedFile,
      prefillText: prefillText
    )
    selectedTab = .chat
  }

  private static func isLoopbackHost(_ host: String) -> Bool {
    let clean = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return clean == "127.0.0.1" || clean == "localhost" || clean == "::1"
  }

  private func scheduleDebouncedReconnect() {
    guard config.isConfigured else { return }
    let shouldReconnect: Bool
    switch connectionState {
    case .idle, .connecting, .offline:
      shouldReconnect = true
    case .connected(let activeHost):
      shouldReconnect = !BaristaPairing.isLocalOrLANHost(activeHost) && !discoveredMacHosts.isEmpty
    }
    guard shouldReconnect else { return }

    reconnectDebounceTask?.cancel()
    reconnectDebounceTask = Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: 350_000_000)
      guard !Task.isCancelled, let self, self.config.isConfigured else { return }
      guard self.connectivityMonitor.networkAvailable || !self.discoveredMacHosts.isEmpty else {
        return
      }
      await self.reconnect(force: false)
    }
  }

  func reconnect(force: Bool = true) async {
    guard config.isConfigured else {
      connectionState = .idle
      return
    }
    let currentIdentity = connectionIdentity
    if let existing = reconnectTask {
      if reconnectIdentity == currentIdentity {
        await existing.value
        return
      }
      existing.cancel()
    }
    let token = UUID()
    reconnectToken = token
    reconnectIdentity = currentIdentity
    let task = Task { @MainActor [weak self] in
      guard let self else { return }
      await self.performReconnect(force: force, identity: currentIdentity)
    }
    reconnectTask = task
    await task.value
    if reconnectToken == token {
      reconnectTask = nil
    }
  }

  private func performReconnect(force: Bool, identity: String) async {
    guard config.isConfigured, connectionIdentity == identity else {
      if !config.isConfigured { connectionState = .idle }
      return
    }
    let isConnected: Bool
    if case .connected = connectionState {
      isConnected = true
    } else {
      isConnected = false
    }
    if force || !isConnected || snapshot == nil {
      connectionState = .connecting
    }

    let winner = await client.probeFastestHost(extraHosts: discoveredMacHosts)
    guard !Task.isCancelled, connectionIdentity == identity else { return }
    if let winner {
      connectionState = .connected(host: winner)
    }
    await refresh(force: force)
  }

  private func kickOffSecondaryRefreshes(identity: String) {
    Task { @MainActor [weak self] in
      guard let self, self.connectionIdentity == identity else { return }
      if let loadedRoots = try? await self.client.fsRoots(),
         !Task.isCancelled,
         self.connectionIdentity == identity {
        self.roots = loadedRoots
      }
    }
    Task { @MainActor [weak self] in
      guard let self, self.connectionIdentity == identity else { return }
      if let msgResp = try? await self.client.afsMessages(limit: 80),
         !Task.isCancelled,
         self.connectionIdentity == identity {
        self.afsMessages = msgResp.messages
        self.mergeAFSTargets(msgResp.targets)
      }
    }
    Task { @MainActor [weak self] in
      guard let self, self.connectionIdentity == identity else { return }
      if let chatsResp = try? await self.client.chatThreads(),
         !Task.isCancelled,
         self.connectionIdentity == identity {
        self.chatThreads = chatsResp.threads
      }
    }
    if localModelsRefreshIdentity != identity {
      localModelsRefreshTask?.cancel()
      localModelsRefreshTask = nil
    }
    if localModelsRefreshTask == nil {
      localModelsRefreshIdentity = identity
      localModelsRefreshTask = Task { @MainActor [weak self] in
        defer {
          if self?.localModelsRefreshIdentity == identity {
            self?.localModelsRefreshTask = nil
          }
        }
        guard let self, self.connectionIdentity == identity else { return }
        if let modelsResp = try? await self.client.localModels(),
           !Task.isCancelled,
           self.connectionIdentity == identity {
          self.localModels = modelsResp
        }
      }
    }
    Task { @MainActor [weak self] in
      guard let self, self.connectionIdentity == identity else { return }
      await self.refreshInfra(force: false)
    }
    Task { @MainActor [weak self] in
      guard let self, self.connectionIdentity == identity else { return }
      await self.refreshAFSExplorer(scope: self.lastExplorerScope, query: self.lastExplorerQuery)
    }
  }

  func refresh(force: Bool = false) async {
    guard config.isConfigured else {
      connectionState = .idle
      return
    }
    let currentIdentity = connectionIdentity
    if let existing = activeRefreshTask {
      if activeRefreshIdentity == currentIdentity {
        let wasForced = activeRefreshIsForced
        await existing.value
        if !force || wasForced || connectionIdentity != currentIdentity {
          return
        }
      } else {
        existing.cancel()
      }
    }
    if let existingAfterWait = activeRefreshTask, activeRefreshIdentity == currentIdentity {
      await existingAfterWait.value
      return
    }
    let token = UUID()
    activeRefreshToken = token
    activeRefreshIdentity = currentIdentity
    activeRefreshIsForced = force
    let task = Task { @MainActor [weak self] in
      guard let self else { return }
      await self.performRefresh(force: force, identity: currentIdentity)
    }
    activeRefreshTask = task
    await task.value
    if activeRefreshToken == token {
      activeRefreshTask = nil
      activeRefreshIsForced = false
    }
  }

  private func performRefresh(force: Bool, identity: String) async {
    guard config.isConfigured, connectionIdentity == identity else {
      if !config.isConfigured { connectionState = .idle }
      return
    }
    loading = true
    defer { loading = false }

    kickOffSecondaryRefreshes(identity: identity)

    do {
      let snap = try await client.snapshot(force: force)
      guard !Task.isCancelled, connectionIdentity == identity else { return }
      snapshot = snap
      if afsMessages.isEmpty && !snap.messages.isEmpty {
        afsMessages = snap.messages
      }

      // Keep MagicDNS & Tailscale IP updated while preserving Simulator loopback (127.0.0.1 / localhost).
      var next = config
      var changed = false
      if !Self.isLoopbackHost(next.host),
         let rawDNS = snap.magicDNS?.trimmingCharacters(in: .whitespacesAndNewlines),
         !rawDNS.isEmpty {
        if BaristaPairing.isLocalOrLANHost(next.host) && next.lanHost.isEmpty {
          next.lanHost = next.host
          next.host = rawDNS
          changed = true
        } else if next.host != rawDNS {
          next.host = rawDNS
          changed = true
        }
      }
      if let rawIP = snap.tailscaleIP?.trimmingCharacters(in: .whitespacesAndNewlines),
         !rawIP.isEmpty,
         next.fallbackIP != rawIP {
        next.fallbackIP = rawIP
        changed = true
      }
      if changed { saveConfig(next) }

      let active = client.activeHost ?? config.candidateHosts.first ?? snap.hostname
      connectionState = .connected(host: active)
      updateWidgetCache(with: snap)
      if let err = statusMessage, err.isError { statusMessage = nil }
    } catch is CancellationError {
      return
    } catch let urlErr as URLError where urlErr.code == .cancelled {
      return
    } catch {
      if Task.isCancelled || connectionIdentity != identity { return }
      connectionState = .offline(error.localizedDescription)
      statusMessage = (error.localizedDescription, true)
    }
  }

  private func updateWidgetCache(with snap: PocketSnapshotEnvelope) {
    let agents = snap.report.agents
    let waiting = agents.filter { !$0.needs.isEmpty || $0.status == "waiting" }
    let working = agents.filter { $0.status == "working" }
    let reviews = snap.report.review
    let totalNeeds = waiting.count + reviews.count

    let headline: String
    let detail: String
    if let firstAgent = waiting.first {
      headline = firstAgent.displayTitle
      detail = firstAgent.needs.isEmpty ? "\(firstAgent.app) waiting" : firstAgent.needs
    } else if let firstReview = reviews.first {
      headline = firstReview.title.isEmpty ? firstReview.project : firstReview.title
      detail = firstReview.reason
    } else if !working.isEmpty {
      headline = "\(working.count) running"
      detail = working.first?.displayTitle ?? "Active session"
    } else {
      headline = "All clear"
      detail = "No agents waiting on you"
    }

    let summary = WidgetSummary(
      hostname: snap.hostname,
      updatedAt: Date(),
      needsCount: totalNeeds,
      workingCount: working.count,
      waitingCount: waiting.count,
      shownCount: snap.shown.count,
      headline: headline,
      detail: detail,
      todayTokens: snap.report.tokens.today.total
    )
    BaristaSharedStore.saveWidgetSummary(summary)
  }

  func downloadAndPreview(remotePath: String) async {
    do {
      let localURL = try await client.downloadToTemp(remotePath: remotePath)
      previewURL = localURL
    } catch {
      statusMessage = (error.localizedDescription, true)
    }
  }

  func dismissShown(_ item: ShownEntry) async {
    do {
      try await client.dismissShown(id: item.id)
      await refresh(force: false)
    } catch {
      statusMessage = (error.localizedDescription, true)
    }
  }

  func decideApproval(_ review: ReviewEntry, decision: String, because: String) async {
    guard !review.requestID.isEmpty else { return }
    do {
      try await client.decideApproval(requestID: review.requestID, decision: decision, because: because)
      statusMessage = ("\(decision.capitalized)d \(review.requestID)", false)
      await refresh(force: true)
    } catch {
      statusMessage = (error.localizedDescription, true)
    }
  }

  func reply(runID: String, message: String) async -> Bool {
    do {
      _ = try await client.replyRun(runID, message: message)
      statusMessage = ("Reply sent to \(runID)", false)
      await refresh(force: true)
      return true
    } catch {
      statusMessage = (error.localizedDescription, true)
      return false
    }
  }

  func handoff(runID: String, to provider: String, note: String = "") async {
    do {
      let res = try await client.handoffRun(runID, to: provider, note: note)
      statusMessage = ("Handed off -> \(res.run?.runID ?? provider)", false)
      await refresh(force: true)
    } catch {
      statusMessage = (error.localizedDescription, true)
    }
  }

  func stop(runID: String) async {
    do {
      _ = try await client.stopRun(runID)
      statusMessage = ("Stopped \(runID)", false)
      await refresh(force: true)
    } catch {
      statusMessage = (error.localizedDescription, true)
    }
  }

  private func mergeAFSTargets(_ incoming: [String]) {
    let base = ["all", "agy", "claude", "codex", "cursor", "local"]
    var seen = Set<String>()
    var merged: [String] = []
    for item in base + incoming {
      let clean = item.trimmingCharacters(in: .whitespacesAndNewlines)
      let key = clean.lowercased()
      if !clean.isEmpty, seen.insert(key).inserted {
        merged.append(clean)
      }
    }
    afsTargets = merged
  }

  func loadMessages(project: String = "") async {
    guard config.isConfigured else { return }
    do {
      let resp = try await client.afsMessages(project: project, limit: 80)
      afsMessages = resp.messages
      mergeAFSTargets(resp.targets)
    } catch {
      statusMessage = (error.localizedDescription, true)
    }
  }

  func sendAFSMessage(
    to: String,
    text: String,
    msgType: String = "ask",
    topic: String = "",
    project: String = "",
    ring: Bool = false,
    replyTo: String = ""
  ) async -> AFSSendResponse? {
    do {
      let resp = try await client.sendAFSMessage(
        to: to,
        text: text,
        msgType: msgType,
        topic: topic,
        project: project,
        ring: ring,
        replyTo: replyTo
      )
      let note = !resp.deliverySummary.isEmpty ? resp.deliverySummary : (resp.detail.isEmpty ? "Sent AFS message to \(to)" : resp.detail)
      statusMessage = (note, false)
      await loadMessages(project: project)
      return resp
    } catch {
      statusMessage = (error.localizedDescription, true)
      return nil
    }
  }

  func ackAFSMessage(id: String, status: String = "done", project: String = "") async {
    do {
      try await client.ackAFSMessage(id: id, status: status, project: project)
      if let idx = afsMessages.firstIndex(where: { $0.id == id }) {
        afsMessages[idx].acked = true
      }
      await loadMessages(project: project)
    } catch {
      statusMessage = (error.localizedDescription, true)
    }
  }

  func steer(
    target: String,
    app: String = "",
    sessionID: String = "",
    runID: String = "",
    project: String = "",
    message: String,
    mode: String = "auto",
    ring: Bool = true
  ) async -> SteerResponse? {
    do {
      let resp = try await client.steer(
        target: target,
        app: app,
        sessionID: sessionID,
        runID: runID,
        project: project,
        message: message,
        mode: mode,
        ring: ring
      )
      statusMessage = (resp.detail.isEmpty ? "Steered \(target)" : resp.detail, false)
      await loadMessages(project: project)
      await refresh(force: true)
      return resp
    } catch {
      statusMessage = (error.localizedDescription, true)
      return nil
    }
  }

  func refreshAFSExplorer(scope: String = "all", query: String = "") async {
    guard config.isConfigured else { return }
    let cleanScope = scope.trimmingCharacters(in: .whitespacesAndNewlines)
    let effectiveScope = cleanScope.isEmpty ? "all" : cleanScope
    let cleanQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let currentIdentity = connectionIdentity

    lastExplorerScope = effectiveScope
    lastExplorerQuery = cleanQuery

    if let existing = afsExplorerTask {
      if afsExplorerIdentity == currentIdentity
        && afsExplorerScope == effectiveScope
        && afsExplorerQuery == cleanQuery {
        await existing.value
        return
      }
      existing.cancel()
    }

    let token = UUID()
    afsExplorerToken = token
    afsExplorerIdentity = currentIdentity
    afsExplorerScope = effectiveScope
    afsExplorerQuery = cleanQuery

    let task = Task { @MainActor [weak self] in
      guard let self else { return }
      await self.performAFSExplorerRefresh(
        scope: effectiveScope,
        query: cleanQuery,
        identity: currentIdentity,
        token: token
      )
    }
    afsExplorerTask = task
    await task.value
    if afsExplorerToken == token {
      afsExplorerTask = nil
    }
  }

  private func performAFSExplorerRefresh(
    scope: String,
    query: String,
    identity: String,
    token: UUID
  ) async {
    guard config.isConfigured, connectionIdentity == identity, afsExplorerToken == token else { return }
    afsExplorerLoading = true
    afsExplorerError = nil
    defer {
      if afsExplorerToken == token {
        afsExplorerLoading = false
      }
    }

    do {
      let resp = try await client.afsExplorer(scope: scope, query: query)
      guard !Task.isCancelled, connectionIdentity == identity, afsExplorerToken == token else { return }
      afsExplorer = resp
      if afsMessages.isEmpty && scope == "all" && query.isEmpty && !resp.messages.isEmpty {
        afsMessages = resp.messages
      }
    } catch is CancellationError {
      return
    } catch let urlErr as URLError where urlErr.code == .cancelled {
      return
    } catch {
      if Task.isCancelled || connectionIdentity != identity || afsExplorerToken != token { return }
      afsExplorerError = error.localizedDescription
    }
  }

  // MARK: - Infrastructure & Model Trainings

  func refreshInfra(force: Bool = false) async {
    guard config.isConfigured else { return }
    let currentIdentity = connectionIdentity
    if let existing = infraRefreshTask {
      if infraRefreshIdentity == currentIdentity {
        let wasForced = infraRefreshIsForced
        await existing.value
        if !force || wasForced || connectionIdentity != currentIdentity {
          return
        }
      } else {
        existing.cancel()
      }
    }
    if let existingAfterWait = infraRefreshTask, infraRefreshIdentity == currentIdentity {
      await existingAfterWait.value
      return
    }
    let token = UUID()
    infraRefreshToken = token
    infraRefreshIdentity = currentIdentity
    infraRefreshIsForced = force
    let task = Task { @MainActor [weak self] in
      guard let self else { return }
      await self.performInfraRefresh(force: force, identity: currentIdentity)
    }
    infraRefreshTask = task
    await task.value
    if infraRefreshToken == token {
      infraRefreshTask = nil
      infraRefreshIsForced = false
    }
  }

  private func performInfraRefresh(force: Bool, identity: String) async {
    guard config.isConfigured, connectionIdentity == identity else { return }
    infraLoading = true
    defer { infraLoading = false }
    do {
      let resp = try await client.infra(force: force)
      guard !Task.isCancelled, connectionIdentity == identity else { return }
      infraSnapshot = resp
    } catch is CancellationError {
      return
    } catch let urlErr as URLError where urlErr.code == .cancelled {
      return
    } catch {
      if Task.isCancelled || connectionIdentity != identity { return }
      if force {
        statusMessage = (error.localizedDescription, true)
      }
    }
  }

  func loadTrainingLog(runID: String, lines: Int = 120) async throws -> TrainingLogResponse {
    guard config.isConfigured else {
      throw BaristaAPIError.notConfigured
    }
    return try await client.trainingLog(id: runID, lines: lines)
  }

  // MARK: - Local AI Models & Direct Chat Threads

  func refreshLocalModels() async {
    guard config.isConfigured else { return }
    do {
      localModels = try await client.localModels()
    } catch {
      statusMessage = (error.localizedDescription, true)
    }
  }

  func loadLocalModel(
    model: String,
    backend: String = "lmstudio",
    contextLength: Int? = nil,
    gpu: String = "max"
  ) async -> Bool {
    do {
      let resp = try await client.loadLocalModel(model: model, backend: backend, contextLength: contextLength, gpu: gpu)
      localModels = resp
      triggerNotificationHaptic(.success)
      statusMessage = ("Loaded \(model)", false)
      return true
    } catch {
      triggerNotificationHaptic(.error)
      statusMessage = (error.localizedDescription, true)
      return false
    }
  }

  func unloadLocalModel(identifier: String = "", all: Bool = false, backend: String = "lmstudio") async -> Bool {
    do {
      let resp = try await client.unloadLocalModel(identifier: identifier, all: all, backend: backend)
      localModels = resp
      triggerHaptic(.light)
      statusMessage = (all ? "Unloaded all local models" : "Unloaded \(identifier)", false)
      return true
    } catch {
      statusMessage = (error.localizedDescription, true)
      return false
    }
  }

  func refreshChatThreads() async {
    guard config.isConfigured else { return }
    do {
      chatThreads = try await client.chatThreads().threads
    } catch {
      statusMessage = (error.localizedDescription, true)
    }
  }

  func refreshChatThread(id: String) async {
    guard config.isConfigured else { return }
    do {
      if let updated = try await client.chatThread(id: id).thread {
        upsertThread(updated)
      }
    } catch {
      statusMessage = (error.localizedDescription, true)
    }
  }

  func createChatThread(
    provider: String,
    model: String = "",
    title: String = "",
    cwd: String = "",
    systemPrompt: String = "",
    initialMessage: String = ""
  ) async -> ChatThreadEntry? {
    do {
      let resp = try await client.createChatThread(
        provider: provider,
        model: model,
        title: title,
        cwd: cwd,
        systemPrompt: systemPrompt,
        initialMessage: initialMessage
      )
      if let thread = resp.thread {
        upsertThread(thread)
        triggerHaptic(.light)
        return thread
      }
      return nil
    } catch {
      statusMessage = (error.localizedDescription, true)
      return nil
    }
  }

  func deleteChatThread(id: String) async {
    do {
      try await client.deleteChatThread(id: id)
      chatThreads.removeAll { $0.id == id }
      if activeDirectChatID == id { activeDirectChatID = nil }
    } catch {
      statusMessage = (error.localizedDescription, true)
    }
  }

  func sendChatMessage(
    threadID: String,
    text: String,
    model: String = "",
    replyTo: String = "",
    attachedFile: String = ""
  ) async -> Bool {
    do {
      let resp = try await client.sendChatMessage(
        threadID: threadID,
        text: text,
        model: model,
        replyTo: replyTo,
        attachedFile: attachedFile
      )
      if let updated = resp.thread {
        upsertThread(updated)
      }
      return true
    } catch {
      statusMessage = (error.localizedDescription, true)
      return false
    }
  }

  func cancelChatTurn(threadID: String) async {
    do {
      let resp = try await client.cancelChatTurn(threadID: threadID)
      if let updated = resp.thread {
        upsertThread(updated)
      }
    } catch {
      statusMessage = (error.localizedDescription, true)
    }
  }

  private func upsertThread(_ thread: ChatThreadEntry) {
    if let idx = chatThreads.firstIndex(where: { $0.id == thread.id }) {
      chatThreads[idx] = thread
    } else {
      chatThreads.insert(thread, at: 0)
    }
    chatThreads.sort { $0.updatedAt > $1.updatedAt }
  }

  func triggerHaptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .light) {
    UIImpactFeedbackGenerator(style: style).impactOccurred()
  }

  func triggerNotificationHaptic(_ type: UINotificationFeedbackGenerator.FeedbackType = .success) {
    UINotificationFeedbackGenerator().notificationOccurred(type)
  }

  private var lastEventRefresh = Date.distantPast

  func handleServerEvent(_ event: BaristaSSEEvent) async {
    guard event.event != "connected" else { return }
    if event.event == "afs_message" {
      async let messages: Void = loadMessages()
      async let explorer: Void = refreshAFSExplorer(scope: lastExplorerScope, query: lastExplorerQuery)
      _ = await (messages, explorer)
    } else if event.event == "afs_updated" {
      async let messages: Void = loadMessages()
      async let explorer: Void = refreshAFSExplorer(scope: lastExplorerScope, query: lastExplorerQuery)
      _ = await (messages, explorer)
      return
    } else if event.event == "local_models_changed" {
      await refreshLocalModels()
      return
    } else if event.event == "infra_updated" {
      await refreshInfra(force: false)
      return
    } else if event.event == "chat_updated" || event.event == "chat_delta" {
      if let tid = event.runID, !tid.isEmpty {
        await refreshChatThread(id: tid)
      } else {
        await refreshChatThreads()
      }
      return
    }
    let now = Date()
    guard now.timeIntervalSince(lastEventRefresh) >= 0.4 else { return }
    lastEventRefresh = now
    await refresh(force: true)
  }

  func listenForEvents() async {
    while !Task.isCancelled && config.isConfigured {
      await client.streamEvents { [weak self] event in
        await self?.handleServerEvent(event)
      }
      if !Task.isCancelled {
        try? await Task.sleep(nanoseconds: 3_000_000_000)
      }
    }
  }
}

enum BaristaFormat {
  private static let isoFracFormatter: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
  }()

  private static let isoFormatter: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    return f
  }()

  static func count(_ value: Double) -> String {
    if value >= 1_000_000_000 { return String(format: "%.2fB", value / 1_000_000_000) }
    if value >= 1_000_000 { return String(format: "%.1fM", value / 1_000_000) }
    if value >= 1_000 { return String(format: "%.1fk", value / 1_000) }
    return String(Int(value.rounded()))
  }

  static func byteCount(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
  }

  static func cost(_ usd: Double?) -> String {
    guard let usd else { return "—" }
    if usd <= 0 { return "$0.00" }
    if usd < 0.01 { return "<$0.01" }
    return String(format: "$%.2f", usd)
  }

  static func parseISO(_ raw: String) -> Date? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    return isoFracFormatter.date(from: trimmed) ?? isoFormatter.date(from: trimmed)
  }

  static func shortTimestamp(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }
    guard let date = parseISO(trimmed) else {
      if trimmed.count >= 16 { return String(trimmed.dropFirst(11).prefix(5)) }
      return trimmed
    }
    let fmt = DateFormatter()
    if Calendar.current.isDateInToday(date) {
      fmt.dateFormat = "HH:mm"
    } else {
      fmt.dateFormat = "MMM d HH:mm"
    }
    return fmt.string(from: date)
  }

  static func dayBucket(_ raw: String) -> String {
    guard let date = parseISO(raw) else { return "Earlier" }
    let cal = Calendar.current
    if cal.isDateInToday(date) { return "Today" }
    if cal.isDateInYesterday(date) { return "Yesterday" }
    let fmt = DateFormatter()
    fmt.dateFormat = "MMM d"
    return fmt.string(from: date)
  }

  static func relativeAge(_ raw: String, now: Date = Date()) -> String {
    guard let date = parseISO(raw) else { return "" }
    let sec = max(0, Int(now.timeIntervalSince(date)))
    if sec < 45 { return "now" }
    if sec < 3600 { return "\(sec / 60)m" }
    if sec < 86400 { return "\(sec / 3600)h" }
    return "\(sec / 86400)d"
  }
}
