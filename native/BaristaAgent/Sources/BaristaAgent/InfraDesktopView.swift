import AppKit
import BaristaCore
import Charts
import SwiftUI

/// Observable state for the native Infra & Trainings desktop surface.
@MainActor
final class InfraModel: ObservableObject {
  static let shared = InfraModel()

  @Published var snapshot: InfraSnapshotResponse?
  @Published var loading = false
  @Published var selectedLog: TrainingLogResponse?
  @Published var logRunTitle: String = ""
  @Published var loadingLog = false
  @Published var busyModelID: String?
  @Published var actionError: String?
  @Published var lastUpdated: Date?

  private var refreshGeneration = 0
  private var logRunID: String?

  var hasActiveTraining: Bool {
    (snapshot?.trainings ?? []).contains { $0.status == "running" }
  }

  var runningCount: Int {
    (snapshot?.trainings ?? []).filter { $0.status == "running" }.count
  }

  /// Refreshes fleet and training state off the main thread.
  func refresh(force: Bool = false) {
    if loading && !force { return }
    refreshGeneration += 1
    let generation = refreshGeneration
    loading = true
    DispatchQueue.global(qos: .userInitiated).async {
      let result = BaristaInfraService.shared.snapshot(force: force)
      Task { @MainActor [weak self] in
        guard let self, self.refreshGeneration == generation else { return }
        self.snapshot = result
        self.loading = false
        self.lastUpdated = Date()
      }
    }
  }

  /// Loads the trailing 200 lines of the primary log for `run` off the main thread.
  func openLog(for run: TrainingRunEntry) {
    logRunTitle = run.name
    logRunID = run.id
    actionError = nil
    loadingLog = true
    let runID = run.id
    let fallbackLogPath = run.logPath
    DispatchQueue.global(qos: .userInitiated).async {
      do {
        let log = try BaristaInfraService.shared.tailLog(runID: runID, lines: 200)
        Task { @MainActor [weak self] in
          guard let self else { return }
          self.loadingLog = false
          self.selectedLog = log
        }
      } catch {
        if let fallbackLogPath,
           let raw = try? String(contentsOfFile: fallbackLogPath, encoding: .utf8) {
          let lines = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
          let trimmed = lines.last == "" ? Array(lines.dropLast()) : lines
          let log = TrainingLogResponse(
            ok: true,
            runID: runID,
            logPath: fallbackLogPath,
            lines: Array(trimmed.suffix(200))
          )
          Task { @MainActor [weak self] in
            guard let self else { return }
            self.loadingLog = false
            self.selectedLog = log
          }
          return
        }
        Task { @MainActor [weak self] in
          guard let self else { return }
          self.loadingLog = false
          self.actionError = error.localizedDescription
        }
      }
    }
  }

  /// Re-reads the currently open training log sheet.
  func refreshSelectedLog() {
    guard let runID = logRunID else { return }
    let existingPath = selectedLog?.logPath
    loadingLog = true
    DispatchQueue.global(qos: .userInitiated).async {
      do {
        let log = try BaristaInfraService.shared.tailLog(runID: runID, lines: 200)
        Task { @MainActor [weak self] in
          guard let self else { return }
          self.loadingLog = false
          self.selectedLog = log
        }
      } catch {
        if let existingPath, !existingPath.isEmpty,
           let raw = try? String(contentsOfFile: existingPath, encoding: .utf8) {
          let lines = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
          let trimmed = lines.last == "" ? Array(lines.dropLast()) : lines
          let log = TrainingLogResponse(
            ok: true,
            runID: runID,
            logPath: existingPath,
            lines: Array(trimmed.suffix(200))
          )
          Task { @MainActor [weak self] in
            guard let self else { return }
            self.loadingLog = false
            self.selectedLog = log
          }
          return
        }
        Task { @MainActor [weak self] in
          guard let self else { return }
          self.loadingLog = false
          self.actionError = error.localizedDescription
        }
      }
    }
  }

  /// Loads a local Oracle-M5 model (`lmstudio` or `ollama`) off-thread, then refreshes the snapshot.
  func loadLocalModel(_ modelID: String, backend: String) {
    guard busyModelID == nil else { return }
    busyModelID = modelID
    actionError = nil
    DispatchQueue.global(qos: .userInitiated).async {
      do {
        _ = try BaristaInfraService.shared.localAI.loadModel(model: modelID, backend: backend)
        let fresh = BaristaInfraService.shared.snapshot(force: true)
        Task { @MainActor [weak self] in
          guard let self else { return }
          self.busyModelID = nil
          self.snapshot = fresh
          self.lastUpdated = Date()
        }
      } catch {
        Task { @MainActor [weak self] in
          guard let self else { return }
          self.busyModelID = nil
          self.actionError = error.localizedDescription
        }
      }
    }
  }

  /// Unloads a local Oracle-M5 model (`lmstudio` or `ollama`) off-thread, then refreshes the snapshot.
  func unloadLocalModel(_ modelID: String, backend: String) {
    guard busyModelID == nil else { return }
    busyModelID = modelID
    actionError = nil
    DispatchQueue.global(qos: .userInitiated).async {
      do {
        _ = try BaristaInfraService.shared.localAI.unloadModel(identifier: modelID, backend: backend)
        let fresh = BaristaInfraService.shared.snapshot(force: true)
        Task { @MainActor [weak self] in
          guard let self else { return }
          self.busyModelID = nil
          self.snapshot = fresh
          self.lastUpdated = Date()
        }
      } catch {
        Task { @MainActor [weak self] in
          guard let self else { return }
          self.busyModelID = nil
          self.actionError = error.localizedDescription
        }
      }
    }
  }
}

/// Native macOS Infra & Trainings canvas rendered inside Barista Files.
struct InfraDesktopView: View {
  enum ScopeFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case trainings = "Trainings"
    case modelsAndPlan = "Models & Plan"
    case machines = "Machines"

