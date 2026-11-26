import BaristaCore
import SwiftUI

private enum AgentsFilter: String, CaseIterable, Identifiable {
  case all, needs, working, agy, managed
  var id: String { rawValue }
}

private enum AgentsGrouping: String, CaseIterable, Identifiable {
  case status = "By Status"
  case app = "By App"
  var id: String { rawValue }
}

struct AgentsTabView: View {
  @EnvironmentObject private var store: BaristaAppState
  @EnvironmentObject private var theme: BaristaThemeSettings
  @Environment(\.horizontalSizeClass) private var sizeClass
  @Environment(\.colorScheme) private var colorScheme
  @State private var filter: AgentsFilter = .all
  @State private var grouping: AgentsGrouping = .status
  @State private var searchText = ""
  @State private var quickSteerAgent: AgentSessionEntry?
  @State private var selectedAgentID: String?
  @State private var columnVisibility: NavigationSplitViewVisibility = .all
  @State private var showInfraSheet = false

  private var allAgents: [AgentSessionEntry] {
    store.snapshot?.report.agents ?? []
  }

  private var selectedAgent: AgentSessionEntry? {
    guard let selectedAgentID else { return nil }
    return allAgents.first(where: { $0.id == selectedAgentID })
  }

  private var searchedAgents: [AgentSessionEntry] {
    let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !q.isEmpty else { return allAgents }
    return allAgents.filter { agent in
      agent.displayTitle.lowercased().contains(q)
        || agent.displayAppName.lowercased().contains(q)
        || agent.cwd.lowercased().contains(q)
        || agent.sessionID.lowercased().contains(q)
        || agent.runID.lowercased().contains(q)
        || agent.needs.lowercased().contains(q)
        || agent.focus.lowercased().contains(q)
    }
  }

  private var filteredAgents: [AgentSessionEntry] {
    searchedAgents.filter { matches($0, filter: filter) }
  }

  private var groupedSections: [(title: String, items: [AgentSessionEntry])] {
    switch grouping {
    case .status:
      let needs = filteredAgents.filter { !$0.needs.isEmpty || $0.status == "waiting" }
      let working = filteredAgents.filter { $0.status == "working" && $0.needs.isEmpty }
      let managed = filteredAgents.filter { $0.isManaged && $0.status != "working" && $0.status != "waiting" && $0.needs.isEmpty }
      let recent = filteredAgents.filter { !$0.isManaged && $0.status != "working" && $0.status != "waiting" && $0.needs.isEmpty }
      return [
        ("Needs Attention", needs),
        ("Working Now", working),
        ("Managed Runs", managed),
        ("Recent Sessions", recent),
      ].filter { !$0.items.isEmpty }

    case .app:
      let order = ["agy", "claude", "codex", "cursor", "local"]
      var buckets: [String: [AgentSessionEntry]] = [:]
      for agent in filteredAgents {
        let key = AgentIdentity.canonicalKey(for: agent.app)
        buckets[key, default: []].append(agent)
      }
      let keys = buckets.keys.sorted { lhs, rhs in
        let lIdx = order.firstIndex(of: lhs) ?? 99
        let rIdx = order.firstIndex(of: rhs) ?? 99
        return lIdx != rIdx ? lIdx < rIdx : lhs < rhs
      }
      return keys.compactMap { key in
        guard let list = buckets[key], !list.isEmpty else { return nil }
        return (AgentIdentity.displayName(for: key), list)
      }
    }
  }

