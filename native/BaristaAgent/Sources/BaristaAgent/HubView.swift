import AppKit
import Charts
import CoreImage.CIFilterBuiltins
import SwiftUI

/// The Hub, shown in place of the listing: what waits on you, files agents
/// showed you, running sessions, handoffs, docs to review, AFS activity, and
/// token use. `HubModel` runs `agent_hub.py` when the page appears and every
/// 30 s while it shows; `ShownItems` is checked every 3 s.
struct HubView: View {
  @ObservedObject var state: BrowserState
  @ObservedObject private var model: HubModel
  @ObservedObject private var shown: ShownItems
  @ObservedObject private var infra = InfraModel.shared
  /// Runs before a row reveals something in Files, so the window can trade
  /// the page for the listing.
  private let onReveal: () -> Void
  @State private var expanded: Set<HubSection> = []
  @State private var allNeeds = false
  @State private var activeSheet: HubSheet?
  @State private var projects: [HubProject] = []
  @State private var actionStatus: (text: String, isError: Bool)?

  private static let needsLimit = 12
  /// Needs You rows flow into columns at least this wide.
  private static let needsColumn: CGFloat = 320

  init(state: BrowserState, model: HubModel = .shared, onReveal: @escaping () -> Void = {}) {
    _state = ObservedObject(wrappedValue: state)
    _model = ObservedObject(wrappedValue: model)
    _shown = ObservedObject(wrappedValue: model.shown)
    self.onReveal = onReveal
  }