    var id: String { rawValue }
  }

  let onOpenFolder: (URL) -> Void

  @ObservedObject private var model = InfraModel.shared
  @ObservedObject private var sidebarPrefs = SidebarPreferences.shared
  @StateObject private var aiFleet = MediaEnhanceModel()

  @State private var scope: ScopeFilter = .all
  @State private var searchQuery = ""
  @State private var showAllTrainings = false
  @State private var expandedMachines: Set<String> = ["oracle-m5", "medical-mechanica", "eva-02", "halext-nj"]
  @State private var expandedModels: Set<String> = ["oracle-m5"]

  private static let initialRunLimit = 12

  init(onOpenFolder: @escaping (URL) -> Void = { _ in }) {
    self.onOpenFolder = onOpenFolder
  }

  private var scale: CGFloat { CGFloat(sidebarPrefs.uiScale) }
  private var theme: ResolvedAppTheme { sidebarPrefs.resolvedTheme }

  var body: some View {
    VStack(spacing: 0) {
      header
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: scaled(16)) {
          if let err = model.actionError, !err.isEmpty {
            errorBanner(err)
          }

          if let snapshot = model.snapshot {
            if scope == .all || scope == .trainings {
              trainingsSection(snapshot.trainings)
            }
            if scope == .all || scope == .modelsAndPlan {
              aiMediaComputeSection
              modelsAndPlanSection(snapshot)
            }
            if scope == .all || scope == .machines {
              machinesSection(snapshot.machines)
              if !snapshot.vastInstances.isEmpty {
                vastSection(snapshot.vastInstances)
              }
            }
          } else {
            loadingState
          }
        }
        .padding(scaled(16))
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .scrollContentBackground(.hidden)
    .background(theme.surface)
    .tint(theme.accent)
    .preferredColorScheme(theme.colorScheme)
    .task {
      if aiFleet.nodes.isEmpty { aiFleet.probeNodes() }
      await monitorLoop()
    }
    .sheet(
      isPresented: Binding(
        get: { model.selectedLog != nil },
        set: { if !$0 { model.selectedLog = nil } }
      )
    ) {
      if let log = model.selectedLog {
        TrainingLogSheetView(
          title: model.logRunTitle,
          log: log,
          loading: model.loadingLog,
          onRefresh: { model.refreshSelectedLog() },
          onClose: { model.selectedLog = nil }
        )
      }
    }
  }

  private func scaled(_ value: CGFloat) -> CGFloat {
    (value * scale).rounded()
  }

  /// Live local & distributed GPU readiness for AI Upscaling, Img2Img, and Video Generation.
  private var aiMediaComputeSection: some View {
    VStack(alignment: .leading, spacing: scaled(8)) {
      HStack {
        Label("Media & Compute GPU Fleet", systemImage: "camera.aperture")
          .font(.system(size: scaled(14), weight: .semibold))
        Spacer()
        Button { AIFleetConfig.openConfigInEditor() } label: {
          Label("Fleet Config", systemImage: "slider.horizontal.3")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .help("Edit ~/.config/barista/ai_fleet.json")
        if aiFleet.probingNodes {
          ProgressView().controlSize(.mini)
        } else {
          Button { aiFleet.probeNodes() } label: {
            Label("Probe GPUs", systemImage: "arrow.clockwise")
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
        }
        Button { BrowserController.shared.showStudio() } label: {
          Label("Open AI Studio", systemImage: "sparkles")
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
      }

      if aiFleet.isRunning {
        VStack(alignment: .leading, spacing: 4) {
          HStack {
            Text(aiFleet.stage).font(.caption.weight(.semibold))
            Spacer()
            Text("\(Int((aiFleet.progress * 100).rounded()))%").font(.caption2.monospacedDigit())
          }
          ProgressView(value: aiFleet.progress)
        }
        .padding(scaled(8))
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
      }

      if aiFleet.nodes.isEmpty {
        Text(aiFleet.probingNodes ? "Probing configured local & remote AI compute nodes…" : "Click Probe GPUs or edit ~/.config/barista/ai_fleet.json to inspect local upscaling and diffusion models.")
          .font(.caption)
          .foregroundStyle(.secondary)
          .padding(scaled(10))
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
      } else {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: scaled(10))], spacing: scaled(10)) {
          ForEach(aiFleet.nodes) { info in
            VStack(alignment: .leading, spacing: scaled(6)) {
              HStack {
                Circle()
                  .fill(info.reachable ? Color.green : Color.red.opacity(0.6))
                  .frame(width: 8, height: 8)
                Text(info.label)
                  .font(.system(size: scaled(12), weight: .semibold))
                  .lineLimit(1)
                Spacer()
                if !info.vramBadge.isEmpty {
                  Text(info.vramBadge)
                    .font(.caption2.monospacedDigit())
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.primary.opacity(0.08), in: Capsule())
                }
              }
              Text(info.gpu.isEmpty ? (info.reachable ? "Online" : "Offline") : info.gpu)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)

              HStack(spacing: 6) {
                if info.id == "local" {
                  aiChip("Metal + VideoToolbox", ok: true)
                  aiChip("Motion Synth", ok: true)
                } else {
                  aiChip("SR: \(info.models.count)", ok: info.isNeuralReady)
                  aiChip("Img2Img: \(info.genImageModels.count)", ok: info.isImageGenReady)
                  aiChip("I2V: \(info.genVideoModels.count)", ok: info.isVideoGenReady)
                }
              }

              if info.reachable && info.id != "local" && info.cuda {
                HStack(spacing: 6) {
                  if !info.isNeuralReady {
                    Button("Install Upscalers") { aiFleet.setupNode(info.id) }
                      .buttonStyle(.bordered).controlSize(.small).disabled(aiFleet.isRunning)
                  }
                  if !info.isImageGenReady {
                    Button("Install SDXL-Turbo") { aiFleet.setupGenModels(nodeID: info.id, pack: "sdxl_turbo") }
                      .buttonStyle(.bordered).controlSize(.small).disabled(aiFleet.isRunning)
                  }
                  if !info.genVideoModels.contains(where: { $0.lowercased().contains("wan") }) {
                    Button("Install Wan 2.2 5B") { aiFleet.setupGenModels(nodeID: info.id, pack: "wan22_ti2v_5b") }
                      .buttonStyle(.bordered).controlSize(.small).disabled(aiFleet.isRunning)
                  }
                  if !info.genVideoModels.contains(where: { $0.lowercased().contains("ltx") }) {
                    Button("Install LTX-Video") { aiFleet.setupGenModels(nodeID: info.id, pack: "ltx_video") }
                      .buttonStyle(.bordered).controlSize(.small).disabled(aiFleet.isRunning)
                  }
                }
              }
            }
            .padding(scaled(10))
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
          }
        }
      }
    }
    .padding(scaled(12))
    .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 10))
    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
  }

  private func aiChip(_ label: String, ok: Bool) -> some View {
    Text(label)
      .font(.system(size: 10, weight: .semibold))
      .padding(.horizontal, 6)
      .padding(.vertical, 2)
      .background((ok ? Color.green : Color.orange).opacity(0.14), in: Capsule())
      .foregroundStyle(ok ? Color.green : Color.orange)
  }

  /// Auto-refreshes initially and polls faster while training is active or stale.
  private func monitorLoop() async {
    if model.snapshot == nil {
      model.refresh(force: false)
    }
    while !Task.isCancelled {
      let interval: Double
      if model.snapshot?.stale == true {
        interval = 2.5
      } else if model.hasActiveTraining {
        interval = 12.0
      } else {
        interval = 45.0
      }
      try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
      if Task.isCancelled { break }
      model.refresh(force: false)
    }
  }

  // MARK: - Header

  private var header: some View {
    HStack(spacing: scaled(12)) {
      HStack(spacing: scaled(8)) {
        Image(systemName: "server.rack")
          .font(.system(size: scaled(16), weight: .semibold))
          .foregroundStyle(theme.accent)
        VStack(alignment: .leading, spacing: 2) {
          Text("Infra & Trainings")
            .font(.system(size: scaled(15), weight: .semibold))
          Text(statusSubtitle)
            .font(.system(size: scaled(11)))
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      }

      Spacer(minLength: scaled(8))

      Picker("Scope", selection: $scope) {
        ForEach(ScopeFilter.allCases) { item in
          Text(item.rawValue).tag(item)
        }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .frame(width: scaled(320))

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
      .help("Refresh fleet & training status (⌘R)")
    }
    .padding(.horizontal, scaled(16))
    .padding(.vertical, scaled(10))
    .background(theme.isCustomSurface ? theme.elevatedSurface.opacity(0.45) : Color.primary.opacity(0.025))
  }

  private var statusSubtitle: String {
    guard let snapshot = model.snapshot else {
      return model.loading ? "Probing fleet & training runs…" : "Waiting for snapshot"
    }
    let onlineCount = snapshot.machines.filter(\.online).count
    let totalMachines = snapshot.machines.count
    let activeCount = model.runningCount
    let runLabel = activeCount > 0
      ? "\(activeCount) running · \(snapshot.trainings.count) runs"
      : "\(snapshot.trainings.count) recent runs"
    var parts = ["\(onlineCount)/\(totalMachines) online", runLabel]
    if !snapshot.modelRegistry.isEmpty {
      parts.append("\(snapshot.modelRegistry.count) registered")
    }
    if let updated = model.lastUpdated {
      let timeText = updated.formatted(date: .omitted, time: .shortened)
      parts.append(snapshot.stale ? "Updated \(timeText) (stale)" : "Updated \(timeText)")
    } else if snapshot.stale {
      parts.append("Stale")
    }
    return parts.joined(separator: " · ")
  }

  private func errorBanner(_ message: String) -> some View {
    HStack(spacing: scaled(8)) {
      Image(systemName: "exclamationmark.triangle.fill")
        .foregroundStyle(.orange)
      Text(message)
        .font(.system(size: scaled(12)))
        .textSelection(.enabled)
      Spacer(minLength: 4)
      Button {
        model.actionError = nil
      } label: {
        Image(systemName: "xmark")
          .font(.system(size: scaled(11), weight: .semibold))
      }
      .buttonStyle(.borderless)
    }
    .padding(.horizontal, scaled(12))
    .padding(.vertical, scaled(8))
    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.orange.opacity(0.12)))
    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.orange.opacity(0.3)))
  }

  private var loadingState: some View {
    VStack(spacing: scaled(10)) {
      ProgressView()
      Text("Probing local training runs, GPUs, and fleet nodes…")
        .font(.system(size: scaled(13)))
        .foregroundStyle(.secondary)
    }
    .padding(scaled(32))
    .frame(maxWidth: .infinity)
    .background(cardFill)
    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
  }

  // MARK: - Trainings Section

  private func trainingsSection(_ runs: [TrainingRunEntry]) -> some View {
    let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    let filtered = trimmedQuery.isEmpty
      ? runs
      : runs.filter {
          $0.name.localizedCaseInsensitiveContains(trimmedQuery)
            || $0.host.localizedCaseInsensitiveContains(trimmedQuery)
            || $0.status.localizedCaseInsensitiveContains(trimmedQuery)
            || ($0.evalSummary?.localizedCaseInsensitiveContains(trimmedQuery) ?? false)
        }
    let activeRuns = filtered.filter { $0.status == "running" }
    let otherRuns = filtered.filter { $0.status != "running" }
    let ordered = activeRuns + otherRuns
    let visible = showAllTrainings ? ordered : Array(ordered.prefix(Self.initialRunLimit))

    return VStack(alignment: .leading, spacing: scaled(10)) {
      subjectLoRARunsSection

      HStack(spacing: scaled(8)) {
        sectionHeader(
          title: "Trainings",
          symbol: "waveform.path.ecg",
          count: filtered.count,
          subtitle: activeRuns.isEmpty ? nil : "\(activeRuns.count) active"
        )
        Spacer(minLength: scaled(8))
        if runs.count > 6 {
          runSearchField
        }
      }

      if visible.isEmpty {
        Text(trimmedQuery.isEmpty
          ? "No training runs found under ~/src/training/runs."
          : "No training runs match “\(trimmedQuery)”.")
          .font(.system(size: scaled(12.5)))
          .foregroundStyle(.secondary)
          .padding(scaled(16))
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(cardFill)
          .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
      } else {
        VStack(spacing: scaled(12)) {
          ForEach(visible) { run in
            trainingRunCard(run)
          }
        }
        if ordered.count > Self.initialRunLimit {
          Button(showAllTrainings ? "Show Fewer Runs" : "Show All \(ordered.count) Runs") {
            showAllTrainings.toggle()
          }
          .buttonStyle(.link)
          .font(.system(size: scaled(12), weight: .medium))
          .padding(.leading, 4)
        }
      }
    }
  }

  private struct SubjectLoRARunRecord: Codable, Identifiable {
    let id: String
    let name: String
    let trigger: String?
    let node: String?
    let status: String
    let step: Int?
    let total_steps: Int?
    let loss: Double?
    let lora_path: String?
    let updated_at: String?
  }

  private var subjectLoRARuns: [SubjectLoRARunRecord] {
    let path = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".local/state/barista/subject_train_runs.json")
    guard let data = try? Data(contentsOf: path),
          let decoded = try? JSONDecoder().decode([SubjectLoRARunRecord].self, from: data) else { return [] }
    return decoded
  }

  @ViewBuilder
  private var subjectLoRARunsSection: some View {
    let runs = subjectLoRARuns
    if !runs.isEmpty {
      VStack(alignment: .leading, spacing: scaled(8)) {
        sectionHeader(
          title: "Subject LoRA Runs",
          symbol: "person.crop.rectangle.stack",
          count: runs.count,
          subtitle: runs.contains(where: { $0.status == "running" }) ? "training active" : nil
        )
        ForEach(runs.prefix(6)) { run in
          HStack(spacing: scaled(10)) {
            VStack(alignment: .leading, spacing: 3) {
              HStack(spacing: 6) {
                Text(run.name)
                  .font(.system(size: scaled(12.5), weight: .semibold))
                if let trig = run.trigger, !trig.isEmpty {
                  Text(trig)
                    .font(.system(size: scaled(10.5), design: .monospaced))
                    .foregroundStyle(.secondary)
                }
                if let node = run.node, !node.isEmpty {
                  Text("· \(node)")
                    .font(.system(size: scaled(11)))
                    .foregroundStyle(.secondary)
                }
              }
              if let step = run.step, let tot = run.total_steps, tot > 0 {
                HStack(spacing: 8) {
                  ProgressView(value: Double(step), total: Double(tot))
                    .frame(width: scaled(180))
                  Text("Step \(step)/\(tot)")
                    .font(.system(size: scaled(11), design: .monospaced))
                    .foregroundStyle(.secondary)
                  if let loss = run.loss {
                    Text(String(format: "loss %.4f", loss))
                      .font(.system(size: scaled(11), design: .monospaced))
                      .foregroundStyle(.secondary)
                  }
                }
              }
            }
            Spacer()
            Text(run.status.uppercased())
              .font(.system(size: scaled(10), weight: .bold))
              .foregroundStyle(run.status == "completed" ? .mint : (run.status == "running" ? .orange : .red))
              .padding(.horizontal, 7)
              .padding(.vertical, 3)
              .background((run.status == "completed" ? Color.mint : (run.status == "running" ? Color.orange : Color.red)).opacity(0.14), in: Capsule())
            if let lp = run.lora_path, !lp.isEmpty, FileManager.default.fileExists(atPath: lp) {
              Button("Reveal LoRA") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: lp)])
              }
              .buttonStyle(.bordered)
              .controlSize(.small)
            }
          }
          .padding(scaled(10))
          .background(cardFill)
          .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
      }
      .padding(.bottom, scaled(8))
    }
  }

  private var runSearchField: some View {
    HStack(spacing: 5) {
      Image(systemName: "magnifyingglass")
        .font(.system(size: scaled(11)))
        .foregroundStyle(.secondary)
      TextField("Filter runs", text: $searchQuery)
        .textFieldStyle(.plain)
        .font(.system(size: scaled(12)))
      if !searchQuery.isEmpty {
        Button { searchQuery = "" } label: {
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

  private func trainingRunCard(_ run: TrainingRunEntry) -> some View {
    let isRunning = run.status.lowercased() == "running"
    let hasLog = run.isRemote
      ? !(run.logPath ?? "").isEmpty
      : (run.logPath.map { !$0.isEmpty && FileManager.default.fileExists(atPath: $0) } ?? false)
    let hasLocalFolder = !run.isRemote && !run.path.isEmpty && FileManager.default.fileExists(atPath: run.path)

    return VStack(alignment: .leading, spacing: scaled(10)) {
      HStack(alignment: .top, spacing: scaled(10)) {
        VStack(alignment: .leading, spacing: scaled(4)) {
          HStack(spacing: scaled(7)) {
            Text(run.name)
              .font(.system(size: scaled(14), weight: .semibold))
              .lineLimit(1)
              .truncationMode(.middle)
              .textSelection(.enabled)
            TrainingStatusBadge(status: run.status, fontSize: scaled(11))
            InfraTagPill(text: run.host, symbol: "desktopcomputer", fontSize: scaled(10.5))
            if run.isRemote {
              InfraTagPill(text: "remote", symbol: "network", tint: .purple, fontSize: scaled(10.5))
            } else if run.backend != "local-rtx" && !run.backend.isEmpty {
              InfraTagPill(text: run.backend, symbol: "cloud", tint: .purple, fontSize: scaled(10.5))
            }
            if let elapsed = InfraFormatters.duration(run.elapsedSec) {
              InfraTagPill(text: elapsed, symbol: "clock", fontSize: scaled(10.5))
            }
          }
          if !run.summary.isEmpty {
            Text(run.summary)
              .font(.system(size: scaled(11.5)))
              .foregroundStyle(.secondary)
              .lineLimit(2)
              .textSelection(.enabled)
          }
        }
        Spacer(minLength: scaled(8))
        if let updatedText = InfraFormatters.relativeDate(run.updatedAt) {
          Text(updatedText)
            .font(.system(size: scaled(11)))
            .foregroundStyle(.tertiary)
            .monospacedDigit()
            .help(run.updatedAt)
        }
      }

      TrainingRunMetricsStrip(run: run, fontScale: scale)

      if !run.lossHistory.isEmpty {
        TrainingLossChartView(
          points: run.lossHistory,
          accent: isRunning ? .green : theme.accent,
          height: scaled(148),
          compact: false
        )
      }

      if let evalSummary = run.evalSummary, !evalSummary.isEmpty {
        evalBadgesRow(evalSummary)
      }

      HStack(spacing: scaled(8)) {
        if hasLocalFolder {
          Button {
            onOpenFolder(URL(fileURLWithPath: run.path))
          } label: {
            Label("Reveal Folder", systemImage: "folder")
          }
          .buttonStyle(.borderedProminent)
        } else if run.isRemote {
          Button {
            ActionRunner.openTerminal("ssh -t " + ActionRunner.shellQuote(run.host), arguments: [])
          } label: {
            Label("Open SSH", systemImage: "terminal")
          }
          .buttonStyle(.borderedProminent)
        }

        Button {
          model.openLog(for: run)
        } label: {
          Label("View Log", systemImage: "doc.text.magnifyingglass")
        }
        .buttonStyle(.bordered)
        .disabled(!hasLog)

        if hasLocalFolder {
          Button {
            ActionRunner.openTerminal("cd " + ActionRunner.shellQuote(run.path), arguments: [])
          } label: {
            Label("Open in Terminal", systemImage: "terminal")
          }
          .buttonStyle(.bordered)
        }

        Button {
          copyText(run.path)
        } label: {
          Label("Copy Path", systemImage: "doc.on.doc")
        }
        .buttonStyle(.bordered)

        Spacer()
      }
      .controlSize(scale >= 1.2 ? .regular : .small)
      .font(.system(size: scaled(11.5)))
    }
    .padding(scaled(14))
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(cardFill)
    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .strokeBorder(
          isRunning ? Color.green.opacity(0.45) : Color.primary.opacity(0.08),
          lineWidth: isRunning ? 1.25 : 1
        )
    )
  }

  private func evalBadgesRow(_ summary: String) -> some View {
    let parts = summary
      .components(separatedBy: "|")
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    return ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: scaled(6)) {
        Label("Evals", systemImage: "checkmark.seal")
          .font(.system(size: scaled(10.5), weight: .semibold))
          .foregroundStyle(.secondary)
        ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
          Text(part)
            .font(.system(size: scaled(10.5), weight: .medium).monospacedDigit())
            .padding(.horizontal, scaled(7))
            .padding(.vertical, scaled(3))
            .background(Capsule().fill(theme.accent.opacity(0.14)))
            .foregroundStyle(.primary)
        }
      }
    }
  }

  // MARK: - Models & Portfolio Plan Section

  private func modelsAndPlanSection(_ snapshot: InfraSnapshotResponse) -> some View {
    VStack(alignment: .leading, spacing: scaled(14)) {
      HStack(spacing: scaled(8)) {
        sectionHeader(
          title: "Models & Portfolio Plan",
          symbol: "cpu",
          count: snapshot.modelPlan.count + snapshot.modelRegistry.count,
          subtitle: snapshot.modelRegistry.isEmpty ? nil : "\(snapshot.modelRegistry.filter(\.existsOnDisk).count) on Mac"
        )
        Spacer(minLength: scaled(8))
        if let planPath = snapshot.planSourcePath, FileManager.default.fileExists(atPath: planPath) {
          Button {
            _ = ViewerController.shared.open([URL(fileURLWithPath: planPath)])
          } label: {
            Label("Portfolio Plan", systemImage: "doc.text")
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
          .help(planPath)
        }
        if let catalogPath = snapshot.catalogSourcePath, FileManager.default.fileExists(atPath: catalogPath) {
          Button {
            _ = ViewerController.shared.open([URL(fileURLWithPath: catalogPath)])
          } label: {
            Label("Model Catalog", systemImage: "books.vertical")
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
          .help(catalogPath)
        }
        if let regPath = snapshot.registrySourcePath, FileManager.default.fileExists(atPath: regPath) {
          Button {
            onOpenFolder(URL(fileURLWithPath: regPath).deletingLastPathComponent())
          } label: {
            Label("~/models", systemImage: "folder")
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
          .help(regPath)
        }
      }

      if !snapshot.modelPlan.isEmpty {
        let grouped = Dictionary(grouping: snapshot.modelPlan, by: \.pillar)
        let pillarOrder = ["Oracle Family", "scawfulbot Persona", "Mac M5 Sidecars"]
        let orderedPillars = grouped.keys.sorted { lhs, rhs in
          let li = pillarOrder.firstIndex(of: lhs) ?? 99
          let ri = pillarOrder.firstIndex(of: rhs) ?? 99
          if li != ri { return li < ri }
          return lhs < rhs
        }

        LazyVGrid(
          columns: [GridItem(.adaptive(minimum: scaled(340)), spacing: scaled(12), alignment: .top)],
          alignment: .leading,
          spacing: scaled(12)
        ) {
          ForEach(orderedPillars, id: \.self) { pillar in
            let slots = grouped[pillar] ?? []
            VStack(alignment: .leading, spacing: scaled(8)) {
              HStack(spacing: scaled(6)) {
                Text(pillar)
                  .font(.system(size: scaled(12.5), weight: .semibold))
                Text("\(slots.count)")
                  .font(.system(size: scaled(10.5), weight: .semibold).monospacedDigit())
                  .foregroundStyle(.secondary)
                  .padding(.horizontal, 5)
                  .padding(.vertical, 1)
                  .background(Capsule().fill(Color.primary.opacity(0.07)))
              }

              ForEach(slots) { slot in
                planSlotRow(slot)
              }
            }
            .padding(scaled(12))
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(cardFill)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
          }
        }
      }

      if !snapshot.modelRegistry.isEmpty {
        VStack(alignment: .leading, spacing: scaled(8)) {
          HStack(spacing: scaled(6)) {
            Label("Mac Model Registry & Retention", systemImage: "tray.2")
              .font(.system(size: scaled(12), weight: .semibold))
              .foregroundStyle(.secondary)
            Text("\(snapshot.modelRegistry.count)")
              .font(.system(size: scaled(10.5), weight: .semibold).monospacedDigit())
              .foregroundStyle(.secondary)
              .padding(.horizontal, 5).padding(.vertical, 1)
              .background(Capsule().fill(Color.primary.opacity(0.07)))
          }

          LazyVGrid(
            columns: [GridItem(.adaptive(minimum: scaled(320)), spacing: scaled(10), alignment: .top)],
            alignment: .leading,
            spacing: scaled(10)
          ) {
            ForEach(snapshot.modelRegistry) { entry in
              registryEntryCard(entry)
            }
          }
        }
      }

      if !snapshot.datasets.isEmpty {
        VStack(alignment: .leading, spacing: scaled(8)) {
          HStack(spacing: scaled(6)) {
            Label("Datasets Ready", systemImage: "tablecells")
              .font(.system(size: scaled(12), weight: .semibold))
              .foregroundStyle(.secondary)
            Text("\(snapshot.datasets.count)")
              .font(.system(size: scaled(10.5), weight: .semibold).monospacedDigit())
              .foregroundStyle(.secondary)
              .padding(.horizontal, 5).padding(.vertical, 1)
              .background(Capsule().fill(Color.primary.opacity(0.07)))
          }

          LazyVGrid(
            columns: [GridItem(.adaptive(minimum: scaled(300)), spacing: scaled(10), alignment: .top)],
            alignment: .leading,
            spacing: scaled(10)
          ) {
            ForEach(snapshot.datasets.prefix(6)) { ds in
              datasetCard(ds)
            }
          }
        }
      }
    }
  }

  private func planSlotRow(_ slot: ModelPlanSlot) -> some View {
    let statusLower = slot.status.lowercased()
    let isRunning = statusLower.hasPrefix("running")
    let isActive = statusLower.contains("active") || statusLower.contains("live")
    let isFallback = statusLower.contains("fallback")
    let tint: Color = isRunning ? .green : (isActive ? theme.accent : (isFallback ? .orange : .secondary))

    return VStack(alignment: .leading, spacing: scaled(4)) {
      HStack(spacing: scaled(6)) {
        if let prio = slot.priority {
          Text("#\(prio)")
            .font(.system(size: scaled(9.5), weight: .bold).monospacedDigit())
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(Capsule().fill(theme.accent.opacity(0.16)))
            .foregroundStyle(theme.accent)
        }
        Text(slot.slot)
          .font(.system(size: scaled(11.5), weight: .semibold, design: .monospaced))
        Spacer(minLength: 4)
        HStack(spacing: 4) {
          if isRunning {
            Circle().fill(Color.green).frame(width: 6, height: 6)
          }
          Text(slot.status)
            .font(.system(size: scaled(10), weight: .semibold))
            .lineLimit(1)
        }
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(Capsule().fill(tint.opacity(0.14)))
        .foregroundStyle(tint)
        .fixedSize()
      }

      if !slot.targetModel.isEmpty {
        Text(slot.targetModel)
          .font(.system(size: scaled(11)))
          .foregroundStyle(.primary)
          .lineLimit(2)
          .textSelection(.enabled)
      }
      if !slot.detail.isEmpty {
        Text(slot.detail)
          .font(.system(size: scaled(10.5)))
          .foregroundStyle(.secondary)
          .lineLimit(2)
      }
    }
    .padding(scaled(8))
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(isRunning ? 0.06 : 0.035)))
    .overlay(
      RoundedRectangle(cornerRadius: 7, style: .continuous)
        .strokeBorder(isRunning ? Color.green.opacity(0.35) : Color.clear)
    )
    .help([slot.slot, slot.targetModel, slot.detail].filter { !$0.isEmpty }.joined(separator: "\n"))
  }

  private func registryEntryCard(_ entry: ModelRegistryEntry) -> some View {
    let decision = (entry.retentionDecision ?? entry.status).lowercased()
    let retentionTint: Color = decision == "keep" ? .green : (decision == "experimental" ? .orange : (decision == "retire" ? .red : .secondary))

    return VStack(alignment: .leading, spacing: scaled(5)) {
      HStack(spacing: scaled(6)) {
        Circle()
          .fill(entry.loaded ? Color.green : (entry.existsOnDisk ? theme.accent.opacity(0.6) : Color.red.opacity(0.6)))
          .frame(width: 6, height: 6)
        Text(entry.id)
          .font(.system(size: scaled(12), weight: .semibold))
          .lineLimit(1)
          .truncationMode(.middle)
          .textSelection(.enabled)
        Spacer(minLength: 4)
        if !entry.lane.isEmpty {
          InfraTagPill(text: entry.lane, tint: theme.accent, fontSize: scaled(9.5))
        }
        InfraTagPill(text: entry.format, fontSize: scaled(9.5))
      }

      HStack(spacing: scaled(6)) {
        InfraTagPill(text: decision, tint: retentionTint, fontSize: scaled(9.5))
        if entry.status.lowercased() != decision {
          InfraTagPill(text: entry.status, fontSize: scaled(9.5))
        }
        if let size = entry.sizeBytes, size > 0 {
          Text(InfraFormatters.bytes(size))
            .font(.system(size: scaled(10)).monospacedDigit())
            .foregroundStyle(.secondary)
        }
        if entry.loaded {
          Text("ready")
            .font(.system(size: scaled(9.5), weight: .semibold))
            .foregroundStyle(.green)
        }
        Spacer(minLength: 4)
        if entry.existsOnDisk && !entry.path.isEmpty {
          Button {
            onOpenFolder(URL(fileURLWithPath: entry.path).deletingLastPathComponent())
          } label: {
            Image(systemName: "folder")
              .font(.system(size: scaled(10.5)))
          }
          .buttonStyle(.borderless)
          .help(entry.path)
        }
      }

      if let reason = entry.retentionReason, !reason.isEmpty {
        Text(reason)
          .font(.system(size: scaled(10.5)))
          .foregroundStyle(.secondary)
          .lineLimit(2)
      }
    }
    .padding(scaled(10))
    .frame(maxWidth: .infinity, alignment: .topLeading)
    .background(cardFill)
    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    .contextMenu {
      Button("Copy Model ID") { copyText(entry.id) }
      if !entry.path.isEmpty {
        Button("Copy Path") { copyText(entry.path) }
        if entry.existsOnDisk {
          Button("Reveal in Files") { onOpenFolder(URL(fileURLWithPath: entry.path).deletingLastPathComponent()) }
        }
      }
    }
  }

  private func datasetCard(_ ds: TrainingDatasetEntry) -> some View {
    VStack(alignment: .leading, spacing: scaled(4)) {
      HStack(spacing: scaled(6)) {
        Text(ds.id)
          .font(.system(size: scaled(11.5), weight: .semibold, design: .monospaced))
          .lineLimit(1)
          .truncationMode(.middle)
        Spacer(minLength: 4)
        if let count = ds.rowCount {
          InfraTagPill(text: "\(count.formatted()) rows", tint: theme.accent, fontSize: scaled(9.5))
        }
      }
      Text(ds.summary)
        .font(.system(size: scaled(10.5)))
        .foregroundStyle(.secondary)
        .lineLimit(2)
      HStack {
        if let rel = InfraFormatters.relativeDate(ds.updatedAt) {
          Text(rel)
            .font(.system(size: scaled(9.5)).monospacedDigit())
            .foregroundStyle(.tertiary)
        }
        Spacer()
        Button("Reveal") {
          onOpenFolder(URL(fileURLWithPath: ds.path))
        }
        .buttonStyle(.borderless)
        .font(.system(size: scaled(10.5), weight: .medium))
      }
    }
    .padding(scaled(10))
    .frame(maxWidth: .infinity, alignment: .topLeading)
    .background(cardFill)
    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    .help(ds.path)
  }

  // MARK: - Fleet Machines & Models Section

  private func machinesSection(_ machines: [MachineNodeEntry]) -> some View {
    VStack(alignment: .leading, spacing: scaled(10)) {
      sectionHeader(
        title: "Fleet Machines & Models",
        symbol: "desktopcomputer.and.macbook",
        count: machines.count,
        subtitle: "\(machines.filter(\.online).count) online"
      )

      LazyVGrid(
        columns: [GridItem(.adaptive(minimum: scaled(380)), spacing: scaled(12), alignment: .top)],
        alignment: .leading,
        spacing: scaled(12)
      ) {
        ForEach(machines) { machine in
          machineCard(machine)
        }
      }
    }
  }

  private func machineCard(_ machine: MachineNodeEntry) -> some View {
    let isExpandedBinding = Binding<Bool>(
      get: { expandedMachines.contains(machine.id) },
      set: { open in
        if open { expandedMachines.insert(machine.id) } else { expandedMachines.remove(machine.id) }
      }
    )

    return DisclosureGroup(isExpanded: isExpandedBinding) {
      VStack(alignment: .leading, spacing: scaled(10)) {
        if !machine.online, let err = machine.error, !err.isEmpty {
          HStack(spacing: 6) {
            Image(systemName: "wifi.exclamationmark")
              .foregroundStyle(.orange)
            Text(err)
              .font(.system(size: scaled(11.5)))
              .foregroundStyle(.secondary)
              .textSelection(.enabled)
          }
          .padding(.horizontal, scaled(8))
          .padding(.vertical, scaled(5))
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(RoundedRectangle(cornerRadius: 6).fill(Color.orange.opacity(0.10)))
        }

        if let gpu = machine.gpu {
          gpuCard(gpu)
        }

        if !machine.services.isEmpty {
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: scaled(5)) {
              ForEach(machine.services, id: \.self) { service in
                InfraTagPill(
                  text: service,
                  symbol: serviceSymbol(service),
                  tint: serviceTint(service),
                  fontSize: scaled(10.5)
                )
              }
            }
          }
        }

        machineModelsDisclosure(machine)
      }
      .padding(.top, scaled(8))
    } label: {
      machineHeaderLabel(machine)
    }
    .padding(scaled(12))
    .frame(maxWidth: .infinity, alignment: .topLeading)
    .background(cardFill)
    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .strokeBorder(Color.primary.opacity(0.08))
    )
  }

  private func machineHeaderLabel(_ machine: MachineNodeEntry) -> some View {
    HStack(alignment: .center, spacing: scaled(8)) {
      Circle()
        .fill(machine.online ? Color.green : Color.red.opacity(0.75))
        .frame(width: scaled(8), height: scaled(8))
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: scaled(6)) {
          Text(machine.name)
            .font(.system(size: scaled(13.5), weight: .semibold))
          if !machine.role.isEmpty {
            Text(machine.role)
              .font(.system(size: scaled(11)))
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
        }
        HStack(spacing: scaled(6)) {
          if !machine.os.isEmpty {
            Text(machine.os)
              .lineLimit(1)
          }
          if !machine.host.isEmpty {
            Text("·")
            Text(machine.lanHost.map { "\($0) / \(machine.host)" } ?? machine.host)
              .monospaced()
              .lineLimit(1)
              .truncationMode(.middle)
          }
          if let uptime = machine.uptime, !uptime.isEmpty {
            Text("· up \(uptime)")
          }
        }
        .font(.system(size: scaled(10.5)))
        .foregroundStyle(.secondary)
      }
      Spacer(minLength: 4)
      InfraTagPill(
        text: machine.route,
        tint: routeTint(machine.route),
        fontSize: scaled(10.5)
      )
    }
    .contentShape(Rectangle())
  }

  private func gpuCard(_ gpu: MachineGPUInfo) -> some View {
    let total = max(1, gpu.vramTotalMiB)
    let clampedUsed = min(max(0, gpu.vramUsedMiB), total)
    let ratio = Double(clampedUsed) / Double(total)
    return VStack(alignment: .leading, spacing: scaled(6)) {
      HStack {
        Label(gpu.name, systemImage: "memorychip")
          .font(.system(size: scaled(12), weight: .medium))
          .lineLimit(1)
        Spacer()
        Text("\(gpu.utilizationPct)% util")
          .font(.system(size: scaled(11), weight: .semibold).monospacedDigit())
          .foregroundStyle(gpu.utilizationPct >= 80 ? .green : .secondary)
      }
      ProgressView(value: Double(clampedUsed), total: Double(total))
        .tint(ratio > 0.9 ? .orange : theme.accent)
      HStack(spacing: scaled(10)) {
        Text("VRAM \(InfraFormatters.vramMiB(gpu.vramUsedMiB)) / \(InfraFormatters.vramMiB(gpu.vramTotalMiB))")
          .monospacedDigit()
        Spacer()
        if let temp = gpu.tempC {
          Label("\(temp) °C", systemImage: "thermometer.medium")
            .foregroundStyle(temp >= 80 ? .orange : .secondary)
            .monospacedDigit()
        }
        if let power = gpu.powerW {
          Label(String(format: "%.0f W", power), systemImage: "bolt.fill")
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
      }
      .font(.system(size: scaled(10.5)))
      .foregroundStyle(.secondary)
    }
    .padding(scaled(10))
    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.04)))
  }

  @ViewBuilder
  private func machineModelsDisclosure(_ machine: MachineNodeEntry) -> some View {
    if machine.models.isEmpty {
      Text("No local models discovered.")
        .font(.system(size: scaled(11.5)))
        .foregroundStyle(.tertiary)
    } else {
      let modelsOpen = Binding<Bool>(
        get: { expandedModels.contains(machine.id) },
        set: { open in
          if open { expandedModels.insert(machine.id) } else { expandedModels.remove(machine.id) }
        }
      )
      let grouped = Dictionary(grouping: machine.models, by: \.backend)
      let orderedBackends = grouped.keys.sorted { lhs, rhs in
        let priority: [String: Int] = ["lmstudio": 0, "mlx": 1, "ollama": 2, "gguf": 3, "hf": 4, "hf-merged": 5, "adapters": 6]
        let lp = priority[lhs.lowercased()] ?? 99
        let rp = priority[rhs.lowercased()] ?? 99
        if lp != rp { return lp < rp }
        return lhs.localizedStandardCompare(rhs) == .orderedAscending
      }

      DisclosureGroup("Models (\(machine.modelCount))", isExpanded: modelsOpen) {
        VStack(alignment: .leading, spacing: scaled(8)) {
          ForEach(orderedBackends, id: \.self) { backend in
            let entries = grouped[backend] ?? []
            VStack(alignment: .leading, spacing: scaled(4)) {
              Text("\(backend) (\(entries.count))")
                .font(.system(size: scaled(10), weight: .semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
              ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                modelRow(entry, isLocalControlPlane: machine.id == "oracle-m5")
              }
            }
          }
        }
        .padding(.top, scaled(4))
      }
      .font(.system(size: scaled(11.5), weight: .medium))
    }
  }

  private func modelRow(_ entry: MachineModelEntry, isLocalControlPlane: Bool) -> some View {
    let canToggle = isLocalControlPlane && (entry.backend == "lmstudio" || entry.backend == "ollama")
    let isBusy = model.busyModelID == entry.id

    return HStack(spacing: scaled(6)) {
      Circle()
        .fill(entry.loaded ? Color.green : Color.secondary.opacity(0.3))
        .frame(width: 6, height: 6)
      Text(entry.name)
        .font(.system(size: scaled(11.5)))
        .lineLimit(1)
        .truncationMode(.middle)
      if let format = entry.format, !format.isEmpty {
        Text(format)
          .font(.system(size: scaled(9.5), weight: .medium))
          .padding(.horizontal, 5)
          .padding(.vertical, 1)
          .background(Capsule().fill(Color.primary.opacity(0.08)))
          .foregroundStyle(.secondary)
      }
      if let sizeBytes = entry.sizeBytes, sizeBytes > 0 {
        Text(InfraFormatters.bytes(sizeBytes))
          .font(.system(size: scaled(10)).monospacedDigit())
          .foregroundStyle(.tertiary)
      }
      Spacer(minLength: 4)
      if canToggle {
        if isBusy {
          ProgressView()
            .controlSize(.mini)
            .padding(.horizontal, 6)
        } else {
          Button(entry.loaded ? "Unload" : "Load") {
            if entry.loaded {
              model.unloadLocalModel(entry.id, backend: entry.backend)
            } else {
              model.loadLocalModel(entry.id, backend: entry.backend)
            }
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
          .tint(entry.loaded ? .orange : theme.accent)
          .disabled(model.busyModelID != nil)
        }
      }
    }
    .padding(.horizontal, scaled(6))
    .padding(.vertical, scaled(3))
    .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(entry.loaded ? 0.05 : 0.02)))
    .help(entry.path ?? entry.id)
    .contextMenu {
      Button("Copy Model Name") { copyText(entry.name) }
      if let path = entry.path, !path.isEmpty {
        Button("Copy Model Path") { copyText(path) }
      }
    }
  }

  // MARK: - Vast.ai Instances Section

  private func vastSection(_ instances: [VastInstanceEntry]) -> some View {
    VStack(alignment: .leading, spacing: scaled(10)) {
      sectionHeader(title: "Vast.ai Instances", symbol: "cloud", count: instances.count)

      LazyVGrid(
        columns: [GridItem(.adaptive(minimum: scaled(340)), spacing: scaled(12), alignment: .top)],
        alignment: .leading,
        spacing: scaled(12)
      ) {
        ForEach(instances) { instance in
          VStack(alignment: .leading, spacing: scaled(8)) {
            HStack(spacing: scaled(6)) {
              Text(instance.label.isEmpty ? "Instance \(instance.id)" : instance.label)
                .font(.system(size: scaled(13), weight: .semibold))
                .lineLimit(1)
              TrainingStatusBadge(status: instance.status, fontSize: scaled(10.5))
              Spacer()
              if let dph = instance.dphTotal {
                Text(String(format: "$%.2f/hr", dph))
                  .font(.system(size: scaled(11), weight: .medium).monospacedDigit())
                  .foregroundStyle(.secondary)
              }
            }

            HStack(spacing: scaled(8)) {
              Label("\(instance.numGpus)x \(instance.gpuName)", systemImage: "memorychip")
                .font(.system(size: scaled(11.5)))
              Spacer()
              if let sshHost = instance.sshHost, !sshHost.isEmpty {
                let port = instance.sshPort ?? 22
                Text("ssh -p \(port) root@\(sshHost)")
                  .font(.system(size: scaled(10.5), design: .monospaced))
                  .foregroundStyle(.secondary)
                  .lineLimit(1)
                  .truncationMode(.middle)
              }
            }

            if let sshHost = instance.sshHost, !sshHost.isEmpty {
              let port = instance.sshPort ?? 22
              let cmd = "ssh -p \(port) root@\(sshHost)"
              HStack(spacing: scaled(8)) {
                Button("Open SSH") { ActionRunner.openTerminal(cmd, arguments: []) }
                  .buttonStyle(.bordered)
                Button("Copy SSH") { copyText(cmd) }
                  .buttonStyle(.bordered)
              }
              .controlSize(.small)
            }
          }
          .padding(scaled(12))
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(cardFill)
          .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
          .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
        }
      }
    }
  }

  // MARK: - Helpers

  private var cardFill: some ShapeStyle {
    theme.isCustomSurface ? theme.elevatedSurface.opacity(0.55) : Color.primary.opacity(0.04)
  }

  private func sectionHeader(title: String, symbol: String, count: Int, subtitle: String? = nil) -> some View {
    HStack(spacing: scaled(7)) {
      Label(title, systemImage: symbol)
        .font(.system(size: scaled(13), weight: .semibold))
      Text("\(count)")
        .font(.system(size: scaled(11), weight: .semibold).monospacedDigit())
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
        .padding(.vertical, 1)
        .background(Capsule().fill(Color.primary.opacity(0.07)))
      if let subtitle, !subtitle.isEmpty {
        Text(subtitle)
          .font(.system(size: scaled(11), weight: .medium))
          .foregroundStyle(.green)
      }
    }
  }

  private func routeTint(_ route: String) -> Color {
    switch route.lowercased() {
    case "local": return theme.accent
    case "ssh": return .green
    case "http": return .orange
    default: return .secondary
    }
  }

  private func serviceSymbol(_ service: String) -> String {
    switch service.lowercased() {
    case "pocket-hub": return "iphone"
    case "lm-studio": return "sparkles"
    case "mlx-embeddings": return "cpu"
    case "ollama": return "terminal"
    case "cuda": return "bolt"
    case "ssh": return "network"
    default: return "gearshape"
    }
  }

  private func serviceTint(_ service: String) -> Color {
    switch service.lowercased() {
    case "cuda", "mlx-embeddings": return .green
    case "lm-studio", "ollama": return theme.accent
    case "pocket-hub": return .purple
    default: return .secondary
    }
  }
}

