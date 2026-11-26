import BaristaCore
import SwiftUI
import UIKit

enum ChatUIFormat {
  static func shortModelName(_ raw: String, maxLength: Int = 18) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }
    var name = trimmed.split(separator: "/").last.map(String.init) ?? trimmed
    if let atIdx = name.firstIndex(of: "@") {
      name = String(name[..<atIdx])
    }
    if name.hasSuffix(":latest") {
      name = String(name.dropLast(":latest".count))
    }
    if let dateRange = name.range(of: #"-\d{8}$"#, options: .regularExpression) {
      name.removeSubrange(dateRange)
    }
    guard name.count > maxLength, maxLength > 1 else { return name }
    return String(name.prefix(maxLength - 1)) + "…"
  }

  static func compactTargets(_ toRaw: String, broadcast: Bool = false) -> String {
    if broadcast { return "all" }
    let targets = toRaw
      .split(separator: ",")
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    guard !targets.isEmpty else { return "all" }
    if targets.count == 1, targets[0] == "*" || targets[0].lowercased() == "all" {
      return "all"
    }
    if targets.count > 2 {
      return "\(targets.count) agents"
    }
    return targets.map { AgentIdentity.displayName(for: $0) }.joined(separator: ", ")
  }

  static func shortContextLength(_ ctx: Int) -> String {
    guard ctx > 0 else { return "" }
    if ctx >= 1024 {
      let k = ctx % 1024 == 0 ? (ctx / 1024) : Int((Double(ctx) / 1024.0).rounded())
      return "\(k)K ctx"
    }
    return "\(ctx) ctx"
  }

  static func singleLine(_ text: String) -> String {
    text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

private enum ChatRoute: Hashable {
  case afsGroup
  case direct(String)
}

private struct NewChatDraft: Identifiable {
  let id = UUID()
  let provider: String
}

struct ChatTabView: View {
  @EnvironmentObject private var store: BaristaAppState
  @Environment(\.horizontalSizeClass) private var sizeClass
  @Environment(\.colorScheme) private var colorScheme

  @State private var navPath: [ChatRoute] = []
  @State private var splitRoute: ChatRoute? = .afsGroup
  @State private var searchQuery = ""
  @State private var newChatDraft: NewChatDraft?
  @State private var showLocalModelsSheet = false

  private var activeAgents: [AgentSessionEntry] {
    (store.snapshot?.report.agents ?? []).filter {
      $0.status == "working" || $0.status == "waiting" || !$0.needs.isEmpty
    }
  }

  private var loadedChatModels: [LocalModelEntry] {
    (store.localModels?.models ?? []).filter { $0.loaded && $0.kind != "embedding" }
  }

  private var localModelsPillText: String {
    guard !loadedChatModels.isEmpty else { return "Models" }
    if loadedChatModels.count == 1 {
      let short = ChatUIFormat.shortModelName(loadedChatModels[0].displayName, maxLength: 14)
      return short.isEmpty ? "1 Loaded" : short
    }
    return "\(loadedChatModels.count) Loaded"
  }

  private var filteredThreads: [ChatThreadEntry] {
    let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let sorted = store.chatThreads.sorted { $0.updatedAt > $1.updatedAt }
    guard !q.isEmpty else { return sorted }
    return sorted.filter { t in
      t.title.lowercased().contains(q)
        || t.provider.lowercased().contains(q)
        || AgentIdentity.chatProviderName(for: t.provider).lowercased().contains(q)
        || t.model.lowercased().contains(q)
        || t.lastMessagePreview.lowercased().contains(q)
    }
  }

  private var matchingAFSCount: Int {
    let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !q.isEmpty else { return 0 }
    return store.afsMessages.filter {
      $0.text.lowercased().contains(q)
        || $0.fromAgent.lowercased().contains(q)
        || $0.toRaw.lowercased().contains(q)
        || $0.topic.lowercased().contains(q)
    }.count
  }

  private var latestAFSMessage: AFSMessageEntry? {
    store.afsMessages.max(by: { $0.timestamp < $1.timestamp })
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
          .navigationTitle("Chats")
        }
      } else if sizeClass == .regular {
        splitView
      } else {
        compactStackView
      }
    }
    .sheet(item: $newChatDraft) { draft in
      NewChatSheet(initialProvider: draft.provider) { created in
        openRoute(.direct(created.id))
      }
      .environmentObject(store)
    }
    .sheet(isPresented: $showLocalModelsSheet) {
      LocalModelsView { chosen in
        showLocalModelsSheet = false
        Task {
          if let created = await store.createChatThread(
            provider: "local",
            model: chosen.identifier,
            title: chosen.displayName
          ) {
            openRoute(.direct(created.id))
          }
        }
      }
      .environmentObject(store)
    }
    .onAppear { consumeCrossTabRequests() }
    .onChange(of: store.activeDirectChatID) { _, _ in consumeCrossTabRequests() }
    .onChange(of: store.pendingChatPreset) { _, _ in consumeCrossTabRequests() }
    .onChange(of: sizeClass) { _, next in
      if next == .regular, let active = navPath.last {
        splitRoute = active
      }
    }
    .onChange(of: store.chatThreads.map(\.id)) { oldIDs, newIDs in
      if case .direct(let id) = splitRoute, oldIDs.contains(id), !newIDs.contains(id) {
        splitRoute = .afsGroup
      }
      if let idx = navPath.firstIndex(where: {
        if case .direct(let id) = $0 { return oldIDs.contains(id) && !newIDs.contains(id) }
        return false
      }) {
        navPath.removeSubrange(idx...)
      }
    }
    .task(id: store.config.isConfigured) {
      guard store.config.isConfigured else { return }
      if store.chatThreads.isEmpty { await store.refreshChatThreads() }
      if store.localModels == nil { await store.refreshLocalModels() }
      if store.afsMessages.isEmpty { await store.loadMessages() }
    }
  }

  private var splitView: some View {
    NavigationSplitView {
      List(selection: $splitRoute) {
        offlineBannerSection
        pinnedChannelsSection(isSplitSidebar: true)
        directChatsSection(isSplitSidebar: true)
      }
      .listStyle(.insetGrouped)
      .scrollDismissesKeyboard(.interactively)
      .searchable(text: $searchQuery, prompt: "Search chats, models, AFS…")
      .navigationTitle("Chats")
      .toolbar { inboxToolbar }
      .refreshable {
        await refreshInboxData()
      }
    } detail: {
      switch splitRoute {
      case .afsGroup:
        AFSGroupChatView()
      case .direct(let threadID):
        DirectChatRoomView(threadID: threadID) {
          if splitRoute == .direct(threadID) {
            splitRoute = .afsGroup
          }
        }
        .id(threadID)
      case nil:
        ContentUnavailableView(
          "Select a Chat",
          systemImage: "bubble.left.and.bubble.right",
          description: Text("Choose All Agents or a direct chat thread from the sidebar.")
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
      }
    }
  }

  private var compactStackView: some View {
    NavigationStack(path: $navPath) {
      List {
        offlineBannerSection
        pinnedChannelsSection(isSplitSidebar: false)
        directChatsSection(isSplitSidebar: false)
      }
      .listStyle(.insetGrouped)
      .scrollDismissesKeyboard(.interactively)
      .searchable(text: $searchQuery, prompt: "Search chats, models, AFS…")
      .navigationTitle("Chats")
      .toolbar { inboxToolbar }
      .navigationDestination(for: ChatRoute.self) { route in
        switch route {
        case .afsGroup:
          AFSGroupChatView()
        case .direct(let threadID):
          DirectChatRoomView(threadID: threadID)
        }
      }
      .refreshable {
        await refreshInboxData()
      }
    }
  }

  @ToolbarContentBuilder
  private var inboxToolbar: some ToolbarContent {
    ToolbarItem(placement: .topBarTrailing) {
      Button {
        showLocalModelsSheet = true
      } label: {
        BaristaToolbarPill(
          icon: "memorychip",
          text: localModelsPillText,
          tint: loadedChatModels.isEmpty ? .secondary : .pink
        )
      }
      .accessibilityLabel("Local AI Models")
    }

    ToolbarItem(placement: .topBarTrailing) {
      Button {
        newChatDraft = NewChatDraft(provider: "local")
      } label: {
        Image(systemName: "square.and.pencil")
      }
      .accessibilityLabel("New Direct Chat")
    }
  }

  // MARK: - Inbox Sections

  @ViewBuilder
  private var offlineBannerSection: some View {
    if case .offline(let msg) = store.connectionState {
      Section {
        BaristaDisconnectedBanner(
          message: msg,
          isConnecting: false,
          onReconnect: { Task { await store.reconnect(force: true) } },
          onScanQR: { store.showQRScanner = true },
          onSettings: { store.showSettings = true }
        )
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
      }
    }
  }

  private func pinnedChannelsSection(isSplitSidebar: Bool) -> some View {
    let isSelected = isSplitSidebar && splitRoute == .afsGroup
    return Section("Pinned") {
      NavigationLink(value: ChatRoute.afsGroup) {
        HStack(spacing: BaristaTheme.Spacing.md) {
          AgentAvatar(agent: "all", status: activeAgents.isEmpty ? nil : "working", size: 42)
            .selectedSidebarAvatarBackdrop(isSelected)
          VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
              Text("All Agents")
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
              Spacer()
              if let latest = latestAFSMessage {
                Text(BaristaFormat.relativeAge(latest.timestamp))
                  .font(.caption2.monospacedDigit())
                  .foregroundStyle(isSelected ? Color.white.opacity(0.82) : Color.secondary)
              }
            }

            HStack(spacing: 6) {
              if matchingAFSCount > 0 {
                Text("\(matchingAFSCount) match\(matchingAFSCount == 1 ? "" : "es")")
                  .font(.caption)
                  .foregroundStyle(isSelected ? Color.white : Color.accentColor)
              } else if let latest = latestAFSMessage {
                Text("\(AgentIdentity.displayName(for: latest.fromAgent)): \(ChatUIFormat.singleLine(latest.text))")
                  .font(.caption)
                  .foregroundStyle(isSelected ? Color.white.opacity(0.88) : Color.secondary)
                  .lineLimit(2)
              } else {
                Text("Tap to message all or @mention")
                  .font(.caption)
                  .foregroundStyle(isSelected ? Color.white.opacity(0.88) : Color.secondary)
                  .lineLimit(1)
              }
              Spacer(minLength: 4)
              if store.unackedChatCount > 0 {
                Text("\(store.unackedChatCount)")
                  .font(.caption2.weight(.semibold).monospacedDigit())
                  .padding(.horizontal, 7)
                  .padding(.vertical, 2)
                  .background(isSelected ? Color.white.opacity(0.24) : Color.accentColor)
                  .foregroundStyle(.white)
                  .clipShape(Capsule())
                  .overlay {
                    if isSelected {
                      Capsule()
                        .stroke(Color.white.opacity(0.35), lineWidth: 0.5)
                    }
                  }
              }
            }
          }
        }
        .padding(.vertical, 3)
      }
    }
  }

  private func directChatsSection(isSplitSidebar: Bool) -> some View {
    Section(filteredThreads.isEmpty ? "Direct Chats" : "Direct Chats (\(filteredThreads.count))") {
      if filteredThreads.isEmpty {
        VStack(alignment: .leading, spacing: 6) {
          Text(searchQuery.isEmpty ? "No direct chats yet" : "No matching direct chats")
            .font(.subheadline.weight(.semibold))
          Text("Start a 1-on-1 chat with Local AI, agy, Gemini, Claude, Codex, or Cursor.")
            .font(.caption)
            .foregroundStyle(.secondary)
          Button {
            newChatDraft = NewChatDraft(provider: "local")
          } label: {
            Label("New Direct Chat", systemImage: "square.and.pencil")
              .font(.caption.weight(.semibold))
              .padding(.horizontal, 11)
              .padding(.vertical, 6)
              .foregroundStyle(Color.accentColor)
              .background(Capsule().fill(Color.accentColor.opacity(BaristaTheme.tonalOpacity(for: colorScheme))))
              .overlay(
                Capsule()
                  .stroke(Color.accentColor.opacity(BaristaTheme.hairlineOpacity(for: colorScheme)), lineWidth: 0.5)
              )
          }
          .buttonStyle(.plain)
          .padding(.top, 2)
        }
        .padding(.vertical, 4)
      } else {
        ForEach(filteredThreads) { thread in
          NavigationLink(value: ChatRoute.direct(thread.id)) {
            DirectThreadInboxRow(
              thread: thread,
              isSelected: isSplitSidebar && splitRoute == .direct(thread.id)
            )
          }
          .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) {
              Task {
                await store.deleteChatThread(id: thread.id)
                if isSplitSidebar && splitRoute == .direct(thread.id) {
                  splitRoute = .afsGroup
                }
              }
            } label: {
              Label("Delete", systemImage: "trash")
            }
          }
        }
      }
    }
  }

  private func refreshInboxData() async {
    async let threads: Void = store.refreshChatThreads()
    async let models: Void = store.refreshLocalModels()
    async let messages: Void = store.loadMessages()
    async let explorer: Void = store.refreshAFSExplorer()
    _ = await (threads, models, messages, explorer)
  }

  private func openRoute(_ route: ChatRoute) {
    splitRoute = route
    if navPath.last != route {
      navPath = [route]
    }
  }

  private func consumeCrossTabRequests() {
    if let directID = store.activeDirectChatID, !directID.isEmpty {
      store.activeDirectChatID = nil
      openRoute(.direct(directID))
      return
    }
    if store.pendingChatPreset != nil {
      openRoute(.afsGroup)
    }
  }
}