  var body: some View {
    VStack(spacing: 0) {
      header
      Divider()
      GeometryReader { geometry in
        ScrollView {
          VStack(alignment: .leading, spacing: 12) {
            notices
            if let snapshot = model.snapshot {
              needsCard
              columns(snapshot, width: geometry.size.width)
            } else {
              emptyState
              shownCard
            }
          }
          .padding(12)
          .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    }
    .task { await poll() }
    .sheet(item: $activeSheet) { sheetView($0) }
  }

  private var now: Date { model.now }

  /// Runs while the page shows; SwiftUI cancels it when the page goes away.
  private func poll() async {
    model.appeared()
    if infra.snapshot == nil { infra.refresh(force: false) }
    var ticks = 0
    while !Task.isCancelled {
      try? await Task.sleep(nanoseconds: UInt64(HubModel.tickInterval * 1_000_000_000))
      if Task.isCancelled { break }
      model.tick()
      ticks += 1
      if ticks % 10 == 0 {
        infra.refresh(force: false)
      }
    }
  }

  // MARK: Header and notices

  private var header: some View {
    HStack(spacing: 8) {
      Label("Hub", systemImage: "square.grid.2x2").font(.headline)
      if let updated = model.updated {
        Text("Updated \(updated.formatted(date: .omitted, time: .shortened))")
          .font(.caption).foregroundStyle(.secondary)
          .help(updatedHelp(updated))
      }
      if let activeRun = (infra.snapshot?.trainings ?? []).first(where: { $0.status.lowercased() == "running" }) {
        Button { BrowserController.shared.showInfra() } label: {
          HStack(spacing: 4) {
            Circle().fill(Color.green).frame(width: 6, height: 6)
            Text(activeRun.maxSteps.map { "\(activeRun.name) · \(activeRun.step)/\($0)" } ?? "\(activeRun.name) · step \(activeRun.step)")
              .font(.caption2.weight(.medium).monospacedDigit())
              .lineLimit(1)
          }
          .padding(.horizontal, 7).padding(.vertical, 3)
          .background(Capsule().fill(Color.green.opacity(0.14)))
          .foregroundStyle(.green)
        }
        .buttonStyle(.plain)
        .help("Live training on \(activeRun.host) — click to open Infra & Trainings")
      }
      Spacer()
      if model.loading || infra.loading { ProgressView().controlSize(.small) }
      Button { KinoHandoff.open([]) } label: { Label("Kino", systemImage: "film.stack") }
        .buttonStyle(.borderless)
        .help("Open Standalone Kino AI Studio")
      Button { state.openInfraTab() } label: { Label("Infra", systemImage: "cpu") }
        .buttonStyle(.borderless)
        .help("Open Infra & Trainings (⇧⌘I)")
      Button { openDispatch(provider: "auto") } label: { Label("Dispatch", systemImage: "paperplane") }
        .buttonStyle(.borderless)
        .help("Launch a provider-agnostic agent run in tmux")
      Button { activeSheet = .pairQR } label: { Label("Pair QR", systemImage: "qrcode") }
        .buttonStyle(.borderless)
        .help("Show QR code to pair the Barista iOS app")
      Button { openPocketHub() } label: { Label("Pocket", systemImage: "iphone.and.arrow.forward") }
        .buttonStyle(.borderless)
        .help("Open Tailscale Pocket Hub web UI (right-click for controls)")
        .contextMenu {
          Button("Open Pocket Hub") { openPocketHub() }
          Button("Pair iOS App (QR)…") { activeSheet = .pairQR }
          Button("Copy Pocket URL") {
            if let url = HubDispatch.pocketURL() {
              copyText(url.absoluteString)
              setStatus("Copied Pocket Hub URL", isError: false)
            } else {
              runPocketCommand("url") { text in
                copyText(text)
                setStatus("Copied Pocket Hub URL", isError: false)
              }
            }
          }
          Divider()
          Button("Start / Restart Pocket Hub") {
            runPocketCommand("restart") { _ in setStatus("Pocket Hub started", isError: false) }
          }
          Button("Stop Pocket Hub") {
            runPocketCommand("stop") { _ in setStatus("Pocket Hub stopped", isError: false) }
          }
        }
      Button {
        model.refresh(force: true)
        infra.refresh(force: true)
      } label: { Label("Refresh", systemImage: "arrow.clockwise") }
        .buttonStyle(.borderless)
        .disabled(model.loading)
        .help("Refresh Hub (⌘R; auto-refreshes every 30 s while open)")
    }
    .padding(8)
  }

  private func updatedHelp(_ updated: Date) -> String {
    var lines = ["Read \(updated.formatted(date: .abbreviated, time: .standard))"]
    if let generated = model.snapshot?.generatedAt {
      lines.append("Generated \(generated.formatted(date: .abbreviated, time: .standard))")
    }
    lines.append(HubFormat.tilde(model.script.path))
    return lines.joined(separator: "\n")
  }

  @ViewBuilder
  private var notices: some View {
    if let status = actionStatus {
      HStack(spacing: 6) {
        Image(systemName: status.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
          .foregroundStyle(status.isError ? .orange : .green)
        Text(status.text).font(.caption).foregroundStyle(.primary).textSelection(.enabled)
        Spacer(minLength: 4)
        Button { actionStatus = nil } label: { Image(systemName: "xmark").font(.caption2) }
          .buttonStyle(.borderless)
      }
      .padding(.horizontal, 8).padding(.vertical, 5)
      .background(RoundedRectangle(cornerRadius: 6).fill((status.isError ? Color.orange : Color.green).opacity(0.10)))
    }
    if let problem = model.problem, model.snapshot != nil {
      notice(problem + (model.updated.map { " Showing the result from \($0.formatted(date: .omitted, time: .shortened))." } ?? ""))
    }
    if let errors = model.snapshot?.errors, !errors.isEmpty {
      VStack(alignment: .leading, spacing: 2) {
        ForEach(Array(errors.prefix(5).enumerated()), id: \.offset) { _, error in notice(error) }
        if errors.count > 5 {
          Text("and \(errors.count - 5) more").font(.caption).foregroundStyle(.tertiary).padding(.leading, 22)
        }
      }
    }
  }

  private func notice(_ text: String) -> some View {
    Label {
      Text(text).textSelection(.enabled)
    } icon: {
      Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
    }
    .font(.caption)
    .foregroundStyle(.secondary)
  }

  /// No snapshot yet: the first run is going, or it failed.
  private var emptyState: some View {
    VStack(spacing: 8) {
      if let problem = model.problem {
        Image(systemName: "exclamationmark.triangle").font(.system(size: 26, weight: .light)).foregroundStyle(.secondary)
        Text("No Hub Data").font(.headline)
        Text(problem).font(.callout).foregroundStyle(.secondary)
          .multilineTextAlignment(.center).textSelection(.enabled)
        Button("Refresh") { model.refresh(force: true) }.disabled(model.loading)
      } else {
        ProgressView().controlSize(.small)
        Text("Reading agent_hub.py…").font(.callout).foregroundStyle(.secondary)
      }
    }
    .padding(24)
    .frame(maxWidth: .infinity)
    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
  }

  // MARK: Layout

  private func columns(_ snapshot: HubSnapshot, width: CGFloat) -> some View {
    HStack(alignment: .top, spacing: 12) {
      ForEach(Array(HubLayout.columns(width: width).enumerated()), id: \.offset) { _, sections in
        VStack(spacing: 12) {
          ForEach(sections, id: \.self) { card($0, snapshot) }
        }
        .frame(maxWidth: .infinity, alignment: .top)
      }
    }
  }

  @ViewBuilder
  private func card(_ section: HubSection, _ snapshot: HubSnapshot) -> some View {
    switch section {
    case .shown: shownCard
    case .agents: agentsCard(snapshot.agents, providers: snapshot.providers)
    case .trainings: trainingsCard
    case .handoffs: handoffsCard(snapshot.handoffs)
    case .review: reviewCard(snapshot.review)
    case .afs: afsCard(snapshot.afs)
    case .tokens:
      HubCard(title: section.title, symbol: section.symbol) {
        if snapshot.tokens.isEmpty {
          placeholder("No token use recorded.")
        } else {
          HubTokensView(tokens: snapshot.tokens)
        }
      }
    }
  }

  private func limited<T>(_ items: [T], _ section: HubSection) -> [T] {
    expanded.contains(section) ? items : Array(items.prefix(section.limit))
  }

  @ViewBuilder
  private func showAll(_ section: HubSection, count: Int) -> some View {
    if count > section.limit {
      let open = expanded.contains(section)
      Button(open ? "Show Fewer" : "Show All \(count)") {
        if open { expanded.remove(section) } else { expanded.insert(section) }
      }
      .buttonStyle(.link).font(.caption).padding(.leading, 6).padding(.top, 2)
    }
  }

  private func placeholder(_ text: LocalizedStringKey) -> some View {
    Text(text).font(.callout).foregroundStyle(.secondary)
      .padding(.horizontal, 6).padding(.vertical, 2)
      .frame(maxWidth: .infinity, alignment: .leading)
  }

  // MARK: Needs You

  private var needsCard: some View {
    let needs = model.needs
    let visible = allNeeds ? needs : Array(needs.prefix(Self.needsLimit))
    return HubCard(title: "Needs You", symbol: "hand.raised", count: needs.isEmpty ? nil : needs.count, accent: true) {
      if needs.isEmpty {
        Label("Nothing waiting on you", systemImage: "checkmark.circle")
          .foregroundStyle(.secondary).padding(.horizontal, 6).padding(.vertical, 2)
      } else {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.needsColumn), spacing: 8, alignment: .top)],
                  alignment: .leading, spacing: 0) {
          ForEach(visible) { needRow($0) }
        }
        if needs.count > Self.needsLimit {
          Button(allNeeds ? "Show Fewer" : "Show All \(needs.count)") { allNeeds.toggle() }
            .buttonStyle(.link).font(.caption).padding(.leading, 6).padding(.top, 2)
        }
      }
    }
  }

  @ViewBuilder
  private func needRow(_ need: HubNeed) -> some View {
    switch need {
    case .agent(let agent):
      agentRow(agent, showApp: true)
    case .review(let review):
      reviewRow(review, showDismiss: true)
    case .handoff(let handoff):
      HubRow(mark: .symbol("arrow.right.circle"), title: title(handoff.title, handoff.path),
             detail: handoff.from.isEmpty ? "" : "from \(handoff.from)",
             chips: chips(project: handoff.project, status: handoff.status),
             time: handoff.time, now: now, help: help(handoff.title, handoff.path), missing: missing(handoff.path)) {
        openOrReveal(handoff.path)
      }
      .contextMenu {
        Button("Dismiss from Needs You") { model.dismiss(handoff.key) }
        Divider()
        fileMenu(handoff.path)
      }
    }
  }

  // MARK: Shown to You

  private var shownCard: some View {
    let items = shown.items
    return HubCard(title: HubSection.shown.title, symbol: HubSection.shown.symbol, count: items.isEmpty ? nil : items.count) {
      if !items.isEmpty {
        Button("Clear All") { shown.clear() }
          .buttonStyle(.borderless).font(.caption)
          .help("Empty Shown to You; the files stay where they are")
      }
    } content: {
      if items.isEmpty {
        placeholder("Nothing yet. Agents put files here with `barista-agent show PATH --note TEXT`.")
      } else {
        ForEach(limited(items, .shown)) { item in
          HStack(alignment: .top, spacing: 0) {
            HubRow(mark: .file(item.path), title: item.name, detail: item.note, detailLines: 2,
                   chips: item.from.isEmpty ? [] : [HubChip(item.from, tint: .accentColor)],
                   time: item.time, now: now, help: HubFormat.tilde(item.path), missing: missing(item.path)) {
              openShown(item)
            }
            Button { shown.remove(item.id) } label: {
              Image(systemName: "xmark.circle.fill").frame(width: 20, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.tertiary)
            .help("Remove from Shown to You")
          }
          .contextMenu {
            Button("Remove from Shown to You") { shown.remove(item.id) }
            Divider()
            fileMenu(item.path)
          }
        }
        showAll(.shown, count: items.count)
      }
    }
  }

  // MARK: Agents

  private func agentsCard(_ agents: [HubAgent], providers: [HubProvider]) -> some View {
    let groups = HubAgent.grouped(agents)
    return HubCard(title: HubSection.agents.title, symbol: HubSection.agents.symbol,
                   count: agents.isEmpty ? nil : agents.count) {
      if !providers.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 6) {
            ForEach(providers) { prov in
              Button { openDispatch(provider: prov.id) } label: {
                HStack(spacing: 4) {
                  Circle().fill(prov.available ? Color.green : Color.secondary.opacity(0.4))
                    .frame(width: 6, height: 6)
                  Text(prov.title).font(.caption2).lineLimit(1)
                }
                .padding(.horizontal, 7).padding(.vertical, 3)
                .background(Capsule().fill(Color.primary.opacity(0.06)))
              }
              .buttonStyle(.plain)
              .help(prov.detail)
            }
          }
          .padding(.horizontal, 6).padding(.bottom, 4)
        }
      }
      if groups.isEmpty {
        placeholder("No agent sessions.")
      } else {
        ForEach(groups) { group in
          VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
              Text(group.app.title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
              Text(summary(group.agents)).font(.caption).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 6).padding(.top, 4).padding(.bottom, 1)
            ForEach(expanded.contains(.agents) ? group.agents : Array(group.agents.prefix(HubSection.agents.limit))) {
              agentRow($0, showApp: false)
            }
          }
        }
        if groups.contains(where: { $0.agents.count > HubSection.agents.limit }) {
          showAll(.agents, count: agents.count)
        }
      }
    }
  }

  /// `2 working · 1 waiting`
  private func summary(_ agents: [HubAgent]) -> String {
    HubAgentStatus.allCases.compactMap { status in
      let count = agents.filter { $0.status == status }.count
      return count == 0 ? nil : "\(count) \(status.rawValue)"
    }
    .joined(separator: " · ")
  }

  private func agentRow(_ agent: HubAgent, showApp: Bool) -> some View {
    var chips: [HubChip] = []
    if showApp { chips.append(HubChip(agent.app.title)) }
    if agent.isManaged { chips.append(HubChip("managed", tint: .blue)) }
    if agent.status == .waiting { chips.append(HubChip("waiting", tint: .orange)) }
    let primaryTitle = agent.status == .waiting
      ? (agent.name.isEmpty ? agent.shownTitle : agent.name)
      : agent.shownTitle
    let waitingDetail = !agent.needs.isEmpty
      ? agent.needs
      : (!agent.title.isEmpty && agent.title != agent.name ? agent.title : "")
    let cwdDetail = agent.cwd.isEmpty ? "" : HubFormat.tilde(agent.cwd)
    let detail = agent.status == .waiting ? (waitingDetail.isEmpty ? cwdDetail : waitingDetail) : cwdDetail
    let help = [
      agent.name,
      agent.status.rawValue,
      !agent.focus.isEmpty ? "Click to focus \(agent.app.title)" : (agent.isManaged ? "Click to view live log" : nil),
      agent.cwd.isEmpty ? nil : HubFormat.tilde(agent.cwd),
    ]
      .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    let canLiveControl = agent.isManaged && (agent.status == .working || agent.status == .waiting)
    let availableProviders = (model.snapshot?.providers ?? []).filter(\.available)
    return HubRow(mark: .status(agent.status), title: primaryTitle,
                  detail: detail, chips: chips,
                  time: agent.updated, now: now, help: help,
                  missing: !agent.isManaged && agent.focus.isEmpty && missing(agent.target)) {
      if !agent.focus.isEmpty {
        launch("/bin/zsh", ["-lc", agent.focus], quiet: true)
      } else if agent.isManaged {
        activeSheet = .log(agent)
      } else if exists(agent.cwd) {
        reveal(agent.cwd)
      } else {
        reveal(agent.path)
      }
    }
    .contextMenu {
      if !agent.focus.isEmpty {
        Button("Focus Session") { launch("/bin/zsh", ["-lc", agent.focus], quiet: true) }
      }
      if agent.isManaged {
        Button("View Live Log") { activeSheet = .log(agent) }
        if canLiveControl && !agent.tmux.isEmpty {
          Button("Reply…") { activeSheet = .reply(agent) }
        }
        if !availableProviders.isEmpty {
          Menu("Hand Off To") {
            ForEach(availableProviders) { prov in
              Button(prov.title) { performHandoff(runID: agent.runID, to: prov.id) }
            }
          }
        }
        if !agent.tmux.isEmpty {
          Button("Attach in Terminal") { ActionRunner.openTerminal("tmux", arguments: ["attach", "-t", agent.tmux]) }
        }
        if canLiveControl {
          Button("Stop Run") { performStop(runID: agent.runID) }
        }
        Divider()
      }
      if exists(agent.cwd) {
        Button("Show Working Folder") { reveal(agent.cwd) }
      }
      if exists(agent.path), agent.path != agent.cwd {
        Button("View Transcript") { revealWithPreview(agent.path) }
      }
      if !agent.target.isEmpty {
        Divider()
        fileMenu(agent.target)
      }
    }
  }

  // MARK: Trainings & Models

  private var trainingsCard: some View {
    let snap = infra.snapshot
    let runs = snap?.trainings ?? []
    let visibleRuns = expanded.contains(.trainings) ? runs : Array(runs.prefix(HubSection.trainings.limit))
    let plan = snap?.modelPlan ?? []
    let registry = snap?.modelRegistry ?? []
    let datasets = snap?.datasets ?? []

    return HubCard(title: HubSection.trainings.title, symbol: HubSection.trainings.symbol,
                   count: runs.isEmpty ? nil : runs.count) {
      Button("Infra & Plan →") { BrowserController.shared.showInfra() }
        .buttonStyle(.borderless).font(.caption)
        .help("Open Infra & Trainings (⇧⌘I)")
    } content: {
      if snap == nil {
        placeholder(infra.loading ? "Probing training runs and Mac registry…" : "Infra snapshot not loaded yet.")
      } else {
        if visibleRuns.isEmpty {
          placeholder("No training runs found.")
        } else {
          ForEach(visibleRuns) { run in
            Button { BrowserController.shared.showInfra() } label: {
              HStack(spacing: 8) {
                Circle()
                  .fill(run.status.lowercased() == "running" ? Color.green : (run.status.lowercased() == "failed" ? Color.red : Color.blue))
                  .frame(width: 7, height: 7)
                VStack(alignment: .leading, spacing: 2) {
                  HStack(spacing: 5) {
                    Text(run.name).lineLimit(1).truncationMode(.middle)
                    Text(run.host)
                      .font(.caption2).foregroundStyle(.secondary)
                      .padding(.horizontal, 5).padding(.vertical, 1)
                      .background(Capsule().fill(Color.primary.opacity(0.08)))
                      .fixedSize()
                  }
                  if !run.summary.isEmpty {
                    Text(run.summary)
                      .font(.caption).foregroundStyle(.secondary)
                      .lineLimit(1).truncationMode(.tail)
                  }
                }
                Spacer(minLength: 4)
                if let maxSteps = run.maxSteps, maxSteps > 0, run.step > 0 {
                  Text("\(run.step)/\(maxSteps)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(run.status.lowercased() == "running" ? .green : .secondary)
                }
              }
              .padding(.horizontal, 6).padding(.vertical, 4)
              .frame(maxWidth: .infinity, alignment: .leading)
              .contentShape(Rectangle())
            }
            .buttonStyle(HubRowStyle())
            .help([run.name, run.status, run.host, run.summary, run.path].filter { !$0.isEmpty }.joined(separator: "\n"))
          }
          showAll(.trainings, count: runs.count)
        }

        if !plan.isEmpty || !registry.isEmpty {
          Divider().padding(.vertical, 4)
          VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
              Text("Model Portfolio & Mac Registry")
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
              Spacer()
              if !registry.isEmpty {
                let onDisk = registry.filter(\.existsOnDisk).count
                Text("\(onDisk)/\(registry.count) on Mac")
                  .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
              }
            }
            .padding(.horizontal, 6)

            ForEach(plan.prefix(6)) { slot in
              Button { BrowserController.shared.showInfra() } label: {
                HStack(spacing: 6) {
                  if let prio = slot.priority {
                    Text("#\(prio)")
                      .font(.caption2.weight(.bold).monospacedDigit())
                      .foregroundStyle(Color.accentColor)
                      .frame(width: 20, alignment: .leading)
                  }
                  Text(slot.slot)
                    .font(.caption.weight(.medium)).lineLimit(1)
                  Spacer(minLength: 4)
                  Text(slot.status)
                    .font(.caption2)
                    .foregroundStyle(slot.status.lowercased().hasPrefix("running") || slot.status.lowercased().contains("active") ? Color.green : .secondary)
                    .lineLimit(1)
                }
                .padding(.horizontal, 6).padding(.vertical, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
              }
              .buttonStyle(HubRowStyle())
              .help([slot.pillar, slot.targetModel, slot.detail].filter { !$0.isEmpty }.joined(separator: "\n"))
            }

            if let topDS = datasets.first {
              Button {
                reveal(topDS.path)
              } label: {
                HStack(spacing: 6) {
                  Image(systemName: "tablecells").font(.caption2).foregroundStyle(.secondary)
                  Text("Dataset \(topDS.id)")
                    .font(.caption2.weight(.medium))
                  Spacer(minLength: 4)
                  if let count = topDS.rowCount {
                    Text("\(count.formatted()) rows")
                      .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                  }
                }
                .padding(.horizontal, 6).padding(.vertical, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
              }
              .buttonStyle(HubRowStyle())
              .help(topDS.summary)
            }
          }
        }
      }
    }
  }

  // MARK: Handoffs and docs to review

  private func handoffsCard(_ handoffs: [HubHandoff]) -> some View {
    HubCard(title: HubSection.handoffs.title, symbol: HubSection.handoffs.symbol,
            count: handoffs.isEmpty ? nil : handoffs.count) {
      if handoffs.isEmpty {
        placeholder("No recent handoffs.")
      } else {
        ForEach(limited(handoffs, .handoffs)) { handoff in
          HubRow(mark: .symbol("arrow.right.circle"), title: title(handoff.title, handoff.path),
                 detail: handoff.from.isEmpty ? "" : "from \(handoff.from)",
                 chips: chips(project: handoff.project, status: handoff.status),
                 time: handoff.time, now: now, help: help(handoff.title, handoff.path), missing: missing(handoff.path)) {
            openOrReveal(handoff.path)
          }
          .contextMenu { fileMenu(handoff.path) }
        }
        showAll(.handoffs, count: handoffs.count)
      }
    }
  }

  private func reviewCard(_ docs: [HubReview]) -> some View {
    HubCard(title: HubSection.review.title, symbol: HubSection.review.symbol, count: docs.isEmpty ? nil : docs.count) {
      if docs.isEmpty {
        placeholder("Nothing to review.")
      } else {
        ForEach(limited(docs, .review)) { doc in
          reviewRow(doc, showDismiss: false)
        }
        showAll(.review, count: docs.count)
      }
    }
  }

  private func reviewRow(_ doc: HubReview, showDismiss: Bool) -> some View {
    let isApproval = doc.reason.lowercased().hasPrefix("approval pending")
    return VStack(alignment: .leading, spacing: 4) {
      HubRow(mark: .symbol(isApproval ? "checkmark.seal" : (showDismiss ? "doc.text.magnifyingglass" : "doc.text")),
             title: title(doc.title, doc.path),
             detail: doc.reason,
             chips: chips(project: doc.project, status: isApproval ? "approval" : (showDismiss ? "review" : "")),
             time: doc.time, now: now,
             help: isApproval ? "Pending AFS approval" : help(doc.title, doc.path),
             missing: !isApproval && missing(doc.path)) {
        if isApproval {
          if !doc.requestID.isEmpty {
            activeSheet = .approval(doc, decision: "approve")
          } else {
            ActionRunner.openTerminal("afs approvals list", arguments: [])
          }
        } else {
          revealWithPreview(doc.path)
        }
      }
      if isApproval && !doc.requestID.isEmpty {
        HStack(spacing: 6) {
          Spacer().frame(width: 22)
          Button("Approve") { activeSheet = .approval(doc, decision: "approve") }
            .buttonStyle(.bordered).controlSize(.small)
          Button("Reject") { activeSheet = .approval(doc, decision: "reject") }
            .buttonStyle(.bordered).controlSize(.small)
        }
        .padding(.bottom, 4)
      }
    }
    .contextMenu {
      if isApproval {
        if !doc.requestID.isEmpty {
          Button("Approve…") { activeSheet = .approval(doc, decision: "approve") }
          Button("Reject…") { activeSheet = .approval(doc, decision: "reject") }
          Divider()
        }
        Button("Review Approvals in Terminal") { ActionRunner.openTerminal("afs approvals list", arguments: []) }
      }
      if showDismiss {
        Button("Dismiss from Needs You") { model.dismiss(doc.key) }
      }
      Divider()
      fileMenu(doc.path)
    }
  }

  // MARK: AFS activity

  private func afsCard(_ events: [HubAFSEvent]) -> some View {
    HubCard(title: HubSection.afs.title, symbol: HubSection.afs.symbol, count: events.isEmpty ? nil : events.count) {
      if events.isEmpty {
        placeholder("No recent AFS activity.")
      } else {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(limited(events, .afs)) { afsRow($0) }
        }
        showAll(.afs, count: events.count)
      }
    }
  }

  /// One line: kind, project, title, age.
  private func afsRow(_ event: HubAFSEvent) -> some View {
    Button { revealWithPreview(event.path) } label: {
      HStack(spacing: 8) {
        Image(systemName: event.symbol).foregroundStyle(.secondary).frame(width: 16)
        Text(event.project.isEmpty ? "–" : event.project)
          .font(.caption).foregroundStyle(.secondary).lineLimit(1)
          .frame(width: 72, alignment: .leading)
        Text(title(event.title, event.path)).lineLimit(1).truncationMode(.tail)
        Spacer(minLength: 4)
        if let time = event.time {
          Text(HubFormat.age(time, now: now)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
      }
      .padding(.horizontal, 6).padding(.vertical, 3)
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(HubRowStyle())
    .opacity(missing(event.path) ? 0.5 : 1)
    .help([event.kind, event.agent, event.path.isEmpty ? "" : HubFormat.tilde(event.path)]
      .filter { !$0.isEmpty }.joined(separator: " · "))
    .contextMenu { fileMenu(event.path) }
  }

  // MARK: Row helpers

  private func title(_ title: String, _ path: String) -> String {
    title.isEmpty ? (path.isEmpty ? "Untitled" : URL(fileURLWithPath: path).lastPathComponent) : title
  }

  private func help(_ title: String, _ path: String) -> String {
    [title, path.isEmpty ? "" : HubFormat.tilde(path)].filter { !$0.isEmpty }.joined(separator: "\n")
  }

  private func chips(project: String, status: String) -> [HubChip] {
    var chips: [HubChip] = []
    if !project.isEmpty { chips.append(HubChip(project, tint: .accentColor)) }
    if !status.isEmpty { chips.append(HubChip(status.replacingOccurrences(of: "_", with: " "))) }
    return chips
  }

  // MARK: File actions

  private func exists(_ path: String) -> Bool { !path.isEmpty && FileManager.default.fileExists(atPath: path) }

  /// A row whose file is gone draws faded; one without a path doesn't.
  private func missing(_ path: String) -> Bool { !path.isEmpty && !FileManager.default.fileExists(atPath: path) }

  private func isFolder(_ path: String) -> Bool {
    var folder: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &folder) && folder.boolValue
  }

  /// Markdown and pictures open in the viewer, a folder in Files, anything
  /// else in its default app.
  private func open(_ path: String) {
    guard exists(path) else { return NSSound.beep() }
    if isFolder(path) { return reveal(path) }
    let url = URL(fileURLWithPath: path)
    if !ViewerController.shared.open([url]) { NSWorkspace.shared.open(url) }
  }

  /// Shows an item put forward by an agent with its preview and banner.
  private func openShown(_ item: ShownItems.Item) {
    guard exists(item.path) else { return NSSound.beep() }
    onReveal()
    if isFolder(item.path) {
      state.go(to: item.url)
    } else {
      state.newTab(at: item.url.deletingLastPathComponent(), selecting: item.url)
      state.showPreview = true
    }
    state.notice = BrowserNotice(from: item.from.isEmpty ? "An agent" : item.from,
                                 note: item.note.isEmpty ? nil : item.note,
                                 url: item.url)
  }

  /// Reveals `path` in Files and ensures the preview pane is visible for files.
  private func revealWithPreview(_ path: String) {
    guard exists(path) else { return NSSound.beep() }
    let folder = isFolder(path)
    reveal(path)
    if !folder { state.showPreview = true }
  }

  /// Markdown and pictures open in the viewer; anything else is shown in Files.
  private func openOrReveal(_ path: String) {
    guard exists(path) else { return NSSound.beep() }
    if isFolder(path) || !ViewerController.shared.open([URL(fileURLWithPath: path)]) { reveal(path) }
  }

  /// A folder opens in Files; a file is selected in its folder.
  private func reveal(_ path: String) {
    guard exists(path) else { return NSSound.beep() }
    let url = URL(fileURLWithPath: path)
    onReveal()
    if isFolder(path) {
      state.go(to: url)
    } else {
      state.go(to: url.deletingLastPathComponent(), selecting: url)
    }
  }

  @ViewBuilder
  private func fileMenu(_ path: String) -> some View {
    Button("Reveal in Files") { reveal(path) }.disabled(!exists(path))
    Button("Copy Path") { copyText(path) }.disabled(path.isEmpty)
    Button("Open With Default App") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }.disabled(!exists(path))
  }

  // MARK: Dispatch, reply, approval & Pocket Hub actions

  private func setStatus(_ text: String, isError: Bool) {
    actionStatus = (text, isError)
  }

  private func openDispatch(provider: String) {
    if projects.isEmpty {
      HubDispatch.projects { loaded in projects = loaded }
    }
    activeSheet = .dispatch(defaultProvider: provider)
  }

  private func openPocketHub() {
    if let url = HubDispatch.pocketURL() {
      NSWorkspace.shared.open(url)
      return
    }
    setStatus("Starting Pocket Hub…", isError: false)
    HubDispatch.pocketCommand("start") { result in
      switch result {
      case .success:
        if let url = HubDispatch.pocketURL() {
          setStatus("Pocket Hub ready", isError: false)
          NSWorkspace.shared.open(url)
        } else {
          setStatus("Pocket Hub started; URL file unavailable", isError: true)
        }
      case .failure(let error):
        setStatus(error.message, isError: true)
      }
    }
  }

  private func runPocketCommand(_ subcommand: String, onSuccess: @escaping (String) -> Void) {
    HubDispatch.pocketCommand(subcommand) { result in
      switch result {
      case .success(let output): onSuccess(output)
      case .failure(let error): setStatus(error.message, isError: true)
      }
    }
  }

  private func performHandoff(runID: String, to provider: String) {
    setStatus("Handing off \(runID) to \(provider)…", isError: false)
    HubDispatch.handoff(runID: runID, to: provider) { result in
      switch result {
      case .success(let newRunID):
        setStatus("Handed off -> \(newRunID.isEmpty ? provider : newRunID)", isError: false)
        model.refresh(force: true)
      case .failure(let error):
        setStatus(error.message, isError: true)
      }
    }
  }

  private func performStop(runID: String) {
    HubDispatch.stop(runID: runID) { result in
      switch result {
      case .success:
        setStatus("Stopped \(runID)", isError: false)
        model.refresh(force: true)
      case .failure(let error):
        setStatus(error.message, isError: true)
      }
    }
  }

  @ViewBuilder
  private func sheetView(_ sheet: HubSheet) -> some View {
    switch sheet {
    case .dispatch(let defaultProvider):
      HubDispatchSheet(
        defaultProvider: defaultProvider,
        providers: model.snapshot?.providers ?? [],
        projects: projects,
        onComplete: { runID in
          setStatus("Launched \(runID.isEmpty ? "agent run" : runID)", isError: false)
          model.refresh(force: true)
        },
        onError: { setStatus($0, isError: true) }
      )
    case .approval(let review, let decision):
      HubApprovalSheet(
        review: review,
        initialDecision: decision,
        onComplete: { verb in
          setStatus("\(verb.capitalized)d \(review.requestID)", isError: false)
          model.refresh(force: true)
        },
        onError: { setStatus($0, isError: true) }
      )
    case .reply(let agent):
      HubReplySheet(
        agent: agent,
        onComplete: {
          setStatus("Reply sent to \(agent.runID)", isError: false)
          model.refresh(force: true)
        },
        onError: { setStatus($0, isError: true) }
      )
    case .log(let agent):
      HubLogSheet(
        agent: agent,
        onReply: { activeSheet = .reply(agent) }
      )
    case .pairQR:
      HubPairQRSheet()
    }
  }
}

