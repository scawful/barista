import BaristaCore
import SwiftUI

struct HubTabView: View {
  @EnvironmentObject private var store: BaristaAppState
  @Environment(\.horizontalSizeClass) private var sizeClass
  @Environment(\.colorScheme) private var colorScheme
  @State private var approvalTarget: (review: ReviewEntry, decision: String)?
  @State private var approvalReason = ""
  @State private var replyAgent: AgentSessionEntry?
  @State private var replyText = ""
  @State private var showNewChatSheet = false
  @State private var newChatInitialProvider = "local"

  private enum RecentChatItem: Identifiable {
    case thread(ChatThreadEntry)
    case afs(AFSMessageEntry)

    var id: String {
      switch self {
      case .thread(let t): return "thread:\(t.id)"
      case .afs(let m): return "afs:\(m.id)"
      }
    }

    var sortDate: Date {
      switch self {
      case .thread(let t): return BaristaFormat.parseISO(t.updatedAt) ?? .distantPast
      case .afs(let m): return BaristaFormat.parseISO(m.timestamp) ?? .distantPast
      }
    }
  }

  private var recentChatItems: [RecentChatItem] {
    let threads = store.chatThreads
      .sorted { $0.updatedAt > $1.updatedAt }
      .prefix(2)
      .map(RecentChatItem.thread)
    let afs = store.afsMessages
      .sorted { $0.timestamp > $1.timestamp }
      .prefix(2)
      .map(RecentChatItem.afs)
    let combined = (threads + afs).sorted { lhs, rhs in
      if lhs.sortDate != rhs.sortDate {
        return lhs.sortDate > rhs.sortDate
      }
      if case .thread = lhs, case .afs = rhs { return true }
      return false
    }
    return Array(combined.prefix(2))
  }

  private var loadedLocalModels: [LocalModelEntry] {
    (store.localModels?.models ?? []).filter { $0.loaded && $0.kind != "embedding" }
  }

  private var localOnline: Bool {
    store.localModels?.lmStudioReachable == true || store.localModels?.ollamaReachable == true
  }

  private var activeRouteBadge: (label: String, icon: String, tint: Color) {
    switch store.connectionState {
    case .connected(let host):
      let lower = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      if lower == "127.0.0.1" || lower == "localhost" || lower == "::1" {
        return ("Local", "laptopcomputer", .green)
      }
      if BaristaPairing.isPrivateLANIPv4(host) || lower.hasSuffix(".local") {
        return ("LAN", "wifi", .green)
      }
      return ("Tailscale", "network", .blue)
    case .connecting, .idle:
      return ("Connecting…", "arrow.triangle.2.circlepath", .secondary)
    case .offline:
      return ("Offline", "wifi.exclamationmark", .orange)
    }
  }

  private var headerStatusDotColor: Color {
    if case .offline = store.connectionState { return .orange }
    if store.statusMessage?.isError == true { return .orange }
    switch store.connectionState {
    case .connected: return .green
    case .connecting, .idle: return .secondary
    case .offline: return .orange
    }
  }

  private func shouldShowStatusBanner(_ banner: (text: String, isError: Bool)) -> Bool {
    if case .offline(let msg) = store.connectionState, banner.isError, banner.text == msg {
      return false
    }
    return true
  }