private struct DirectThreadInboxRow: View {
  let thread: ChatThreadEntry
  var isSelected: Bool = false

  private var isThinking: Bool { thread.status == "thinking" }

  private var displayTitle: String {
    let trimmed = thread.title.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? AgentIdentity.chatProviderName(for: thread.provider) : trimmed
  }

  private var subtitleLine: String {
    let providerName = AgentIdentity.chatProviderName(for: thread.provider)
    if isThinking {
      return "\(providerName) · Generating reply…"
    }
    let preview = ChatUIFormat.singleLine(thread.lastMessagePreview)
    if !preview.isEmpty {
      return "\(providerName) · \(preview)"
    }
    return "\(providerName) · Tap to start"
  }

  var body: some View {
    HStack(spacing: BaristaTheme.Spacing.md) {
      AgentAvatar(agent: thread.provider, status: isThinking ? "working" : nil, size: 42)
        .selectedSidebarAvatarBackdrop(isSelected)
      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 6) {
          Text(displayTitle)
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
          Spacer()
          if isThinking {
            Text("Thinking")
              .font(.caption2.weight(.medium))
              .foregroundStyle(isSelected ? Color.white : Color.teal)
          } else if !thread.updatedAt.isEmpty {
            Text(BaristaFormat.relativeAge(thread.updatedAt))
              .font(.caption2.monospacedDigit())
              .foregroundStyle(isSelected ? Color.white.opacity(0.82) : Color.secondary)
          }
        }

        Text(subtitleLine)
          .font(.caption)
          .foregroundStyle(isSelected ? Color.white.opacity(isThinking ? 0.95 : 0.85) : (isThinking ? Color.teal : Color.secondary))
          .lineLimit(1)
      }
    }
    .padding(.vertical, 3)
  }
}