private enum HubSheet: Identifiable {
  case dispatch(defaultProvider: String)
  case approval(HubReview, decision: String)
  case reply(HubAgent)
  case log(HubAgent)
  case pairQR

  var id: String {
    switch self {
    case .dispatch(let provider): return "dispatch|\(provider)"
    case .approval(let review, let decision): return "approval|\(review.requestID)|\(decision)"
    case .reply(let agent): return "reply|\(agent.runID)"
    case .log(let agent): return "log|\(agent.runID)"
    case .pairQR: return "pairQR"
    }
  }
}

private struct HubDispatchSheet: View {
  @Environment(\.dismiss) private var dismiss
  let providers: [HubProvider]
  let projects: [HubProject]
  let onComplete: (String) -> Void
  let onError: (String) -> Void

  @State private var provider: String
  @State private var cwd: String
  @State private var mode = "interactive"
  @State private var modelName = ""
  @State private var prompt = ""
  @State private var sending = false
  @State private var errorMessage: String?

  init(defaultProvider: String, providers: [HubProvider], projects: [HubProject],
       onComplete: @escaping (String) -> Void, onError: @escaping (String) -> Void) {
    self.providers = providers
    self.projects = projects
    self.onComplete = onComplete
    self.onError = onError
    _provider = State(initialValue: defaultProvider)
    _cwd = State(initialValue: projects.first?.path ?? FileManager.default.homeDirectoryForCurrentUser.path)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Dispatch Agent").font(.headline)
      Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
        GridRow {
          Text("Provider").foregroundStyle(.secondary)
          Picker("Provider", selection: $provider) {
            Text("Auto (Best Available)").tag("auto")
            ForEach(providers) { prov in
              Text(prov.available ? prov.title : "\(prov.title) (unavailable)").tag(prov.id)
            }
          }
          .labelsHidden()
        }
        GridRow {
          Text("Project").foregroundStyle(.secondary)
          if projects.isEmpty {
            TextField("Working directory", text: $cwd)
          } else {
            Picker("Project", selection: $cwd) {
              ForEach(projects) { project in
                Text(project.name).tag(project.path)
              }
            }
            .labelsHidden()
          }
        }
        GridRow {
          Text("Mode").foregroundStyle(.secondary)
          HStack(spacing: 8) {
            Picker("Mode", selection: $mode) {
              Text("Interactive (tmux)").tag("interactive")
              Text("One-shot").tag("oneshot")
            }
            .labelsHidden()
            TextField("Optional model", text: $modelName)
          }
        }
      }
      TextEditor(text: $prompt)
        .font(.body)
        .frame(minHeight: 110)
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.14)))
      if let errorMessage {
        Text(errorMessage).font(.caption).foregroundStyle(.red)
      }
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Send") { submit() }
          .keyboardShortcut(.defaultAction)
          .disabled(sending || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }
    .padding(16)
    .frame(width: 480)
  }

  private func submit() {
    let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    sending = true
    errorMessage = nil
    HubDispatch.dispatch(provider: provider, prompt: trimmed, cwd: cwd,
                         model: modelName.trimmingCharacters(in: .whitespacesAndNewlines),
                         mode: mode) { result in
      sending = false
      switch result {
      case .success(let runID):
        dismiss()
        onComplete(runID)
      case .failure(let error):
        errorMessage = error.message
        onError(error.message)
      }
    }
  }
}