  var body: some View {
    Group {
      if !store.config.isConfigured {
        NavigationStack {
          BaristaUnpairedView(
            onScanQR: { store.showQRScanner = true },
            onSettings: { store.showSettings = true }
          )
          .background(Color(.systemGroupedBackground))
          .navigationTitle("Agents")
        }
      } else if sizeClass == .regular {
        NavigationSplitView(columnVisibility: $columnVisibility) {
          agentsList(isSplit: true)
            .navigationSplitViewColumnWidth(min: 350, ideal: 400, max: 460)
        } detail: {
          if let selectedAgent {
            SessionDetailView(agent: selectedAgent)
              .id(selectedAgent.id)
          } else {
            ContentUnavailableView(
              "Select an Agent",
              systemImage: "cpu",
              description: Text("Choose a session from the sidebar to inspect live output or steer.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Agents")
            .navigationBarTitleDisplayMode(.inline)
          }
        }
      } else {
        NavigationStack {
          agentsList(isSplit: false)
        }
      }
    }
    .sheet(item: $quickSteerAgent) { agent in
      QuickSteerSheet(agent: agent)
        .environmentObject(store)
        .presentationDetents([.medium])
    }
    .sheet(isPresented: $showInfraSheet) {
      NavigationStack {
        InfraView()
          .toolbar {
            ToolbarItem(placement: .cancellationAction) {
              Button("Done") { showInfraSheet = false }
            }
          }
      }
      .environmentObject(store)
      .environmentObject(theme)
      .tint(theme.accentColor)
      .preferredColorScheme(theme.preferredColorScheme)
    }
  }

  @ViewBuilder
  private func agentsList(isSplit: Bool) -> some View {
    Group {
      if isSplit {
        List(selection: $selectedAgentID) {
          agentsListContent(isSplit: true)
        }
      } else {
        List {
          agentsListContent(isSplit: false)
        }
      }
    }
    .scrollDismissesKeyboard(.interactively)
    .navigationTitle("Agents")
    .searchable(text: $searchText, prompt: "Search sessions, folders, IDs…")
    .toolbar {
      ToolbarItemGroup(placement: .topBarTrailing) {
        Menu {
          Picker("Group By", selection: $grouping) {
            ForEach(AgentsGrouping.allCases) { g in
              Text(g.rawValue).tag(g)
            }
          }
          Divider()
          Button {
            store.showLocalModels = true
          } label: {
            Label("Local AI Models", systemImage: "cpu")
          }
          Button {
            showInfraSheet = true
          } label: {
            Label("Infra & Trainings", systemImage: "server.rack")
          }
          Button {
            store.showTokenomics = true
          } label: {
            Label("Tokenomics", systemImage: "chart.bar.xaxis")
          }
          Button {
            store.openChat(target: "all")
          } label: {
            Label("Open Group Chat", systemImage: "bubble.left.and.bubble.right")
          }
          Divider()
          Button {
            Task { await store.refresh(force: true) }
          } label: {
            Label("Refresh", systemImage: "arrow.clockwise")
          }
        } label: {
          Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("Agents Options")

        Button {
          store.openDispatch()
        } label: {
          Image(systemName: "plus")
        }
        .accessibilityLabel("Dispatch Agent")
      }
    }
    .refreshable {
      await store.refresh(force: true)
    }
  }

  @ViewBuilder
  private func agentsListContent(isSplit: Bool) -> some View {
    if case .offline(let msg) = store.connectionState {
      Section {
        BaristaDisconnectedBanner(
          message: msg,
          isConnecting: false,
          onReconnect: { Task { await store.reconnect(force: true) } },
          onScanQR: { store.showQRScanner = true },
          onSettings: { store.showSettings = true }
        )
        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
        .listRowBackground(Color.clear)
        .selectionDisabled()
      }
    }

    Section {
      filterChipsBar
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0))
        .listRowSeparator(.hidden)
        .selectionDisabled()
    }

    if groupedSections.isEmpty {
      ContentUnavailableView {
        Label("No Matching Sessions", systemImage: "cpu")
      } description: {
        Text(searchText.isEmpty ? "Tap + to dispatch an agent on your Mac." : "No sessions match \"\(searchText)\".")
      }
      .listRowBackground(Color.clear)
      .selectionDisabled()
    } else {
      ForEach(groupedSections, id: \.title) { section in
        Section("\(section.title) (\(section.items.count))") {
          ForEach(section.items) { agent in
            let statusLower = agent.status.lowercased()
            let isWorking = statusLower == "working" || statusLower == "running"
            let showBadge = grouping == .app || !isWorking
            if isSplit {
              AgentSessionRow(agent: agent, showStatusBadge: showBadge)
                .contentShape(Rectangle())
                .modifier(AgentRowSwipeActions(agent: agent, store: store, onQuickSteer: { quickSteerAgent = agent }))
                .tag(agent.id)
            } else {
              NavigationLink {
                SessionDetailView(agent: agent)
              } label: {
                AgentSessionRow(agent: agent, showStatusBadge: showBadge)
              }
              .modifier(AgentRowSwipeActions(agent: agent, store: store, onQuickSteer: { quickSteerAgent = agent }))
            }
          }
        }
      }
    }
  }

  private var filterChipsBar: some View {
    let isRegular = sizeClass == .regular
    return ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: isRegular ? 4 : 6) {
        ForEach(AgentsFilter.allCases) { item in
          let count = searchedAgents.filter { matches($0, filter: item) }.count
          let active = filter == item
          let tint = filterColor(item)
          let chipText = (count > 0 || item == .all) ? "\(filterTitle(item)) \(count)" : filterTitle(item)
          Button {
            filter = item
          } label: {
            Text(chipText)
              .font(.caption2.weight(.semibold))
              .monospacedDigit()
              .lineLimit(1)
              .fixedSize()
              .padding(.horizontal, isRegular ? 7 : 9)
              .padding(.vertical, 6)
              .background(active ? tint : Color(.secondarySystemGroupedBackground))
              .foregroundStyle(active ? .white : .primary)
              .clipShape(Capsule())
              .overlay(
                Capsule()
                  .stroke(
                    active ? Color.clear : Color(.separator).opacity(BaristaTheme.hairlineOpacity(for: colorScheme) * 0.8),
                    lineWidth: 0.5
                  )
              )
          }
          .buttonStyle(.plain)
        }
      }
      .padding(.horizontal, isRegular ? 2 : 16)
      .padding(.vertical, 2)
    }
  }

  private func matches(_ agent: AgentSessionEntry, filter: AgentsFilter) -> Bool {
    switch filter {
    case .all: return true
    case .needs: return !agent.needs.isEmpty || agent.status == "waiting"
    case .working: return agent.status == "working"
    case .agy: return AgentIdentity.canonicalKey(for: agent.app) == "agy"
    case .managed: return agent.isManaged
    }
  }

  private func filterTitle(_ item: AgentsFilter) -> String {
    switch item {
    case .all: return "All"
    case .needs: return "Needs"
    case .working: return "Working"
    case .agy: return "agy"
    case .managed: return "Managed"
    }
  }

  private func filterColor(_ item: AgentsFilter) -> Color {
    switch item {
    case .all: return .accentColor
    case .needs: return .orange
    case .working: return .green
    case .agy: return .teal
    case .managed: return .indigo
    }
  }
}

