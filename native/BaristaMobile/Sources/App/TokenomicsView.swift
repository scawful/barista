import BaristaCore
import Charts
import SwiftUI

struct TokenomicsView: View {
  @EnvironmentObject private var store: BaristaAppState
  @Environment(\.horizontalSizeClass) private var sizeClass
  @Environment(\.colorScheme) private var colorScheme
  @State private var windowIndex = 0 // 0=Today, 1=7 Days

  private var tokens: TokenReportEntry {
    store.snapshot?.report.tokens ?? TokenReportEntry()
  }

  private var activeTotals: TokenTotalsEntry {
    windowIndex == 0 ? tokens.today : tokens.week
  }

  private var sortedApps: [TokenAppRow] {
    tokens.byApp
      .filter { (windowIndex == 0 ? $0.today.total : $0.week.total) > 0 }
      .sorted {
        let lhs = windowIndex == 0 ? $0.today.total : $0.week.total
        let rhs = windowIndex == 0 ? $1.today.total : $1.week.total
        return lhs > rhs
      }
  }

  private var sortedModels: [TokenModelRow] {
    tokens.byModel
      .filter { $0.week.total > 0 }
      .sorted { $0.week.total > $1.week.total }
  }

  private var cacheHitPercent: Int {
    let denom = activeTotals.input + activeTotals.cacheRead
    guard denom > 0 else { return 0 }
    return Int((activeTotals.cacheRead / denom * 100).rounded())
  }

  private var axisDateStrings: [String] {
    let dates = tokens.daily.map(\.date)
    let count = dates.count
    if count <= 1 { return dates }
    if count == 2 { return [] }
    if count <= 4 { return [dates[1]] }

    let start = count >= 10 ? 2 : 1
    let end = count - 1 - start
    let desiredTicks = count >= 12 ? 4 : (count >= 7 ? 3 : 2)
    var seen = Set<Int>()
    var selected: [String] = []
    for i in 0..<desiredTicks {
      let idx = start + Int((Double(i) * Double(end - start) / Double(desiredTicks - 1)).rounded())
      if idx >= 0, idx < count, seen.insert(idx).inserted {
        selected.append(dates[idx])
      }
    }
    return selected
  }

