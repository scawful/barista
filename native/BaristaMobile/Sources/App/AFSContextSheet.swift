import BaristaCore
import SwiftUI
import UIKit

private enum AFSContextTab: String, CaseIterable, Identifiable {
  case docs = "Docs"
  case tasks = "Tasks"
  case sessions = "Sessions"

  var id: String { rawValue }
}

private enum AFSDocCategory: String, CaseIterable, Identifiable {
  case knowledge = "Knowledge"
  case memory = "Memory"
  case scratchpad = "Scratchpad"
  case handoffs = "Handoffs"
  case proposals = "Proposals"
  case other = "Other"

  var id: String { rawValue }

  static func from(_ raw: String) -> AFSDocCategory {
    let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    switch lower {
    case "knowledge":
      return .knowledge
    case "memory":
      return .memory
    case "scratchpad", "note", "notes":
      return .scratchpad
    case "handoff", "handoffs":
      return .handoffs
    case "proposal", "proposals", "design-proposals", "design_proposals":
      return .proposals
    default:
      return .other
    }
  }

  var symbolName: String {
    switch self {
    case .knowledge: return "book.closed"
    case .memory: return "brain"
    case .scratchpad: return "note.text"
    case .handoffs: return "arrow.right.circle"
    case .proposals: return "lightbulb"
    case .other: return "doc.text"
    }
  }

  var tint: Color {
    switch self {
    case .knowledge: return .blue
    case .memory: return .purple
    case .scratchpad: return .teal
    case .handoffs: return .orange
    case .proposals: return .pink
    case .other: return .secondary
    }
  }
}

private enum AFSTaskSection: String, CaseIterable, Identifiable {
  case inProgress = "In Progress"
  case open = "Open"
  case done = "Done"

  var id: String { rawValue }

  static func from(_ status: String) -> AFSTaskSection {
    let lower = status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    switch lower {
    case "in_progress", "in-progress", "in progress", "working", "active", "running":
      return .inProgress
    case "done", "completed", "complete", "closed", "resolved", "cancelled", "canceled":
      return .done
    default:
      return .open
    }
  }
}