private struct AgentRowSwipeActions: ViewModifier {
  let agent: AgentSessionEntry
  @ObservedObject var store: BaristaAppState
  let onQuickSteer: () -> Void

  func body(content: Content) -> some View {
    content
      .swipeActions(edge: .leading, allowsFullSwipe: false) {
        Button {
          let target = AgentIdentity.shortHandle(for: agent.app)
          let direct = AgentIdentity.canonicalKey(for: agent.app) == "agy" && !agent.sessionID.isEmpty
          store.openChat(
            target: target,
            sessionID: agent.sessionID,
            project: agent.cwd,
            mode: direct ? "direct" : "afs"
          )
        } label: {
          Label("Chat", systemImage: "bubble.left")
        }
        .tint(.blue)

        Button {
          onQuickSteer()
        } label: {
          Label("Steer", systemImage: "arrow.triangle.turn.up.right.diamond")
        }
        .tint(.teal)
      }
      .swipeActions(edge: .trailing, allowsFullSwipe: false) {
        if agent.isManaged, store.runsByID[agent.runID]?.alive == true {
          Button(role: .destructive) {
            Task { await store.stop(runID: agent.runID) }
          } label: {
            Label("Stop", systemImage: "stop.circle")
          }
        }
        if !agent.path.isEmpty {
          Button {
            store.openFile(path: agent.path)
          } label: {
            Label("File", systemImage: "doc.text")
          }
          .tint(.indigo)
        }
      }
  }
}

private func cleanFocus(_ focus: String, agent: AgentSessionEntry) -> String? {
  let trimmed = focus.trimmingCharacters(in: .whitespacesAndNewlines)
  guard !trimmed.isEmpty else { return nil }

  let lower = trimmed.lowercased()
  if lower.hasPrefix("app:") || lower.hasPrefix("bundle:") {
    return nil
  }

  let sessionLower = agent.sessionID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  let runLower = agent.runID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  let appLower = agent.app.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  let canonicalLower = AgentIdentity.canonicalKey(for: agent.app).lowercased()

  var rawIDs = Set<String>()
  if !sessionLower.isEmpty {
    rawIDs.insert(sessionLower)
    if !appLower.isEmpty { rawIDs.insert("\(appLower):\(sessionLower)") }
    if !canonicalLower.isEmpty { rawIDs.insert("\(canonicalLower):\(sessionLower)") }
  }
  if !runLower.isEmpty {
    rawIDs.insert(runLower)
    rawIDs.insert("run:\(runLower)")
    if !appLower.isEmpty { rawIDs.insert("\(appLower):\(runLower)") }
  }
  if rawIDs.contains(lower) {
    return nil
  }

  if UUID(uuidString: trimmed) != nil {
    return nil
  }

  if let colonIdx = trimmed.firstIndex(of: ":") {
    let prefix = trimmed[..<colonIdx]
    let suffix = trimmed[trimmed.index(after: colonIdx)...].trimmingCharacters(in: .whitespaces)
    if !prefix.contains(" "), !suffix.isEmpty {
      if UUID(uuidString: suffix) != nil {
        return nil
      }
      if !sessionLower.isEmpty && suffix.lowercased() == sessionLower {
        return nil
      }
      if !runLower.isEmpty && suffix.lowercased() == runLower {
        return nil
      }
      if suffix.range(of: #"^[0-9a-fA-F]{8,}(-[0-9a-fA-F]{4,}){2,}$"#, options: .regularExpression) != nil {
        return nil
      }
      if suffix.range(of: #"^[0-9a-fA-F]{16,}$"#, options: .regularExpression) != nil {
        return nil
      }
    }
  }

  if trimmed.range(of: #"^[0-9a-fA-F]{8,}(-[0-9a-fA-F]{4,}){2,}$"#, options: .regularExpression) != nil {
    return nil
  }
  if trimmed.range(of: #"^[0-9a-fA-F]{16,}$"#, options: .regularExpression) != nil {
    return nil
  }

  return trimmed
}

private struct AgentSessionRow: View {
  let agent: AgentSessionEntry
  var showStatusBadge: Bool = true

  private var repoName: String {
    let name = agent.folderName.trimmingCharacters(in: .whitespacesAndNewlines)
    return name == "/" ? "" : name
  }

  private var ageText: String {
    guard let updated = agent.updated, !updated.isEmpty else { return "" }
    let age = BaristaFormat.relativeAge(updated)
    return age.isEmpty ? BaristaFormat.shortTimestamp(updated) : age
  }