private extension View {
  func selectedSidebarAvatarBackdrop(_ isSelected: Bool) -> some View {
    background {
      if isSelected {
        Circle()
          .fill(Color.white.opacity(0.92))
          .overlay(
            Circle()
              .stroke(Color.white.opacity(0.60), lineWidth: 1)
          )
      }
    }
  }
}

// MARK: - AFS Group Chat Room

struct AFSGroupChatView: View {
  @EnvironmentObject private var store: BaristaAppState
  @Environment(\.horizontalSizeClass) private var sizeClass
  @Environment(\.colorScheme) private var colorScheme

  @State private var selectedTarget = "all"
  @State private var selectedProject = ""
  @State private var deliveryMode = "afs" // afs, direct, dispatch
  @State private var msgType = "ask"
  @State private var selectedAgySessionID = ""
  @State private var ringAgent = true
  @State private var unackedOnly = false
  @State private var selectedTopic = ""
  @State private var composeTopic = ""
  @State private var showSearch = false
  @State private var searchQuery = ""
  @State private var replyToMessage: AFSMessageEntry?
  @State private var attachedFile = ""
  @State private var draftText = ""
  @State private var sending = false
  @State private var optimisticOutgoing: (target: String, text: String)?
  @State private var lastDeliveryReceipt: (summary: String, runID: String?)?
  @State private var distanceFromBottom = false
  @State private var showRosterSheet = false
  @State private var showAFSContextSheet = false
  @State private var inspectedAgent: AgentSessionEntry?
  @FocusState private var composerFocused: Bool

  private var allAgents: [AgentSessionEntry] {
    store.snapshot?.report.agents ?? []
  }

  private var activeAgents: [AgentSessionEntry] {
    allAgents.filter { $0.status == "working" || $0.status == "waiting" || !$0.needs.isEmpty }
  }

  private var agySessions: [AgentSessionEntry] {
    allAgents.filter { AgentIdentity.canonicalKey(for: $0.app) == "agy" }
  }

  private var effectiveAgySession: AgentSessionEntry? {
    if !selectedAgySessionID.isEmpty,
       let match = agySessions.first(where: { $0.sessionID == selectedAgySessionID || $0.id == selectedAgySessionID }) {
      return match
    }
    return agySessions.first
  }

  private var roomTitle: String {
    selectedTarget == "all" ? "All Agents" : AgentIdentity.displayName(for: selectedTarget)
  }

  private var mergedTopics: [String] {
    var seen = Set<String>()
    var list: [String] = []
    let recentMessageTopics = store.afsMessages
      .sorted { $0.timestamp > $1.timestamp }
      .map(\.topic)
    let explorerTopics = store.afsExplorer?.topics ?? []
    let candidates = recentMessageTopics + explorerTopics + (selectedTopic.isEmpty ? [] : [selectedTopic])
    for raw in candidates {
      let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      let key = clean.lowercased()
      guard !clean.isEmpty, key != "all", key != "unacked", seen.insert(key).inserted else { continue }
      list.append(clean)
    }
    return list
  }

  private var hasActiveFilter: Bool {
    selectedTarget != "all"
  }

  private var orderedMessages: [AFSMessageEntry] {
    let filtered = store.afsMessages.filter { msg in
      if unackedOnly && msg.acked { return false }
      if !selectedTopic.isEmpty {
        let msgTopic = msg.topic.trimmingCharacters(in: .whitespacesAndNewlines)
        if msgTopic.caseInsensitiveCompare(selectedTopic) != .orderedSame {
          return false
        }
      }
      if !selectedProject.isEmpty {
        let projName = URL(fileURLWithPath: selectedProject).lastPathComponent.lowercased()
        let matchesProject = msg.project.isEmpty
          || msg.project == selectedProject
          || msg.project.lowercased() == projName
          || msg.topic.lowercased() == projName
        if !matchesProject { return false }
      }
      if selectedTarget != "all" {
        let targetKey = AgentIdentity.canonicalKey(for: selectedTarget)
        let matchesTarget = msg.broadcast
          || AgentIdentity.canonicalKey(for: msg.fromAgent) == targetKey
          || msg.fromAgent.lowercased().contains(targetKey)
          || msg.toRaw.lowercased().contains(targetKey)
        if !matchesTarget { return false }
      }
      let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      if !q.isEmpty {
        let hit = msg.text.lowercased().contains(q)
          || msg.fromAgent.lowercased().contains(q)
          || msg.toRaw.lowercased().contains(q)
          || msg.topic.lowercased().contains(q)
        if !hit { return false }
      }
      return true
    }
    return filtered.sorted { $0.timestamp < $1.timestamp }
  }

  private var messagesByID: [String: AFSMessageEntry] {
    Dictionary(uniqueKeysWithValues: store.afsMessages.map { ($0.id, $0) })
  }

  private var timelineRows: [ChatTimelineRow] {
    var rows: [ChatTimelineRow] = []
    var currentBucket = ""
    for (idx, msg) in orderedMessages.enumerated() {
      let bucket = BaristaFormat.dayBucket(msg.timestamp)
      if bucket != currentBucket {
        currentBucket = bucket
        rows.append(.dayHeader(id: "day-\(bucket)-\(idx)", title: bucket))
      }
      let prev = idx > 0 ? orderedMessages[idx - 1] : nil
      let sameDayAsPrev = prev.map { BaristaFormat.dayBucket($0.timestamp) == bucket } ?? false
      let groupedWithPrev = sameDayAsPrev
        && prev != nil
        && AgentIdentity.canonicalKey(for: prev!.fromAgent) == AgentIdentity.canonicalKey(for: msg.fromAgent)
        && prev!.fromAgent.lowercased() == msg.fromAgent.lowercased()
      rows.append(.message(msg: msg, groupedWithPrevious: groupedWithPrev))
    }
    return rows
  }