struct AFSContextSheet: View {
  @EnvironmentObject private var store: BaristaAppState
  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.horizontalSizeClass) private var sizeClass

  var onMessageAgent: (String) -> Void

  @State private var selectedTab: AFSContextTab = .docs
  @State private var selectedScope = "all"
  @State private var searchQuery = ""
  @State private var knownContexts: [AFSContextSummary] = []
  @State private var searchDebounceTask: Task<Void, Never>?

  init(onMessageAgent: @escaping (String) -> Void = { _ in }) {
    self.onMessageAgent = onMessageAgent
  }

  private var explorer: AFSExplorerResponse? {
    store.afsExplorer
  }

  private var scopeChoices: [AFSContextSummary] {
    let source = knownContexts.isEmpty ? (explorer?.contexts ?? []) : knownContexts
    var seen = Set<String>(["all"])
    var items: [AFSContextSummary] = []
    for ctx in source {
      let cleanID = textValue(ctx.id).trimmingCharacters(in: .whitespacesAndNewlines)
      let key = cleanID.lowercased()
      guard !cleanID.isEmpty, seen.insert(key).inserted else { continue }
      items.append(ctx)
    }
    return items
  }

  private var trimmedQuery: String {
    searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }

  private var filteredDocuments: [AFSDocumentEntry] {
    let docs = explorer?.documents ?? []
    let scoped = docs.filter { matchesSelectedScope(project: textValue($0.project), path: textValue($0.path)) }
    guard !trimmedQuery.isEmpty else { return scoped }
    return scoped.filter { doc in
      textValue(doc.title).lowercased().contains(trimmedQuery)
        || textValue(doc.category).lowercased().contains(trimmedQuery)
        || textValue(doc.project).lowercased().contains(trimmedQuery)
        || textValue(doc.path).lowercased().contains(trimmedQuery)
        || textValue(doc.snippet).lowercased().contains(trimmedQuery)
    }
  }

  private var groupedDocumentSections: [(category: AFSDocCategory, docs: [AFSDocumentEntry])] {
    var buckets: [AFSDocCategory: [AFSDocumentEntry]] = [:]
    for doc in filteredDocuments {
      let cat = AFSDocCategory.from(textValue(doc.category))
      buckets[cat, default: []].append(doc)
    }
    return AFSDocCategory.allCases.compactMap { category in
      guard let docs = buckets[category], !docs.isEmpty else { return nil }
      let sorted = docs.sorted { textValue($0.modifiedAt) > textValue($1.modifiedAt) }
      return (category: category, docs: sorted)
    }
  }

  private var filteredTasks: [AFSTaskEntry] {
    let tasks = explorer?.tasks ?? []
    let scoped = tasks.filter { matchesSelectedScope(project: textValue($0.project), path: textValue($0.path)) }
    guard !trimmedQuery.isEmpty else { return scoped }
    return scoped.filter { task in
      textValue(task.title).lowercased().contains(trimmedQuery)
        || textValue(task.taskID).lowercased().contains(trimmedQuery)
        || textValue(task.status).lowercased().contains(trimmedQuery)
        || textValue(task.owner).lowercased().contains(trimmedQuery)
        || textValue(task.project).lowercased().contains(trimmedQuery)
        || priorityLabel(task.priority).lowercased().contains(trimmedQuery)
    }
  }

  private var groupedTaskSections: [(section: AFSTaskSection, tasks: [AFSTaskEntry])] {
    var buckets: [AFSTaskSection: [AFSTaskEntry]] = [:]
    for task in filteredTasks {
      let section = AFSTaskSection.from(textValue(task.status))
      buckets[section, default: []].append(task)
    }
    return AFSTaskSection.allCases.compactMap { section in
      guard let tasks = buckets[section], !tasks.isEmpty else { return nil }
      let sorted = tasks.sorted { lhs, rhs in
        let lRank = priorityRank(lhs.priority)
        let rRank = priorityRank(rhs.priority)
        if lRank != rRank { return lRank < rRank }
        return textValue(lhs.updatedAt) > textValue(rhs.updatedAt)
      }
      return (section: section, tasks: sorted)
    }
  }

  private var filteredSessions: [AFSSessionEntry] {
    let sessions = explorer?.sessions ?? []
    let scoped = sessions.filter { matchesSelectedScope(project: textValue($0.project), path: "") }
    guard !trimmedQuery.isEmpty else { return scoped }
    return scoped.filter { session in
      textValue(session.agent).lowercased().contains(trimmedQuery)
        || AgentIdentity.displayName(for: textValue(session.agent)).lowercased().contains(trimmedQuery)
        || textValue(session.host).lowercased().contains(trimmedQuery)
        || textValue(session.project).lowercased().contains(trimmedQuery)
    }
  }

  private var filteredSubscriptions: [AFSSubscriptionEntry] {
    let subs = explorer?.subscriptions ?? []
    let scoped = subs.filter { matchesSelectedScope(project: textValue($0.project), path: "") }
    guard !trimmedQuery.isEmpty else { return scoped }
    return scoped.filter { sub in
      textValue(sub.agent).lowercased().contains(trimmedQuery)
        || AgentIdentity.displayName(for: textValue(sub.agent)).lowercased().contains(trimmedQuery)
        || textValue(sub.project).lowercased().contains(trimmedQuery)
        || sub.topics.contains(where: { $0.lowercased().contains(trimmedQuery) })
    }
  }

  private var subscriptionsByAgent: [String: [String]] {
    var map: [String: [String]] = [:]
    for sub in explorer?.subscriptions ?? [] {
      let key = textValue(sub.agent).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      guard !key.isEmpty else { continue }
      var existing = map[key, default: []]
      for topic in sub.topics {
        let clean = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty, !existing.contains(where: { $0.caseInsensitiveCompare(clean) == .orderedSame }) {
          existing.append(clean)
        }
      }
      map[key] = existing
    }
    return map
  }

  private var summaryTotals: (docs: Int, tasks: Int, sessions: Int, unacked: Int)? {
    guard let explorer else { return nil }
    if selectedScope == "all" {
      if explorer.contexts.isEmpty {
        let activeTasks = explorer.tasks.filter { AFSTaskSection.from(textValue($0.status)) != .done }.count
        let unacked = explorer.messages.filter { !$0.acked && AgentIdentity.canonicalKey(for: $0.fromAgent) != "scawful" }.count
        return (explorer.documents.count, activeTasks, explorer.sessions.count, unacked)
      }
      let docs = explorer.contexts.reduce(0) {
        $0 + $1.knowledgeCount + $1.memoryCount + $1.scratchpadCount + $1.handoffCount + $1.proposalCount
      }
      let activeTasks = explorer.contexts.reduce(0) { $0 + $1.activeTaskCount }
      let sessions = explorer.contexts.reduce(0) { $0 + $1.sessionCount }
      let unacked = explorer.contexts.reduce(0) { $0 + $1.unackedCount }
      return (
        max(docs, explorer.documents.count),
        max(activeTasks, filteredTasks.filter { AFSTaskSection.from(textValue($0.status)) != .done }.count),
        max(sessions, explorer.sessions.count),
        unacked
      )
    }
    if let match = scopeChoices.first(where: { $0.id == selectedScope }) {
      let docs = match.knowledgeCount + match.memoryCount + match.scratchpadCount + match.handoffCount + match.proposalCount
      return (
        max(docs, filteredDocuments.count),
        max(match.activeTaskCount, filteredTasks.filter { AFSTaskSection.from(textValue($0.status)) != .done }.count),
        max(match.sessionCount, filteredSessions.count),
        match.unackedCount
      )
    }
    let activeTasks = filteredTasks.filter { AFSTaskSection.from(textValue($0.status)) != .done }.count
    return (filteredDocuments.count, activeTasks, filteredSessions.count, 0)
  }

  var body: some View {
    NavigationStack {
      List {
        if case .offline(let msg) = store.connectionState {
          Section {
            BaristaDisconnectedBanner(
              message: msg,
              isConnecting: false,
              onReconnect: {
                Task {
                  await store.reconnect(force: true)
                  await store.refreshAFSExplorer(scope: selectedScope, query: searchQuery)
                }
              },
              onScanQR: {
                dismiss()
                store.showQRScanner = true
              },
              onSettings: {
                dismiss()
                store.showSettings = true
              }
            )
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            .listRowBackground(Color.clear)
          }
        }

        Section {
          Picker("AFS View", selection: $selectedTab) {
            ForEach(AFSContextTab.allCases) { tab in
              Text(tabSegmentLabel(tab)).tag(tab)
            }
          }
          .pickerStyle(.segmented)
          .listRowBackground(Color.clear)
          .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0))
        }

        Section {
          HStack(spacing: BaristaTheme.Spacing.sm) {
            Image(systemName: "square.stack.3d.up")
              .font(.subheadline.weight(.semibold))
              .foregroundStyle(Color.accentColor)
            Text("Context")
              .font(.subheadline.weight(.medium))
            Spacer(minLength: BaristaTheme.Spacing.sm)
            Picker("Context", selection: $selectedScope) {
              Text("All").tag("all")
              ForEach(scopeChoices, id: \.id) { ctx in
                Text(contextDisplayName(ctx)).tag(ctx.id)
              }
            }
            .pickerStyle(.menu)
            .labelsHidden()
          }

          if let totals = summaryTotals {
            ScrollView(.horizontal, showsIndicators: false) {
              HStack(spacing: 6) {
                BaristaPill(text: "\(totals.docs) docs", icon: "doc.text", tint: .blue)
                BaristaPill(text: "\(totals.tasks) active", icon: "checklist", tint: .orange)
                BaristaPill(text: "\(totals.sessions) sessions", icon: "bolt.horizontal.circle", tint: .teal)
                if totals.unacked > 0 {
                  BaristaPill(text: "\(totals.unacked) unacked", icon: "envelope.badge", tint: .red)
                }
              }
              .padding(.vertical, 2)
            }
          }
        }

        if explorer == nil && store.afsExplorerLoading {
          Section {
            HStack {
              Spacer()
              VStack(spacing: 10) {
                ProgressView()
                Text("Loading AFS context…")
                  .font(.subheadline)
                  .foregroundStyle(.secondary)
              }
              .padding(.vertical, 28)
              Spacer()
            }
            .listRowBackground(Color.clear)
          }
        } else if explorer == nil, let err = store.afsExplorerError {
          Section {
            ContentUnavailableView {
              Label("Could Not Load AFS Context", systemImage: "exclamationmark.triangle")
            } description: {
              Text(err)
            } actions: {
              Button("Retry") {
                Task { await store.refreshAFSExplorer(scope: selectedScope, query: searchQuery) }
              }
              .buttonStyle(.borderedProminent)
            }
            .listRowBackground(Color.clear)
          }
        } else {
          switch selectedTab {
          case .docs:
            docsContent
          case .tasks:
            tasksContent
          case .sessions:
            sessionsContent
          }
        }
      }
      .listStyle(.insetGrouped)
      .scrollDismissesKeyboard(.interactively)
      .searchable(
        text: $searchQuery,
        placement: .navigationBarDrawer(displayMode: .always),
        prompt: "Search docs, tasks, sessions…"
      )
      .refreshable {
        await store.refreshAFSExplorer(scope: selectedScope, query: searchQuery)
      }
      .frame(maxWidth: sizeClass == .regular ? 760 : .infinity)
      .frame(maxWidth: .infinity)
      .background(Color(.systemGroupedBackground))
      .navigationTitle("AFS Context")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Done") { dismiss() }
        }
        ToolbarItem(placement: .topBarTrailing) {
          Button {
            Task { await store.refreshAFSExplorer(scope: selectedScope, query: searchQuery) }
          } label: {
            if store.afsExplorerLoading {
              ProgressView()
            } else {
              Image(systemName: "arrow.clockwise")
            }
          }
          .disabled(store.afsExplorerLoading)
          .accessibilityLabel("Refresh AFS Context")
        }
      }
      .task {
        syncKnownContexts(from: store.afsExplorer)
        await store.refreshAFSExplorer(scope: selectedScope, query: searchQuery)
      }
      .onChange(of: store.afsExplorerLoading) { _, isLoading in
        if !isLoading {
          syncKnownContexts(from: store.afsExplorer)
        }
      }
      .onChange(of: selectedScope) { _, nextScope in
        Task { await store.refreshAFSExplorer(scope: nextScope, query: searchQuery) }
      }
      .onChange(of: searchQuery) { _, nextQuery in
        searchDebounceTask?.cancel()
        let clean = nextQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        searchDebounceTask = Task {
          if !clean.isEmpty {
            try? await Task.sleep(nanoseconds: 300_000_000)
          }
          guard !Task.isCancelled else { return }
          await store.refreshAFSExplorer(scope: selectedScope, query: clean)
        }
      }
      .onSubmit(of: .search) {
        searchDebounceTask?.cancel()
        Task { await store.refreshAFSExplorer(scope: selectedScope, query: searchQuery) }
      }
      .onDisappear {
        searchDebounceTask?.cancel()
        if selectedScope != "all" || !trimmedQuery.isEmpty {
          Task { await store.refreshAFSExplorer(scope: "all", query: "") }
        }
      }
    }
  }

  // MARK: - Docs Tab

  @ViewBuilder
  private var docsContent: some View {
    if groupedDocumentSections.isEmpty {
      Section {
        ContentUnavailableView {
          Label(trimmedQuery.isEmpty ? "No AFS Documents" : "No Matching Documents", systemImage: "doc.text")
        } description: {
          Text(
            trimmedQuery.isEmpty
              ? "Knowledge, memory, scratchpad, handoffs, and proposals for this context will appear here."
              : "No documents matched \"\(searchQuery)\"."
          )
        }
        .listRowBackground(Color.clear)
      }
    } else {
      ForEach(groupedDocumentSections, id: \.category.id) { group in
        Section {
          ForEach(group.docs, id: \.id) { doc in
            documentRow(doc, category: group.category, siblings: group.docs)
          }
        } header: {
          HStack(spacing: 6) {
            Image(systemName: group.category.symbolName)
              .font(.caption.weight(.semibold))
              .foregroundStyle(group.category.tint)
            Text("\(group.category.rawValue) (\(group.docs.count))")
          }
        }
      }
    }
  }

  private func documentRow(
    _ doc: AFSDocumentEntry,
    category: AFSDocCategory,
    siblings: [AFSDocumentEntry]
  ) -> some View {
    let rawPath = textValue(doc.path).trimmingCharacters(in: .whitespacesAndNewlines)
    let rawTitle = textValue(doc.title).trimmingCharacters(in: .whitespacesAndNewlines)
    let title = rawTitle.isEmpty ? URL(fileURLWithPath: rawPath).lastPathComponent : rawTitle
    let snippet = ChatUIFormat.singleLine(textValue(doc.snippet))
    let project = projectLabel(textValue(doc.project))
    let modified = relativeTimeLabel(textValue(doc.modifiedAt))
    let size = byteCountValue(doc.sizeBytes)
    let kind = rawPath.isEmpty ? FileViewerKind.text : FileViewerKind.detect(path: rawPath)

    return Button {
      openDocument(doc, siblings: siblings)
    } label: {
      HStack(alignment: .top, spacing: BaristaTheme.Spacing.md) {
        RoundedRectangle(cornerRadius: BaristaTheme.Radius.chip)
          .fill(category.tint.opacity(BaristaTheme.tonalOpacity(for: colorScheme)))
          .frame(width: 34, height: 34)
          .overlay(
            Image(systemName: rawPath.isEmpty ? category.symbolName : kind.symbolName)
              .font(.system(size: 14, weight: .semibold))
              .foregroundStyle(category.tint)
          )

        VStack(alignment: .leading, spacing: 5) {
          HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title)
              .font(.subheadline.weight(.semibold))
              .foregroundStyle(.primary)
              .lineLimit(2)
            Spacer(minLength: 4)
            if !modified.isEmpty {
              Text(modified)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }
          }

          if !snippet.isEmpty {
            Text(snippet)
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(2)
          }

          HStack(spacing: 6) {
            if !project.isEmpty {
              BaristaPill(text: project, icon: "folder", tint: .accentColor)
            }
            if size > 0 {
              Text(BaristaFormat.byteCount(size))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
              .font(.caption2.weight(.semibold))
              .foregroundStyle(.tertiary)
          }
        }
      }
      .padding(.vertical, 2)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(rawPath.isEmpty)
    .contextMenu {
      if !rawPath.isEmpty {
        Button {
          openDocument(doc, siblings: siblings)
        } label: {
          Label("Open in Viewer", systemImage: "doc.text.magnifyingglass")
        }
        Button {
          Task {
            try? await store.client.showOnMac(path: rawPath, note: "Opened from AFS Context", from: "Barista iOS")
            store.statusMessage = ("Added to Shown on Mac", false)
          }
        } label: {
          Label("Show on Mac", systemImage: "macwindow")
        }
        Button {
          UIPasteboard.general.string = rawPath
          store.triggerHaptic(.light)
        } label: {
          Label("Copy Path", systemImage: "doc.on.doc")
        }
      }
    }
  }

  // MARK: - Tasks Tab

  @ViewBuilder
  private var tasksContent: some View {
    if groupedTaskSections.isEmpty {
      Section {
        ContentUnavailableView {
          Label(trimmedQuery.isEmpty ? "No AFS Tasks" : "No Matching Tasks", systemImage: "checklist")
        } description: {
          Text(
            trimmedQuery.isEmpty
              ? "Open, in-progress, and completed AFS work items will appear here."
              : "No tasks matched \"\(searchQuery)\"."
          )
        }
        .listRowBackground(Color.clear)
      }
    } else {
      ForEach(groupedTaskSections, id: \.section.id) { group in
        Section("\(group.section.rawValue) (\(group.tasks.count))") {
          ForEach(group.tasks, id: \.id) { task in
            taskRow(task)
          }
        }
      }
    }
  }

  private func taskRow(_ task: AFSTaskEntry) -> some View {
    let prioText = priorityLabel(task.priority)
    let prioTint = priorityColor(prioText)
    let statusText = textValue(task.status)
    let owner = textValue(task.owner).trimmingCharacters(in: .whitespacesAndNewlines)
    let project = projectLabel(textValue(task.project))
    let updated = relativeTimeLabel(textValue(task.updatedAt))
    let taskPath = textValue(task.path).trimmingCharacters(in: .whitespacesAndNewlines)
    let taskIDText = textValue(task.taskID).trimmingCharacters(in: .whitespacesAndNewlines)

    let rowBody = VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .top, spacing: 6) {
        Text(textValue(task.title).isEmpty ? (taskIDText.isEmpty ? "Untitled Task" : taskIDText) : textValue(task.title))
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(.primary)
          .lineLimit(2)
        Spacer(minLength: 4)
        if !updated.isEmpty {
          Text(updated)
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
      }

      HStack(spacing: 6) {
        if !prioText.isEmpty {
          BaristaPill(text: prioText, tint: prioTint)
        }
        TaskStatusBadge(status: statusText)
        if !project.isEmpty {
          BaristaPill(text: project, icon: "folder", tint: .secondary)
        }
        Spacer(minLength: 0)
        if !taskPath.isEmpty {
          Image(systemName: "chevron.right")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.tertiary)
        }
      }

      if !owner.isEmpty || !taskIDText.isEmpty {
        HStack(spacing: 8) {
          if !owner.isEmpty {
            HStack(spacing: 4) {
              Image(systemName: "person.fill")
                .font(.caption2)
                .foregroundStyle(AgentIdentity.color(for: owner))
              Text(owner)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
          }
          if !taskIDText.isEmpty {
            Text(taskIDText)
              .font(.caption2.monospaced())
              .foregroundStyle(.tertiary)
              .lineLimit(1)
          }
        }
      }
    }
    .padding(.vertical, 2)
    .contentShape(Rectangle())

    return Group {
      if !taskPath.isEmpty {
        Button {
          openFilePath(taskPath)
        } label: {
          rowBody
        }
        .buttonStyle(.plain)
      } else {
        rowBody
      }
    }
    .contextMenu {
      if !owner.isEmpty {
        Button {
          messageAgent(owner)
        } label: {
          Label("Message \(owner)", systemImage: "bubble.left.and.bubble.right")
        }
      }
      if !taskPath.isEmpty {
        Button {
          openFilePath(taskPath)
        } label: {
          Label("Open Task File", systemImage: "doc.text")
        }
      }
      if !taskIDText.isEmpty {
        Button {
          UIPasteboard.general.string = taskIDText
          store.triggerHaptic(.light)
        } label: {
          Label("Copy Task ID", systemImage: "doc.on.doc")
        }
      }
    }
  }

  // MARK: - Sessions Tab

  @ViewBuilder
  private var sessionsContent: some View {
    if filteredSessions.isEmpty && filteredSubscriptions.isEmpty {
      Section {
        ContentUnavailableView {
          Label(
            trimmedQuery.isEmpty ? "No Registered AFS Sessions" : "No Matching Sessions",
            systemImage: "bolt.horizontal.circle"
          )
        } description: {
          Text(
            trimmedQuery.isEmpty
              ? "Active AFS sessions and topic subscriptions will appear here."
              : "No sessions or subscriptions matched \"\(searchQuery)\"."
          )
        }
        .listRowBackground(Color.clear)
      }
    } else {
      Section("Registered Sessions (\(filteredSessions.count))") {
        if filteredSessions.isEmpty {
          Text("No live AFS sessions in this scope.")
            .font(.subheadline)
            .foregroundStyle(.secondary)
        } else {
          ForEach(filteredSessions, id: \.id) { session in
            sessionRow(session)
          }
        }
      }

      Section("Subscribed Topics (\(filteredSubscriptions.count))") {
        if filteredSubscriptions.isEmpty {
          Text("No agent topic subscriptions recorded.")
            .font(.subheadline)
            .foregroundStyle(.secondary)
        } else {
          ForEach(filteredSubscriptions, id: \.id) { sub in
            subscriptionRow(sub)
          }
        }
      }
    }
  }

  private func sessionRow(_ session: AFSSessionEntry) -> some View {
    let agent = textValue(session.agent).trimmingCharacters(in: .whitespacesAndNewlines)
    let display = agent.isEmpty ? "Agent" : AgentIdentity.displayName(for: agent)
    let host = textValue(session.host).trimmingCharacters(in: .whitespacesAndNewlines)
    let project = projectLabel(textValue(session.project))
    let lastSeenRaw = textValue(session.lastSeenAt).isEmpty ? textValue(session.registeredAt) : textValue(session.lastSeenAt)
    let age = relativeTimeLabel(lastSeenRaw)
    let topics = subscriptionsByAgent[agent.lowercased()] ?? []

    return Button {
      messageAgent(agent)
    } label: {
      HStack(alignment: .top, spacing: BaristaTheme.Spacing.md) {
        AgentAvatar(agent: agent, status: isRecentTimestamp(lastSeenRaw) ? "working" : nil, size: 36)

        VStack(alignment: .leading, spacing: 5) {
          HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(display)
              .font(.subheadline.weight(.semibold))
              .foregroundStyle(.primary)
              .lineLimit(1)
            if !agent.isEmpty && display.caseInsensitiveCompare(agent) != .orderedSame {
              Text(agent)
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 4)
            if !age.isEmpty {
              Text(age)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }
          }

          HStack(spacing: 6) {
            if !project.isEmpty {
              BaristaPill(text: project, icon: "folder", tint: .accentColor)
            }
            if !host.isEmpty {
              BaristaPill(text: host, icon: "desktopcomputer", tint: .secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "bubble.left.fill")
              .font(.caption)
              .foregroundStyle(Color.accentColor)
          }

          if !topics.isEmpty {
            topicBadgesStrip(topics)
          }
        }
      }
      .padding(.vertical, 2)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  private func subscriptionRow(_ sub: AFSSubscriptionEntry) -> some View {
    let agent = textValue(sub.agent).trimmingCharacters(in: .whitespacesAndNewlines)
    let display = agent.isEmpty ? "Agent" : AgentIdentity.displayName(for: agent)
    let project = projectLabel(textValue(sub.project))
    let updated = relativeTimeLabel(textValue(sub.updatedAt))

    return Button {
      messageAgent(agent)
    } label: {
      HStack(alignment: .top, spacing: BaristaTheme.Spacing.md) {
        AgentAvatar(agent: agent, size: 32)

        VStack(alignment: .leading, spacing: 5) {
          HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(display)
              .font(.subheadline.weight(.semibold))
              .foregroundStyle(.primary)
              .lineLimit(1)
            if !agent.isEmpty && display.caseInsensitiveCompare(agent) != .orderedSame {
              Text(agent)
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 4)
            if !updated.isEmpty {
              Text(updated)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }
          }

          if !project.isEmpty {
            BaristaPill(text: project, icon: "folder", tint: .secondary)
          }

          if sub.topics.isEmpty {
            Text("All topics")
              .font(.caption)
              .foregroundStyle(.secondary)
          } else {
            topicBadgesStrip(sub.topics)
          }
        }
      }
      .padding(.vertical, 2)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  private func topicBadgesStrip(_ topics: [String]) -> some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 5) {
        ForEach(topics, id: \.self) { topic in
          BaristaPill(text: topic, icon: "number", tint: .purple)
        }
      }
    }
  }

  // MARK: - Actions & Formatting Helpers

  private func openDocument(_ doc: AFSDocumentEntry, siblings: [AFSDocumentEntry]) {
    let path = textValue(doc.path).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !path.isEmpty else { return }
    let siblingPaths = siblings
      .map { textValue($0.path).trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    let request = BaristaAppState.FileViewerRequest(path: path, siblingPaths: siblingPaths)
    store.triggerHaptic(.light)
    dismiss()
    Task { @MainActor in
      try? await Task.sleep(nanoseconds: 280_000_000)
      store.activeFileViewer = request
    }
  }

  private func openFilePath(_ rawPath: String) {
    let path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !path.isEmpty else { return }
    let request = BaristaAppState.FileViewerRequest(path: path)
    store.triggerHaptic(.light)
    dismiss()
    Task { @MainActor in
      try? await Task.sleep(nanoseconds: 280_000_000)
      store.activeFileViewer = request
    }
  }

  private func messageAgent(_ agent: String) {
    let clean = agent.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !clean.isEmpty else { return }
    store.triggerHaptic(.light)
    dismiss()
    onMessageAgent(clean)
  }

  private func syncKnownContexts(from response: AFSExplorerResponse?) {
    guard let response else { return }
    let incoming = response.contexts
    guard !incoming.isEmpty else { return }
    if response.scope == "all" && trimmedQuery.isEmpty {
      knownContexts = incoming
      return
    }
    var merged = knownContexts
    for ctx in incoming {
      if let idx = merged.firstIndex(where: { $0.id == ctx.id }) {
        merged[idx] = ctx
      } else {
        merged.append(ctx)
      }
    }
    knownContexts = merged
  }

  private func tabSegmentLabel(_ tab: AFSContextTab) -> String {
    guard explorer != nil else { return tab.rawValue }
    switch tab {
    case .docs: return "Docs (\(filteredDocuments.count))"
    case .tasks: return "Tasks (\(filteredTasks.count))"
    case .sessions: return "Sessions (\(filteredSessions.count))"
    }
  }

  private func contextDisplayName(_ ctx: AFSContextSummary) -> String {
    let name = textValue(ctx.name).trimmingCharacters(in: .whitespacesAndNewlines)
    if !name.isEmpty { return name }
    let root = textValue(ctx.rootPath).trimmingCharacters(in: .whitespacesAndNewlines)
    if !root.isEmpty { return URL(fileURLWithPath: root).lastPathComponent }
    return textValue(ctx.id)
  }

  private func matchesSelectedScope(project: String, path: String) -> Bool {
    guard selectedScope != "all" else { return true }
    let selectedLower = selectedScope.lowercased()
    let cleanProject = project.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let projLast = cleanProject.isEmpty ? "" : URL(fileURLWithPath: cleanProject).lastPathComponent
    if cleanProject == selectedLower || projLast == selectedLower {
      return true
    }
    if let match = scopeChoices.first(where: { $0.id.lowercased() == selectedLower }) {
      let ctxName = textValue(match.name).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      let ctxRoot = textValue(match.rootPath).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      if !ctxName.isEmpty && (cleanProject == ctxName || projLast == ctxName) {
        return true
      }
      if !ctxRoot.isEmpty && !path.isEmpty && path.lowercased().hasPrefix(ctxRoot) {
        return true
      }
    }
    if !path.isEmpty && path.lowercased().contains("/\(selectedLower)/") {
      return true
    }
    return false
  }

  private func projectLabel(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.lowercased() != "global" else { return "" }
    if trimmed.contains("/") {
      return URL(fileURLWithPath: trimmed).lastPathComponent
    }
    return trimmed
  }

  private func relativeTimeLabel(_ raw: String) -> String {
    let age = BaristaFormat.relativeAge(raw)
    if !age.isEmpty { return age }
    return BaristaFormat.shortTimestamp(raw)
  }

  private func isRecentTimestamp(_ raw: String) -> Bool {
    guard let date = BaristaFormat.parseISO(raw) else { return false }
    return Date().timeIntervalSince(date) < 1_800
  }

  private func priorityColor(_ prio: String) -> Color {
    switch prio.uppercased() {
    case "P0", "CRITICAL", "URGENT": return .red
    case "P1", "HIGH": return .orange
    case "P2", "MEDIUM", "NORMAL": return .blue
    default: return .secondary
    }
  }

  // Overloaded helpers ensure compatibility whether BaristaCore fields are String/String? or Int/Int64.
  private func textValue(_ value: String) -> String { value }
  private func textValue(_ value: String?) -> String { value ?? "" }

  private func byteCountValue(_ value: Int) -> Int64 { Int64(value) }
  private func byteCountValue(_ value: Int64) -> Int64 { value }
  private func byteCountValue(_ value: Int?) -> Int64 { Int64(value ?? 0) }
  private func byteCountValue(_ value: Int64?) -> Int64 { value ?? 0 }

  private func priorityLabel(_ value: Int) -> String { "P\(value)" }
  private func priorityLabel(_ value: Int?) -> String { value.map { "P\($0)" } ?? "" }
  private func priorityLabel(_ value: String) -> String {
    let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !clean.isEmpty else { return "" }
    if let num = Int(clean) { return "P\(num)" }
    return clean.uppercased()
  }
  private func priorityLabel(_ value: String?) -> String { priorityLabel(value ?? "") }

  private func priorityRank(_ value: Int) -> Int { value }
  private func priorityRank(_ value: Int?) -> Int { value ?? 99 }
  private func priorityRank(_ value: String) -> Int {
    let clean = value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    if let num = Int(clean) { return num }
    if clean.hasPrefix("P"), let num = Int(clean.dropFirst()) { return num }
    switch clean {
    case "CRITICAL", "URGENT": return 0
    case "HIGH": return 1
    case "MEDIUM", "NORMAL": return 2
    case "LOW": return 3
    default: return 99
    }
  }
  private func priorityRank(_ value: String?) -> Int { priorityRank(value ?? "") }
}