  private var cleanNeeds: String {
    agent.needs.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private var metadataLead: String {
    var parts = [agent.displayAppName]
    if agent.isManaged {
      parts.append("Managed")
    }
    if !repoName.isEmpty {
      parts.append(repoName)
    }
    return parts.joined(separator: " · ")
  }

  var body: some View {
    HStack(alignment: .top, spacing: BaristaTheme.Spacing.md) {
      AgentAvatar(agent: agent.app, status: agent.status, size: 36)
        .padding(.top, 2)

      VStack(alignment: .leading, spacing: 3) {
        Text(agent.displayTitle)
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(.primary)
          .lineLimit(2)

        if !cleanNeeds.isEmpty {
          Label(cleanNeeds, systemImage: "exclamationmark.circle.fill")
            .font(.caption)
            .foregroundStyle(.orange)
            .lineLimit(2)
        } else if let focus = cleanFocus(agent.focus, agent: agent) {
          Text(focus)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(2)
        }

        HStack(spacing: 4) {
          if agent.isManaged {
            BaristaStatusDot(color: .indigo, size: 5)
          }
          Text(metadataLead)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
          if !ageText.isEmpty {
            Text("· \(ageText)")
              .font(.caption.monospacedDigit())
              .foregroundStyle(.secondary)
              .lineLimit(1)
              .layoutPriority(1)
          }
          Spacer(minLength: 4)
          if showStatusBadge {
            StatusBadgePill(status: agent.status)
              .layoutPriority(1)
          }
        }
      }
    }
    .padding(.vertical, 2)
  }
}

private struct QuickSteerSheet: View {
  @EnvironmentObject private var store: BaristaAppState
  @Environment(\.dismiss) private var dismiss
  let agent: AgentSessionEntry

  @State private var mode = "afs"
  @State private var ring = true
  @State private var text = ""
  @State private var sending = false

  private var isAgy: Bool {
    AgentIdentity.canonicalKey(for: agent.app) == "agy" && !agent.isManaged && !agent.sessionID.isEmpty
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          HStack(spacing: 10) {
            AgentAvatar(agent: agent.app, status: agent.status, size: 34)
            VStack(alignment: .leading, spacing: 2) {
              Text(agent.displayTitle).font(.subheadline.weight(.semibold))
              Text(agent.displayAppName).font(.caption).foregroundStyle(.secondary)
            }
          }
        }

        if !agent.isManaged {
          Section("Route") {
            Picker("Route", selection: $mode) {
              if isAgy { Text("Direct agy -r").tag("direct") }
              Text("AFS Bus").tag("afs")
              Text("New Run").tag("dispatch")
            }
            .pickerStyle(.segmented)
            if mode == "afs" {
              Toggle("Ring session", isOn: $ring)
            }
          }
        }

        Section("Instruction") {
          TextEditor(text: $text)
            .frame(minHeight: 100)
        }
      }
      .scrollDismissesKeyboard(.interactively)
      .navigationTitle("Quick Steer")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("Send") { Task { await submit() } }
            .disabled(sending || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }
      .onAppear {
        if isAgy { mode = "direct" }
      }
    }
  }

  private func submit() async {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    sending = true
    defer { sending = false }
    let res = await store.steer(
      target: agent.app.isEmpty ? agent.name : agent.app,
      app: agent.app,
      sessionID: agent.sessionID,
      runID: agent.runID,
      project: agent.cwd,
      message: trimmed,
      mode: agent.isManaged ? "auto" : mode,
      ring: ring
    )
    if res != nil {
      dismiss()
    }
  }
}

struct RunDetailView: View {
  let agent: AgentSessionEntry

  var body: some View {
    SessionDetailView(agent: agent)
  }
}

private enum TranscriptViewFilter: String, CaseIterable, Identifiable {
  case chat = "Chat"
  case all = "All"
  case raw = "Raw Log"
  var id: String { rawValue }
}

struct SessionDetailView: View {
  @EnvironmentObject private var store: BaristaAppState
  @Environment(\.horizontalSizeClass) private var sizeClass
  @Environment(\.colorScheme) private var colorScheme
  let agent: AgentSessionEntry

  @State private var runTail: RunTailResponse?
  @State private var sessionTail: SessionTailResponse?
  @State private var loadingTail = false
  @State private var tailError: String?
  @State private var livePolling = false
  @State private var viewFilter: TranscriptViewFilter = .chat
  @State private var transcriptSearch = ""
  @State private var steerMode = "afs"
  @State private var ringAgent = true
  @State private var messageText = ""
  @State private var sending = false
  @State private var handoffBusy = false
  @State private var feedbackBanner: String?
  @State private var launchedChildSession: AgentSessionEntry?

  private var liveRun: ManagedRunEntry? {
    guard !agent.runID.isEmpty else { return nil }
    return store.runsByID[agent.runID]
  }

  private var isAgy: Bool {
    AgentIdentity.canonicalKey(for: agent.app) == "agy"
  }

  private var canDirectAgy: Bool {
    !agent.isManaged && isAgy && !agent.sessionID.isEmpty
  }

