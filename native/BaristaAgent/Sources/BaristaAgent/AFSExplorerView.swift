import AppKit
import BaristaCore
import SwiftUI

/// Sub-navigation facets inside `AFSExplorerView`.
enum AFSExplorerFacet: String, CaseIterable, Identifiable {
  case hivemind = "Hivemind"
  case knowledge = "Knowledge"
  case memory = "Memory"
  case scratchpad = "Scratchpad"
  case tasks = "Tasks & Proposals"
  case sessions = "Sessions"

  var id: String { rawValue }

  var symbol: String {
    switch self {
    case .hivemind: return "bubble.left.and.exclamationmark.bubble.right"
    case .knowledge: return "books.vertical"
    case .memory: return "brain"
    case .scratchpad: return "note.text"
    case .tasks: return "checklist"
    case .sessions: return "antenna.radiowaves.left.and.right"
    }
  }
}

/// Observable state and mutations for the native AFS Explorer tab.
@MainActor
final class AFSExplorerModel: ObservableObject {
  static let shared = AFSExplorerModel()

  @Published var snapshot: AFSExplorerResponse?
  @Published var loading = false
  @Published var selectedScope = "all"
  @Published var query = ""
  @Published var actionError: String?
  @Published var statusToast: String?
  @Published var lastUpdated: Date?

  @Published var selectedFacet: AFSExplorerFacet = .hivemind
  @Published var selectedTopicFilter = "all"
  @Published var selectedDocID: String?
  @Published var selectedTaskOrProposalKey: String?
  @Published var scratchpadSubfilter = "all"

  @Published var composerTo = "all"
  @Published var composerMsgType = "ask"
  @Published var composerTopic = ""
  @Published var composerProject = ""
  @Published var composerRing = false
  @Published var composerText = ""
  @Published var sending = false
  @Published var busyItemID: String?
  @Published var composerFocusTrigger = 0

  private var refreshGeneration = 0
  private var toastTask: Task<Void, Never>?

  var unackedTotal: Int {
    guard let snapshot else { return 0 }
    if !snapshot.contexts.isEmpty {
      let scopeLower = selectedScope.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      if scopeLower.isEmpty || scopeLower == "all" {
        return snapshot.contexts.reduce(0) { $0 + $1.unackedCount }
      }
      if let scoped = snapshot.contexts.first(where: {
        $0.id.lowercased() == scopeLower || $0.name.lowercased() == scopeLower || $0.rootPath == selectedScope
      }) {
        return scoped.unackedCount
      }
    }
    return snapshot.messages.filter { !$0.acked }.count
  }

  func refresh(force: Bool = false) {
    if loading && !force { return }
    refreshGeneration += 1
    let generation = refreshGeneration
    let scope = selectedScope
    let currentQuery = query
    loading = true

    DispatchQueue.global(qos: .userInitiated).async {
      let response = BaristaAFSService.shared.explorerSnapshot(scope: scope, query: currentQuery, limit: 80)
      Task { @MainActor [weak self] in
        guard let self, self.refreshGeneration == generation else { return }
        self.snapshot = response
        self.loading = false
        self.lastUpdated = Date()
      }
    }
  }

  func sendMessage(to: String, text: String, msgType: String, topic: String, project: String, ring: Bool) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      actionError = "Message text cannot be empty."
      return
    }
    guard !sending else { return }
    sending = true
    actionError = nil

    let scope = selectedScope
    let currentQuery = query
    let targetProject = project.isEmpty && scope != "all" ? scope : project

    DispatchQueue.global(qos: .userInitiated).async {
      do {
        let sent = try BaristaAFSService.shared.sendMessage(
          from: "scawful",
          to: to,
          text: trimmed,
          msgType: msgType,
          topic: topic.trimmingCharacters(in: .whitespacesAndNewlines),
          project: targetProject,
          ring: ring,
          replyTo: ""
        )
        let fresh = BaristaAFSService.shared.explorerSnapshot(scope: scope, query: currentQuery, limit: 80)
        Task { @MainActor [weak self] in
          guard let self else { return }
          self.sending = false
          self.snapshot = fresh
          self.lastUpdated = Date()
          if self.composerText.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed {
            self.composerText = ""
          }
          let note = sent.deliverySummary.isEmpty ? sent.detail : sent.deliverySummary
          self.showToast(note.isEmpty ? "Sent to \(to)" : note)
        }
      } catch {
        Task { @MainActor [weak self] in
          guard let self else { return }
          self.sending = false
          self.actionError = error.localizedDescription
        }
      }
    }
  }

  func ackMessage(_ msg: AFSMessageEntry, status: String = "done") {
    guard busyItemID == nil else { return }
    busyItemID = msg.id
    actionError = nil

    let scope = selectedScope
    let currentQuery = query
    let messageID = msg.id
    let project = msg.project

    DispatchQueue.global(qos: .userInitiated).async {
      do {
        try BaristaAFSService.shared.ackMessage(id: messageID, by: "scawful", status: status, project: project)
        let fresh = BaristaAFSService.shared.explorerSnapshot(scope: scope, query: currentQuery, limit: 80)
        Task { @MainActor [weak self] in
          guard let self else { return }
          self.busyItemID = nil
          self.snapshot = fresh
          self.lastUpdated = Date()
          self.showToast("Acked message as \(status)")
        }
      } catch {
        Task { @MainActor [weak self] in
          guard let self else { return }
          self.busyItemID = nil
          self.actionError = error.localizedDescription
        }
      }
    }
  }

  func promoteDocument(_ doc: AFSDocumentEntry) {
    guard busyItemID == nil else { return }
    busyItemID = doc.id
    actionError = nil

    let scope = selectedScope
    let currentQuery = query
    let sourcePath = doc.path
    let title = doc.title

    DispatchQueue.global(qos: .userInitiated).async {
      do {
        let promoted = try BaristaAFSService.shared.promoteToKnowledge(
          sourcePath: sourcePath,
          title: title,
          targetContextRoot: nil
        )
        let fresh = BaristaAFSService.shared.explorerSnapshot(scope: scope, query: currentQuery, limit: 80)
        Task { @MainActor [weak self] in
          guard let self else { return }
          self.busyItemID = nil
          self.snapshot = fresh
          self.lastUpdated = Date()
          self.showToast("Promoted “\(promoted.title)” to Knowledge")
        }
      } catch {
        Task { @MainActor [weak self] in
          guard let self else { return }
          self.busyItemID = nil
          self.actionError = error.localizedDescription
        }
      }
    }
  }

  func updateTaskStatus(_ task: AFSTaskEntry, to status: String) {
    guard busyItemID == nil else { return }
    busyItemID = task.id
    actionError = nil

    let scope = selectedScope
    let currentQuery = query
    let taskURL = URL(fileURLWithPath: task.path)

    DispatchQueue.global(qos: .userInitiated).async {
      do {
        try AFSActions.setStatus(taskURL, to: status)
        let fresh = BaristaAFSService.shared.explorerSnapshot(scope: scope, query: currentQuery, limit: 80)
        Task { @MainActor [weak self] in
          guard let self else { return }
          self.busyItemID = nil
          self.snapshot = fresh
          self.lastUpdated = Date()
          self.showToast("Task updated to \(status.replacingOccurrences(of: "_", with: " "))")
        }
      } catch {
        Task { @MainActor [weak self] in
          guard let self else { return }
          self.busyItemID = nil
          self.actionError = error.localizedDescription
        }
      }
    }
  }

  func composeToAgent(_ agent: String, project: String = "", topic: String = "") {
    let cleanAgent = agent.trimmingCharacters(in: .whitespacesAndNewlines)
    composerTo = cleanAgent.isEmpty ? "all" : cleanAgent
    if !project.isEmpty {
      composerProject = project
    }
    if !topic.isEmpty {
      composerTopic = topic
    }
    selectedFacet = .hivemind
    composerFocusTrigger += 1
  }

  func showToast(_ message: String) {
    statusToast = message
    toastTask?.cancel()
    toastTask = Task { [weak self] in
      try? await Task.sleep(nanoseconds: 4_000_000_000)
      guard !Task.isCancelled else { return }
      self?.statusToast = nil
    }
  }
}

/// Native AFS Explorer surface replacing `AFS Browser.app` inside Barista Files.
struct AFSExplorerView: View {
  let onOpenFolder: (URL) -> Void