// MARK: - Reusable Training & Log Components (shared with Preview.swift)

struct TrainingStatusBadge: View {
  let status: String
  var fontSize: CGFloat = 11
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var normalized: String { status.lowercased() }

  private var tint: Color {
    switch normalized {
    case "running": return .green
    case "completed": return .blue
    case "failed": return .red
    case "stopped": return .secondary
    default: return .secondary
    }
  }

  var body: some View {
    HStack(spacing: 4) {
      if normalized == "running" {
        Circle()
          .fill(Color.green)
          .frame(width: 6, height: 6)
          .shadow(color: Color.green.opacity(0.75), radius: 3)
          .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion)
      }
      Text(normalized)
        .font(.system(size: fontSize, weight: .semibold))
    }
    .padding(.horizontal, 7)
    .padding(.vertical, 2)
    .foregroundStyle(tint)
    .background(Capsule().fill(tint.opacity(0.15)))
    .fixedSize()
  }
}

struct InfraTagPill: View {
  let text: String
  var symbol: String? = nil
  var tint: Color = .secondary
  var fontSize: CGFloat = 10.5

  var body: some View {
    HStack(spacing: 3) {
      if let symbol {
        Image(systemName: symbol)
          .font(.system(size: max(8.5, fontSize - 1)))
      }
      Text(text)
        .font(.system(size: fontSize, weight: .medium))
        .lineLimit(1)
    }
    .padding(.horizontal, 6)
    .padding(.vertical, 2)
    .foregroundStyle(tint == .secondary ? Color.secondary : tint)
    .background(Capsule().fill(tint == .secondary ? Color.primary.opacity(0.07) : tint.opacity(0.15)))
    .fixedSize()
  }
}