  private var effectiveStatus: String {
    liveRun?.status ?? sessionTail?.status ?? agent.status
  }

  private var filteredLines: [SessionTranscriptLine] {
    let base = sessionTail?.lines ?? []
    let roleFiltered: [SessionTranscriptLine]
    if viewFilter == .chat {
      let clean = base.filter { $0.role.lowercased() != "tool" }
      roleFiltered = clean.isEmpty ? base : clean
    } else {
      roleFiltered = base
    }
    let q = transcriptSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !q.isEmpty else { return roleFiltered }
    return roleFiltered.filter {
      $0.text.lowercased().contains(q) || $0.role.lowercased().contains(q) || $0.model.lowercased().contains(q)
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      ScrollViewReader { proxy in
        ScrollView {
          VStack(alignment: .leading, spacing: BaristaTheme.Spacing.md) {
            headerCard
            controlsCard
            if let feedbackBanner, !feedbackBanner.isEmpty {
              steerFeedbackCard(feedbackBanner)
            }
            transcriptCard(proxy: proxy)
          }
          .padding()
          .frame(maxWidth: sizeClass == .regular ? 820 : .infinity)
          .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
      }

      Divider()
      composerDock
    }
    .background(Color(.systemGroupedBackground))
    .navigationTitle(agent.displayTitle)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItemGroup(placement: .topBarTrailing) {
        Button {
          livePolling.toggle()
        } label: {
          HStack(spacing: 4) {
            BaristaStatusDot(color: livePolling ? .green : Color.secondary.opacity(0.5), size: 7)
            Text("LIVE")
              .font(.caption2.bold())
          }
          .padding(.horizontal, 8)
          .padding(.vertical, 4)
          .background(livePolling ? Color.green.opacity(BaristaTheme.tonalFillOpacity) : Color(.tertiarySystemFill))
          .clipShape(Capsule())
        }
        .buttonStyle(.plain)

        Button {
          Task { await loadTail() }
        } label: {
          if loadingTail {
            ProgressView()
          } else {
            Image(systemName: "arrow.clockwise")
          }
        }
      }
    }
    .navigationDestination(item: $launchedChildSession) { child in
      SessionDetailView(agent: child)
    }
    .onAppear {
      if canDirectAgy {
        steerMode = "direct"
      } else if AgentIdentity.canonicalKey(for: agent.app) == "codex" {
        ringAgent = true
      }
      livePolling = (agent.status == "working" || liveRun?.alive == true)
    }
    .task {
      await loadTail()
    }
    .task(id: livePolling) {
      guard livePolling else { return }
      while !Task.isCancelled && livePolling {
        try? await Task.sleep(nanoseconds: 4_000_000_000)
        if !Task.isCancelled && livePolling {
          await loadTail()
        }
      }
    }
  }