  private var mentionSuggestions: [String] {
    guard let query = ChatMentionParser.activeMentionQuery(in: draftText) else { return [] }
    return store.afsTargets.filter { target in
      if query.isEmpty { return true }
      let label = AgentIdentity.displayName(for: target).lowercased()
      return target.lowercased().contains(query) || label.contains(query)
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      topicFilterStrip
      if hasActiveFilter {
        activeFilterBar
      }
      if showSearch {
        chatSearchBar
      }
      if let receipt = lastDeliveryReceipt, !receipt.summary.isEmpty {
        deliveryReceiptPill(receipt)
      }
      messageStream
      composerDock
    }
    .background(Color(.systemGroupedBackground))
    .navigationTitle(roomTitle)
    .navigationBarTitleDisplayMode(.inline)
    .toolbarBackground(.visible, for: .navigationBar)
    .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
    .toolbar {
      ToolbarItem(placement: .principal) {
        Button {
          showRosterSheet = true
        } label: {
          VStack(spacing: 1) {
            Text(roomTitle)
              .font(.subheadline.weight(.semibold))
              .foregroundStyle(.primary)
              .lineLimit(1)
            Text("\(activeAgents.count) active ▾")
              .font(.caption2.monospacedDigit())
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(roomTitle), \(activeAgents.count) active, open agent roster")
      }

      ToolbarItemGroup(placement: .topBarTrailing) {
        Button {
          showAFSContextSheet = true
        } label: {
          Image(systemName: "square.stack.3d.up")
        }
        .accessibilityLabel("AFS Context")

        Menu {
          Menu {
            ForEach(store.afsTargets, id: \.self) { target in
              Button {
                selectedTarget = target
              } label: {
                let label = AgentIdentity.displayName(for: target)
                let unread = targetUnreadCount(target)
                let isSelected = selectedTarget.lowercased() == target.lowercased()
                let icon = isSelected ? "checkmark" : AgentIdentity.symbol(for: target)
                Label(unread > 0 ? "\(label) (\(unread))" : label, systemImage: icon)
              }
            }
          } label: {
            Label("Target: \(AgentIdentity.displayName(for: selectedTarget))", systemImage: "line.3.horizontal.decrease.circle")
          }

          Button {
            unackedOnly.toggle()
          } label: {
            Label("Unread Only", systemImage: unackedOnly ? "checkmark.circle.fill" : "envelope.badge")
          }

          Button {
            withAnimation(.easeInOut(duration: 0.15)) {
              showSearch.toggle()
              if !showSearch { searchQuery = "" }
            }
          } label: {
            Label(showSearch ? "Hide Search" : "Search", systemImage: "magnifyingglass")
          }

          Button {
            Task {
              await store.loadMessages(project: selectedProject)
              await store.refreshAFSExplorer()
              await store.refresh(force: true)
            }
          } label: {
            Label("Refresh", systemImage: "arrow.clockwise")
          }

          Divider()

          Button {
            store.openDispatch(
              provider: selectedTarget == "all" ? "auto" : AgentIdentity.canonicalKey(for: selectedTarget),
              cwd: selectedProject
            )
          } label: {
            Label("New Agent Dispatch", systemImage: "paperplane")
          }

          let unacked = orderedMessages.filter { !$0.acked }
          if !unacked.isEmpty {
            Button {
              Task {
                for msg in unacked.prefix(15) {
                  await store.ackAFSMessage(id: msg.id, project: msg.project)
                }
              }
            } label: {
              Label("Ack \(min(unacked.count, 15)) Visible", systemImage: "checkmark.seal")
            }
          }
        } label: {
          Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("Group Chat Actions")
      }
    }
    .sheet(isPresented: $showAFSContextSheet) {
      AFSContextSheet(onMessageAgent: { agent in
        showAFSContextSheet = false
        let clean = agent.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty {
          selectedTarget = AgentIdentity.shortHandle(for: clean)
          if deliveryMode == "direct" && AgentIdentity.canonicalKey(for: clean) != "agy" {
            deliveryMode = "afs"
          }
          Task { @MainActor in
            try? await Task.sleep(nanoseconds: 220_000_000)
            composerFocused = true
          }
        }
      })
      .environmentObject(store)
    }
    .sheet(isPresented: $showRosterSheet) {
      AgentRosterSheet(
        agents: allAgents,
        selectedAgyID: $selectedAgySessionID,
        onSelectDirectAgy: { session in
          selectedTarget = "agy"
          selectedAgySessionID = session.sessionID
          if !session.cwd.isEmpty { selectedProject = session.cwd }
          deliveryMode = "direct"
          showRosterSheet = false
        },
        onInspect: { session in
          showRosterSheet = false
          inspectedAgent = session
        },
        onOpenTargetChat: { handle in
          selectedTarget = handle
          showRosterSheet = false
        }
      )
      .presentationDetents([.medium, .large])
    }
    .navigationDestination(item: $inspectedAgent) { agent in
      SessionDetailView(agent: agent)
    }
    .onAppear { applyPendingPreset() }
    .onChange(of: store.pendingChatPreset) { _, _ in applyPendingPreset() }
    .onChange(of: selectedTarget) { _, next in
      let lower = AgentIdentity.canonicalKey(for: next)
      if lower == "codex" || lower == "agy" || lower == "all" {
        ringAgent = true
      }
      if lower == "agy", selectedAgySessionID.isEmpty, let first = agySessions.first {
        selectedAgySessionID = first.sessionID
      }
      if lower != "agy" && deliveryMode == "direct" {
        deliveryMode = "afs"
      }
    }
    .task {
      if store.afsMessages.isEmpty {
        await store.loadMessages(project: selectedProject)
      }
      if store.afsExplorer == nil {
        await store.refreshAFSExplorer()
      }
      if selectedAgySessionID.isEmpty, let first = agySessions.first {
        selectedAgySessionID = first.sessionID
      }
    }
  }

  // MARK: - Topic Strip, Conditional Filter, Search & Receipt Bars

  private var topicFilterStrip: some View {
    let topics = mergedTopics
    let unackedTotal = store.afsMessages.filter {
      !$0.acked && AgentIdentity.canonicalKey(for: $0.fromAgent) != "scawful"
    }.count

    return ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 6) {
        topicFilterPill(
          title: "All",
          icon: "tray.full",
          isActive: selectedTopic.isEmpty && !unackedOnly,
          tint: .accentColor
        ) {
          withAnimation(.easeInOut(duration: 0.16)) {
            selectedTopic = ""
            unackedOnly = false
            composeTopic = ""
          }
        }

        topicFilterPill(
          title: unackedTotal > 0 ? "Unacked (\(unackedTotal))" : "Unacked",
          icon: "envelope.badge",
          isActive: unackedOnly,
          tint: .orange
        ) {
          withAnimation(.easeInOut(duration: 0.16)) {
            unackedOnly.toggle()
          }
        }

        ForEach(topics, id: \.self) { topic in
          let isSelected = selectedTopic.caseInsensitiveCompare(topic) == .orderedSame
          topicFilterPill(
            title: topic,
            icon: "number",
            isActive: isSelected,
            tint: .purple
          ) {
            withAnimation(.easeInOut(duration: 0.16)) {
              if isSelected {
                selectedTopic = ""
                if composeTopic.caseInsensitiveCompare(topic) == .orderedSame {
                  composeTopic = ""
                }
              } else {
                selectedTopic = topic
                composeTopic = topic
              }
            }
          }
        }
      }
      .padding(.horizontal, BaristaTheme.Spacing.md)
      .padding(.vertical, 7)
    }
    .frame(maxWidth: sizeClass == .regular ? 760 : .infinity)
    .frame(maxWidth: .infinity)
    .background(Color(.secondarySystemGroupedBackground))
    .overlay(alignment: .bottom) {
      Divider()
    }
  }

  private func topicFilterPill(
    title: String,
    icon: String,
    isActive: Bool,
    tint: Color,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      HStack(spacing: 4) {
        Image(systemName: icon)
          .font(.caption2.weight(.semibold))
        Text(title)
          .font(.caption.weight(isActive ? .semibold : .medium))
          .lineLimit(1)
      }
      .fixedSize()
      .padding(.horizontal, 10)
      .padding(.vertical, 5)
      .background(isActive ? tint : Color(.tertiarySystemFill))
      .foregroundStyle(isActive ? Color.white : Color.primary)
      .clipShape(Capsule())
      .overlay(
        Capsule()
          .stroke(
            isActive ? Color.clear : Color(.separator).opacity(BaristaTheme.hairlineOpacity(for: colorScheme) * 0.8),
            lineWidth: 0.5
          )
      )
    }
    .buttonStyle(.plain)
  }