struct TrainingRunMetricsStrip: View {
  let run: TrainingRunEntry
  var fontScale: CGFloat = 1.0
  var compact: Bool = false

  private var stepValue: String {
    if let maxSteps = run.maxSteps, maxSteps > 0 {
      return "\(run.step) / \(maxSteps)"
    }
    return "\(run.step)"
  }

  var body: some View {
    let tiles: [(label: String, value: String, progress: Double?)] = [
      (
        "Step",
        stepValue,
        (run.maxSteps ?? 0) > 0 ? min(1, max(0, Double(run.step) / Double(run.maxSteps!))) : nil
      ),
      ("Epoch", run.epoch.map { String(format: "%.2f", $0) } ?? "–", nil),
      ("Latest Loss", run.latestLoss.map { String(format: "%.4f", $0) } ?? "–", nil),
      ("Min Loss", run.minLoss.map { String(format: "%.4f", $0) } ?? "–", nil),
      ("Peak VRAM", run.peakVramMiB.map(InfraFormatters.vramMiB) ?? "–", nil),
      ("Peak Power", run.peakPowerW.map { String(format: "%.0f W", $0) } ?? "–", nil),
      ("Peak Temp", run.peakTempC.map { "\($0) °C" } ?? "–", nil),
    ]

    LazyVGrid(
      columns: [GridItem(.adaptive(minimum: compact ? 84 : 102), spacing: 6 * fontScale, alignment: .top)],
      alignment: .leading,
      spacing: 6 * fontScale
    ) {
      ForEach(tiles, id: \.label) { tile in
        VStack(alignment: .leading, spacing: 2) {
          Text(tile.label)
            .font(.system(size: 9.5 * fontScale, weight: .medium))
            .foregroundStyle(.secondary)
          Text(tile.value)
            .font(.system(size: (compact ? 11.5 : 12.5) * fontScale, weight: .semibold).monospacedDigit())
            .lineLimit(1)
          if let progress = tile.progress {
            ProgressView(value: progress)
              .controlSize(.mini)
          }
        }
        .padding(.horizontal, 8 * fontScale)
        .padding(.vertical, 5 * fontScale)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.045)))
      }
    }
  }
}

