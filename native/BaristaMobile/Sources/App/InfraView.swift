import BaristaCore
import Charts
import SwiftUI
import UIKit

private enum InfraFilter: String, CaseIterable, Identifiable {
  case all = "All"
  case trainings = "Trainings"
  case machines = "Machines"

  var id: String { rawValue }
}

struct InfraView: View {
  @EnvironmentObject private var store: BaristaAppState
  @Environment(\.horizontalSizeClass) private var sizeClass
  @Environment(\.colorScheme) private var colorScheme

  @State private var filter: InfraFilter = .all
  @State private var expandedMachineIDs: Set<String> = []
  @State private var didSeedExpansion = false
  @State private var selectedLogRun: TrainingRunEntry?
  @State private var busyModelKey: String?

  private var trainings: [TrainingRunEntry] {
    store.infraSnapshot?.trainings ?? []
  }

  private var machines: [MachineNodeEntry] {
    store.infraSnapshot?.machines ?? []
  }

  private var vastInstances: [VastInstanceEntry] {
    store.infraSnapshot?.vastInstances ?? []
  }

  private var showTrainings: Bool {
    filter == .all || filter == .trainings
  }

  private var showMachines: Bool {
    filter == .all || filter == .machines
  }

  var body: some View {
    Group {
      if !store.config.isConfigured {
        BaristaUnpairedView(
          onScanQR: { store.showQRScanner = true },
          onSettings: { store.showSettings = true }
        )
        .background(BaristaGroupedBackground())
      } else {
        List {
          if case .offline(let msg) = store.connectionState {
            Section {
              BaristaDisconnectedBanner(
                message: msg,
                isConnecting: false,
                onReconnect: {
                  Task {
                    await store.reconnect(force: true)
                    await store.refreshInfra(force: true)
                  }
                },
                onScanQR: { store.showQRScanner = true },
                onSettings: { store.showSettings = true }
              )
              .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
              .listRowBackground(Color.clear)
            }
          }

          if let snapshot = store.infraSnapshot {
            Section {
              Picker("Filter", selection: $filter) {
                ForEach(InfraFilter.allCases) { item in
                  Text(item.rawValue).tag(item)
                }
              }
              .pickerStyle(.segmented)
              .listRowBackground(Color.clear)
              .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0))
            }

            summaryHeaderSection(snapshot)

            if showTrainings {
              trainingsSection
            }

            if showMachines {
              machinesSection
              if !vastInstances.isEmpty {
                vastSection
              }
            }
          } else if store.infraLoading {
            HStack {
              Spacer()
              ProgressView("Loading infrastructure…")
              Spacer()
            }
            .padding(.vertical, 32)
            .listRowBackground(Color.clear)
          } else {
            ContentUnavailableView {
              Label("No Infra Snapshot Yet", systemImage: "server.rack")
            } description: {
              Text("Pull down or tap Refresh to inspect machines, GPUs, and training runs.")
            } actions: {
              Button("Refresh") {
                Task { await store.refreshInfra(force: true) }
              }
              .buttonStyle(.bordered)
            }
            .listRowBackground(Color.clear)
          }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .refreshable {
          await store.refreshInfra(force: true)
        }
        .frame(maxWidth: sizeClass == .regular ? 820 : .infinity)
        .frame(maxWidth: .infinity)
        .background(BaristaGroupedBackground())
      }
    }
    .navigationTitle("Infra & Trainings")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      if store.config.isConfigured {
        ToolbarItem(placement: .topBarTrailing) {
          Button {
            Task { await store.refreshInfra(force: true) }
          } label: {
            if store.infraLoading {
              ProgressView()
            } else {
              Image(systemName: "arrow.clockwise")
            }
          }
          .disabled(store.infraLoading)
          .accessibilityLabel("Refresh Infra")
        }
      }
    }
    .sheet(item: $selectedLogRun) { run in
      TrainingLogSheet(run: run)
        .environmentObject(store)
    }
    .task {
      seedInitialExpansionIfNeeded()
      if store.config.isConfigured && store.infraSnapshot == nil {
        await store.refreshInfra(force: false)
      }
    }
    .onChange(of: store.infraSnapshot?.generatedAt) { _, _ in
      seedInitialExpansionIfNeeded()
    }
  }

  private func seedInitialExpansionIfNeeded() {
    guard !didSeedExpansion, !machines.isEmpty else { return }
    didSeedExpansion = true
    let initial = machines.filter { $0.online && ($0.gpu != nil || $0.id == "oracle-m5") }.map(\.id)
    if !initial.isEmpty {
      expandedMachineIDs = Set(initial)
    } else if let first = machines.first {
      expandedMachineIDs = [first.id]
    }
  }

  // MARK: - Overview Header

  private func summaryHeaderSection(_ snapshot: InfraSnapshotResponse) -> some View {
    let onlineCount = machines.filter(\.online).count
    let activeTrainings = trainings.filter { $0.status.lowercased() == "running" }.count
    let totalModels = machines.reduce(0) { $0 + max($1.modelCount, $1.models.count) }

    return Section {
      HStack(spacing: BaristaTheme.Spacing.md) {
        summaryStat(
          title: "Machines",
          value: "\(onlineCount)/\(machines.count)",
          subtitle: "online",
          tint: onlineCount > 0 ? .green : .orange
        )
        Divider().frame(height: 30)
        summaryStat(
          title: "Trainings",
          value: "\(trainings.count)",
          subtitle: activeTrainings > 0 ? "\(activeTrainings) running" : "tracked",
          tint: activeTrainings > 0 ? .green : .accentColor
        )
        Divider().frame(height: 30)
        summaryStat(
          title: "Models",
          value: "\(totalModels)",
          subtitle: "across nodes",
          tint: .teal
        )
      }
      .padding(.vertical, BaristaTheme.Spacing.xs)

      if snapshot.stale || !snapshot.generatedAt.isEmpty {
        HStack(spacing: 6) {
          if snapshot.stale {
            BaristaPill(text: "Cached", icon: "clock", tint: .orange)
          }
          if !snapshot.generatedAt.isEmpty {
            Text("Updated \(BaristaFormat.shortTimestamp(snapshot.generatedAt))")
              .font(.caption2.monospacedDigit())
              .foregroundStyle(.secondary)
          }
          Spacer()
        }
      }
    }
  }

  private func summaryStat(title: String, value: String, subtitle: String, tint: Color) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(title)
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.secondary)
      HStack(alignment: .firstTextBaseline, spacing: 4) {
        Text(value)
          .font(.title3.bold().monospacedDigit())
          .foregroundStyle(tint)
        Text(subtitle)
          .font(.caption2)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  // MARK: - Trainings Section

  private var trainingsSection: some View {
    Section("Trainings (\(trainings.count))") {
      if trainings.isEmpty {
        Text("No training runs found.")
          .font(.subheadline)
          .foregroundStyle(.secondary)
      } else {
        ForEach(trainings) { run in
          trainingRunCard(run)
        }
      }
    }
  }

  private func trainingRunCard(_ run: TrainingRunEntry) -> some View {
    let badge = Self.trainingStatusBadge(run.status)

    return VStack(alignment: .leading, spacing: BaristaTheme.Spacing.sm) {
      HStack(alignment: .top, spacing: BaristaTheme.Spacing.sm) {
        VStack(alignment: .leading, spacing: 3) {
          Text(run.name)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
            .lineLimit(2)

          HStack(spacing: 5) {
            Text(run.host)
              .font(.caption.weight(.medium))
              .foregroundStyle(.secondary)
            if !run.backend.isEmpty {
              Text("· \(run.backend)")
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            if let elapsed = run.elapsedSec, elapsed > 0 {
              Text("· \(Self.formatDuration(elapsed))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            let age = BaristaFormat.relativeAge(run.updatedAt)
            if !age.isEmpty {
              Text("· \(age)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.tertiary)
            }
          }
          .lineLimit(1)
        }

        Spacer(minLength: BaristaTheme.Spacing.xs)

        HStack(spacing: 4) {
          BaristaStatusDot(color: badge.tint, size: 6)
          Text(badge.label)
            .font(.caption2.weight(.semibold))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .foregroundStyle(badge.tint)
        .background(Capsule().fill(badge.tint.opacity(BaristaTheme.tonalOpacity(for: colorScheme))))
        .overlay(
          Capsule()
            .stroke(badge.tint.opacity(BaristaTheme.hairlineOpacity(for: colorScheme)), lineWidth: 0.5)
        )
        .layoutPriority(1)
      }

      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 6) {
          if let maxSteps = run.maxSteps, maxSteps > 0 {
            BaristaPill(
              text: "Step \(run.step)/\(maxSteps)",
              icon: "figure.run",
              tint: badge.tint
            )
          } else if run.step > 0 {
            BaristaPill(text: "Step \(run.step)", icon: "figure.run", tint: badge.tint)
          }

          if let epoch = run.epoch {
            BaristaPill(text: String(format: "Epoch %.2f", epoch), tint: .secondary)
          }

          if let loss = run.latestLoss {
            BaristaPill(text: String(format: "Loss %.3f", loss), tint: .accentColor)
          }

          if let minLoss = run.minLoss {
            BaristaPill(text: String(format: "Min %.3f", minLoss), tint: .teal)
          }
        }
      }

      if let maxSteps = run.maxSteps, maxSteps > 0 {
        let progress = min(1.0, max(0.0, Double(run.step) / Double(maxSteps)))
        thinProgressBar(ratio: progress, tint: badge.tint)
      }

      if run.peakVramMiB != nil || run.peakPowerW != nil || run.peakTempC != nil {
        HStack(spacing: 6) {
          if let vram = run.peakVramMiB, vram > 0 {
            BaristaPill(text: Self.formatVRAM(vram), icon: "memorychip", tint: .indigo)
          }
          if let power = run.peakPowerW, power > 0 {
            BaristaPill(text: "\(Int(power.rounded())) W", icon: "bolt.fill", tint: .orange)
          }
          if let temp = run.peakTempC, temp > 0 {
            BaristaPill(text: "\(temp) °C", icon: "thermometer.medium", tint: temp >= 80 ? .red : .teal)
          }
          Spacer(minLength: 0)
        }
      }

      if !run.lossHistory.isEmpty {
        lossChart(points: run.lossHistory, tint: badge.tint)
      }

      if let evalSummary = run.evalSummary, !evalSummary.isEmpty {
        Text(evalSummary)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(3)
      } else if !run.summary.isEmpty && run.status.lowercased() == "failed" {
        Text(run.summary)
          .font(.caption)
          .foregroundStyle(.red)
          .lineLimit(2)
      }

      HStack {
        if !run.path.isEmpty {
          Text(BaristaTheme.prettyPath(run.path))
            .font(.caption2.monospaced())
            .foregroundStyle(.tertiary)
            .lineLimit(1)
            .truncationMode(.middle)
        }
        Spacer(minLength: BaristaTheme.Spacing.sm)
        Button {
          selectedLogRun = run
        } label: {
          BaristaToolbarPill(icon: "doc.text.magnifyingglass", text: "View Log", tint: .accentColor)
        }
        .buttonStyle(.plain)
      }
    }
    .padding(.vertical, BaristaTheme.Spacing.xs)
  }

  private func lossChart(points: [TrainingMetricPoint], tint: Color) -> some View {
    let losses = points.map(\.loss)
    let minLoss = losses.min() ?? 0
    let maxLoss = losses.max() ?? 1
    let span = max(0.02, maxLoss - minLoss)
    let yMin = max(0, minLoss - span * 0.12)
    let yMax = maxLoss + span * 0.12

    return VStack(alignment: .leading, spacing: 4) {
      Chart {
        if points.count >= 2 {
          ForEach(points) { pt in
            AreaMark(
              x: .value("Step", pt.step),
              yStart: .value("Base", yMin),
              yEnd: .value("Loss", pt.loss)
            )
            .interpolationMethod(.monotone)
            .foregroundStyle(
              LinearGradient(
                colors: [tint.opacity(0.28), tint.opacity(0.02)],
                startPoint: .top,
                endPoint: .bottom
              )
            )

            LineMark(
              x: .value("Step", pt.step),
              y: .value("Loss", pt.loss)
            )
            .interpolationMethod(.monotone)
            .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            .foregroundStyle(tint)
          }
        }

        if let last = points.last {
          PointMark(
            x: .value("Step", last.step),
            y: .value("Loss", last.loss)
          )
          .foregroundStyle(tint)
          .symbolSize(34)
        }
      }
      .chartYScale(domain: yMin...yMax)
      .chartXAxis {
        AxisMarks(values: .automatic(desiredCount: 4)) { value in
          AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 2]))
            .foregroundStyle(Color(.separator).opacity(BaristaTheme.hairlineOpacity(for: colorScheme)))
          AxisValueLabel {
            if let step = value.as(Int.self) {
              Text("\(step)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }
          }
        }
      }
      .chartYAxis {
        AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
          AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
            .foregroundStyle(Color(.separator).opacity(BaristaTheme.hairlineOpacity(for: colorScheme)))
          AxisValueLabel {
            if let num = value.as(Double.self) {
              Text(String(format: "%.2f", num))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }
          }
        }
      }
      .frame(height: 112)
      .padding(.top, 2)
    }
  }

  // MARK: - Machines & Models Section

  private var machinesSection: some View {
    Section("Machines & Models (\(machines.count))") {
      if machines.isEmpty {
        Text("No machines registered.")
          .font(.subheadline)
          .foregroundStyle(.secondary)
      } else {
        ForEach(machines) { machine in
          machineCard(machine)
        }
      }
    }
  }

  private func machineCard(_ machine: MachineNodeEntry) -> some View {
    let isExpanded = Binding<Bool>(
      get: { expandedMachineIDs.contains(machine.id) },
      set: { open in
        if open {
          expandedMachineIDs.insert(machine.id)
        } else {
          expandedMachineIDs.remove(machine.id)
        }
      }
    )

    return DisclosureGroup(isExpanded: isExpanded) {
      VStack(alignment: .leading, spacing: BaristaTheme.Spacing.md) {
        if !machine.online, let err = machine.error, !err.isEmpty {
          Label(err, systemImage: "exclamationmark.triangle.fill")
            .font(.caption)
            .foregroundStyle(.orange)
        }

        if !machine.host.isEmpty || (machine.uptime?.isEmpty == false) {
          HStack(spacing: 8) {
            if !machine.host.isEmpty {
              Text(machine.host)
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
            }
            if let uptime = machine.uptime, !uptime.isEmpty {
              Text("· up \(uptime)")
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
          }
        }

        if let gpu = machine.gpu {
          gpuStatsBlock(gpu)
        }

        if !machine.services.isEmpty {
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
              ForEach(machine.services, id: \.self) { service in
                BaristaPill(text: service, icon: Self.serviceIcon(for: service), tint: Self.serviceColor(for: service))
              }
            }
          }
        }

        let grouped = Self.groupedModels(for: machine)
        if grouped.isEmpty {
          Text("No models reported on this node.")
            .font(.caption)
            .foregroundStyle(.secondary)
        } else {
          VStack(alignment: .leading, spacing: BaristaTheme.Spacing.sm) {
            ForEach(grouped, id: \.backend) { group in
              VStack(alignment: .leading, spacing: 6) {
                HStack {
                  Text(Self.backendTitle(group.backend))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                  Spacer()
                  Text("\(group.models.count)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
                }

                ForEach(group.models) { model in
                  machineModelRow(machine: machine, model: model)
                }
              }
              .padding(.top, 2)
            }
          }
        }
      }
      .padding(.top, BaristaTheme.Spacing.sm)
    } label: {
      machineHeaderLabel(machine)
    }
  }

  private func machineHeaderLabel(_ machine: MachineNodeEntry) -> some View {
    let routeTint: Color = machine.online ? .green : .secondary
    let modelTotal = max(machine.modelCount, machine.models.count)

    return VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: BaristaTheme.Spacing.sm) {
        BaristaStatusDot(color: machine.online ? .green : Color.secondary.opacity(0.45), size: 8)
        Text(machine.name)
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(.primary)
          .lineLimit(1)
        Spacer(minLength: BaristaTheme.Spacing.xs)
        BaristaPill(
          text: machine.route.isEmpty ? (machine.online ? "online" : "offline") : machine.route,
          tint: routeTint
        )
      }

      HStack(spacing: 6) {
        let subtitle = [machine.role, machine.os]
          .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
          .filter { !$0.isEmpty }
          .joined(separator: " · ")
        if !subtitle.isEmpty {
          Text(subtitle)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        Spacer(minLength: 4)
        if let gpu = machine.gpu {
          Text("\(gpu.utilizationPct)% · \(Self.formatVRAM(gpu.vramTotalMiB))")
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        } else if modelTotal > 0 {
          Text("\(modelTotal) models")
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
      }
    }
    .padding(.vertical, 2)
  }

  private func gpuStatsBlock(_ gpu: MachineGPUInfo) -> some View {
    let ratio = gpu.vramTotalMiB > 0
      ? min(1.0, max(0.0, Double(gpu.vramUsedMiB) / Double(gpu.vramTotalMiB)))
      : 0.0
    let barTint: Color = ratio >= 0.88 ? .red : (ratio >= 0.65 ? .orange : .green)

    return VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: BaristaTheme.Spacing.sm) {
        Image(systemName: "gpu")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.indigo)
        Text(gpu.name.isEmpty ? "GPU" : gpu.name)
          .font(.caption.weight(.semibold))
          .lineLimit(1)
        Spacer()
        Text("\(gpu.utilizationPct)% util")
          .font(.caption.monospacedDigit().weight(.semibold))
          .foregroundStyle(gpu.utilizationPct >= 80 ? .green : .secondary)
      }

      thinProgressBar(ratio: ratio, tint: barTint)

      HStack(spacing: 8) {
        Text("VRAM \(Self.formatVRAM(gpu.vramUsedMiB)) / \(Self.formatVRAM(gpu.vramTotalMiB))")
          .font(.caption2.monospacedDigit())
          .foregroundStyle(.secondary)
        Spacer()
        if let temp = gpu.tempC {
          Text("\(temp) °C")
            .font(.caption2.monospacedDigit())
            .foregroundStyle(temp >= 80 ? .red : .secondary)
        }
        if let power = gpu.powerW {
          Text("\(Int(power.rounded())) W")
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
      }
    }
    .padding(10)
    .background(
      RoundedRectangle(cornerRadius: BaristaTheme.Radius.chip, style: .continuous)
        .fill(Color(.tertiarySystemFill).opacity(colorScheme == .dark ? 0.55 : 0.65))
    )
    .overlay(
      RoundedRectangle(cornerRadius: BaristaTheme.Radius.chip, style: .continuous)
        .stroke(Color(.separator).opacity(BaristaTheme.hairlineOpacity(for: colorScheme) * 0.7), lineWidth: 0.5)
    )
  }

  private func machineModelRow(machine: MachineNodeEntry, model: MachineModelEntry) -> some View {
    let isOracleLocal = machine.id == "oracle-m5" && (model.backend == "lmstudio" || model.backend == "ollama")
    let matchedLocal = isOracleLocal
      ? store.localModels?.models.first(where: { $0.id == model.id && $0.backend == model.backend })
      : nil
    let effectiveLoaded = matchedLocal?.loaded ?? model.loaded
    let busyKey = "\(machine.id):\(model.backend):\(model.id)"
    let isBusy = busyModelKey == busyKey

    return HStack(spacing: BaristaTheme.Spacing.sm) {
      BaristaStatusDot(
        color: effectiveLoaded ? .green : Color.secondary.opacity(colorScheme == .dark ? 0.45 : 0.35),
        size: 7
      )

      VStack(alignment: .leading, spacing: 2) {
        Text(model.name)
          .font(.caption.weight(.medium))
          .foregroundStyle(.primary)
          .lineLimit(1)
          .truncationMode(.middle)

        HStack(spacing: 6) {
          if let fmt = model.format, !fmt.isEmpty {
            Text(fmt)
              .font(.caption2)
              .foregroundStyle(.secondary)
          }
          if let bytes = model.sizeBytes, bytes > 0 {
            Text(BaristaFormat.byteCount(bytes))
              .font(.caption2.monospacedDigit())
              .foregroundStyle(.secondary)
          }
        }
      }

      Spacer(minLength: 4)

      if isOracleLocal {
        let tint: Color = effectiveLoaded ? .red : .accentColor
        Button {
          Task {
            await toggleOracleModel(
              model: model,
              matchedLocal: matchedLocal,
              currentlyLoaded: effectiveLoaded,
              busyKey: busyKey
            )
          }
        } label: {
          if isBusy {
            ProgressView()
              .controlSize(.small)
              .frame(minWidth: 52, minHeight: 22)
          } else {
            Text(effectiveLoaded ? "Unload" : "Load")
              .font(.caption2.weight(.semibold))
              .padding(.horizontal, 9)
              .padding(.vertical, 4)
              .foregroundStyle(tint)
              .background(Capsule().fill(tint.opacity(BaristaTheme.tonalOpacity(for: colorScheme))))
              .overlay(
                Capsule()
                  .stroke(tint.opacity(BaristaTheme.hairlineOpacity(for: colorScheme)), lineWidth: 0.5)
              )
          }
        }
        .buttonStyle(.plain)
        .disabled(busyModelKey != nil)
      }
    }
    .padding(.vertical, 2)
  }

  private func toggleOracleModel(
    model: MachineModelEntry,
    matchedLocal: LocalModelEntry?,
    currentlyLoaded: Bool,
    busyKey: String
  ) async {
    busyModelKey = busyKey
    defer { busyModelKey = nil }
    let ok: Bool
    if currentlyLoaded {
      let identifier = matchedLocal?.identifier ?? model.id
      ok = await store.unloadLocalModel(identifier: identifier, all: false, backend: model.backend)
    } else {
      let ctx = matchedLocal.map { $0.maxContextLength > 0 ? min(8192, $0.maxContextLength) : 8192 } ?? 8192
      ok = await store.loadLocalModel(model: model.id, backend: model.backend, contextLength: ctx)
    }
    if ok {
      await store.refreshInfra(force: false)
    }
  }

  // MARK: - Vast.ai Section

  private var vastSection: some View {
    Section("Vast.ai Instances (\(vastInstances.count))") {
      ForEach(vastInstances) { instance in
        let isRunning = instance.status.lowercased() == "running"
        let statusTint: Color = isRunning ? .green : .secondary
        VStack(alignment: .leading, spacing: 5) {
          HStack(spacing: BaristaTheme.Spacing.sm) {
            Text(instance.label.isEmpty ? "Instance \(instance.id)" : instance.label)
              .font(.subheadline.weight(.semibold))
            Spacer()
            BaristaPill(text: instance.status.capitalized, tint: statusTint)
          }

          HStack(spacing: 8) {
            Text("\(instance.numGpus)× \(instance.gpuName)")
              .font(.caption)
              .foregroundStyle(.secondary)
            if let dph = instance.dphTotal {
              Text(String(format: "$%.2f/hr", dph))
                .font(.caption.monospacedDigit().weight(.medium))
                .foregroundStyle(.green)
            }
            Spacer()
            if let host = instance.sshHost, !host.isEmpty {
              let portSuffix = instance.sshPort.map { ":\($0)" } ?? ""
              Text("\(host)\(portSuffix)")
                .font(.caption2.monospaced())
                .foregroundStyle(.tertiary)
                .lineLimit(1)
            }
          }
        }
        .padding(.vertical, 2)
      }
    }
  }

  // MARK: - Formatting & Helpers

  private func thinProgressBar(ratio: Double, tint: Color) -> some View {
    let clamped = max(0, min(1, ratio))
    return GeometryReader { geo in
      ZStack(alignment: .leading) {
        Capsule()
          .fill(Color(.tertiarySystemFill))
        Capsule()
          .fill(tint)
          .frame(width: max(clamped > 0 ? 4 : 0, geo.size.width * CGFloat(clamped)))
      }
    }
    .frame(height: 5)
  }

  static func formatVRAM(_ mib: Int) -> String {
    String(format: "%.1f GB", Double(mib) / 1024.0)
  }

  static func formatDuration(_ seconds: Int) -> String {
    let mins = seconds / 60
    let secs = seconds % 60
    if mins >= 60 {
      return "\(mins / 60)h \(mins % 60)m"
    }
    if mins > 0 {
      return "\(mins)m \(secs)s"
    }
    return "\(secs)s"
  }

  static func trainingStatusBadge(_ status: String) -> (label: String, tint: Color) {
    switch status.lowercased() {
    case "running", "working":
      return ("Running", .green)
    case "completed", "done", "succeeded":
      return ("Completed", .blue)
    case "failed", "error":
      return ("Failed", .red)
    case "stopped", "cancelled", "canceled":
      return ("Stopped", .secondary)
    default:
      return (status.isEmpty ? "Unknown" : status.capitalized, .secondary)
    }
  }

  private static func serviceIcon(for service: String) -> String {
    switch service.lowercased() {
    case "pocket-hub": return "antenna.radiowaves.left.and.right"
    case "lm-studio", "ollama": return "cpu"
    case "cuda": return "gpu"
    case "ssh": return "terminal"
    default: return "bolt.fill"
    }
  }

  private static func serviceColor(for service: String) -> Color {
    switch service.lowercased() {
    case "pocket-hub": return .accentColor
    case "lm-studio": return .teal
    case "ollama": return .green
    case "cuda": return .indigo
    case "ssh": return .orange
    default: return .secondary
    }
  }

  private static func backendTitle(_ backend: String) -> String {
    switch backend.lowercased() {
    case "lmstudio": return "LM Studio"
    case "ollama": return "Ollama"
    case "gguf": return "GGUF"
    case "hf": return "Hugging Face"
    case "hf-merged": return "HF Merged"
    case "adapters": return "Adapters"
    case "checkpoints": return "Checkpoints"
    case "rsi-candidates": return "RSI Candidates"
    case "dir": return "Models Folder"
    default: return backend.uppercased()
    }
  }

  private static func groupedModels(for machine: MachineNodeEntry) -> [(backend: String, models: [MachineModelEntry])] {
    let order = ["lmstudio", "ollama", "gguf", "hf", "hf-merged", "adapters", "checkpoints", "rsi-candidates", "dir"]
    var buckets: [String: [MachineModelEntry]] = [:]
    for model in machine.models {
      let key = model.backend.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      buckets[key.isEmpty ? "dir" : key, default: []].append(model)
    }
    return buckets.keys.sorted { lhs, rhs in
      let li = order.firstIndex(of: lhs) ?? 99
      let ri = order.firstIndex(of: rhs) ?? 99
      return li != ri ? li < ri : lhs < rhs
    }.compactMap { key in
      guard let items = buckets[key], !items.isEmpty else { return nil }
      let sorted = items.sorted { lhs, rhs in
        if lhs.loaded != rhs.loaded { return lhs.loaded && !rhs.loaded }
        return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
      }
      return (key, sorted)
    }
  }
}