  private var activeFilterBar: some View {
    HStack(spacing: BaristaTheme.Spacing.sm) {
      if selectedTarget != "all" {
        BaristaPill(
          text: AgentIdentity.displayName(for: selectedTarget),
          icon: AgentIdentity.symbol(for: selectedTarget),
          tint: AgentIdentity.color(for: selectedTarget)
        )
      }
      if unackedOnly {
        BaristaPill(text: "Unread Only", icon: "envelope.badge", tint: .accentColor)
      }
      Spacer(minLength: BaristaTheme.Spacing.xs)
      Button("Clear") {
        withAnimation(.easeInOut(duration: 0.15)) {
          selectedTarget = "all"
          unackedOnly = false
          selectedTopic = ""
          composeTopic = ""
        }
      }
      .font(.caption.weight(.semibold))
      .foregroundStyle(Color.accentColor)
    }
    .padding(.horizontal, BaristaTheme.Spacing.md)
    .padding(.vertical, 6)
    .frame(maxWidth: sizeClass == .regular ? 760 : .infinity)
    .frame(maxWidth: .infinity)
    .background(Color(.secondarySystemGroupedBackground))
    .overlay(alignment: .bottom) {
      Divider()
    }
  }

  private func targetUnreadCount(_ target: String) -> Int {
    let msgs = store.afsMessages.filter { !$0.acked && AgentIdentity.canonicalKey(for: $0.fromAgent) != "scawful" }
    if target == "all" { return msgs.count }
    let key = AgentIdentity.canonicalKey(for: target)
    return msgs.filter { AgentIdentity.canonicalKey(for: $0.fromAgent) == key || $0.toRaw.lowercased().contains(key) }.count
  }

  private var chatSearchBar: some View {
    HStack(spacing: BaristaTheme.Spacing.sm) {
      Image(systemName: "magnifyingglass")
        .font(.caption)
        .foregroundStyle(.secondary)
      TextField("Filter messages by text, agent, topic…", text: $searchQuery)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .font(.subheadline)
      if !searchQuery.isEmpty {
        Button { searchQuery = "" } label: {
          Image(systemName: "xmark.circle.fill")
            .foregroundStyle(.secondary)
        }
      }
      Button("Done") {
        withAnimation(.easeInOut(duration: 0.15)) {
          searchQuery = ""
          showSearch = false
        }
      }
      .font(.caption.weight(.semibold))
      .foregroundStyle(Color.accentColor)
    }
    .padding(.horizontal, BaristaTheme.Spacing.md)
    .padding(.vertical, 7)
    .frame(maxWidth: sizeClass == .regular ? 760 : .infinity)
    .frame(maxWidth: .infinity)
    .background(Color(.secondarySystemGroupedBackground))
    .overlay(alignment: .bottom) {
      Divider()
    }
  }