private struct HubApprovalSheet: View {
  @Environment(\.dismiss) private var dismiss
  let review: HubReview
  let onComplete: (String) -> Void
  let onError: (String) -> Void

  @State private var decision: String
  @State private var because = ""
  @State private var sending = false
  @State private var errorMessage: String?

  init(review: HubReview, initialDecision: String,
       onComplete: @escaping (String) -> Void, onError: @escaping (String) -> Void) {
    self.review = review
    self.onComplete = onComplete
    self.onError = onError
    _decision = State(initialValue: initialDecision)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Approval Decision").font(.headline)
      Text(review.title.isEmpty ? review.requestID : review.title).font(.callout.weight(.medium))
      Text("\(review.reason) · \(review.requestID)").font(.caption).foregroundStyle(.secondary)
      Picker("Decision", selection: $decision) {
        Text("Approve").tag("approve")
        Text("Reject").tag("reject")
      }
      .pickerStyle(.segmented)
      TextField("Reason (--because)", text: $because)
      if let errorMessage {
        Text(errorMessage).font(.caption).foregroundStyle(.red)
      }
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button(decision == "approve" ? "Approve" : "Reject") { submit() }
          .keyboardShortcut(.defaultAction)
          .disabled(sending || because.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }
    .padding(16)
    .frame(width: 420)
  }