  private var headerCard: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 12) {
        AgentAvatar(agent: agent.app, status: effectiveStatus, size: 42)
        VStack(alignment: .leading, spacing: 3) {
          HStack(spacing: 6) {
            Text(agent.displayAppName)
              .font(.caption.bold())
              .foregroundStyle(AgentIdentity.color(for: agent.app))
            StatusBadgePill(status: effectiveStatus)
          }
          Text(agent.displayTitle)
            .font(.headline)
            .lineLimit(2)
        }
        Spacer()
      }

      if !agent.needs.isEmpty {
        Label(agent.needs, systemImage: "exclamationmark.bubble.fill")
          .font(.subheadline)
          .foregroundStyle(.orange)
      } else if let focus = cleanFocus(agent.focus, agent: agent) {
        Text(focus)
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }

      VStack(alignment: .leading, spacing: 4) {
        if !agent.cwd.isEmpty {
          Label(BaristaTheme.prettyPath(agent.cwd), systemImage: "folder")
            .font(.caption2.monospaced())
            .foregroundStyle(.secondary)
            .lineLimit(2)
        }
        if !agent.runID.isEmpty {
          Label("Run: \(agent.runID)\(agent.tmux.isEmpty ? "" : " · tmux \(agent.tmux)")", systemImage: "terminal")
            .font(.caption2.monospaced())
            .foregroundStyle(.secondary)
        } else if !agent.sessionID.isEmpty {
          Label("Session: \(agent.sessionID)", systemImage: "number")
            .font(.caption2.monospaced())
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      }

      if let attached = liveRun?.files, !attached.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 6) {
            ForEach(attached, id: \.self) { filePath in
              Button {
                store.openFile(path: filePath)
              } label: {
                Label(URL(fileURLWithPath: filePath).lastPathComponent, systemImage: "doc")
                  .font(.caption2.monospaced())
                  .padding(.horizontal, 8)
                  .padding(.vertical, 4)
                  .background(Color(.tertiarySystemFill))
                  .clipShape(Capsule())
              }
              .buttonStyle(.plain)
            }
          }
        }
      }

      HStack(spacing: 8) {
        if !agent.path.isEmpty {
          Button {
            store.openFile(path: agent.path)
          } label: {
            Label("Open File", systemImage: "doc.richtext")
              .font(.caption.weight(.semibold))
          }
          .buttonStyle(.bordered)
        }

        Button {
          store.openChat(
            target: AgentIdentity.shortHandle(for: agent.app),
            sessionID: agent.sessionID,
            project: agent.cwd,
            mode: canDirectAgy ? "direct" : "afs"
          )
        } label: {
          Label("Group Chat", systemImage: "bubble.left.and.bubble.right")
            .font(.caption.weight(.semibold))
        }
        .buttonStyle(.bordered)
      }
    }
    .padding()
    .background(Color(.secondarySystemGroupedBackground))
    .clipShape(RoundedRectangle(cornerRadius: BaristaTheme.Radius.card))
    .overlay(
      RoundedRectangle(cornerRadius: BaristaTheme.Radius.card)
        .stroke(Color(.separator).opacity(BaristaTheme.hairlineOpacity(for: colorScheme) * 0.65), lineWidth: BaristaTheme.hairlineWidth)
    )
  }

  private var controlsCard: some View {
    VStack(alignment: .leading, spacing: 10) {
      if agent.isManaged {
        HStack {
          Menu {
            ForEach(["agy", "claude", "codex", "cursor", "local"], id: \.self) { target in
              Button("Handoff -> \(AgentIdentity.displayName(for: target))") {
                Task {
                  handoffBusy = true
                  await store.handoff(runID: agent.runID, to: target)
                  handoffBusy = false
                }
              }
            }
          } label: {
            Label(handoffBusy ? "Handing off…" : "Handoff", systemImage: "arrow.triangle.branch")
              .font(.subheadline.weight(.medium))
          }
          .buttonStyle(.bordered)
          .disabled(handoffBusy)

          Spacer()

          if liveRun?.alive == true {
            Button(role: .destructive) {
              Task { await store.stop(runID: agent.runID) }
            } label: {
              Label("Stop", systemImage: "stop.circle")
                .font(.subheadline.weight(.medium))
            }
            .buttonStyle(.bordered)
          }
        }
      } else {
        Text("Steer Route")
          .font(.caption.bold())
          .foregroundStyle(.secondary)

        Picker("Steer Route", selection: $steerMode) {
          if canDirectAgy {
            Text("Direct agy -r").tag("direct")
          }
          Text("AFS Bus").tag("afs")
          Text("New Run").tag("dispatch")
        }
        .pickerStyle(.segmented)

        if steerMode == "afs" {
          Toggle("Ring active \(agent.displayAppName) session on delivery", isOn: $ringAgent)
            .font(.caption)
        }
      }
    }
    .padding()
    .background(Color(.secondarySystemGroupedBackground))
    .clipShape(RoundedRectangle(cornerRadius: BaristaTheme.Radius.card))
    .overlay(
      RoundedRectangle(cornerRadius: BaristaTheme.Radius.card)
        .stroke(Color(.separator).opacity(BaristaTheme.hairlineOpacity(for: colorScheme) * 0.65), lineWidth: BaristaTheme.hairlineWidth)
    )
  }

  private func steerFeedbackCard(_ message: String) -> some View {
    HStack(spacing: 8) {
      Image(systemName: "checkmark.circle.fill")
        .foregroundStyle(.green)
      Text(message)
        .font(.caption.weight(.medium))
      Spacer()
    }
    .padding(10)
    .background(Color.green.opacity(0.12))
    .clipShape(RoundedRectangle(cornerRadius: 12))
  }

  private func transcriptCard(proxy: ScrollViewProxy) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text(agent.isManaged ? "Live Run Output" : "Session Transcript")
          .font(.subheadline.bold())
        Spacer()
        if !agent.isManaged {
          Picker("Transcript View", selection: $viewFilter) {
            ForEach(TranscriptViewFilter.allCases) { f in
              Text(f.rawValue).tag(f)
            }
          }
          .pickerStyle(.segmented)
          .frame(maxWidth: 200)
        }
      }

      if !agent.isManaged && (sessionTail?.lines.count ?? 0) > 6 {
        TextField("Search transcript…", text: $transcriptSearch)
          .textFieldStyle(.roundedBorder)
          .font(.caption)
      }

      if let tailError {
        Text(tailError)
          .font(.caption)
          .foregroundStyle(.secondary)
      } else if agent.isManaged {
        let output = runTail?.output.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if output.isEmpty {
          Text(loadingTail ? "Loading output…" : "No output yet.")
            .font(.caption)
            .foregroundStyle(.secondary)
        } else {
          Text(output)
            .font(.caption.monospaced())
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      } else if viewFilter == .raw, let raw = sessionTail?.rawOutput, !raw.isEmpty {
        Text(raw)
          .font(.caption.monospaced())
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
      } else if !filteredLines.isEmpty {
        VStack(alignment: .leading, spacing: 10) {
          ForEach(filteredLines) { line in
            TranscriptTurnBubble(line: line)
          }
        }
      } else if let raw = sessionTail?.rawOutput, !raw.isEmpty {
        Text(raw)
          .font(.caption.monospaced())
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
      } else {
        Text(loadingTail ? "Loading transcript…" : "No transcript entries available.")
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      HStack {
        Spacer()
        Button {
          withAnimation { proxy.scrollTo("transcript-end", anchor: .bottom) }
        } label: {
          Label("Latest", systemImage: "arrow.down.circle")
            .font(.caption2.weight(.semibold))
        }
        .buttonStyle(.bordered)
        .controlSize(.mini)
      }
      .id("transcript-end")
    }
    .padding()
    .background(Color(.secondarySystemGroupedBackground))
    .clipShape(RoundedRectangle(cornerRadius: BaristaTheme.Radius.card))
    .overlay(
      RoundedRectangle(cornerRadius: BaristaTheme.Radius.card)
        .stroke(Color(.separator).opacity(BaristaTheme.hairlineOpacity(for: colorScheme) * 0.65), lineWidth: BaristaTheme.hairlineWidth)
    )
  }

  private var composerDock: some View {
    VStack(spacing: 6) {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 6) {
          ForEach(["Status?", "Continue cleanly", "Run tests", "Summarize diff"], id: \.self) { chip in
            Button(chip) {
              messageText = messageText.isEmpty ? chip : "\(messageText) \(chip)"
            }
            .font(.caption2.weight(.medium))
            .buttonStyle(.bordered)
            .controlSize(.mini)
          }
        }
        .padding(.horizontal, 12)
      }

      HStack(alignment: .bottom, spacing: 8) {
        TextField(composerHint, text: $messageText, axis: .vertical)
          .lineLimit(1...4)
          .padding(.horizontal, 12)
          .padding(.vertical, 8)
          .background(Color(.secondarySystemGroupedBackground))
          .clipShape(RoundedRectangle(cornerRadius: BaristaTheme.Radius.composer))
          .overlay(
            RoundedRectangle(cornerRadius: BaristaTheme.Radius.composer)
              .stroke(Color(.separator).opacity(BaristaTheme.hairlineOpacity(for: colorScheme)), lineWidth: BaristaTheme.hairlineWidth)
          )

        Button {
          Task { await sendSteer() }
        } label: {
          if sending {
            ProgressView().frame(width: 30, height: 30)
          } else {
            Image(systemName: "arrow.up.circle.fill")
              .font(.system(size: 30))
          }
        }
        .disabled(sending || messageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
      .padding(.horizontal, 12)
    }
    .frame(maxWidth: sizeClass == .regular ? 820 : .infinity)
    .frame(maxWidth: .infinity)
    .padding(.vertical, 8)
    .background(.bar)
  }

  private var composerHint: String {
    if agent.isManaged { return "Reply to managed run…" }
    switch steerMode {
    case "direct": return "Direct prompt via agy -r…"
    case "dispatch": return "Launch new \(agent.displayAppName) run…"
    default: return "Steer \(agent.displayAppName) via AFS…"
    }
  }

  private func loadTail() async {
    loadingTail = true
    tailError = nil
    defer { loadingTail = false }
    do {
      if agent.isManaged {
        runTail = try await store.client.tailRun(agent.runID, lines: 160)
      } else if !agent.path.isEmpty {
        sessionTail = try await store.client.sessionTail(path: agent.path, app: agent.app, lines: 80)
      }
    } catch {
      tailError = error.localizedDescription
    }
  }

  private func sendSteer() async {
    let trimmed = messageText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    sending = true
    defer { sending = false }

    if agent.isManaged && liveRun?.alive == true && !agent.tmux.isEmpty {
      let ok = await store.reply(runID: agent.runID, message: trimmed)
      if ok {
        messageText = ""
        feedbackBanner = "Sent tmux reply to \(agent.runID)"
        await loadTail()
      }
      return
    }

    let modeToSend = agent.isManaged ? "dispatch" : steerMode
    if let res = await store.steer(
      target: agent.app.isEmpty ? agent.name : agent.app,
      app: agent.app,
      sessionID: agent.sessionID,
      runID: agent.runID,
      project: agent.cwd,
      message: trimmed,
      mode: modeToSend,
      ring: ringAgent
    ) {
      messageText = ""
      feedbackBanner = res.detail
      if let launched = res.run {
        launchedChildSession = AgentSessionEntry(
          name: launched.provider,
          app: launched.app,
          status: launched.status,
          title: launched.title,
          needs: launched.needs,
          cwd: launched.cwd,
          updated: launched.updatedAt,
          path: launched.logPath,
          runID: launched.runID,
          tmux: launched.tmux
        )
      }
      await loadTail()
    }
  }
}