  private func deliveryReceiptPill(_ receipt: (summary: String, runID: String?)) -> some View {
    let isWarning = receipt.summary.lowercased().contains("did not answer")
      || receipt.summary.lowercased().contains("could not ring")
    let accent: Color = isWarning ? .orange : .green
    return HStack(spacing: 6) {
      Image(systemName: isWarning ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
        .font(.caption)
        .foregroundStyle(accent)
      Text(receipt.summary)
        .font(.caption.weight(.medium))
        .foregroundStyle(.primary)
        .lineLimit(1)
      if let runID = receipt.runID, !runID.isEmpty {
        Button("View") {
          store.selectedTab = .agents
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(Color.accentColor)
        .accessibilityLabel("View Run \(runID)")
      }
      Button {
        withAnimation(.easeInOut(duration: 0.15)) {
          lastDeliveryReceipt = nil
        }
      } label: {
        Image(systemName: "xmark.circle.fill")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 6)
    .background(accent.opacity(BaristaTheme.tonalOpacity(for: colorScheme)))
    .clipShape(Capsule())
    .overlay(
      Capsule()
        .stroke(accent.opacity(BaristaTheme.hairlineOpacity(for: colorScheme)), lineWidth: BaristaTheme.hairlineWidth)
    )
    .padding(.horizontal, BaristaTheme.Spacing.md)
    .padding(.top, 6)
  }

  // MARK: - Message Stream

  private var messageStream: some View {
    ZStack(alignment: .bottomTrailing) {
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(spacing: 6) {
            if timelineRows.isEmpty && optimisticOutgoing == nil {
              ContentUnavailableView {
                Label("Start the Conversation", systemImage: "bubble.left.and.bubble.right")
              } description: {
                Text("Message All agents or type @agy, @codex, @claude to steer sessions cleanly. Swipe down to dismiss keyboard.")
              }
              .padding(.top, 44)
            } else {
              ForEach(timelineRows) { row in
                switch row {
                case .dayHeader(_, let title):
                  Text(title)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .background(Color(.tertiarySystemFill))
                    .clipShape(Capsule())
                    .padding(.vertical, 6)

                case .message(let msg, let grouped):
                  GroupChatBubbleRow(
                    msg: msg,
                    groupedWithPrevious: grouped,
                    quotedParent: msg.replyTo.isEmpty ? nil : messagesByID[msg.replyTo],
                    onReply: {
                      replyToMessage = msg
                      let senderKey = AgentIdentity.canonicalKey(for: msg.fromAgent)
                      if senderKey != "scawful" && selectedTarget == "all" {
                        selectedTarget = AgentIdentity.shortHandle(for: msg.fromAgent)
                      }
                      composerFocused = true
                    },
                    onAck: {
                      Task { await store.ackAFSMessage(id: msg.id, project: msg.project) }
                    },
                    onSteerSender: {
                      let key = AgentIdentity.canonicalKey(for: msg.fromAgent)
                      if key == "agy" {
                        selectedTarget = "agy"
                        deliveryMode = "direct"
                      } else {
                        selectedTarget = msg.fromAgent
                      }
                      composerFocused = true
                    },
                    onInspectSender: {
                      let key = AgentIdentity.canonicalKey(for: msg.fromAgent)
                      if let match = allAgents.first(where: { AgentIdentity.canonicalKey(for: $0.app) == key }) {
                        inspectedAgent = match
                      }
                    }
                  )
                  .id(msg.id)
                }
              }

              if let pending = optimisticOutgoing {
                HStack(alignment: .bottom) {
                  Spacer(minLength: 48)
                  VStack(alignment: .trailing, spacing: 3) {
                    if pending.target != "all" {
                      Text("@\(AgentIdentity.shortHandle(for: pending.target))")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    }
                    CompactMarkdownView(text: pending.text, isOnDarkAccent: true, baseFontSize: 15)
                      .padding(.horizontal, 13)
                      .padding(.vertical, 9)
                      .background(Color.accentColor.opacity(0.68))
                      .clipShape(RoundedRectangle(cornerRadius: BaristaTheme.Radius.bubble))
                    HStack(spacing: 4) {
                      ProgressView().controlSize(.mini)
                      Text("Sending…")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                  }
                  .frame(maxWidth: sizeClass == .regular ? 520 : .infinity, alignment: .trailing)
                }
                .padding(.top, 6)
                .id("optimistic-outgoing")
              }
            }

            Color.clear
              .frame(height: 8)
              .id("chat-bottom")
              .onAppear { distanceFromBottom = false }
              .onDisappear { distanceFromBottom = true }
          }
          .padding(.horizontal, BaristaTheme.Spacing.md)
          .padding(.vertical, BaristaTheme.Spacing.sm)
          .frame(maxWidth: sizeClass == .regular ? 760 : .infinity)
          .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .onTapGesture {
          dismissKeyboard()
        }
        .refreshable {
          await store.loadMessages(project: selectedProject)
        }
        .onAppear { scrollToBottom(proxy: proxy, animated: false) }
        .onChange(of: orderedMessages.count) { _, _ in
          scrollToBottom(proxy: proxy, animated: true)
        }
        .onChange(of: optimisticOutgoing?.text) { _, next in
          if next != nil {
            scrollToBottom(proxy: proxy, animated: true)
          }
        }

        if distanceFromBottom && !orderedMessages.isEmpty {
          ChatScrollToBottomButton {
            scrollToBottom(proxy: proxy, animated: true)
          }
          .padding(.trailing, 14)
          .padding(.bottom, BaristaTheme.Spacing.md)
        }
      }
    }
  }

  private func scrollToBottom(proxy: ScrollViewProxy, animated: Bool) {
    DispatchQueue.main.async {
      if animated {
        withAnimation(.easeOut(duration: 0.2)) {
          proxy.scrollTo("chat-bottom", anchor: .bottom)
        }
      } else {
        proxy.scrollTo("chat-bottom", anchor: .bottom)
      }
    }
  }

  private func dismissKeyboard() {
    composerFocused = false
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
  }

  // MARK: - Composer & Mention Autocomplete

  private var composerDock: some View {
    VStack(spacing: 6) {
      if !mentionSuggestions.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 6) {
            ForEach(mentionSuggestions, id: \.self) { handle in
              Button {
                draftText = ChatMentionParser.applyMention(handle, to: draftText)
              } label: {
                HStack(spacing: 5) {
                  AgentAvatar(agent: handle, size: 18)
                  Text("@\(AgentIdentity.shortHandle(for: handle))")
                    .font(.caption.weight(.semibold))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(Capsule())
                .overlay(
                  Capsule()
                    .stroke(Color(.separator).opacity(BaristaTheme.hairlineOpacity(for: colorScheme)), lineWidth: BaristaTheme.hairlineWidth)
                )
              }
              .buttonStyle(.plain)
            }
          }
          .padding(.horizontal, BaristaTheme.Spacing.md)
        }
        .transition(.move(edge: .bottom).combined(with: .opacity))
      }

      if hasActiveContextChips {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 6) {
            if let reply = replyToMessage {
              ChatDismissChip(
                icon: "arrowshape.turn.up.left.fill",
                text: "Replying to \(AgentIdentity.displayName(for: reply.fromAgent))",
                tint: .blue
              ) {
                replyToMessage = nil
              }
            }
            if !attachedFile.isEmpty {
              ChatDismissChip(
                icon: "paperclip",
                text: URL(fileURLWithPath: attachedFile).lastPathComponent,
                tint: .purple
              ) {
                attachedFile = ""
              }
            }
            if deliveryMode == "direct" && AgentIdentity.canonicalKey(for: selectedTarget) == "agy" {
              ChatDismissChip(
                icon: "sparkles",
                text: "Direct agy -r · \(effectiveAgySession?.displayTitle ?? "thread")",
                tint: .teal
              ) {
                deliveryMode = "afs"
              }
            } else if deliveryMode == "dispatch" {
              ChatDismissChip(icon: "paperplane.fill", text: "New Run", tint: .indigo) {
                deliveryMode = "afs"
              }
            }
            if !composeTopic.isEmpty {
              ChatDismissChip(
                icon: "number",
                text: composeTopic,
                tint: .purple
              ) {
                composeTopic = ""
              }
            }
            if !selectedProject.isEmpty {
              ChatDismissChip(
                icon: "folder.fill",
                text: URL(fileURLWithPath: selectedProject).lastPathComponent,
                tint: .secondary
              ) {
                selectedProject = ""
                Task { await store.loadMessages(project: "") }
              }
            }
          }
          .padding(.horizontal, BaristaTheme.Spacing.md)
        }
      }

      HStack(alignment: .bottom, spacing: BaristaTheme.Spacing.sm) {
        Menu {
          Section("Delivery Route") {
            Button {
              deliveryMode = "afs"
            } label: {
              Label("AFS Group Bus", systemImage: deliveryMode == "afs" ? "checkmark" : "bubble.left.and.bubble.right")
            }
            if AgentIdentity.canonicalKey(for: selectedTarget) == "agy" && !agySessions.isEmpty {
              Button {
                deliveryMode = "direct"
              } label: {
                Label("Direct agy -r Turn", systemImage: deliveryMode == "direct" ? "checkmark" : "sparkles")
              }
            }
            Button {
              deliveryMode = "dispatch"
            } label: {
              Label("Launch New Run", systemImage: deliveryMode == "dispatch" ? "checkmark" : "paperplane")
            }
          }

          if deliveryMode == "afs" {
            Section("AFS Options") {
              Button {
                ringAgent.toggle()
              } label: {
                Label(ringAgent ? "Ring Enabled" : "Enable Ring", systemImage: ringAgent ? "bell.fill" : "bell.slash")
              }
              Menu("Type: \(msgType)") {
                ForEach(["ask", "handoff", "blocker", "status"], id: \.self) { t in
                  Button(t) { msgType = t }
                }
              }
            }
          }

          if let projects = store.snapshot?.projects, !projects.isEmpty {
            Menu("Project Scope") {
              Button("Global (All)") {
                selectedProject = ""
                Task { await store.loadMessages(project: "") }
              }
              ForEach(projects) { proj in
                Button(proj.name) {
                  selectedProject = proj.path
                  Task { await store.loadMessages(project: proj.path) }
                }
              }
            }
          }

          if let shown = store.snapshot?.shown, !shown.isEmpty {
            Menu("Attach Recent File") {
              ForEach(shown.prefix(6)) { item in
                Button(item.name) { attachedFile = item.path }
              }
            }
          }

          Section("Quick Prompts") {
            ForEach(["Status update?", "Summarize current progress", "Run focused verification tests", "Pause & hand off cleanly"], id: \.self) { quick in
              Button(quick) {
                draftText = draftText.isEmpty ? quick : "\(draftText) \(quick)"
              }
            }
          }
        } label: {
          Image(systemName: "plus.circle.fill")
            .font(.system(size: 26))
            .foregroundStyle(.secondary)
        }
        .padding(.bottom, 3)

        TextField(composerPlaceholder, text: $draftText, axis: .vertical)
          .lineLimit(1...5)
          .padding(.vertical, 6)
          .focused($composerFocused)

        if deliveryMode == "afs" {
          Button {
            ringAgent.toggle()
            store.triggerHaptic(.light)
          } label: {
            Image(systemName: ringAgent ? "bell.fill" : "bell.slash")
              .font(.system(size: 16, weight: .medium))
              .foregroundStyle(ringAgent ? Color.orange : Color.secondary.opacity(0.65))
              .frame(width: 28, height: 28)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .padding(.bottom, 2)
          .accessibilityLabel(ringAgent ? "Ring enabled, tap to mute" : "Ring muted, tap to enable")
        }

        Button {
          Task { await send() }
        } label: {
          if sending {
            ProgressView()
              .frame(width: 30, height: 30)
          } else {
            Image(systemName: "arrow.up.circle.fill")
              .font(.system(size: 30))
              .foregroundStyle(canSend ? Color.accentColor : Color.secondary.opacity(0.4))
          }
        }
        .disabled(!canSend)
        .padding(.bottom, 1)
      }
      .padding(.horizontal, BaristaTheme.Spacing.sm)
      .padding(.vertical, 5)
      .background(Color(.secondarySystemGroupedBackground))
      .clipShape(RoundedRectangle(cornerRadius: BaristaTheme.Radius.composer))
      .overlay(
        RoundedRectangle(cornerRadius: BaristaTheme.Radius.composer)
          .stroke(Color(.separator).opacity(BaristaTheme.hairlineOpacity(for: colorScheme)), lineWidth: BaristaTheme.hairlineWidth)
      )
      .padding(.horizontal, BaristaTheme.Spacing.md)
      .padding(.vertical, BaristaTheme.Spacing.sm)
    }
    .frame(maxWidth: sizeClass == .regular ? 760 : .infinity)
    .frame(maxWidth: .infinity)
    .background(Color(.systemGroupedBackground))
  }