  private func submit() {
    let reason = because.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !reason.isEmpty else { return }
    sending = true
    errorMessage = nil
    HubDispatch.decideApproval(requestID: review.requestID, decision: decision, because: reason) { result in
      sending = false
      switch result {
      case .success:
        dismiss()
        onComplete(decision)
      case .failure(let error):
        errorMessage = error.message
        onError(error.message)
      }
    }
  }
}

private struct HubReplySheet: View {
  @Environment(\.dismiss) private var dismiss
  let agent: HubAgent
  let onComplete: () -> Void
  let onError: (String) -> Void

  @State private var message = ""
  @State private var sending = false
  @State private var errorMessage: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Reply to \(agent.shownTitle)").font(.headline)
      Text("Run \(agent.runID) · \(agent.app.title)").font(.caption).foregroundStyle(.secondary)
      TextField("Message to send to session", text: $message, axis: .vertical)
        .lineLimit(3...6)
      if let errorMessage {
        Text(errorMessage).font(.caption).foregroundStyle(.red)
      }
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Send Reply") { submit() }
          .keyboardShortcut(.defaultAction)
          .disabled(sending || message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }
    .padding(16)
    .frame(width: 420)
  }

  private func submit() {
    let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    sending = true
    errorMessage = nil
    HubDispatch.reply(runID: agent.runID, message: text) { result in
      sending = false
      switch result {
      case .success:
        dismiss()
        onComplete()
      case .failure(let error):
        errorMessage = error.message
        onError(error.message)
      }
    }
  }
}