struct TrainingLossChartView: View {
  let points: [TrainingMetricPoint]
  let accent: Color
  var height: CGFloat = 148
  var compact: Bool = false

  private var yDomain: ClosedRange<Double> {
    let losses = points.map(\.loss).filter(\.isFinite)
    guard let minLoss = losses.min(), let maxLoss = losses.max() else { return 0...1 }
    let span = maxLoss - minLoss
    if span < 0.0005 {
      let pad = max(0.02, abs(minLoss) * 0.1)
      return max(0, minLoss - pad)...(maxLoss + pad)
    }
    let pad = span * 0.12
    return max(0, minLoss - pad)...(maxLoss + pad)
  }

  var body: some View {
    let indexed = Array(points.enumerated())
    let last = indexed.last

    VStack(alignment: .leading, spacing: 4) {
      HStack {
        Text("Loss Curve")
          .font(.system(size: compact ? 10 : 11, weight: .semibold))
          .foregroundStyle(.secondary)
          .textCase(.uppercase)
        Spacer()
        if let first = points.first, let tail = points.last {
          Text(String(format: "%.3f → %.3f", first.loss, tail.loss))
            .font(.system(size: compact ? 10 : 11).monospacedDigit())
            .foregroundStyle(.secondary)
        }
      }

      Chart {
        ForEach(indexed, id: \.offset) { item in
          AreaMark(
            x: .value("Step", item.element.step),
            yStart: .value("Baseline", yDomain.lowerBound),
            yEnd: .value("Loss", item.element.loss)
          )
          .interpolationMethod(.monotone)
          .foregroundStyle(
            LinearGradient(
              colors: [accent.opacity(0.28), accent.opacity(0.02)],
              startPoint: .top,
              endPoint: .bottom
            )
          )

          LineMark(
            x: .value("Step", item.element.step),
            y: .value("Loss", item.element.loss)
          )
          .interpolationMethod(.monotone)
          .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
          .foregroundStyle(accent)
        }

        if let last {
          PointMark(
            x: .value("Step", last.element.step),
            y: .value("Loss", last.element.loss)
          )
          .symbolSize(46)
          .foregroundStyle(accent)
        }
      }
      .chartYScale(domain: yDomain)
      .chartXAxis {
        AxisMarks(values: .automatic(desiredCount: compact ? 4 : 6)) { value in
          AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
            .foregroundStyle(Color.primary.opacity(0.1))
          AxisValueLabel {
            if let step = value.as(Int.self) {
              Text("\(step)")
                .font(.caption2.monospacedDigit())
            }
          }
        }
      }
      .chartYAxis {
        AxisMarks(position: .leading, values: .automatic(desiredCount: compact ? 3 : 4)) { value in
          AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
            .foregroundStyle(Color.primary.opacity(0.09))
          AxisValueLabel {
            if let loss = value.as(Double.self) {
              Text(String(format: "%.2f", loss))
                .font(.caption2.monospacedDigit())
            }
          }
        }
      }
      .frame(height: height)
    }
    .padding(compact ? 8 : 10)
    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.03)))
  }
}