private struct TaskStatusBadge: View {
  @Environment(\.colorScheme) private var colorScheme
  let status: String

  private var normalized: String {
    status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }

  private var label: String {
    switch normalized {
    case "in_progress", "in-progress", "in progress", "working", "active":
      return "In Progress"
    case "open", "pending", "todo":
      return "Open"
    case "blocked":
      return "Blocked"
    case "done", "completed", "complete", "closed", "resolved":
      return "Done"
    default:
      return status.isEmpty ? "Open" : status.replacingOccurrences(of: "_", with: " ").capitalized
    }
  }

  private var tint: Color {
    switch normalized {
    case "in_progress", "in-progress", "in progress", "working", "active":
      return .green
    case "blocked":
      return .red
    case "done", "completed", "complete", "closed", "resolved":
      return .blue
    default:
      return .orange
    }
  }

  var body: some View {
    HStack(spacing: 4) {
      BaristaStatusDot(color: tint, size: 6)
      Text(label)
        .font(.caption2.weight(.medium))
        .lineLimit(1)
    }
    .padding(.horizontal, 7)
    .padding(.vertical, 3)
    .foregroundStyle(tint)
    .background(Capsule().fill(tint.opacity(BaristaTheme.tonalOpacity(for: colorScheme))))
    .overlay(
      Capsule()
        .stroke(tint.opacity(BaristaTheme.hairlineOpacity(for: colorScheme) * 0.75), lineWidth: 0.5)
    )
  }
}