private struct HubLogSheet: View {
  @Environment(\.dismiss) private var dismiss
  let agent: HubAgent
  let onReply: () -> Void

  @State private var output = "Loading…"
  @State private var meta = ""
  @State private var loading = true

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        VStack(alignment: .leading, spacing: 2) {
          Text(agent.shownTitle).font(.headline)
          Text(meta.isEmpty ? agent.runID : meta).font(.caption).foregroundStyle(.secondary)
        }
        Spacer()
        Button("Reload") { load() }.disabled(loading)
        if !agent.tmux.isEmpty {
          Button("Reply…") {
            dismiss()
            onReply()
          }
        }
        Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
      }
      ScrollView {
        Text(output)
          .font(.system(.caption, design: .monospaced))
          .frame(maxWidth: .infinity, alignment: .leading)
          .textSelection(.enabled)
          .padding(8)
      }
      .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
    }
    .padding(16)
    .frame(width: 640, height: 440)
    .onAppear { load() }
  }

  private func load() {
    loading = true
    HubDispatch.tail(runID: agent.runID, lines: 200) { result in
      loading = false
      switch result {
      case .success(let res):
        meta = "\(agent.runID) · \(res.status) (\(res.source))"
        output = res.output.isEmpty ? "(no output yet)" : res.output
      case .failure(let error):
        output = error.message
      }
    }
  }
}