  var body: some View {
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

      Section {
        Picker("Window", selection: $windowIndex) {
          Text("Today").tag(0)
          Text("7 Days").tag(1)
        }
        .pickerStyle(.segmented)
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0))
      }

      Section {
        VStack(spacing: 12) {
          HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
              Text(windowIndex == 0 ? "Today's Usage" : "7-Day Usage")
                .font(.caption)
                .foregroundStyle(.secondary)
              Text(BaristaFormat.count(activeTotals.total))
                .font(.title.bold().monospacedDigit())
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
              Text("Est. API Value")
                .font(.caption)
                .foregroundStyle(.secondary)
              Text(BaristaFormat.cost(activeTotals.costUSD))
                .font(.title2.bold().monospacedDigit())
                .foregroundStyle(.green)
            }
          }

          Divider()

          if sizeClass == .regular {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: BaristaTheme.Spacing.md), count: 4), spacing: BaristaTheme.Spacing.md) {
              metricTile("Input", BaristaFormat.count(activeTotals.input))
              metricTile("Output", BaristaFormat.count(activeTotals.output))
              metricTile("Cache Read", BaristaFormat.count(activeTotals.cacheRead))
              metricTile("Cache Hit", "\(cacheHitPercent)%")
            }
          } else {
            HStack(spacing: BaristaTheme.Spacing.sm) {
              metricCell("Input", BaristaFormat.count(activeTotals.input))
              Spacer(minLength: 4)
              metricCell("Output", BaristaFormat.count(activeTotals.output))
              Spacer(minLength: 4)
              metricCell("Cache Read", BaristaFormat.count(activeTotals.cacheRead))
              Spacer(minLength: 4)
              metricCell("Cache Hit", "\(cacheHitPercent)%")
            }
          }
        }
        .padding(.vertical, BaristaTheme.Spacing.xs)
      }

      if let quota = tokens.codexQuota {
        let rem5 = quota.primaryRemainingPercent ?? quota.primaryUsedPercent.map { max(0, 100 - $0) }
        let remWk = quota.secondaryRemainingPercent ?? quota.secondaryUsedPercent.map { max(0, 100 - $0) }
        if rem5 != nil || remWk != nil || !(quota.planType ?? "").isEmpty {
          Section("Codex Plan Quota") {
            if let plan = quota.planType, !plan.isEmpty {
              HStack {
                Text("Plan")
                  .foregroundStyle(.secondary)
                Spacer()
                BaristaPill(text: plan.capitalized, tint: .green)
              }
            }

            if let rem5 {
              quotaRow(title: "5-Hour Window", remaining: rem5)
            }
            if let remWk {
              quotaRow(title: "Weekly Window", remaining: remWk)
            }

            if let updated = quota.updatedAt, !updated.isEmpty {
              Text("Updated \(BaristaFormat.shortTimestamp(updated))")
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
          }
        }
      }

      if !tokens.daily.isEmpty {
        Section("14-Day Trend") {
          Chart(tokens.daily) { row in
            BarMark(
              x: .value("Day", row.date),
              y: .value("Tokens", row.total)
            )
            .foregroundStyle(Color.accentColor.gradient)
            .cornerRadius(4)
          }
          .chartXAxis {
            AxisMarks(values: axisDateStrings) { value in
              AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 2]))
                .foregroundStyle(Color(.separator).opacity(BaristaTheme.hairlineOpacity(for: colorScheme) * 1.4))
              AxisValueLabel {
                if let raw = value.as(String.self) {
                  Text(Self.compactDayLabel(raw))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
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
                  Text(BaristaFormat.count(num))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
              }
            }
          }
          .frame(height: sizeClass == .regular ? 180 : 140)
          .padding(.vertical, 6)
        }
      }

      Section("By Model Lane (\(windowIndex == 0 ? "Today" : "7 Days"))") {
        if sortedApps.isEmpty {
          Text("No model lane usage recorded in this window.")
            .font(.subheadline)
            .foregroundStyle(.secondary)
        } else {
          let maxTotal = max(1, sortedApps.map { windowIndex == 0 ? $0.today.total : $0.week.total }.max() ?? 1)
          ForEach(sortedApps) { row in
            let rowTotals = windowIndex == 0 ? row.today : row.week
            let laneTint = AgentIdentity.color(for: row.app)
            VStack(alignment: .leading, spacing: 6) {
              HStack(spacing: BaristaTheme.Spacing.sm) {
                BaristaStatusDot(color: laneTint, size: 8)
                Text(AgentIdentity.modelLaneName(for: row.app))
                  .font(.subheadline.weight(.semibold))
                Spacer()
                Text(BaristaFormat.count(rowTotals.total))
                  .font(.subheadline.bold().monospacedDigit())
                if rowTotals.costUSD != nil {
                  BaristaPill(text: BaristaFormat.cost(rowTotals.costUSD), tint: .green)
                }
              }

              thinProgressBar(value: rowTotals.total, total: maxTotal, tint: laneTint)

              HStack(spacing: 10) {
                Text("In \(BaristaFormat.count(rowTotals.input))")
                Text("Out \(BaristaFormat.count(rowTotals.output))")
                if rowTotals.cacheRead > 0 {
                  Text("Cache \(BaristaFormat.count(rowTotals.cacheRead))")
                }
              }
              .font(.caption2.monospacedDigit())
              .foregroundStyle(.secondary)
            }
            .padding(.vertical, 3)
          }
        }
      }

      Section("By Model (7 Days)") {
        if sortedModels.isEmpty {
          Text("No model breakdown recorded in the last 7 days.")
            .font(.subheadline)
            .foregroundStyle(.secondary)
        } else {
          ForEach(sortedModels) { row in
            VStack(alignment: .leading, spacing: 4) {
              HStack(spacing: BaristaTheme.Spacing.sm) {
                Text(row.model)
                  .font(.subheadline.weight(.medium))
                  .lineLimit(1)
                  .truncationMode(.middle)
                Spacer(minLength: 4)
                Text(BaristaFormat.count(row.week.total))
                  .font(.subheadline.bold().monospacedDigit())
                if row.week.costUSD != nil {
                  BaristaPill(text: BaristaFormat.cost(row.week.costUSD), tint: .green)
                }
              }
              HStack(spacing: 10) {
                Text("In \(BaristaFormat.count(row.week.input))")
                Text("Out \(BaristaFormat.count(row.week.output))")
                if row.week.cacheRead > 0 {
                  Text("Cache \(BaristaFormat.count(row.week.cacheRead))")
                }
              }
              .font(.caption2.monospacedDigit())
              .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
          }
        }
      }
    }
    .listStyle(.insetGrouped)
    .scrollContentBackground(.hidden)
    .scrollDismissesKeyboard(.interactively)
    .refreshable {
      if case .offline = store.connectionState {
        await store.reconnect(force: true)
      } else {
        await store.refresh(force: true)
      }
    }
    .frame(maxWidth: sizeClass == .regular ? 820 : .infinity)
    .frame(maxWidth: .infinity)
    .background(Color(.systemGroupedBackground).ignoresSafeArea())
    .navigationTitle("Tokenomics")
    .navigationBarTitleDisplayMode(.inline)
  }

  private func metricCell(_ title: String, _ value: String) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(title)
        .font(.caption2)
        .foregroundStyle(.secondary)
      Text(value)
        .font(.subheadline.weight(.semibold).monospacedDigit())
        .lineLimit(1)
    }
  }

  private func metricTile(_ title: String, _ value: String) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title)
        .font(.caption2)
        .foregroundStyle(.secondary)
      Text(value)
        .font(.headline.weight(.semibold).monospacedDigit())
        .lineLimit(1)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, BaristaTheme.Spacing.md)
    .padding(.vertical, BaristaTheme.Spacing.sm)
    .background(
      RoundedRectangle(cornerRadius: BaristaTheme.Radius.chip, style: .continuous)
        .fill(Color(.tertiarySystemFill).opacity(colorScheme == .dark ? 0.65 : 0.55))
    )
    .overlay(
      RoundedRectangle(cornerRadius: BaristaTheme.Radius.chip, style: .continuous)
        .stroke(Color(.separator).opacity(BaristaTheme.hairlineOpacity(for: colorScheme) * 0.6), lineWidth: BaristaTheme.hairlineWidth)
    )
  }

  private func quotaRow(title: String, remaining: Double) -> some View {
    let clamped = max(0, min(100, remaining))
    let tint: Color = clamped <= 15 ? .red : (clamped <= 35 ? .orange : .green)
    return VStack(alignment: .leading, spacing: 5) {
      HStack {
        Text(title)
          .font(.subheadline)
        Spacer()
        Text("\(Int(clamped.rounded()))% left")
          .font(.subheadline.bold().monospacedDigit())
          .foregroundStyle(tint)
      }
      thinProgressBar(value: clamped, total: 100, tint: tint)
    }
    .padding(.vertical, 2)
  }

  private func thinProgressBar(value: Double, total: Double, tint: Color) -> some View {
    let ratio = total > 0 ? max(0, min(1, value / total)) : 0
    return GeometryReader { geo in
      ZStack(alignment: .leading) {
        Capsule()
          .fill(Color(.tertiarySystemFill))
        Capsule()
          .fill(tint)
          .frame(width: max(ratio > 0 ? 4 : 0, geo.size.width * CGFloat(ratio)))
      }
    }
    .frame(height: 5)
  }

  private static func compactDayLabel(_ date: String) -> String {
    let parts = date.split(separator: "-")
    if parts.count == 3, let m = Int(parts[1]), let d = Int(parts[2]) {
      return "\(m)/\(d)"
    }
    guard date.count >= 10 else { return date }
    return String(date.dropFirst(5))
  }
}