  var body: some View {
    NavigationStack {
      Group {
        if !store.config.isConfigured {
          BaristaUnpairedView(
            onScanQR: { store.showQRScanner = true },
            onSettings: { store.showSettings = true }
          )
          .background(Color(.systemGroupedBackground).ignoresSafeArea())
        } else {
          List {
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
              }
            }

            if let banner = store.statusMessage, shouldShowStatusBanner(banner) {
              Section {
                HStack(spacing: BaristaTheme.Spacing.sm) {
                  Image(systemName: banner.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(banner.isError ? .orange : .green)
                  Text(banner.text)
                    .font(.subheadline)
                    .lineLimit(2)
                  Spacer()
                  Button {
                    store.statusMessage = nil
                  } label: {
                    Image(systemName: "xmark.circle.fill")
                      .foregroundStyle(.secondary)
                  }
                  .buttonStyle(.plain)
                }
              }
            }

            if let snap = store.snapshot {
              macHeaderSection(snap)

              let waitingAgents = snap.report.agents.filter { !$0.needs.isEmpty || $0.status == "waiting" }
              let reviews = snap.report.review
              if !waitingAgents.isEmpty || !reviews.isEmpty {
                needsAttentionSection(waitingAgents: waitingAgents, reviews: reviews)
              }

              recentActivitySectionIfNeeded(snap)
              infraSummarySection
              usageSummarySection(snap.report.tokens)
            } else if store.loading || store.connectionState == .connecting {
              HStack {
                Spacer()
                ProgressView("Connecting to Mac…")
                Spacer()
              }
              .padding(.vertical, 32)
              .listRowBackground(Color.clear)
            } else {
              ContentUnavailableView {
                Label("No Snapshot Yet", systemImage: "wifi.slash")
              } description: {
                Text("Pull down to refresh from \(store.config.candidateHosts.first ?? "your Mac").")
              } actions: {
                Button("Retry") { Task { await store.reconnect(force: true) } }
                  .buttonStyle(.bordered)
              }
              .listRowBackground(Color.clear)
            }
          }
          .listStyle(.insetGrouped)
          .scrollContentBackground(.hidden)
          .refreshable {
            if case .offline = store.connectionState {
              await store.reconnect(force: true)
            } else {
              await store.refresh(force: true)
            }
          }
      .frame(maxWidth: sizeClass == .regular ? 820 : .infinity)
      .frame(maxWidth: .infinity)
      .background(BaristaGroupedBackground())
        }
      }
      .navigationDestination(isPresented: $store.showInfra) {
        InfraView()
      }
      .navigationTitle("Barista")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button {
            store.showSettings = true
          } label: {
            Image(systemName: "gearshape")
          }
          .accessibilityLabel("Settings")
        }
        ToolbarItem(placement: .topBarTrailing) {
          Button {
            Task {
              if case .offline = store.connectionState {
                await store.reconnect(force: true)
              } else {
                await store.refresh(force: true)
              }
            }
          } label: {
            Image(systemName: "arrow.clockwise")
          }
          .disabled(store.loading || !store.config.isConfigured)
          .accessibilityLabel("Refresh")
        }
      }
      .alert(
        approvalTarget?.decision == "reject" ? "Reject Approval" : "Approve Request",
        isPresented: Binding(get: { approvalTarget != nil }, set: { if !$0 { approvalTarget = nil } })
      ) {
        TextField("Reason (--because)", text: $approvalReason)
        Button(approvalTarget?.decision == "reject" ? "Reject" : "Approve", role: approvalTarget?.decision == "reject" ? .destructive : nil) {
          if let target = approvalTarget {
            let reason = approvalReason.trimmingCharacters(in: .whitespacesAndNewlines)
            approvalReason = ""
            approvalTarget = nil
            if !reason.isEmpty {
              Task { await store.decideApproval(target.review, decision: target.decision, because: reason) }
            }
          }
        }
        Button("Cancel", role: .cancel) {
          approvalReason = ""
          approvalTarget = nil
        }
      } message: {
        Text(approvalTarget?.review.title ?? "")
      }
      .sheet(item: $replyAgent) { agent in
        NavigationStack {
          Form {
            Section(agent.displayTitle) {
              TextField("Message to send to session", text: $replyText, axis: .vertical)
                .lineLimit(3...8)
            }
          }
          .navigationTitle("Reply")
          .navigationBarTitleDisplayMode(.inline)
          .toolbar {
            ToolbarItem(placement: .cancellationAction) {
              Button("Cancel") { replyAgent = nil; replyText = "" }
            }
            ToolbarItem(placement: .confirmationAction) {
              Button("Send") {
                let msg = replyText.trimmingCharacters(in: .whitespacesAndNewlines)
                let rid = agent.runID
                replyAgent = nil
                replyText = ""
                Task { _ = await store.reply(runID: rid, message: msg) }
              }
              .disabled(replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
          }
        }
        .presentationDetents([.medium])
      }
      .sheet(isPresented: $showNewChatSheet) {
        NewChatSheet(initialProvider: newChatInitialProvider) { created in
          store.activeDirectChatID = created.id
          store.selectedTab = .chat
        }
        .environmentObject(store)
      }
    }
  }

  // MARK: - Section 1: Mac Status Header Card

  private func macHeaderSection(_ snap: PocketSnapshotEnvelope) -> some View {
    let workingCount = snap.report.agents.filter { $0.status == "working" }.count
    let hostName = snap.hostname.isEmpty ? "Mac" : snap.hostname
    let route = activeRouteBadge
    let tonalOpacity = BaristaTheme.tonalOpacity(for: colorScheme)
    let hairlineOpacity = BaristaTheme.hairlineOpacity(for: colorScheme)

    return Section {
      VStack(alignment: .leading, spacing: BaristaTheme.Spacing.md) {
        VStack(alignment: .leading, spacing: BaristaTheme.Spacing.xs) {
          HStack(spacing: BaristaTheme.Spacing.sm) {
            BaristaStatusDot(color: headerStatusDotColor, size: 8)
            Text(hostName)
              .font(.headline)
              .lineLimit(1)
            Spacer(minLength: BaristaTheme.Spacing.sm)
            Button {
              store.showSettings = true
            } label: {
              BaristaPill(text: route.label, icon: route.icon, tint: route.tint)
            }
            .buttonStyle(.plain)
            .layoutPriority(1)
            .accessibilityLabel("Connection route \(route.label)")
            Text("\(snap.report.agents.count) sessions")
              .font(.caption.monospacedDigit())
              .foregroundStyle(.secondary)
              .layoutPriority(1)
          }

          HStack(spacing: 5) {
            Text("\(workingCount) working")
              .font(.subheadline)
              .foregroundStyle(.secondary)
            Text("·")
              .font(.subheadline)
              .foregroundStyle(.tertiary)
            Button {
              store.showLocalModels = true
            } label: {
              HStack(spacing: 3) {
                Image(systemName: "cpu")
                  .font(.caption2)
                Text(localModelsHeaderLabel)
                  .lineLimit(1)
                  .truncationMode(.tail)
                Image(systemName: "chevron.right")
                  .font(.system(size: 9, weight: .semibold))
              }
              .font(.subheadline.weight(.medium))
              .foregroundStyle(loadedLocalModels.isEmpty ? Color.secondary : Color.green)
            }
            .buttonStyle(.plain)
          }
        }

        HStack(spacing: 10) {
          Button {
            newChatInitialProvider = "local"
            showNewChatSheet = true
          } label: {
            Label("New Chat", systemImage: "plus.bubble.fill")
              .font(.subheadline.weight(.semibold))
              .frame(maxWidth: .infinity)
              .padding(.vertical, 9)
              .foregroundStyle(Color.accentColor)
              .background(
                RoundedRectangle(cornerRadius: BaristaTheme.Radius.chip, style: .continuous)
                  .fill(Color.accentColor.opacity(tonalOpacity))
              )
              .overlay(
                RoundedRectangle(cornerRadius: BaristaTheme.Radius.chip, style: .continuous)
                  .stroke(Color.accentColor.opacity(hairlineOpacity), lineWidth: BaristaTheme.hairlineWidth)
              )
          }
          .buttonStyle(.plain)

          Button {
            store.openDispatch()
          } label: {
            Label("Dispatch", systemImage: "paperplane.fill")
              .font(.subheadline.weight(.semibold))
              .frame(maxWidth: .infinity)
              .padding(.vertical, 9)
              .foregroundStyle(.primary)
              .background(
                RoundedRectangle(cornerRadius: BaristaTheme.Radius.chip, style: .continuous)
                  .fill(Color(.tertiarySystemFill))
              )
              .overlay(
                RoundedRectangle(cornerRadius: BaristaTheme.Radius.chip, style: .continuous)
                  .stroke(Color(.separator).opacity(hairlineOpacity), lineWidth: BaristaTheme.hairlineWidth)
              )
          }
          .buttonStyle(.plain)
        }
      }
      .padding(.vertical, BaristaTheme.Spacing.xs)
    }
  }

  // MARK: - Section 2: Needs Attention

  private func needsAttentionSection(
    waitingAgents: [AgentSessionEntry],
    reviews: [ReviewEntry]
  ) -> some View {
    Section("Needs Attention (\(waitingAgents.count + reviews.count))") {
      ForEach(waitingAgents) { agent in
        VStack(alignment: .leading, spacing: 6) {
          HStack(spacing: BaristaTheme.Spacing.sm) {
            AgentAvatar(agent: agent.app, status: agent.status, size: 28)
            Text(agent.displayTitle)
              .font(.subheadline.weight(.semibold))
              .lineLimit(1)
            Spacer(minLength: BaristaTheme.Spacing.xs)
            BaristaPill(text: agent.displayAppName, tint: AgentIdentity.color(for: agent.app))
          }
          Text(agent.needs.isEmpty ? "Waiting for reply" : agent.needs)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(2)
          HStack(spacing: BaristaTheme.Spacing.sm) {
            if agent.isManaged {
              Button("Reply") { replyAgent = agent }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            } else {
              Button("Chat") {
                let target = AgentIdentity.shortHandle(for: agent.app)
                let direct = AgentIdentity.canonicalKey(for: agent.app) == "agy" && !agent.sessionID.isEmpty
                store.openChat(
                  target: target,
                  sessionID: agent.sessionID,
                  project: agent.cwd,
                  mode: direct ? "direct" : "afs"
                )
              }
              .buttonStyle(.borderedProminent)
              .controlSize(.small)
            }
            NavigationLink(agent.isManaged ? "Live Log" : "Open Session") {
              SessionDetailView(agent: agent)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
          }
        }
        .padding(.vertical, BaristaTheme.Spacing.xs)
      }

      ForEach(reviews) { rev in
        VStack(alignment: .leading, spacing: 6) {
          Text(rev.title.isEmpty ? rev.project : rev.title)
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
          Text(rev.reason)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(2)
          if rev.isApproval && !rev.requestID.isEmpty {
            HStack(spacing: BaristaTheme.Spacing.sm) {
              Button("Approve") {
                approvalTarget = (rev, "approve")
              }
              .buttonStyle(.borderedProminent)
              .tint(.green)
              .controlSize(.small)
              Button("Reject") {
                approvalTarget = (rev, "reject")
              }
              .buttonStyle(.bordered)
              .tint(.red)
              .controlSize(.small)
            }
          } else if !rev.path.isEmpty {
            Button("Preview File") {
              store.openFile(path: rev.path)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
          }
        }
        .padding(.vertical, BaristaTheme.Spacing.xs)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
          if rev.isApproval && !rev.requestID.isEmpty {
            Button("Reject", role: .destructive) { approvalTarget = (rev, "reject") }
            Button("Approve") { approvalTarget = (rev, "approve") }.tint(.green)
          }
        }
      }
    }
  }

  // MARK: - Section 3: Recent Activity

  @ViewBuilder
  private func recentActivitySectionIfNeeded(_ snap: PocketSnapshotEnvelope) -> some View {
    if !recentChatItems.isEmpty || !snap.shown.isEmpty {
      Section("Recent Activity") {
        ForEach(recentChatItems) { item in
          switch item {
          case .thread(let thread):
            Button {
              store.activeDirectChatID = thread.id
              store.selectedTab = .chat
            } label: {
              HStack(spacing: 10) {
                AgentAvatar(agent: thread.provider, status: thread.status == "thinking" ? "working" : nil, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                  HStack(spacing: 6) {
                    Text(thread.title.isEmpty ? AgentIdentity.chatProviderName(for: thread.provider) : thread.title)
                      .font(.subheadline.weight(.medium))
                      .foregroundStyle(.primary)
                      .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(BaristaFormat.relativeAge(thread.updatedAt))
                      .font(.caption2.monospacedDigit())
                      .foregroundStyle(.secondary)
                  }
                  Text("\(AgentIdentity.chatProviderName(for: thread.provider)) · \(thread.lastMessagePreview.isEmpty ? "Direct chat" : thread.lastMessagePreview)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
                Image(systemName: "chevron.right")
                  .font(.caption2)
                  .foregroundStyle(.tertiary)
              }
            }
            .buttonStyle(.plain)

          case .afs(let msg):
            Button {
              store.openChat(target: "all")
            } label: {
              HStack(spacing: 10) {
                AgentAvatar(agent: msg.fromAgent, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                  HStack(spacing: 4) {
                    Text(AgentIdentity.displayName(for: msg.fromAgent))
                      .font(.subheadline.weight(.medium))
                      .foregroundStyle(.primary)
                      .lineLimit(1)
                    if let recipients = formattedRecipients(for: msg) {
                      Text(recipients)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Text(BaristaFormat.shortTimestamp(msg.timestamp))
                      .font(.caption2.monospacedDigit())
                      .foregroundStyle(.secondary)
                  }
                  Text(msg.text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
                Image(systemName: "chevron.right")
                  .font(.caption2)
                  .foregroundStyle(.tertiary)
              }
            }
            .buttonStyle(.plain)
          }
        }

        ForEach(snap.shown.prefix(2)) { item in
          let hasNote = !item.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          Button {
            store.openFile(path: item.path)
          } label: {
            HStack(spacing: 10) {
              Circle()
                .fill(Color.accentColor.opacity(BaristaTheme.tonalOpacity(for: colorScheme)))
                .frame(width: 28, height: 28)
                .overlay(
                  Image(systemName: "doc.text")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                )
              VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                  Text(item.name)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                  Spacer(minLength: 4)
                  if !item.from.isEmpty {
                    Text(item.from)
                      .font(.caption2)
                      .foregroundStyle(.secondary)
                      .lineLimit(1)
                  }
                }
                Text(shownSubtitle(for: item))
                  .font(.caption)
                  .foregroundStyle(.secondary)
                  .lineLimit(1)
                  .truncationMode(hasNote ? .tail : .middle)
              }
              Image(systemName: "chevron.right")
                .font(.caption2)
                .foregroundStyle(.tertiary)
            }
          }
          .buttonStyle(.plain)
          .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button("Dismiss", role: .destructive) {
              Task { await store.dismissShown(item) }
            }
          }
        }
      }
    }
  }

  private var localModelsHeaderLabel: String {
    if loadedLocalModels.isEmpty {
      return localOnline ? "Local AI (0 loaded)" : "No local model"
    }
    if loadedLocalModels.count == 1 {
      return loadedLocalModels[0].displayName
    }
    return "\(loadedLocalModels[0].displayName) +\(loadedLocalModels.count - 1)"
  }

  private func formattedRecipients(for msg: AFSMessageEntry) -> String? {
    if msg.broadcast { return "-> All" }
    let parts = msg.toRaw
      .split(separator: ",")
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    guard !parts.isEmpty else { return nil }
    if parts.count > 2 {
      return "-> \(parts.count) agents"
    }
    let names = parts.map { AgentIdentity.displayName(for: $0) }
    return "-> \(names.joined(separator: ", "))"
  }

  private func shownSubtitle(for item: ShownEntry) -> String {
    let note = item.note.trimmingCharacters(in: .whitespacesAndNewlines)
    if !note.isEmpty {
      return note
    }
    let parentDir = URL(fileURLWithPath: item.path).deletingLastPathComponent().path
    return BaristaTheme.prettyPath(parentDir)
  }

  // MARK: - Section 3.5: Infra & Trainings Summary

  private var infraSummarySection: some View {
    let infra = store.infraSnapshot
    let machines = infra?.machines ?? []
    let onlineCount = machines.filter(\.online).count
    let latestTraining = infra?.trainings.first
    let gpuNode = machines.first(where: { $0.online && $0.gpu != nil }) ?? machines.first(where: { $0.gpu != nil })

    return Section("Infra & Trainings") {
      NavigationLink {
        InfraView()
      } label: {
        VStack(alignment: .leading, spacing: 8) {
          if let run = latestTraining {
            let badge = InfraView.trainingStatusBadge(run.status)
            HStack(spacing: BaristaTheme.Spacing.sm) {
              BaristaStatusDot(color: badge.tint, size: 7)
              Text(run.name)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
              Spacer(minLength: 4)
              BaristaPill(text: badge.label, tint: badge.tint)
            }

            HStack(spacing: 8) {
              if let maxSteps = run.maxSteps, maxSteps > 0 {
                Text("Step \(run.step)/\(maxSteps)")
                  .font(.caption.monospacedDigit())
                  .foregroundStyle(.secondary)
              } else if run.step > 0 {
                Text("Step \(run.step)")
                  .font(.caption.monospacedDigit())
                  .foregroundStyle(.secondary)
              }
              if let loss = run.latestLoss {
                Text(String(format: "· loss %.3f", loss))
                  .font(.caption.monospacedDigit())
                  .foregroundStyle(.secondary)
              }
              Spacer()
              Text(run.host)
                .font(.caption2)
                .foregroundStyle(.tertiary)
            }
          } else {
            HStack(spacing: BaristaTheme.Spacing.sm) {
              Image(systemName: "server.rack")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.accentColor)
              Text(store.infraLoading && infra == nil ? "Checking nodes & trainings…" : "GPU Nodes & Trainings")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
              Spacer()
            }
          }

          HStack(spacing: 8) {
            if !machines.isEmpty {
              Text("\(onlineCount)/\(machines.count) machines online")
                .font(.caption)
                .foregroundStyle(onlineCount > 0 ? .green : .orange)
            } else {
              Text("Tap to inspect cluster")
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            if let gpu = gpuNode?.gpu {
              Text("· \(gpuNode?.name ?? "GPU") \(gpu.utilizationPct)%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
          }
        }
        .padding(.vertical, BaristaTheme.Spacing.xs)
      }
    }
  }

  // MARK: - Section 4: Usage Summary Card

  private func usageSummarySection(_ tokens: TokenReportEntry) -> some View {
    Section("Usage") {
      NavigationLink {
        TokenomicsView()
      } label: {
        VStack(alignment: .leading, spacing: 10) {
          HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
              Text("Today")
                .font(.caption)
                .foregroundStyle(.secondary)
              Text(BaristaFormat.count(tokens.today.total))
                .font(.title3.bold().monospacedDigit())
              if let usd = tokens.today.costUSD {
                Text(BaristaFormat.cost(usd))
                  .font(.caption.weight(.medium).monospacedDigit())
                  .foregroundStyle(.green)
              }
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 2) {
              Text("7 Days")
                .font(.caption)
                .foregroundStyle(.secondary)
              Text(BaristaFormat.count(tokens.week.total))
                .font(.title3.bold().monospacedDigit())
              if let usd = tokens.week.costUSD {
                Text(BaristaFormat.cost(usd))
                  .font(.caption.weight(.medium).monospacedDigit())
                  .foregroundStyle(.green)
              }
            }
          }

          let activeApps = tokens.byApp
            .filter { $0.week.total > 0 || $0.today.total > 0 }
            .sorted { $0.week.total > $1.week.total }
          if !activeApps.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
              HStack(spacing: 6) {
                ForEach(activeApps) { appRow in
                  HStack(spacing: 5) {
                    BaristaStatusDot(color: AgentIdentity.color(for: appRow.app), size: 6)
                    Text(AgentIdentity.modelLaneName(for: appRow.app))
                      .font(.caption2.weight(.medium))
                    Text(BaristaFormat.count(appRow.week.total))
                      .font(.caption2.monospacedDigit())
                      .foregroundStyle(.secondary)
                  }
                  .padding(.horizontal, 8)
                  .padding(.vertical, 3.5)
                  .background(Capsule().fill(Color(.tertiarySystemFill)))
                }
              }
            }
          }

          if let quota = tokens.codexQuota {
            let rem5 = quota.primaryRemainingPercent ?? quota.primaryUsedPercent.map { max(0, 100 - $0) }
            let remWk = quota.secondaryRemainingPercent ?? quota.secondaryUsedPercent.map { max(0, 100 - $0) }
            if rem5 != nil || remWk != nil {
              VStack(alignment: .leading, spacing: 5) {
                if let plan = quota.planType, !plan.isEmpty {
                  Text("Codex \(plan.capitalized)")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                }
                HStack(spacing: 12) {
                  if let rem5 {
                    VStack(alignment: .leading, spacing: 3) {
                      HStack {
                        Text("5h")
                          .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Int(rem5.rounded()))%")
                          .foregroundStyle(rem5 <= 20 ? .orange : .green)
                      }
                      .font(.caption2.weight(.medium).monospacedDigit())
                      compactQuotaBar(remaining: rem5)
                    }
                  }
                  if let remWk {
                    VStack(alignment: .leading, spacing: 3) {
                      HStack {
                        Text("Wk")
                          .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Int(remWk.rounded()))%")
                          .foregroundStyle(remWk <= 20 ? .orange : .green)
                      }
                      .font(.caption2.weight(.medium).monospacedDigit())
                      compactQuotaBar(remaining: remWk)
                    }
                  }
                }
              }
              .padding(.top, 2)
            }
          }
        }
        .padding(.vertical, BaristaTheme.Spacing.xs)
      }
    }
  }

  private func compactQuotaBar(remaining: Double) -> some View {
    let clamped = max(0, min(100, remaining))
    let tint: Color = clamped <= 15 ? .red : (clamped <= 35 ? .orange : .green)
    return GeometryReader { geo in
      ZStack(alignment: .leading) {
        Capsule()
          .fill(Color(.tertiarySystemFill))
        Capsule()
          .fill(tint)
          .frame(width: max(clamped > 0 ? 3 : 0, geo.size.width * CGFloat(clamped / 100.0)))
      }
    }
    .frame(height: 4)
  }
}