private struct HubPairQRSheet: View {
  @Environment(\.dismiss) private var dismiss
  @State private var pairURI = ""
  @State private var hostDisplay = ""
  @State private var errorMessage: String?

  private static let ciContext = CIContext()

  var body: some View {
    VStack(spacing: 12) {
      Text("Pair Barista iOS App").font(.headline)
      Text("Scan from BaristaMobile ▸ Settings ▸ Pair with Mac (Tailscale or local network).")
        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
      if let image = qrImage(from: pairURI) {
        Image(nsImage: image)
          .interpolation(.none)
          .resizable()
          .frame(width: 210, height: 210)
          .padding(10)
          .background(RoundedRectangle(cornerRadius: 12).fill(Color.white))
      } else if let errorMessage {
        Text(errorMessage).font(.caption).foregroundStyle(.red)
      } else {
        ProgressView().frame(width: 210, height: 210)
      }
      if !hostDisplay.isEmpty {
        Text(hostDisplay).font(.caption.monospaced()).foregroundStyle(.secondary)
      }
      HStack(spacing: 8) {
        Button("Copy Pair Link") { copyText(pairURI) }.disabled(pairURI.isEmpty)
        Spacer()
        Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
      }
    }
    .padding(18)
    .frame(width: 340)
    .onAppear { load() }
  }

  private func load() {
    HubDispatch.pairURI { result in
      switch result {
      case .success(let uri):
        pairURI = uri
        if let comps = URLComponents(string: uri),
           let host = comps.queryItems?.first(where: { $0.name == "host" })?.value {
          let port = comps.queryItems?.first(where: { $0.name == "port" })?.value ?? "55270"
          hostDisplay = "\(host):\(port)"
        }
      case .failure(let error):
        errorMessage = error.message
      }
    }
  }

  private func qrImage(from text: String) -> NSImage? {
    guard !text.isEmpty, let data = text.data(using: .utf8) else { return nil }
    let filter = CIFilter.qrCodeGenerator()
    filter.message = data
    filter.correctionLevel = "M"
    guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
          let cg = Self.ciContext.createCGImage(output, from: output.extent)
    else { return nil }
    return NSImage(cgImage: cg, size: NSSize(width: output.extent.width, height: output.extent.height))
  }
}

// MARK: - Cards and rows

/// A section of the page: a header with a count and an optional trailing
/// control, over its rows. Needs You is the accent one.
private struct HubCard<Accessory: View, Content: View>: View {
  let title: String
  let symbol: String
  var count: Int?
  var accent = false
  @ViewBuilder var accessory: Accessory
  @ViewBuilder var content: Content

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 6) {
        Label(title, systemImage: symbol).font(.headline)
          .foregroundStyle(accent ? Color.accentColor : Color.primary)
        if let count { Text("\(count)").foregroundStyle(.secondary).monospacedDigit() }
        Spacer(minLength: 4)
        accessory
      }
      .padding(.horizontal, 6)
      .padding(.bottom, 2)
      content
    }
    .padding(8)
    .frame(maxWidth: .infinity, alignment: .topLeading)
    .background(RoundedRectangle(cornerRadius: 8)
      .fill(accent ? Color.accentColor.opacity(0.08) : Color.primary.opacity(0.04)))
    .overlay {
      if accent { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor.opacity(0.35)) }
    }
  }
}

extension HubCard where Accessory == EmptyView {
  init(title: String, symbol: String, count: Int? = nil, accent: Bool = false, @ViewBuilder content: () -> Content) {
    self.init(title: title, symbol: symbol, count: count, accent: accent, accessory: { EmptyView() }, content: content)
  }
}

private enum HubMark {
  case symbol(String)
  case status(HubAgentStatus)
  case file(String)
}

private struct HubChip {
  let text: String
  var tint: Color?

  init(_ text: String, tint: Color? = nil) {
    self.text = text
    self.tint = tint
  }
}

/// A clickable row: mark, title, chips and detail, and an age on the right.
private struct HubRow: View {
  let mark: HubMark
  let title: String
  var detail = ""
  var detailLines = 1
  var chips: [HubChip] = []
  var time: Date?
  let now: Date
  var help = ""
  var missing = false
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(alignment: .top, spacing: 8) {
        markView.frame(width: 16, height: 16)
        VStack(alignment: .leading, spacing: 2) {
          Text(title).lineLimit(1).truncationMode(.tail)
          if !detail.isEmpty || !chips.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
              ForEach(Array(chips.enumerated()), id: \.offset) { _, chip in chipView(chip) }
              if !detail.isEmpty {
                Text(detail).font(.caption).foregroundStyle(.secondary)
                  .lineLimit(detailLines).truncationMode(detailLines == 1 ? .middle : .tail)
              }
            }
          }
        }
        Spacer(minLength: 4)
        if let time {
          Text(HubFormat.age(time, now: now)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
      }
      .padding(.horizontal, 6).padding(.vertical, 4)
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(HubRowStyle())
    .opacity(missing ? 0.5 : 1)
    .help([help, time.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? ""]
      .filter { !$0.isEmpty }.joined(separator: "\n"))
  }

  @ViewBuilder
  private var markView: some View {
    switch mark {
    case .symbol(let name): Image(systemName: name).foregroundStyle(.secondary)
    case .status(let status): HubStatusDot(status: status)
    case .file(let path): FileIcon(url: URL(fileURLWithPath: path), points: 16)
    }
  }

  private func chipView(_ chip: HubChip) -> some View {
    Text(chip.text).font(.caption2).lineLimit(1)
      .padding(.horizontal, 5).padding(.vertical, 1)
      .background(Capsule().fill(chip.tint.map { $0.opacity(0.18) } ?? Color.primary.opacity(0.08)))
      .fixedSize()
  }
}

/// Working pulses green, waiting is orange, idle gray, done a check.
private struct HubStatusDot: View {
  let status: HubAgentStatus
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    switch status {
    case .working:
      Image(systemName: "circle.fill").font(.system(size: 8)).foregroundStyle(.green)
        .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion)
    case .waiting:
      Image(systemName: "circle.fill").font(.system(size: 8)).foregroundStyle(.orange)
    case .idle:
      Image(systemName: "circle.fill").font(.system(size: 8)).foregroundStyle(.tertiary)
    case .done:
      Image(systemName: "checkmark.circle").font(.system(size: 10)).foregroundStyle(.tertiary)
    }
  }
}

/// The house hover and press fills: primary at 0.08 and 0.16.
private struct HubRowStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    Lit(configuration: configuration)
  }

  private struct Lit: View {
    let configuration: ButtonStyleConfiguration
    @State private var hovering = false

    var body: some View {
      configuration.label
        .background(RoundedRectangle(cornerRadius: 5)
          .fill(Color.primary.opacity(configuration.isPressed ? 0.16 : hovering ? 0.08 : 0)))
        .onHover { hovering = $0 }
    }
  }
}