  private var hasActiveContextChips: Bool {
    replyToMessage != nil
      || !attachedFile.isEmpty
      || deliveryMode != "afs"
      || !composeTopic.isEmpty
      || !selectedProject.isEmpty
  }

  private var canSend: Bool {
    !sending && (!draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachedFile.isEmpty)
  }

  private var composerPlaceholder: String {
    switch deliveryMode {
    case "direct":
      return "Direct agy -r · \(effectiveAgySession?.displayTitle ?? "thread")…"
    case "dispatch":
      return "Launch \(AgentIdentity.displayName(for: selectedTarget)) run…"
    default:
      let name = AgentIdentity.displayName(for: selectedTarget)
      if !composeTopic.isEmpty {
        return selectedTarget == "all" ? "Message All in #\(composeTopic)…" : "Message \(name) in #\(composeTopic)…"
      }
      return selectedTarget == "all" ? "Message All or type @agy, @codex…" : "Message \(name) via AFS…"
    }
  }

  // MARK: - Actions & Presets

  private func applyPendingPreset() {
    guard let preset = store.pendingChatPreset else { return }
    store.pendingChatPreset = nil
    if !preset.target.isEmpty { selectedTarget = preset.target }
    if !preset.sessionID.isEmpty { selectedAgySessionID = preset.sessionID }
    if !preset.project.isEmpty { selectedProject = preset.project }
    if !preset.mode.isEmpty { deliveryMode = preset.mode }
    if !preset.attachedFile.isEmpty { attachedFile = preset.attachedFile }
    if !preset.prefillText.isEmpty { draftText = preset.prefillText }
    Task { await store.loadMessages(project: selectedProject) }
  }

  private func send() async {
    let rawDraft = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
    let routed = ChatMentionParser.resolveRouting(
      text: rawDraft,
      defaultTarget: selectedTarget,
      knownTargets: store.afsTargets
    )
    var body = routed.cleanedText
    if !attachedFile.isEmpty {
      let note = "File: \(attachedFile)"
      body = body.isEmpty ? "Please review \(attachedFile)" : "\(body)\n\n\(note)"
    }
    guard !body.isEmpty else { return }

    let effectiveTarget = routed.target
    let canonicalTarget = AgentIdentity.canonicalKey(for: effectiveTarget)
    let effectiveMode = (deliveryMode == "direct" && canonicalTarget != "agy") ? "afs" : deliveryMode

    let previousDraft = draftText
    let currentReply = replyToMessage
    let currentFile = attachedFile

    sending = true
    store.triggerHaptic(.light)
    optimisticOutgoing = (target: effectiveTarget, text: body)
    draftText = ""
    replyToMessage = nil
    attachedFile = ""

    defer {
      sending = false
      optimisticOutgoing = nil
    }

    if let reply = currentReply, effectiveMode == "afs" {
      let effectiveTopic = composeTopic.isEmpty ? reply.topic : composeTopic
      if let resp = await store.sendAFSMessage(
        to: effectiveTarget,
        text: body,
        msgType: msgType,
        topic: effectiveTopic,
        project: selectedProject.isEmpty ? reply.project : selectedProject,
        ring: ringAgent,
        replyTo: reply.id
      ) {
        store.triggerNotificationHaptic(.success)
        let summary = !resp.deliverySummary.isEmpty ? resp.deliverySummary : resp.detail
        if !summary.isEmpty { lastDeliveryReceipt = (summary: summary, runID: nil) }
      } else {
        draftText = previousDraft
        replyToMessage = currentReply
        attachedFile = currentFile
      }
      return
    }

    let agyCwd = effectiveAgySession?.cwd ?? ""
    let proj = !selectedProject.isEmpty ? selectedProject : (effectiveMode == "direct" ? agyCwd : "")
    let sid = (effectiveMode == "direct" && canonicalTarget == "agy")
      ? (effectiveAgySession?.sessionID ?? "")
      : ""

    if effectiveMode == "afs" && (msgType != "ask" || !composeTopic.isEmpty) {
      let effectiveTopic = !composeTopic.isEmpty
        ? composeTopic
        : (proj.isEmpty ? "" : URL(fileURLWithPath: proj).lastPathComponent)
      if let resp = await store.sendAFSMessage(
        to: effectiveTarget,
        text: body,
        msgType: msgType,
        topic: effectiveTopic,
        project: proj,
        ring: ringAgent,
        replyTo: ""
      ) {
        store.triggerNotificationHaptic(.success)
        let summary = !resp.deliverySummary.isEmpty ? resp.deliverySummary : resp.detail
        if !summary.isEmpty { lastDeliveryReceipt = (summary: summary, runID: nil) }
      } else {
        draftText = previousDraft
        attachedFile = currentFile
      }
      return
    }

    if let res = await store.steer(
      target: effectiveTarget,
      app: effectiveTarget == "all" ? "" : canonicalTarget,
      sessionID: sid,
      runID: "",
      project: proj,
      message: body,
      mode: effectiveMode,
      ring: ringAgent
    ) {
      store.triggerNotificationHaptic(.success)
      if !res.detail.isEmpty {
        lastDeliveryReceipt = (summary: res.detail, runID: res.run?.runID)
      }
    } else {
      draftText = previousDraft
      replyToMessage = currentReply
      attachedFile = currentFile
    }
  }
}

// MARK: - Subviews

private enum ChatTimelineRow: Identifiable {
  case dayHeader(id: String, title: String)
  case message(msg: AFSMessageEntry, groupedWithPrevious: Bool)

  var id: String {
    switch self {
    case .dayHeader(let id, _): return id
    case .message(let msg, _): return "msg-\(msg.id)"
    }
  }
}

private struct GroupChatBubbleRow: View {
  @Environment(\.horizontalSizeClass) private var sizeClass
  @Environment(\.colorScheme) private var colorScheme

  let msg: AFSMessageEntry
  let groupedWithPrevious: Bool
  let quotedParent: AFSMessageEntry?
  let onReply: () -> Void
  let onAck: () -> Void
  let onSteerSender: () -> Void
  let onInspectSender: () -> Void

  private var isFromUser: Bool {
    AgentIdentity.canonicalKey(for: msg.fromAgent) == "scawful"
  }