private struct TranscriptTurnBubble: View {
  let line: SessionTranscriptLine

  private var isUser: Bool {
    line.role.lowercased() == "user"
  }

  private var roleColor: Color {
    switch line.role.lowercased() {
    case "user": return .blue
    case "assistant": return .teal
    case "tool": return .orange
    default: return .secondary
    }
  }

  var body: some View {
    HStack {
      if isUser { Spacer(minLength: 36) }
      VStack(alignment: .leading, spacing: 5) {
        HStack(spacing: 6) {
          Text(isUser ? "You" : line.role.capitalized)
            .font(.caption2.bold())
            .foregroundStyle(isUser ? Color.white.opacity(0.9) : roleColor)
          if !line.model.isEmpty {
            Text(line.model)
              .font(.caption2.monospaced())
              .foregroundStyle(isUser ? Color.white.opacity(0.75) : .secondary)
              .lineLimit(1)
          }
          Spacer()
          if !line.time.isEmpty {
            Text(BaristaFormat.shortTimestamp(line.time))
              .font(.caption2.monospacedDigit())
              .foregroundStyle(isUser ? Color.white.opacity(0.75) : .secondary)
          }
        }

        if line.role.lowercased() == "tool" || line.role.lowercased() == "system" {
          Text(line.text)
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
        } else {
          CompactMarkdownView(text: line.text, isOnDarkAccent: isUser, baseFontSize: 14)
        }
      }
      .padding(10)
      .background(
        isUser
          ? AnyShapeStyle(Color.accentColor)
          : AnyShapeStyle(Color(.tertiarySystemGroupedBackground))
      )
      .clipShape(RoundedRectangle(cornerRadius: BaristaTheme.Radius.bubble))
      if !isUser { Spacer(minLength: 18) }
    }
  }
}