// MARK: - Training Log Sheet

struct TrainingLogSheet: View {
  @EnvironmentObject private var store: BaristaAppState
  @Environment(\.dismiss) private var dismiss
  let run: TrainingRunEntry

  @State private var logResponse: TrainingLogResponse?
  @State private var loading = true
  @State private var errorMessage: String?
  @State private var copied = false

  private var logText: String {
    (logResponse?.lines ?? []).joined(separator: "\n")
  }

  var body: some View {
    NavigationStack {
      Group {
        if loading && logResponse == nil {
          VStack(spacing: 12) {
            ProgressView()
              .controlSize(.large)
            Text("Loading log for \(run.name)…")
              .font(.subheadline)
              .foregroundStyle(.secondary)
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(Color(.systemGroupedBackground))
        } else if let errorMessage, logResponse == nil {
          ContentUnavailableView {
            Label("Could Not Load Log", systemImage: "exclamationmark.triangle")
          } description: {
            Text(errorMessage)
          } actions: {
            Button("Retry") { Task { await fetchLog() } }
              .buttonStyle(.borderedProminent)
          }
        } else if let logResponse, logResponse.lines.isEmpty {
          ContentUnavailableView {
            Label("No Log Output", systemImage: "doc.text")
          } description: {
            Text("No log lines were found for \(run.name).")
          }
        } else {
          VStack(spacing: 0) {
            if let path = logResponse?.logPath, !path.isEmpty {
              HStack(spacing: 8) {
                Text(BaristaTheme.prettyPath(path))
                  .font(.caption2.monospaced())
                  .foregroundStyle(.secondary)
                  .lineLimit(1)
                  .truncationMode(.middle)
                Spacer()
                Text("\(logResponse?.lines.count ?? 0) lines")
                  .font(.caption2.monospacedDigit())
                  .foregroundStyle(.secondary)
              }
              .padding(.horizontal, 14)
              .padding(.vertical, 8)
              .background(Color(.secondarySystemGroupedBackground))
              Divider()
            }

            ScrollView([.horizontal, .vertical]) {
              Text(logText)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(Color(red: 0.90, green: 0.92, blue: 0.96))
                .textSelection(.enabled)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color(red: 0.09, green: 0.10, blue: 0.14))
          }
        }
      }
      .navigationTitle(run.name)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Done") { dismiss() }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
          Button {
            UIPasteboard.general.string = logText
            copied = true
            Task {
              try? await Task.sleep(nanoseconds: 1_400_000_000)
              copied = false
            }
          } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
              .foregroundStyle(copied ? .green : .accentColor)
          }
          .disabled(logText.isEmpty)
          .accessibilityLabel("Copy Log")

          Button {
            Task { await fetchLog() }
          } label: {
            if loading {
              ProgressView()
            } else {
              Image(systemName: "arrow.clockwise")
            }
          }
          .disabled(loading)
          .accessibilityLabel("Refresh Log")
        }
      }
      .task {
        await fetchLog()
      }
    }
  }

  private func fetchLog() async {
    loading = true
    errorMessage = nil
    defer { loading = false }
    do {
      logResponse = try await store.loadTrainingLog(runID: run.id, lines: 160)
    } catch {
      errorMessage = error.localizedDescription
    }
  }
}