  @ObservedObject private var model = AFSExplorerModel.shared
  @ObservedObject private var sidebarPrefs = SidebarPreferences.shared
  @FocusState private var composerFocused: Bool
  @State private var searchDebounce: Task<Void, Never>?

  init(onOpenFolder: @escaping (URL) -> Void = { _ in }) {
    self.onOpenFolder = onOpenFolder
  }

  private var scale: CGFloat { CGFloat(sidebarPrefs.uiScale) }
  private var theme: ResolvedAppTheme { sidebarPrefs.resolvedTheme }

  private func scaled(_ value: CGFloat) -> CGFloat {
    (value * scale).rounded()
  }

  private var cardFill: some ShapeStyle {
    theme.isCustomSurface ? theme.elevatedSurface.opacity(0.55) : Color.primary.opacity(0.04)
  }

  var body: some View {
    VStack(spacing: 0) {
      topHeader
      Divider().opacity(0.6)
      facetBar
      Divider()

      if let err = model.actionError, !err.isEmpty {
        bannerView(err, isError: true) { model.actionError = nil }
        Divider().opacity(0.4)
      } else if let toast = model.statusToast, !toast.isEmpty {
        bannerView(toast, isError: false) { model.statusToast = nil }
        Divider().opacity(0.4)
      }

      contentArea
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .scrollContentBackground(.hidden)
    .background(theme.surface)
    .tint(theme.accent)
    .preferredColorScheme(theme.colorScheme)
    .onChange(of: model.selectedScope) { _, _ in
      model.refresh(force: true)
    }
    .onChange(of: model.query) { _, _ in
      searchDebounce?.cancel()
      searchDebounce = Task {
        try? await Task.sleep(nanoseconds: 250_000_000)
        guard !Task.isCancelled else { return }
        model.refresh(force: true)
      }
    }
    .onChange(of: model.composerFocusTrigger) { _, _ in
      DispatchQueue.main.async { composerFocused = true }
    }
    .task {
      if model.snapshot == nil {
        model.refresh(force: false)
      }
    }
  }

  // MARK: - Top Header & Facets

  private var topHeader: some View {
    VStack(spacing: scaled(8)) {
      HStack(spacing: scaled(10)) {
        HStack(spacing: scaled(8)) {
          Image(systemName: "square.stack.3d.up")
            .font(.system(size: scaled(16), weight: .semibold))
            .foregroundStyle(theme.accent)
          VStack(alignment: .leading, spacing: 2) {
            Text("AFS Explorer")
              .font(.system(size: scaled(15), weight: .semibold))
              .lineLimit(1)
            Text(headerSubtitle)
              .font(.system(size: scaled(11)))
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
        }

        approvalsTierPill

        Spacer(minLength: scaled(8))

        scopePicker

        searchField

        Button {
          model.refresh(force: true)
        } label: {
          HStack(spacing: scaled(5)) {
            if model.loading {
              ProgressView().controlSize(.small)
            } else {
              Image(systemName: "arrow.clockwise")
            }
            Text("Refresh")
          }
          .font(.system(size: scaled(12), weight: .medium))
        }
        .buttonStyle(.bordered)
        .controlSize(scale >= 1.2 ? .regular : .small)
        .keyboardShortcut("r", modifiers: .command)
        .disabled(model.loading)
        .help("Refresh AFS snapshot (⌘R)")
      }
    }
    .padding(.horizontal, scaled(16))
    .padding(.vertical, scaled(10))
    .background(theme.isCustomSurface ? theme.elevatedSurface.opacity(0.45) : Color.primary.opacity(0.025))
  }

  private var headerSubtitle: String {
    guard let snapshot = model.snapshot else {
      return model.loading ? "Scanning .context roots and SQLite hivemind…" : "Ready"
    }
    let contexts = snapshot.contexts.count
    let unacked = model.unackedTotal
    var parts = [
      "\(contexts) context\(contexts == 1 ? "" : "s")",
      "\(snapshot.messages.count) msgs" + (unacked > 0 ? " (\(unacked) unacked)" : ""),
      "\(snapshot.documents.count) docs",
    ]
    if let updated = model.lastUpdated {
      parts.append("Updated \(updated.formatted(date: .omitted, time: .shortened))")
    }
    return parts.joined(separator: " · ")
  }

  private var approvalsTierPill: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: scaled(5)) {
        Image(systemName: "checkmark.shield")
          .font(.system(size: scaled(10.5), weight: .semibold))
          .foregroundStyle(.green)
        Text("Auto: hivemind/scratchpad/tasks/knowledge/memory · Gated: push/deploy/delete")
          .font(.system(size: scaled(10.5), weight: .medium))
          .foregroundStyle(.secondary)
      }
      .padding(.horizontal, scaled(8))
      .padding(.vertical, scaled(3))
      .background(Capsule().fill(Color.primary.opacity(0.055)))
      .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
      .fixedSize()

      HStack(spacing: scaled(4)) {
        Image(systemName: "checkmark.shield")
          .font(.system(size: scaled(10.5), weight: .semibold))
          .foregroundStyle(.green)
        Text("Auto-write · Gated: push/deploy/delete")
          .font(.system(size: scaled(10.5), weight: .medium))
          .foregroundStyle(.secondary)
      }
      .padding(.horizontal, scaled(7))
      .padding(.vertical, scaled(3))
      .background(Capsule().fill(Color.primary.opacity(0.055)))
      .fixedSize()
    }
    .help("Approvals tier: Auto-approved local context edits (hivemind, scratchpad, tasks, knowledge, memory); Gated actions (git push, deploy, destructive delete) stay gated.")
  }

  private var scopePicker: some View {
    let contexts = model.snapshot?.contexts ?? []
    let activeName: String = {
      if model.selectedScope == "all" { return "All Contexts" }
      if let found = contexts.first(where: { $0.id == model.selectedScope || $0.name == model.selectedScope }) {
        return "\(found.name) (\(contextTotalCount(found)))"
      }
      return model.selectedScope
    }()
    let allTotal = contexts.reduce(0) { $0 + contextTotalCount($1) }

    return Menu {
      Button {
        model.selectedScope = "all"
      } label: {
        if model.selectedScope == "all" {
          Label("All Contexts (\(allTotal))", systemImage: "checkmark")
        } else {
          Text("All Contexts (\(allTotal))")
        }
      }
      if !contexts.isEmpty { Divider() }
      ForEach(contexts, id: \.id) { ctx in
        let count = contextTotalCount(ctx)
        let selected = model.selectedScope == ctx.id || model.selectedScope == ctx.name
        Button {
          model.selectedScope = ctx.id
        } label: {
          if selected {
            Label("\(ctx.name) (\(count))", systemImage: "checkmark")
          } else {
            Text("\(ctx.name) (\(count))")
          }
        }
      }
    } label: {
      HStack(spacing: scaled(5)) {
        ScaledSymbol.image("folder.badge.gearshape", pointSize: scaled(11.5), weight: .medium)
          .foregroundStyle(theme.accent)
        Text(activeName)
          .font(.system(size: scaled(11.5), weight: .medium))
          .lineLimit(1)
        ScaledSymbol.image("chevron.down", pointSize: scaled(9.5), weight: .semibold)
          .foregroundStyle(.secondary)
      }
      .padding(.horizontal, scaled(9))
      .padding(.vertical, scaled(4))
      .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.06)))
      .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .fixedSize()
    .help("Filter AFS explorer by context root")
  }

  private func contextTotalCount(_ ctx: AFSContextSummary) -> Int {
    ctx.messageCount + ctx.knowledgeCount + ctx.memoryCount + ctx.scratchpadCount
      + ctx.handoffCount + ctx.activeTaskCount + ctx.proposalCount
  }

  private var searchField: some View {
    HStack(spacing: scaled(5)) {
      Image(systemName: "magnifyingglass")
        .font(.system(size: scaled(11)))
        .foregroundStyle(.secondary)
      TextField("Search AFS…", text: $model.query)
        .textFieldStyle(.plain)
        .font(.system(size: scaled(12)))
        .onSubmit { model.refresh(force: true) }
      if !model.query.isEmpty {
        Button {
          model.query = ""
          model.refresh(force: true)
        } label: {
          Image(systemName: "xmark.circle.fill")
            .font(.system(size: scaled(11)))
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
      }
    }
    .padding(.horizontal, scaled(8))
    .padding(.vertical, scaled(4))
    .frame(width: scaled(200))
    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
  }

  private var facetBar: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: scaled(6)) {
        ForEach(AFSExplorerFacet.allCases) { facet in
          let active = model.selectedFacet == facet
          let count = facetCount(facet)
          Button {
            model.selectedFacet = facet
          } label: {
            HStack(spacing: scaled(5)) {
              Image(systemName: facet.symbol)
                .font(.system(size: scaled(11), weight: .semibold))
              Text(facet.rawValue)
                .font(.system(size: scaled(12), weight: active ? .semibold : .medium))
                .lineLimit(1)
              if let count, count > 0 {
                Text("\(count)")
                  .font(.system(size: scaled(10), weight: .bold).monospacedDigit())
                  .padding(.horizontal, scaled(5))
                  .padding(.vertical, 1)
                  .background(Capsule().fill(active ? theme.accent.opacity(0.25) : Color.primary.opacity(0.08)))
              }
            }
            .padding(.horizontal, scaled(10))
            .padding(.vertical, scaled(5))
            .foregroundStyle(active ? theme.accent : .secondary)
            .background(
              RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(active ? theme.accent.opacity(0.15) : Color.clear)
            )
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
        }
      }
      .padding(.horizontal, scaled(16))
      .padding(.vertical, scaled(6))
    }
    .background(Color.primary.opacity(0.02))
  }

  private func facetCount(_ facet: AFSExplorerFacet) -> Int? {
    guard let snapshot = model.snapshot else { return nil }
    switch facet {
    case .hivemind: return snapshot.messages.count
    case .knowledge: return documents(for: .knowledge, in: snapshot).count
    case .memory: return documents(for: .memory, in: snapshot).count
    case .scratchpad: return documents(for: .scratchpad, in: snapshot).count
    case .tasks: return snapshot.tasks.count + proposalDocuments(in: snapshot).count
    case .sessions: return snapshot.sessions.count + snapshot.subscriptions.count
    }
  }

  private func bannerView(_ text: String, isError: Bool, dismiss: @escaping () -> Void) -> some View {
    let tint: Color = isError ? .orange : .green
    return HStack(spacing: scaled(8)) {
      Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
        .foregroundStyle(tint)
      Text(text)
        .font(.system(size: scaled(12)))
        .textSelection(.enabled)
        .lineLimit(2)
      Spacer(minLength: 4)
      Button(action: dismiss) {
        Image(systemName: "xmark")
          .font(.system(size: scaled(11), weight: .semibold))
      }
      .buttonStyle(.borderless)
    }
    .padding(.horizontal, scaled(14))
    .padding(.vertical, scaled(7))
    .background(tint.opacity(0.12))
  }

  // MARK: - Facet Content

  @ViewBuilder
  private var contentArea: some View {
    if let snapshot = model.snapshot {
      switch model.selectedFacet {
      case .hivemind:
        hivemindFacet(snapshot)
      case .knowledge, .memory, .scratchpad:
        documentsFacet(snapshot, facet: model.selectedFacet)
      case .tasks:
        tasksAndProposalsFacet(snapshot)
      case .sessions:
        sessionsFacet(snapshot)
      }
    } else {
      VStack(spacing: scaled(10)) {
        ProgressView()
        Text("Loading AFS contexts, hivemind stream, knowledge, memory, and tasks…")
          .font(.system(size: scaled(13)))
          .foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  // MARK: - Hivemind Facet

  private func hivemindFacet(_ snapshot: AFSExplorerResponse) -> some View {
    let messages = filteredMessages(snapshot)
    let unackedCount = snapshot.messages.filter { !$0.acked }.count

    return VStack(spacing: 0) {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: scaled(6)) {
          topicPill(title: "All", key: "all", count: snapshot.messages.count, tint: theme.accent)
          topicPill(title: "Unacked", key: "__unacked__", count: unackedCount, tint: unackedCount > 0 ? .orange : .secondary)
          ForEach(snapshot.topics, id: \.self) { topic in
            let count = snapshot.messages.filter { $0.topic.caseInsensitiveCompare(topic) == .orderedSame }.count
            topicPill(title: "#\(topic)", key: topic, count: count, tint: theme.accent)
          }
        }
        .padding(.horizontal, scaled(16))
        .padding(.vertical, scaled(8))
      }
      .background(Color.primary.opacity(0.015))
      Divider().opacity(0.5)

      if messages.isEmpty {
        VStack(spacing: scaled(6)) {
          Image(systemName: "tray")
            .font(.system(size: scaled(26), weight: .light))
            .foregroundStyle(.tertiary)
          Text("No hivemind messages match the active filter.")
            .font(.system(size: scaled(12.5)))
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: scaled(8)) {
            ForEach(messages, id: \.id) { msg in
              messageCard(msg)
            }
          }
          .padding(scaled(14))
        }
      }

      Divider()
      hivemindComposer(snapshot)
    }
  }

  private func topicPill(title: String, key: String, count: Int, tint: Color) -> some View {
    let active = model.selectedTopicFilter == key
    return Button {
      model.selectedTopicFilter = key
    } label: {
      HStack(spacing: scaled(4)) {
        Text(title)
          .font(.system(size: scaled(11), weight: active ? .semibold : .medium))
          .lineLimit(1)
        if count > 0 {
          Text("\(count)")
            .font(.system(size: scaled(10), weight: .semibold).monospacedDigit())
            .foregroundStyle(active ? tint : .secondary)
        }
      }
      .padding(.horizontal, scaled(9))
      .padding(.vertical, scaled(4))
      .foregroundStyle(active ? tint : .secondary)
      .background(
        Capsule().fill(active ? tint.opacity(0.16) : Color.primary.opacity(0.055))
      )
      .fixedSize()
    }
    .buttonStyle(.plain)
  }

  private func filteredMessages(_ snapshot: AFSExplorerResponse) -> [AFSMessageEntry] {
    let trimmed = model.query.trimmingCharacters(in: .whitespacesAndNewlines)
    return snapshot.messages.filter { msg in
      switch model.selectedTopicFilter {
      case "all": break
      case "__unacked__": if msg.acked { return false }
      default:
        if msg.topic.caseInsensitiveCompare(model.selectedTopicFilter) != .orderedSame { return false }
      }
      guard !trimmed.isEmpty else { return true }
      return msg.fromAgent.localizedCaseInsensitiveContains(trimmed)
        || msg.toRaw.localizedCaseInsensitiveContains(trimmed)
        || msg.topic.localizedCaseInsensitiveContains(trimmed)
        || msg.project.localizedCaseInsensitiveContains(trimmed)
        || msg.text.localizedCaseInsensitiveContains(trimmed)
        || msg.msgType.localizedCaseInsensitiveContains(trimmed)
    }
  }

  private func messageCard(_ msg: AFSMessageEntry) -> some View {
    let style = AgentProviderStyle.of(msg.fromAgent)
    let toLabel = msg.toRaw.isEmpty ? (msg.broadcast ? "all" : "all") : msg.toRaw
    let isBusy = model.busyItemID == msg.id
    let relTime = InfraFormatters.relativeDate(msg.timestamp) ?? msg.timestamp

    return VStack(alignment: .leading, spacing: scaled(6)) {
      HStack(spacing: scaled(6)) {
        Image(systemName: style.symbol)
          .font(.system(size: scaled(11)))
          .foregroundStyle(style.color)
        Text(msg.fromAgent.isEmpty ? "?" : msg.fromAgent)
          .font(.system(size: scaled(12.5), weight: .semibold))
        Image(systemName: "arrow.right")
          .font(.system(size: scaled(10)))
          .foregroundStyle(.tertiary)
        Text(toLabel)
          .font(.system(size: scaled(12), weight: .medium))
          .foregroundStyle(.secondary)
          .lineLimit(1)

        InfraTagPill(text: msg.msgType.isEmpty ? "status" : msg.msgType,
                     tint: messageTypeTint(msg.msgType),
                     fontSize: scaled(10))

        if !msg.topic.isEmpty {
          Button {
            model.selectedTopicFilter = msg.topic
          } label: {
            InfraTagPill(text: "#\(msg.topic)", tint: theme.accent, fontSize: scaled(10))
          }
          .buttonStyle(.plain)
          .help("Filter by #\(msg.topic)")
        }

        if !msg.project.isEmpty {
          InfraTagPill(text: msg.project, symbol: "folder", fontSize: scaled(10))
        }

        Spacer(minLength: scaled(6))

        Text(relTime)
          .font(.system(size: scaled(10.5)).monospacedDigit())
          .foregroundStyle(.tertiary)
          .help(msg.timestamp)

        if isBusy {
          ProgressView().controlSize(.mini)
        } else if msg.acked {
          InfraTagPill(text: "Done", symbol: "checkmark.circle.fill", tint: .green, fontSize: scaled(10))
        } else {
          Button {
            model.ackMessage(msg, status: "done")
          } label: {
            Label("Done", systemImage: "checkmark.circle")
              .font(.system(size: scaled(11), weight: .medium))
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
          .help("Mark message done (afs messages ack)")
        }

        Button {
          model.composeToAgent(msg.fromAgent, project: msg.project, topic: msg.topic)
        } label: {
          Image(systemName: "arrowshape.turn.up.left")
            .font(.system(size: scaled(11)))
        }
        .buttonStyle(.borderless)
        .help("Reply to \(msg.fromAgent)")
      }

      Text(msg.text)
        .font(.system(size: scaled(12.5)))
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(scaled(11))
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(cardFill)
    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 9, style: .continuous)
        .strokeBorder(msg.acked ? Color.primary.opacity(0.07) : Color.orange.opacity(0.32))
    )
    .contextMenu {
      Button("Mark Done") { model.ackMessage(msg, status: "done") }
      Button("Mark Read") { model.ackMessage(msg, status: "read") }
      Button("Reply to \(msg.fromAgent)") {
        model.composeToAgent(msg.fromAgent, project: msg.project, topic: msg.topic)
      }
      Divider()
      Button("Copy Message ID") { copyText(msg.id) }
      Button("Copy Text") { copyText(msg.text) }
    }
  }

  private func messageTypeTint(_ type: String) -> Color {
    switch type.lowercased() {
    case "ask": return .orange
    case "handoff": return .purple
    case "status": return .blue
    default: return .secondary
    }
  }

  private func hivemindComposer(_ snapshot: AFSExplorerResponse) -> some View {
    let baseTargets = ["all", "claude", "codex", "agy", "cursor", "local"]
    let sessionAgents = snapshot.sessions.map(\.agent).filter { !$0.isEmpty }
    var targetOptions = baseTargets
    for agent in sessionAgents where !targetOptions.contains(where: { $0.caseInsensitiveCompare(agent) == .orderedSame }) {
      targetOptions.append(agent)
    }
    if !targetOptions.contains(where: { $0.caseInsensitiveCompare(model.composerTo) == .orderedSame }) {
      targetOptions.append(model.composerTo)
    }

    return HStack(spacing: scaled(8)) {
      Picker("Target", selection: $model.composerTo) {
        ForEach(targetOptions, id: \.self) { target in
          Text(target).tag(target)
        }
      }
      .labelsHidden()
      .frame(width: scaled(108))
      .help("Target agent or broadcast (all)")

      Picker("Type", selection: $model.composerMsgType) {
        Text("ask").tag("ask")
        Text("status").tag("status")
        Text("handoff").tag("handoff")
      }
      .labelsHidden()
      .frame(width: scaled(88))
      .help("AFS message type")

      if snapshot.contexts.count > 1 {
        Picker("Project", selection: $model.composerProject) {
          Text("Auto").tag("")
          ForEach(snapshot.contexts, id: \.id) { ctx in
            Text(ctx.name).tag(ctx.name)
          }
        }
        .labelsHidden()
        .frame(width: scaled(115))
        .help("Target context project")
      }

      TextField("topic", text: $model.composerTopic)
        .textFieldStyle(.roundedBorder)
        .font(.system(size: scaled(11.5)))
        .frame(width: scaled(110))
        .help("Optional AFS topic tag")

      Button {
        model.composerRing.toggle()
      } label: {
        Image(systemName: model.composerRing ? "bell.fill" : "bell")
          .foregroundStyle(model.composerRing ? Color.orange : Color.secondary)
          .frame(width: scaled(24), height: scaled(22))
      }
      .buttonStyle(.bordered)
      .controlSize(.small)
      .help(model.composerRing ? "Ring target agent(s) on send" : "Do not ring target agent(s)")

      TextField("Broadcast or message \(model.composerTo)…", text: $model.composerText)
        .textFieldStyle(.roundedBorder)
        .font(.system(size: scaled(12)))
        .focused($composerFocused)
        .onSubmit {
          sendFromComposer()
        }

      Button {
        sendFromComposer()
      } label: {
        if model.sending {
          ProgressView().controlSize(.small)
        } else {
          Label("Send", systemImage: "paperplane.fill")
        }
      }
      .buttonStyle(.borderedProminent)
      .controlSize(scale >= 1.2 ? .regular : .small)
      .disabled(model.sending || model.composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
    .padding(.horizontal, scaled(14))
    .padding(.vertical, scaled(9))
    .background(theme.isCustomSurface ? theme.elevatedSurface.opacity(0.55) : Color.primary.opacity(0.03))
  }

  private func sendFromComposer() {
    model.sendMessage(
      to: model.composerTo,
      text: model.composerText,
      msgType: model.composerMsgType,
      topic: model.composerTopic,
      project: model.composerProject,
      ring: model.composerRing
    )
  }

  // MARK: - Knowledge / Memory / Scratchpad Facets

  private func documentsFacet(_ snapshot: AFSExplorerResponse, facet: AFSExplorerFacet) -> some View {
    let allDocs = documents(for: facet, in: snapshot)
    let subfiltered: [AFSDocumentEntry] = {
      guard facet == .scratchpad else { return allDocs }
      switch model.scratchpadSubfilter {
      case "scratchpad": return allDocs.filter { $0.category.lowercased().contains("scratchpad") }
      case "handoffs": return allDocs.filter { $0.category.lowercased().contains("handoff") }
      case "briefings": return allDocs.filter { $0.category.lowercased().contains("briefing") }
      default: return allDocs
      }
    }()
    let docs = filterDocuments(subfiltered)
    let activeDoc = docs.first(where: { $0.id == model.selectedDocID }) ?? docs.first

    return HStack(spacing: 0) {
      VStack(spacing: 0) {
        if facet == .scratchpad {
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: scaled(5)) {
              scratchpadChip("All", key: "all", count: allDocs.count)
              scratchpadChip("Scratchpad", key: "scratchpad",
                             count: allDocs.filter { $0.category.lowercased().contains("scratchpad") }.count)
              scratchpadChip("Handoffs", key: "handoffs",
                             count: allDocs.filter { $0.category.lowercased().contains("handoff") }.count)
              scratchpadChip("Briefings", key: "briefings",
                             count: allDocs.filter { $0.category.lowercased().contains("briefing") }.count)
            }
            .padding(.horizontal, scaled(10))
            .padding(.vertical, scaled(6))
          }
          Divider().opacity(0.5)
        }

        if docs.isEmpty {
          VStack(spacing: scaled(6)) {
            Image(systemName: facet.symbol)
              .font(.system(size: scaled(24), weight: .light))
              .foregroundStyle(.tertiary)
            Text("No \(facet.rawValue.lowercased()) documents found.")
              .font(.system(size: scaled(12)))
              .foregroundStyle(.secondary)
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
          List(docs, id: \.id, selection: Binding(
            get: { activeDoc?.id },
            set: { model.selectedDocID = $0 }
          )) { doc in
            documentRow(doc, selected: activeDoc?.id == doc.id)
              .tag(doc.id)
              .listRowSeparator(.hidden)
              .listRowBackground(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                  .fill(activeDoc?.id == doc.id ? theme.accent.opacity(0.16) : Color.clear)
                  .padding(.horizontal, 4)
              )
              .onTapGesture { model.selectedDocID = doc.id }
          }
          .listStyle(.plain)
        }
      }
      .frame(width: max(260, scaled(310)))
      .background(theme.sidebarSurface.opacity(0.55))

      Divider()

      if let activeDoc {
        AFSDocumentPreviewPane(
          document: activeDoc,
          showPromote: isPromotable(activeDoc),
          busyPromoting: model.busyItemID == activeDoc.id,
          onRevealFolder: { onOpenFolder($0) },
          onPromote: { model.promoteDocument(activeDoc) },
          onToast: { model.showToast($0) }
        )
      } else {
        Text("Select a document to preview it.")
          .font(.system(size: scaled(13)))
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
  }

  private func scratchpadChip(_ title: String, key: String, count: Int) -> some View {
    let active = model.scratchpadSubfilter == key
    return Button {
      model.scratchpadSubfilter = key
    } label: {
      Text(count > 0 ? "\(title) (\(count))" : title)
        .font(.system(size: scaled(10.5), weight: active ? .semibold : .medium))
        .padding(.horizontal, scaled(7))
        .padding(.vertical, scaled(3))
        .foregroundStyle(active ? theme.accent : .secondary)
        .background(Capsule().fill(active ? theme.accent.opacity(0.16) : Color.primary.opacity(0.06)))
        .fixedSize()
    }
    .buttonStyle(.plain)
  }

  private func documentRow(_ doc: AFSDocumentEntry, selected: Bool) -> some View {
    let relTime = InfraFormatters.relativeDate(doc.modifiedAt)
    let sizeText = formatSizeBytes(doc.sizeBytes)

    return VStack(alignment: .leading, spacing: scaled(4)) {
      HStack(spacing: scaled(5)) {
        Text(doc.title.isEmpty ? URL(fileURLWithPath: doc.path).lastPathComponent : doc.title)
          .font(.system(size: scaled(12.5), weight: selected ? .semibold : .medium))
          .lineLimit(1)
          .truncationMode(.middle)
        Spacer(minLength: 4)
        if let relTime {
          Text(relTime)
            .font(.system(size: scaled(10)).monospacedDigit())
            .foregroundStyle(.tertiary)
        }
      }

      HStack(spacing: scaled(5)) {
        if !doc.project.isEmpty {
          InfraTagPill(text: doc.project, fontSize: scaled(9.5))
        }
        if !doc.category.isEmpty {
          InfraTagPill(text: doc.category, tint: theme.accent, fontSize: scaled(9.5))
        }
        if let sizeText {
          Text(sizeText)
            .font(.system(size: scaled(10)).monospacedDigit())
            .foregroundStyle(.tertiary)
        }
      }

      if !doc.snippet.isEmpty {
        Text(doc.snippet)
          .font(.system(size: scaled(11)))
          .foregroundStyle(.secondary)
          .lineLimit(2)
      }
    }
    .padding(.vertical, scaled(4))
    .contentShape(Rectangle())
  }

  private func documents(for facet: AFSExplorerFacet, in snapshot: AFSExplorerResponse) -> [AFSDocumentEntry] {
    snapshot.documents.filter { doc in
      let cat = doc.category.lowercased()
      switch facet {
      case .knowledge:
        return cat.contains("knowledge")
      case .memory:
        return cat.contains("memory")
      case .scratchpad:
        return cat.contains("scratchpad") || cat.contains("handoff") || cat.contains("briefing")
      case .hivemind, .tasks, .sessions:
        return false
      }
    }
  }

  private func proposalDocuments(in snapshot: AFSExplorerResponse) -> [AFSDocumentEntry] {
    snapshot.documents.filter { doc in
      let cat = doc.category.lowercased()
      return cat.contains("proposal") || doc.path.localizedCaseInsensitiveContains("/proposals/")
    }
  }

  private func filterDocuments(_ docs: [AFSDocumentEntry]) -> [AFSDocumentEntry] {
    let trimmed = model.query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return docs }
    return docs.filter {
      $0.title.localizedCaseInsensitiveContains(trimmed)
        || $0.project.localizedCaseInsensitiveContains(trimmed)
        || $0.category.localizedCaseInsensitiveContains(trimmed)
        || $0.path.localizedCaseInsensitiveContains(trimmed)
        || $0.snippet.localizedCaseInsensitiveContains(trimmed)
    }
  }

  private func isPromotable(_ doc: AFSDocumentEntry) -> Bool {
    let cat = doc.category.lowercased()
    return !cat.contains("knowledge")
  }

  // MARK: - Tasks & Proposals Facet

  private func tasksAndProposalsFacet(_ snapshot: AFSExplorerResponse) -> some View {
    let trimmed = model.query.trimmingCharacters(in: .whitespacesAndNewlines)
    let tasks = snapshot.tasks.filter { task in
      guard !trimmed.isEmpty else { return true }
      return task.title.localizedCaseInsensitiveContains(trimmed)
        || task.status.localizedCaseInsensitiveContains(trimmed)
        || (optString(task.owner) ?? "").localizedCaseInsensitiveContains(trimmed)
        || task.project.localizedCaseInsensitiveContains(trimmed)
        || task.path.localizedCaseInsensitiveContains(trimmed)
    }
    let proposals = filterDocuments(proposalDocuments(in: snapshot))

    let previewDoc: AFSDocumentEntry? = {
      if let key = model.selectedTaskOrProposalKey {
        if let doc = proposals.first(where: { "doc:\($0.id)" == key }) {
          return doc
        }
        if let task = tasks.first(where: { "task:\($0.id)" == key }) {
          return AFSDocumentEntry(
            id: "task:\(task.id)",
            title: task.title,
            category: "task",
            project: task.project,
            path: task.path,
            modifiedAt: task.updatedAt,
            sizeBytes: 0,
            snippet: ""
          )
        }
      }
      if let firstProposal = proposals.first { return firstProposal }
      if let firstTask = tasks.first {
        return AFSDocumentEntry(
          id: "task:\(firstTask.id)",
          title: firstTask.title,
          category: "task",
          project: firstTask.project,
          path: firstTask.path,
          modifiedAt: firstTask.updatedAt,
          sizeBytes: 0,
          snippet: ""
        )
      }
      return nil
    }()

    return HStack(spacing: 0) {
      ScrollView {
        VStack(alignment: .leading, spacing: scaled(14)) {
          VStack(alignment: .leading, spacing: scaled(8)) {
            sectionHeading("Tasks", symbol: "checklist", count: tasks.count)
            if tasks.isEmpty {
              Text("No AFS tasks in this scope.")
                .font(.system(size: scaled(12)))
                .foregroundStyle(.secondary)
                .padding(scaled(12))
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(cardFill)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else {
              ForEach(tasks, id: \.id) { task in
                taskCard(task, selected: previewDoc?.id == "task:\(task.id)")
              }
            }
          }

          VStack(alignment: .leading, spacing: scaled(8)) {
            sectionHeading("Proposals", symbol: "doc.badge.gearshape", count: proposals.count)
            if proposals.isEmpty {
              Text("No proposal files surfaced in this scope.")
                .font(.system(size: scaled(12)))
                .foregroundStyle(.secondary)
                .padding(scaled(12))
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(cardFill)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else {
              ForEach(proposals, id: \.id) { doc in
                proposalCard(doc, selected: previewDoc?.id == doc.id)
              }
            }
          }
        }
        .padding(scaled(14))
      }
      .frame(width: max(320, scaled(400)))
      .background(theme.sidebarSurface.opacity(0.45))

      Divider()

      if let previewDoc {
        AFSDocumentPreviewPane(
          document: previewDoc,
          showPromote: previewDoc.category != "task" && isPromotable(previewDoc),
          busyPromoting: model.busyItemID == previewDoc.id,
          onRevealFolder: { onOpenFolder($0) },
          onPromote: { model.promoteDocument(previewDoc) },
          onToast: { model.showToast($0) }
        )
      } else {
        Text("Select a task or proposal to preview it.")
          .font(.system(size: scaled(13)))
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
  }

  private func taskCard(_ task: AFSTaskEntry, selected: Bool) -> some View {
    let priorityValue = optInt(task.priority)
    let ownerValue = optString(task.owner)?.trimmingCharacters(in: .whitespacesAndNewlines)
    let taskIDValue = optString(task.taskID)?.trimmingCharacters(in: .whitespacesAndNewlines)
    let canEditStatus = taskIDValue != nil && !(taskIDValue?.isEmpty ?? true)
    let isBusy = model.busyItemID == task.id
    let taskURL = URL(fileURLWithPath: task.path)
    let normalizedStatus = task.status.lowercased()

    return VStack(alignment: .leading, spacing: scaled(6)) {
      HStack(alignment: .firstTextBaseline, spacing: scaled(6)) {
        Text(priorityValue.map { "P\($0)" } ?? "–")
          .font(.system(size: scaled(10.5), weight: .bold).monospaced())
          .foregroundStyle(priorityTint(priorityValue))
          .padding(.horizontal, 6)
          .padding(.vertical, 2)
          .background(Capsule().fill(priorityTint(priorityValue).opacity(0.15)))

        Text(task.title)
          .font(.system(size: scaled(12.5), weight: .semibold))
          .lineLimit(2)

        Spacer(minLength: 4)

        InfraTagPill(
          text: task.status.replacingOccurrences(of: "_", with: " "),
          tint: taskStatusTint(normalizedStatus),
          fontSize: scaled(10)
        )
      }

      HStack(spacing: scaled(6)) {
        if let ownerValue, !ownerValue.isEmpty {
          InfraTagPill(text: ownerValue, symbol: "person", fontSize: scaled(9.5))
        }
        if !task.project.isEmpty {
          InfraTagPill(text: task.project, symbol: "folder", fontSize: scaled(9.5))
        }
        if let updated = InfraFormatters.relativeDate(task.updatedAt) {
          Text(updated)
            .font(.system(size: scaled(10)).monospacedDigit())
            .foregroundStyle(.tertiary)
        }
        Spacer(minLength: 4)

        Button {
          onOpenFolder(taskURL.deletingLastPathComponent())
        } label: {
          Label("Reveal", systemImage: "folder")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)

        if canEditStatus {
          if isBusy {
            ProgressView().controlSize(.small)
          } else {
            let nextStatus = normalizedStatus == "pending" ? "in_progress" : (normalizedStatus == "in_progress" ? "done" : "pending")
            let nextLabel = nextStatus == "in_progress" ? "Start" : (nextStatus == "done" ? "Done" : "Reopen")
            Button(nextLabel) {
              model.updateTaskStatus(task, to: nextStatus)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)

            Menu {
              ForEach(AFSContext.statuses.filter { $0 != normalizedStatus }, id: \.self) { status in
                Button("Mark \(status.replacingOccurrences(of: "_", with: " ").capitalized)") {
                  model.updateTaskStatus(task, to: status)
                }
              }
            } label: {
              ScaledSymbol.image("ellipsis.circle", pointSize: scaled(13), weight: .medium)
                .frame(width: max(24, scaled(26)), height: max(24, scaled(26)))
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
          }
        }
      }
    }
    .padding(scaled(10))
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(selected ? theme.accent.opacity(0.14) : Color.primary.opacity(0.04))
    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 8, style: .continuous)
        .strokeBorder(selected ? theme.accent.opacity(0.45) : Color.primary.opacity(0.08))
    )
    .contentShape(Rectangle())
    .onTapGesture {
      model.selectedTaskOrProposalKey = "task:\(task.id)"
    }
  }

  private func proposalCard(_ doc: AFSDocumentEntry, selected: Bool) -> some View {
    VStack(alignment: .leading, spacing: scaled(4)) {
      HStack(spacing: scaled(6)) {
        Text(doc.title)
          .font(.system(size: scaled(12.5), weight: .semibold))
          .lineLimit(1)
        Spacer(minLength: 4)
        if let rel = InfraFormatters.relativeDate(doc.modifiedAt) {
          Text(rel)
            .font(.system(size: scaled(10)).monospacedDigit())
            .foregroundStyle(.tertiary)
        }
      }
      HStack(spacing: scaled(6)) {
        if !doc.project.isEmpty {
          InfraTagPill(text: doc.project, symbol: "folder", fontSize: scaled(9.5))
        }
        Spacer(minLength: 4)
        Button {
          onOpenFolder(URL(fileURLWithPath: doc.path).deletingLastPathComponent())
        } label: {
          Label("Reveal", systemImage: "folder")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
      }
      if !doc.snippet.isEmpty {
        Text(doc.snippet)
          .font(.system(size: scaled(11)))
          .foregroundStyle(.secondary)
          .lineLimit(2)
      }
    }
    .padding(scaled(10))
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(selected ? theme.accent.opacity(0.14) : Color.primary.opacity(0.04))
    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 8, style: .continuous)
        .strokeBorder(selected ? theme.accent.opacity(0.45) : Color.primary.opacity(0.08))
    )
    .contentShape(Rectangle())
    .onTapGesture {
      model.selectedTaskOrProposalKey = "doc:\(doc.id)"
    }
  }

  private func priorityTint(_ priority: Int?) -> Color {
    switch priority {
    case 0: return .red
    case 1: return .orange
    case 2: return theme.accent
    case 3: return .secondary
    default: return .secondary
    }
  }

  private func taskStatusTint(_ status: String) -> Color {
    switch status {
    case "in_progress": return .blue
    case "done": return .green
    case "failed": return .red
    default: return .orange
    }
  }

  // MARK: - Sessions & Subscriptions Facet

  private func sessionsFacet(_ snapshot: AFSExplorerResponse) -> some View {
    let trimmed = model.query.trimmingCharacters(in: .whitespacesAndNewlines)
    let sessions = snapshot.sessions.filter { session in
      guard !trimmed.isEmpty else { return true }
      return session.agent.localizedCaseInsensitiveContains(trimmed)
        || session.host.localizedCaseInsensitiveContains(trimmed)
        || session.project.localizedCaseInsensitiveContains(trimmed)
    }
    let subscriptions = snapshot.subscriptions.filter { sub in
      guard !trimmed.isEmpty else { return true }
      return sub.agent.localizedCaseInsensitiveContains(trimmed)
        || sub.project.localizedCaseInsensitiveContains(trimmed)
        || sub.topics.contains { $0.localizedCaseInsensitiveContains(trimmed) }
    }

    return ScrollView {
      VStack(alignment: .leading, spacing: scaled(16)) {
        VStack(alignment: .leading, spacing: scaled(10)) {
          sectionHeading("Live Sessions", symbol: "antenna.radiowaves.left.and.right", count: sessions.count)
          if sessions.isEmpty {
            Text("No registered AFS sessions in this scope.")
              .font(.system(size: scaled(12.5)))
              .foregroundStyle(.secondary)
              .padding(scaled(14))
              .frame(maxWidth: .infinity, alignment: .leading)
              .background(cardFill)
              .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
          } else {
            LazyVGrid(
              columns: [GridItem(.adaptive(minimum: scaled(330)), spacing: scaled(10), alignment: .top)],
              alignment: .leading,
              spacing: scaled(10)
            ) {
              ForEach(sessions, id: \.id) { session in
                sessionCard(session)
              }
            }
          }
        }

        VStack(alignment: .leading, spacing: scaled(10)) {
          sectionHeading("Topic Subscriptions", symbol: "bell.badge", count: subscriptions.count)
          if subscriptions.isEmpty {
            Text("No AFS topic subscriptions registered in this scope.")
              .font(.system(size: scaled(12.5)))
              .foregroundStyle(.secondary)
              .padding(scaled(14))
              .frame(maxWidth: .infinity, alignment: .leading)
              .background(cardFill)
              .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
          } else {
            LazyVGrid(
              columns: [GridItem(.adaptive(minimum: scaled(330)), spacing: scaled(10), alignment: .top)],
              alignment: .leading,
              spacing: scaled(10)
            ) {
              ForEach(subscriptions, id: \.id) { sub in
                subscriptionCard(sub)
              }
            }
          }
        }
      }
      .padding(scaled(16))
    }
  }

  private func sessionCard(_ session: AFSSessionEntry) -> some View {
    let style = AgentProviderStyle.of(session.agent.isEmpty ? session.host : session.agent)
    let seenText = InfraFormatters.relativeDate(session.lastSeenAt) ?? session.lastSeenAt
    let regText = InfraFormatters.relativeDate(session.registeredAt) ?? session.registeredAt
    let targetAgent = session.agent.isEmpty ? session.host : session.agent

    return VStack(alignment: .leading, spacing: scaled(8)) {
      HStack(spacing: scaled(7)) {
        Image(systemName: style.symbol)
          .font(.system(size: scaled(13)))
          .foregroundStyle(style.color)
        Text(targetAgent.isEmpty ? session.id : targetAgent)
          .font(.system(size: scaled(13), weight: .semibold))
          .lineLimit(1)
          .truncationMode(.middle)
        Spacer(minLength: 4)
        if !session.project.isEmpty {
          InfraTagPill(text: session.project, symbol: "folder", fontSize: scaled(10))
        }
      }

      HStack(spacing: scaled(8)) {
        if !session.host.isEmpty {
          InfraTagPill(text: session.host, symbol: "desktopcomputer", fontSize: scaled(10))
        }
        Text("Seen \(seenText)")
          .font(.system(size: scaled(10.5)).monospacedDigit())
          .foregroundStyle(.secondary)
          .help("Last seen: \(session.lastSeenAt) · Registered: \(regText)")
        Spacer()
        Button {
          model.composeToAgent(targetAgent, project: session.project)
        } label: {
          Label("Message Agent", systemImage: "paperplane")
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
      }
    }
    .padding(scaled(12))
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(cardFill)
    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
  }

  private func subscriptionCard(_ sub: AFSSubscriptionEntry) -> some View {
    let style = AgentProviderStyle.of(sub.agent)
    let updatedText = InfraFormatters.relativeDate(sub.updatedAt) ?? sub.updatedAt

    return VStack(alignment: .leading, spacing: scaled(8)) {
      HStack(spacing: scaled(7)) {
        Image(systemName: style.symbol)
          .font(.system(size: scaled(13)))
          .foregroundStyle(style.color)
        Text(sub.agent)
          .font(.system(size: scaled(13), weight: .semibold))
          .lineLimit(1)
        Spacer(minLength: 4)
        if !sub.project.isEmpty {
          InfraTagPill(text: sub.project, symbol: "folder", fontSize: scaled(10))
        }
      }

      if !sub.topics.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: scaled(5)) {
            ForEach(sub.topics, id: \.self) { topic in
              InfraTagPill(text: "#\(topic)", tint: theme.accent, fontSize: scaled(10))
            }
          }
        }
      }

      HStack {
        if !updatedText.isEmpty {
          Text("Updated \(updatedText)")
            .font(.system(size: scaled(10.5)).monospacedDigit())
            .foregroundStyle(.secondary)
        }
        Spacer()
        Button {
          model.composeToAgent(sub.agent, project: sub.project, topic: sub.topics.first ?? "")
        } label: {
          Label("Message Agent", systemImage: "paperplane")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
      }
    }
    .padding(scaled(12))
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(cardFill)
    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
  }

  private func sectionHeading(_ title: String, symbol: String, count: Int) -> some View {
    HStack(spacing: scaled(7)) {
      Label(title, systemImage: symbol)
        .font(.system(size: scaled(13), weight: .semibold))
      Text("\(count)")
        .font(.system(size: scaled(11), weight: .semibold).monospacedDigit())
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
        .padding(.vertical, 1)
        .background(Capsule().fill(Color.primary.opacity(0.07)))
    }
  }

  // MARK: - Type-Safe Contract Helpers

  private func optString(_ value: String?) -> String? { value }
  private func optInt(_ value: Int?) -> Int? { value }
  private func optInt64(_ value: Int64?) -> Int64? { value }
  private func optInt64(_ value: Int?) -> Int64? { value.map(Int64.init) }

  private func formatSizeBytes(_ bytes: Int64?) -> String? {
    guard let value = bytes, value > 0 else { return nil }
    return ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
  }

  private func formatSizeBytes(_ bytes: Int?) -> String? {
    guard let value = bytes, value > 0 else { return nil }
    return ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .file)
  }
}

// MARK: - Inline Document Preview Pane

private struct AFSDocumentPreviewPane: View {
  let document: AFSDocumentEntry
  let showPromote: Bool
  let busyPromoting: Bool
  let onRevealFolder: (URL) -> Void
  let onPromote: () -> Void
  let onToast: (String) -> Void

  @ObservedObject private var sidebarPrefs = SidebarPreferences.shared
  @State private var loadedContent: PreviewContent?
  @State private var folderItems: [FileEntry] = []
  @State private var loadedKey = ""

  private var docURL: URL { URL(fileURLWithPath: document.path) }
  private var isFolder: Bool {
    var isDir: ObjCBool = false
    return FileManager.default.fileExists(atPath: docURL.path, isDirectory: &isDir) && isDir.boolValue
  }
  private var scale: CGFloat { CGFloat(sidebarPrefs.uiScale) }
  private var theme: ResolvedAppTheme { sidebarPrefs.resolvedTheme }
  private var key: String { "\(document.path)|\(document.modifiedAt)" }

  private func scaled(_ value: CGFloat) -> CGFloat { (value * scale).rounded() }

  var body: some View {
    VStack(spacing: 0) {
      actionHeader
      Divider()
      previewBody
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .task(id: key) {
      let currentKey = key
      let url = docURL
      let folder = isFolder
      let result = await Task.detached(priority: .userInitiated) { () -> (PreviewContent?, [FileEntry]) in
        if folder {
          let entries = FileListing.load(url, hidden: false) ?? []
          let readme = entries.first {
            let name = $0.name.lowercased()
            return !$0.isFolder && (name == "readme.md" || name == "handoff.md" || name.hasSuffix(".md"))
          }
          return (readme.map { Preview.load($0.url) }, entries)
        }
        return (Preview.load(url), [])
      }.value
      guard !Task.isCancelled else { return }
      loadedContent = result.0
      folderItems = result.1
      loadedKey = currentKey
    }
  }

  private var actionHeader: some View {
    VStack(alignment: .leading, spacing: scaled(8)) {
      HStack(spacing: scaled(8)) {
        VStack(alignment: .leading, spacing: 2) {
          Text(document.title.isEmpty ? docURL.lastPathComponent : document.title)
            .font(.system(size: scaled(14), weight: .semibold))
            .lineLimit(1)
            .truncationMode(.middle)
          Text((document.path as NSString).abbreviatingWithTildeInPath)
            .font(.system(size: scaled(10.5), design: .monospaced))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
        }
        Spacer(minLength: 6)

        if case .document? = loadedContent {
          fontStepper(
            label: "\(Int(sidebarPrefs.markdownFontSize))pt",
            canDecrease: sidebarPrefs.markdownFontSize > SidebarPreferences.markdownFontSizeRange.lowerBound,
            canIncrease: sidebarPrefs.markdownFontSize < SidebarPreferences.markdownFontSizeRange.upperBound,
            onDecrease: { sidebarPrefs.stepMarkdownFontSize(-1) },
            onReset: { sidebarPrefs.resetMarkdownFontSize() },
            onIncrease: { sidebarPrefs.stepMarkdownFontSize(1) }
          )
        } else if case .text? = loadedContent {
          Button {
            sidebarPrefs.codeWrapLines.toggle()
          } label: {
            Image(systemName: "arrow.turn.down.left")
              .font(.system(size: scaled(10.5), weight: .semibold))
              .foregroundStyle(sidebarPrefs.codeWrapLines ? theme.accent : .secondary)
              .padding(.horizontal, 6)
              .padding(.vertical, 3)
              .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                  .fill(sidebarPrefs.codeWrapLines ? theme.accent.opacity(0.16) : Color.primary.opacity(0.06))
              )
          }
          .buttonStyle(.plain)
          .help(sidebarPrefs.codeWrapLines ? "Disable Word Wrap" : "Wrap Long Lines")

          fontStepper(
            label: "\(Int(sidebarPrefs.codeFontSize))pt",
            canDecrease: sidebarPrefs.codeFontSize > SidebarPreferences.codeFontSizeRange.lowerBound,
            canIncrease: sidebarPrefs.codeFontSize < SidebarPreferences.codeFontSizeRange.upperBound,
            onDecrease: { sidebarPrefs.stepCodeFontSize(-1) },
            onReset: { sidebarPrefs.resetCodeFontSize() },
            onIncrease: { sidebarPrefs.stepCodeFontSize(1) }
          )
        }
      }

      HStack(spacing: scaled(8)) {
        Button {
          onRevealFolder(isFolder ? docURL : docURL.deletingLastPathComponent())
        } label: {
          Label("Reveal Folder", systemImage: "folder")
        }
        .buttonStyle(.borderedProminent)

        Button {
          Editor.edit(docURL)
        } label: {
          Label("Open in Editor", systemImage: "square.and.pencil")
        }
        .buttonStyle(.bordered)

        if showPromote && !isFolder {
          Button {
            onPromote()
          } label: {
            if busyPromoting {
              ProgressView().controlSize(.mini)
            } else {
              Label("Promote to Knowledge", systemImage: "arrow.up.doc")
            }
          }
          .buttonStyle(.bordered)
          .disabled(busyPromoting)
        }

        Button {
          copyText(document.path)
          onToast("Copied path to clipboard")
        } label: {
          Label("Copy Path", systemImage: "doc.on.doc")
        }
        .buttonStyle(.bordered)

        Spacer()
      }
      .controlSize(scale >= 1.2 ? .regular : .small)
      .font(.system(size: scaled(11.5)))
    }
    .padding(.horizontal, scaled(14))
    .padding(.vertical, scaled(10))
    .background(Color.primary.opacity(0.02))
  }

  @ViewBuilder
  private var previewBody: some View {
    if loadedKey != key {
      ProgressView().controlSize(.small)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if isFolder && !folderItems.isEmpty && loadedContent == nil {
      ScrollView {
        VStack(alignment: .leading, spacing: scaled(6)) {
          Text("Folder Contents (\(folderItems.count))")
            .font(.system(size: scaled(12), weight: .semibold))
            .foregroundStyle(.secondary)
          ForEach(folderItems) { entry in
            HStack(spacing: scaled(6)) {
              FileIcon(url: entry.url, points: 16, modified: entry.modified)
              Text(entry.name).font(.system(size: scaled(12)))
              Spacer()
              if let size = entry.size {
                Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                  .font(.caption).foregroundStyle(.secondary)
              }
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
              if entry.isFolder { onRevealFolder(entry.url) } else { Editor.edit(entry.url) }
            }
          }
        }
        .padding(scaled(16))
      }
    } else if let content = loadedContent {
      switch content {
      case .document(let blocks):
        MarkdownDocumentView(
          blocks: blocks,
          base: isFolder ? docURL : docURL.deletingLastPathComponent(),
          open: { $0.perform() },
          fontSize: CGFloat(sidebarPrefs.markdownFontSize)
        )
      case .text(let text, let note, let spans):
        VStack(spacing: 0) {
          if let note {
            Text(note)
              .font(.caption)
              .foregroundStyle(.secondary)
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(.horizontal, 12)
              .padding(.vertical, 5)
            Divider()
          }
          AFSRawTextView(
            text: text,
            spans: spans,
            fontSize: CGFloat(sidebarPrefs.codeFontSize),
            wrapLines: sidebarPrefs.codeWrapLines,
            preferredScheme: theme.colorScheme
          )
        }
      case .image(let image):
        Image(nsImage: image)
          .resizable()
          .scaledToFit()
          .padding(16)
      default:
        Text(document.snippet.isEmpty ? "No inline preview available for this file." : document.snippet)
          .font(.system(size: scaled(12.5)))
          .foregroundStyle(.secondary)
          .textSelection(.enabled)
          .padding(scaled(20))
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      }
    } else {
      Text("File could not be read.")
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  private func fontStepper(
    label: String,
    canDecrease: Bool,
    canIncrease: Bool,
    onDecrease: @escaping () -> Void,
    onReset: @escaping () -> Void,
    onIncrease: @escaping () -> Void
  ) -> some View {
    HStack(spacing: 3) {
      Button(action: onDecrease) {
        Text("A-").font(.system(size: 10.5, weight: .medium)).padding(.horizontal, 2)
      }
      .disabled(!canDecrease)
      Button(action: onReset) {
        Text(label).font(.system(size: 10.5, weight: .semibold).monospacedDigit()).padding(.horizontal, 2)
      }
      Button(action: onIncrease) {
        Text("A+").font(.system(size: 10.5, weight: .medium)).padding(.horizontal, 2)
      }
      .disabled(!canIncrease)
    }
    .buttonStyle(.borderless)
    .padding(.horizontal, 6)
    .padding(.vertical, 2)
    .background(Capsule().fill(Color.primary.opacity(0.06)))
    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
  }
}

/// Selectable monospace text view honoring `codeFontSize`, `codeWrapLines`, and theme scheme.
private struct AFSRawTextView: NSViewRepresentable {
  let text: String
  let spans: [SyntaxSpan]
  var fontSize: CGFloat = 12
  var wrapLines: Bool = false
  var preferredScheme: ColorScheme? = nil

  final class Coordinator {
    var text = ""
    var spans: [SyntaxSpan] = []
    var fontSize: CGFloat = 12
    var wrapLines = false
    var isDark = false
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSTextView.scrollableTextView()
    scroll.drawsBackground = false
    let isDark = (preferredScheme ?? context.environment.colorScheme) == .dark
    scroll.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
    if let view = scroll.documentView as? NSTextView {
      view.isEditable = false
      view.isSelectable = true
      view.drawsBackground = false
      view.textContainerInset = NSSize(width: 12, height: 10)
      render(in: view, scroll: scroll, isDark: isDark, coordinator: context.coordinator)
    }
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    let coord = context.coordinator
    let isDark = (preferredScheme ?? context.environment.colorScheme) == .dark
    guard let view = scroll.documentView as? NSTextView,
          coord.text != text || coord.spans != spans || coord.fontSize != fontSize
            || coord.wrapLines != wrapLines || coord.isDark != isDark
    else { return }
    render(in: view, scroll: scroll, isDark: isDark, coordinator: coord)
  }

  private func render(in view: NSTextView, scroll: NSScrollView, isDark: Bool, coordinator: Coordinator) {
    let textChanged = coordinator.text != text
    let wrapChanged = coordinator.wrapLines != wrapLines || textChanged
    let styleChanged = textChanged || coordinator.spans != spans || coordinator.fontSize != fontSize || coordinator.isDark != isDark

    (coordinator.text, coordinator.spans, coordinator.fontSize, coordinator.wrapLines, coordinator.isDark) =
      (text, spans, fontSize, wrapLines, isDark)

    let appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
    scroll.appearance = appearance
    view.appearance = appearance

    if wrapChanged {
      view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
      if wrapLines {
        scroll.hasHorizontalScroller = false
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        let width = scroll.contentSize.width > 0 ? scroll.contentSize.width : 420
        view.frame.size.width = width
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
      } else {
        scroll.hasHorizontalScroller = true
        view.isHorizontallyResizable = true
        view.autoresizingMask = []
        view.textContainer?.widthTracksTextView = false
        view.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
      }
      if let container = view.textContainer {
        view.layoutManager?.ensureLayout(for: container)
      }
    }

    if textChanged {
      view.string = text
      view.scrollToBeginningOfDocument(nil)
    }

    if styleChanged {
      let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
      let baseColor = isDark
        ? NSColor(srgbRed: 0.90, green: 0.92, blue: 0.96, alpha: 1.0)
        : NSColor(srgbRed: 0.13, green: 0.15, blue: 0.19, alpha: 1.0)
      view.font = font
      view.textColor = baseColor
      if let storage = view.textStorage, storage.length > 0 {
        let fullRange = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.addAttribute(.font, value: font, range: fullRange)
        storage.addAttribute(.foregroundColor, value: baseColor, range: fullRange)
        for span in spans where NSMaxRange(span.range) <= storage.length {
          storage.addAttribute(.foregroundColor, value: Self.tokenColor(span.token, dark: isDark), range: span.range)
        }
        storage.endEditing()
      }
    }
  }

  private static func tokenColor(_ token: SyntaxToken, dark: Bool) -> NSColor {
    switch (token, dark) {
    case (.comment, true): return NSColor(srgbRed: 0.56, green: 0.60, blue: 0.68, alpha: 1.0)
    case (.comment, false): return NSColor(srgbRed: 0.42, green: 0.46, blue: 0.53, alpha: 1.0)
    case (.string, true): return NSColor(srgbRed: 0.62, green: 0.84, blue: 0.56, alpha: 1.0)
    case (.string, false): return NSColor(srgbRed: 0.13, green: 0.52, blue: 0.24, alpha: 1.0)
    case (.number, true): return NSColor(srgbRed: 0.96, green: 0.71, blue: 0.45, alpha: 1.0)
    case (.number, false): return NSColor(srgbRed: 0.76, green: 0.36, blue: 0.06, alpha: 1.0)
    case (.keyword, true): return NSColor(srgbRed: 0.94, green: 0.55, blue: 0.72, alpha: 1.0)
    case (.keyword, false): return NSColor(srgbRed: 0.69, green: 0.14, blue: 0.45, alpha: 1.0)
    case (.label, true): return NSColor(srgbRed: 0.52, green: 0.82, blue: 0.86, alpha: 1.0)
    case (.label, false): return NSColor(srgbRed: 0.08, green: 0.46, blue: 0.56, alpha: 1.0)
    }
  }
}