// MARK: - Tokens

private struct HubTokensView: View {
  let tokens: HubTokens
  @State private var selected: Date?

  /// Input, output, cache read, cache write.
  static let splitStyles: [Color] = [
    Color.accentColor, Color.accentColor.opacity(0.5), Color.primary.opacity(0.35), Color.primary.opacity(0.15),
  ]
  private static let numberWidth: CGFloat = 56

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      ViewThatFits(in: .horizontal) {
        HStack(alignment: .top, spacing: 8) {
          tile("Today", tokens.today)
          tile("7 Days", tokens.week)
        }
        VStack(spacing: 8) {
          tile("Today", tokens.today)
          tile("7 Days", tokens.week)
        }
      }
      let days = HubTokens.lastDays(tokens.daily)
      if !days.isEmpty { chart(days) }
      if !tokens.byApp.isEmpty { byApp }
      if !tokens.byModel.isEmpty { byModel }
    }
    .padding(.horizontal, 6)
  }

  private func heading(_ text: String) -> some View {
    Text(text).font(.caption.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
  }

  private func tile(_ title: String, _ totals: HubTokenTotals) -> some View {
    let active = totals.input + totals.output
    return VStack(alignment: .leading, spacing: 5) {
      heading(title)
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        Text(HubFormat.count(totals.total)).font(.title2.weight(.semibold)).monospacedDigit()
        if let cost = totals.cost { Text("Est. " + HubFormat.cost(cost)).foregroundStyle(.secondary).monospacedDigit() }
      }
      if active > 0, totals.total > active {
        Text("\(HubFormat.count(active)) active · \(Int((totals.cacheRead / max(1, totals.total) * 100).rounded()))% cached")
          .font(.caption2)
          .foregroundStyle(.secondary)
          .monospacedDigit()
      }
      if totals.hasSplit {
        HubSplitBar(totals: totals)
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 2) {
          GridRow {
            legend(totals, 0)
            legend(totals, 1)
          }
          GridRow {
            legend(totals, 2)
            legend(totals, 3)
          }
        }
      }
    }
    .padding(8)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .controlBackgroundColor)))
    .help((totals.split + [("Total", totals.total)])
      .map { "\($0.name): \($0.value.formatted(.number.precision(.fractionLength(0))))" }
      .joined(separator: "\n"))
  }

  private func legend(_ totals: HubTokenTotals, _ index: Int) -> some View {
    let part = totals.split[index]
    return HStack(spacing: 4) {
      RoundedRectangle(cornerRadius: 2).fill(Self.splitStyles[index]).frame(width: 7, height: 7)
      Text(part.name).foregroundStyle(.secondary)
      Text(HubFormat.count(part.value)).monospacedDigit()
    }
    .font(.caption)
    .lineLimit(1)
  }

  @ViewBuilder
  private func chart(_ days: [HubTokens.Day]) -> some View {
    let calendar = Calendar.current
    let pick = selected.flatMap { date in days.first { calendar.isDate($0.date, inSameDayAs: date) } }
    VStack(alignment: .leading, spacing: 4) {
      HStack {
        heading("\(days.count) Days")
        Spacer()
        if let pick {
          Text("\(pick.date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())) · \(HubFormat.count(pick.total))")
            .font(.caption).monospacedDigit()
        } else {
          Text("\(HubFormat.count(days.reduce(0) { $0 + $1.total })) in all")
            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
      }
      Chart(days) { day in
        BarMark(x: .value("Day", day.date, unit: .day), y: .value("Tokens", day.total))
          .foregroundStyle(Color.accentColor.opacity(pick == nil || pick?.date == day.date ? 0.85 : 0.35))
          .cornerRadius(2)
      }
      .chartXSelection(value: $selected)
      .chartYAxis {
        AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
          AxisGridLine()
          AxisValueLabel {
            if let number = value.as(Double.self) { Text(HubFormat.count(number)) }
          }
        }
      }
      .chartXAxis {
        AxisMarks(values: .stride(by: .day, count: 3)) { _ in
          AxisValueLabel(format: .dateTime.month(.defaultDigits).day(), centered: true)
        }
      }
      .frame(height: 96)
    }
  }

  private var byApp: some View {
    VStack(alignment: .leading, spacing: 3) {
      HStack {
        heading("By App")
        Spacer()
        heading("Today").frame(width: Self.numberWidth, alignment: .trailing)
        heading("7 Days").frame(width: Self.numberWidth, alignment: .trailing)
      }
      ForEach(tokens.byApp.sorted { $0.week.total > $1.week.total }) { app in
        HStack {
          Text(HubAgentApp.title(app.app)).lineLimit(1)
          Spacer(minLength: 6)
          Text(HubFormat.count(app.today.total)).frame(width: Self.numberWidth, alignment: .trailing)
          Text(HubFormat.count(app.week.total)).frame(width: Self.numberWidth, alignment: .trailing)
        }
        .font(.callout).monospacedDigit()
      }
    }
  }

  private var byModel: some View {
    let models = tokens.byModel.sorted { $0.week.total > $1.week.total }
    let top = max(1, models.first?.week.total ?? 1)
    return VStack(alignment: .leading, spacing: 3) {
      heading("By Model · 7 Days")
      ForEach(models.prefix(HubSection.tokens.limit)) { model in
        HStack(spacing: 6) {
          Text(model.model.isEmpty ? "Unknown" : model.model).lineLimit(1).truncationMode(.middle)
          Spacer(minLength: 6)
          if let cost = model.week.cost { Text("Est. " + HubFormat.cost(cost)).foregroundStyle(.secondary) }
          Text(HubFormat.count(model.week.total)).frame(minWidth: 44, alignment: .trailing)
        }
        .font(.callout).monospacedDigit()
        .padding(.horizontal, 4).padding(.vertical, 1)
        .background(alignment: .leading) {
          GeometryReader { geometry in
            RoundedRectangle(cornerRadius: 3).fill(Color.accentColor.opacity(0.12))
              .frame(width: geometry.size.width * max(0, model.week.total) / top)
          }
        }
      }
      if models.count > HubSection.tokens.limit {
        Text("and \(models.count - HubSection.tokens.limit) more").font(.caption).foregroundStyle(.tertiary)
      }
    }
  }
}

/// Input vs output ratio when non-cached tokens exist; falls back to full split otherwise.
private struct HubSplitBar: View {
  let totals: HubTokenTotals

  var body: some View {
    let active = totals.input + totals.output
    let parts = active > 0 ? Array(totals.split.prefix(2)) : totals.split
    let sum = max(1, parts.reduce(0) { $0 + $1.value })
    GeometryReader { geometry in
      HStack(spacing: 0) {
        ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
          Rectangle().fill(HubTokensView.splitStyles[index])
            .frame(width: geometry.size.width * max(0, part.value) / sum)
        }
      }
    }
    .frame(height: 6)
    .clipShape(Capsule())
  }
}