struct TrainingLogSheetView: View {
  let title: String
  let log: TrainingLogResponse
  let loading: Bool
  let onRefresh: () -> Void
  let onClose: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        VStack(alignment: .leading, spacing: 2) {
          Text(title.isEmpty ? log.runID : title)
            .font(.headline)
          if !log.logPath.isEmpty {
            Text((log.logPath as NSString).abbreviatingWithTildeInPath)
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
              .truncationMode(.middle)
          }
        }
        Spacer()
        if loading {
          ProgressView().controlSize(.small)
        }
        Button {
          onRefresh()
        } label: {
          Label("Refresh", systemImage: "arrow.clockwise")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(loading)

        Button {
          copyText(log.lines.joined(separator: "\n"))
        } label: {
          Label("Copy", systemImage: "doc.on.doc")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(log.lines.isEmpty)

        if !log.logPath.isEmpty {
          Button {
            NSWorkspace.shared.open(URL(fileURLWithPath: log.logPath))
          } label: {
            Label("Open File", systemImage: "arrow.up.forward.app")
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
        }

        Button("Close") {
          onClose()
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .keyboardShortcut(.cancelAction)
      }
      .padding(12)

      Divider()

      if log.lines.isEmpty {
        Text("No log lines available yet.")
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollView([.vertical, .horizontal]) {
          Text(log.lines.joined(separator: "\n"))
            .font(.system(size: 11.5, design: .monospaced))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
        }
      }
    }
    .frame(minWidth: 680, minHeight: 460)
  }
}

enum InfraFormatters {
  static func vramMiB(_ mib: Int) -> String {
    if mib >= 1024 {
      return String(format: "%.1f GiB", Double(mib) / 1024.0)
    }
    return "\(mib) MiB"
  }

  static func bytes(_ sizeBytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
  }

  static func duration(_ secs: Int?) -> String? {
    guard let secs, secs >= 0 else { return nil }
    let hours = secs / 3600
    let mins = (secs % 3600) / 60
    let rem = secs % 60
    if hours > 0 { return "\(hours)h \(mins)m" }
    if mins > 0 { return "\(mins)m \(rem)s" }
    return "\(rem)s"
  }

  static func relativeDate(_ rawISO: String) -> String? {
    guard !rawISO.isEmpty else { return nil }
    let frac = ISO8601DateFormatter()
    frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    guard let date = frac.date(from: rawISO) ?? ISO8601DateFormatter().date(from: rawISO) else {
      return nil
    }
    let rel = RelativeDateTimeFormatter()
    rel.unitsStyle = .abbreviated
    return rel.localizedString(for: date, relativeTo: Date())
  }
}