struct DispatchSheet: View {
  @EnvironmentObject private var store: BaristaAppState
  @Environment(\.dismiss) private var dismiss
  let draft: BaristaAppState.DispatchDraft

  @State private var provider: String
  @State private var cwd: String
  @State private var mode = "interactive"
  @State private var model = ""
  @State private var prompt: String
  @State private var sending = false
  @State private var errorText: String?

  init(draft: BaristaAppState.DispatchDraft) {
    self.draft = draft
    _provider = State(initialValue: draft.provider.isEmpty ? "auto" : draft.provider)
    _cwd = State(initialValue: draft.cwd)
    _prompt = State(initialValue: draft.initialPrompt)
  }

  private var availableProviders: [ProviderEntry] {
    let fromReport = store.snapshot?.report.providers ?? []
    var seen = Set(fromReport.map(\.id))
    var list = fromReport
    let defaults: [(String, String)] = [
      ("auto", "Auto"),
      ("agy", "agy"),
      ("agy-sdk", "Gemini"),
      ("claude", "Claude"),
      ("codex", "Codex"),
      ("cursor", "Cursor"),
      ("local", "Local"),
    ]
    for (id, label) in defaults where seen.insert(id).inserted {
      list.append(ProviderEntry(id: id, label: label, available: true))
    }
    return list
  }

  var body: some View {
    NavigationStack {
      Form {
        Section("Provider") {
          Picker("Agent", selection: $provider) {
            ForEach(availableProviders) { item in
              Text(item.displayTitle).tag(item.id)
            }
          }
          Picker("Mode", selection: $mode) {
            Text("Interactive").tag("interactive")
            Text("Print / One-shot").tag("print")
          }
          TextField("Optional model override", text: $model)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        }

        Section("Working Directory") {
          if let projects = store.snapshot?.projects, !projects.isEmpty {
            Picker("Project", selection: $cwd) {
              ForEach(projects) { proj in
                Text(proj.name).tag(proj.path)
              }
            }
          }
          TextField("~/src/...", text: $cwd)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .font(.caption.monospaced())
          if cwd.hasPrefix("/Users/") {
            Text(BaristaTheme.prettyPath(cwd))
              .font(.caption2.monospaced())
              .foregroundStyle(.secondary)
          }
        }

        if !draft.files.isEmpty {
          Section("Attached Files") {
            ForEach(draft.files, id: \.self) { file in
              VStack(alignment: .leading, spacing: 2) {
                Text(URL(fileURLWithPath: file).lastPathComponent)
                  .font(.subheadline.weight(.medium))
                Text(BaristaTheme.prettyPath(URL(fileURLWithPath: file).deletingLastPathComponent().path))
                  .font(.caption2.monospaced())
                  .foregroundStyle(.secondary)
                  .lineLimit(1)
              }
            }
          }
        }

        Section("Prompt") {
          TextEditor(text: $prompt)
            .frame(minHeight: 120)
        }

        if let errorText {
          Section {
            Text(errorText)
              .font(.caption)
              .foregroundStyle(.red)
          }
        }
      }
      .scrollDismissesKeyboard(.interactively)
      .navigationTitle("Dispatch Agent")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button {
            Task { await submit() }
          } label: {
            if sending {
              ProgressView()
            } else {
              Text("Launch")
            }
          }
          .disabled(sending || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }
    }
  }

  private func submit() async {
    let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    sending = true
    errorText = nil
    defer { sending = false }
    do {
      let res = try await store.client.dispatch(
        provider: provider,
        prompt: trimmed,
        cwd: cwd,
        model: model.trimmingCharacters(in: .whitespacesAndNewlines),
        mode: mode,
        files: draft.files
      )
      store.statusMessage = ("Dispatched \(res.run?.runID ?? provider)", false)
      await store.refresh(force: true)
      dismiss()
    } catch {
      errorText = error.localizedDescription
    }
  }
}