  var body: some View {
    HStack(alignment: .bottom, spacing: BaristaTheme.Spacing.sm) {
      if isFromUser {
        Spacer(minLength: 48)
        userBubble
          .frame(maxWidth: sizeClass == .regular ? 520 : .infinity, alignment: .trailing)
      } else {
        if groupedWithPrevious {
          Color.clear.frame(width: 28, height: 1)
        } else {
          AgentAvatar(agent: msg.fromAgent, size: 28)
        }
        agentBubble
          .frame(maxWidth: sizeClass == .regular ? 520 : .infinity, alignment: .leading)
        Spacer(minLength: sizeClass == .regular ? 48 : 32)
      }
    }
    .padding(.top, groupedWithPrevious ? 1 : 6)
    .swipeToReply(onReply: onReply)
    .contextMenu {
      Button(action: onReply) {
        Label("Reply", systemImage: "arrowshape.turn.up.left")
      }
      if !msg.acked {
        Button(action: onAck) {
          Label("Mark Done", systemImage: "checkmark.seal")
        }
      }
      Button {
        UIPasteboard.general.string = msg.text
      } label: {
        Label("Copy Text", systemImage: "doc.on.doc")
      }
      if !isFromUser {
        Divider()
        Button(action: onSteerSender) {
          Label("Steer \(AgentIdentity.displayName(for: msg.fromAgent))", systemImage: "arrow.triangle.turn.up.right.diamond")
        }
        Button(action: onInspectSender) {
          Label("Inspect Session", systemImage: "terminal")
        }
      }
    }
  }

  private var userBubble: some View {
    VStack(alignment: .trailing, spacing: 4) {
      if !msg.broadcast || !msg.topic.isEmpty {
        HStack(spacing: 4) {
          if !msg.broadcast && !msg.toRaw.isEmpty {
            let formattedTarget = msg.toRaw.contains(",")
              ? ChatUIFormat.compactTargets(msg.toRaw)
              : "@\(AgentIdentity.shortHandle(for: msg.toRaw))"
            Text(formattedTarget)
              .font(.caption2.weight(.semibold))
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
          if !msg.topic.isEmpty {
            Text(msg.topic)
              .font(.caption2)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
        }
      }

      if let quotedParent {
        quoteSnippet(quotedParent, onBlue: true)
      }

      CompactMarkdownView(text: msg.text, isOnDarkAccent: true, baseFontSize: 15)
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .background(Color.accentColor)
        .clipShape(RoundedRectangle(cornerRadius: BaristaTheme.Radius.bubble))

      HStack(spacing: 5) {
        if msg.acked {
          Image(systemName: "checkmark.seal.fill")
            .font(.caption2)
            .foregroundStyle(.green)
        }
        Text(BaristaFormat.shortTimestamp(msg.timestamp))
          .font(.caption2.monospacedDigit())
          .foregroundStyle(.secondary)
      }
    }
  }

  private var agentBubble: some View {
    VStack(alignment: .leading, spacing: 4) {
      if !groupedWithPrevious {
        HStack(spacing: 5) {
          Text(AgentIdentity.displayName(for: msg.fromAgent))
            .font(.caption.bold())
            .foregroundStyle(AgentIdentity.color(for: msg.fromAgent))
            .lineLimit(1)
          Image(systemName: "arrow.right")
            .font(.system(size: 9))
            .foregroundStyle(.tertiary)
          Text(ChatUIFormat.compactTargets(msg.toRaw, broadcast: msg.broadcast))
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
          if !msg.topic.isEmpty {
            Text(msg.topic)
              .font(.caption2.weight(.medium))
              .padding(.horizontal, 6)
              .padding(.vertical, 1)
              .background(Color.accentColor.opacity(BaristaTheme.tonalOpacity(for: colorScheme)))
              .clipShape(Capsule())
              .lineLimit(1)
          }
        }
      }

      VStack(alignment: .leading, spacing: 6) {
        if let quotedParent {
          quoteSnippet(quotedParent, onBlue: false)
        }

        CompactMarkdownView(text: msg.text, isOnDarkAccent: false, baseFontSize: 15)

        HStack(spacing: 10) {
          if !msg.msgType.isEmpty && msg.msgType != "status" {
            Text(msg.msgType)
              .font(.caption2.monospaced())
              .foregroundStyle(.secondary)
          }
          if !msg.project.isEmpty && msg.project != "global" {
            Text(URL(fileURLWithPath: msg.project).lastPathComponent)
              .font(.caption2.monospaced())
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
          Spacer()
          if msg.acked {
            Image(systemName: "checkmark.seal.fill")
              .font(.caption2)
              .foregroundStyle(.green)
          } else {
            Button(action: onAck) {
              Label("Done", systemImage: "checkmark")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.green)
            }
            .buttonStyle(.plain)
          }
          Button(action: onReply) {
            Image(systemName: "arrowshape.turn.up.left")
              .font(.caption2)
              .foregroundStyle(.secondary)
          }
          .buttonStyle(.plain)
          Text(BaristaFormat.shortTimestamp(msg.timestamp))
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
      }
      .padding(.horizontal, BaristaTheme.Spacing.md)
      .padding(.vertical, 9)
      .background(Color(.secondarySystemGroupedBackground))
      .clipShape(RoundedRectangle(cornerRadius: BaristaTheme.Radius.bubble))
      .overlay(
        RoundedRectangle(cornerRadius: BaristaTheme.Radius.bubble)
          .stroke(Color(.separator).opacity(BaristaTheme.hairlineOpacity(for: colorScheme)), lineWidth: BaristaTheme.hairlineWidth)
      )
    }
  }

  private func quoteSnippet(_ parent: AFSMessageEntry, onBlue: Bool) -> some View {
    ChatQuoteBar(
      senderName: AgentIdentity.displayName(for: parent.fromAgent),
      text: parent.text,
      tint: AgentIdentity.color(for: parent.fromAgent),
      onDarkAccent: onBlue
    )
  }
}

private struct AgentRosterSheet: View {
  let agents: [AgentSessionEntry]
  @Binding var selectedAgyID: String
  let onSelectDirectAgy: (AgentSessionEntry) -> Void
  let onInspect: (AgentSessionEntry) -> Void
  let onOpenTargetChat: (String) -> Void

  @Environment(\.dismiss) private var dismiss

  private var agyList: [AgentSessionEntry] {
    agents.filter { AgentIdentity.canonicalKey(for: $0.app) == "agy" }
  }

  private var otherList: [AgentSessionEntry] {
    agents.filter { AgentIdentity.canonicalKey(for: $0.app) != "agy" }
  }

  var body: some View {
    NavigationStack {
      List {
        Section("Direct agy Threads (\(agyList.count))") {
          if agyList.isEmpty {
            Text("No active agy sessions found.")
              .font(.subheadline)
              .foregroundStyle(.secondary)
          } else {
            ForEach(agyList) { session in
              HStack(spacing: 10) {
                AgentAvatar(agent: session.app, status: session.status, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                  Text(session.displayTitle)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                  HStack(spacing: 6) {
                    StatusBadgePill(status: session.status)
                    if !session.cwd.isEmpty {
                      Text(URL(fileURLWithPath: session.cwd).lastPathComponent)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                    }
                  }
                }
                Spacer()
                Button("Direct") {
                  onSelectDirectAgy(session)
                }
                .buttonStyle(.borderedProminent)
                .tint(.teal)
                .controlSize(.mini)

                Button {
                  onInspect(session)
                } label: {
                  Image(systemName: "doc.text.magnifyingglass")
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
              }
            }
          }
        }

        if !otherList.isEmpty {
          Section("Other Sessions (\(otherList.count))") {
            ForEach(otherList.prefix(20)) { session in
              HStack(spacing: 10) {
                AgentAvatar(agent: session.app, status: session.status, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                  Text(session.displayTitle)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                  Text("\(session.displayAppName) · \(session.status)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Button("AFS") {
                  onOpenTargetChat(AgentIdentity.shortHandle(for: session.app))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                Button {
                  onInspect(session)
                } label: {
                  Image(systemName: "chevron.right")
                    .font(.caption2)
                }
              }
            }
          }
        }
      }
      .navigationTitle("Agent Roster")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
        }
      }
    }
  }
}
