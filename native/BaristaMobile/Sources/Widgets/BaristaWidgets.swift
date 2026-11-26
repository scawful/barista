import BaristaCore
import SwiftUI
import WidgetKit

struct BaristaStatusEntry: TimelineEntry {
  let date: Date
  let summary: WidgetSummary
}

struct BaristaTimelineProvider: TimelineProvider {
  func placeholder(in context: Context) -> BaristaStatusEntry {
    BaristaStatusEntry(
      date: Date(),
      summary: WidgetSummary(hostname: "oracle-m5", needsCount: 2, workingCount: 1, waitingCount: 1,
                             shownCount: 3, headline: "Review Hub PR", detail: "Waiting for follow-up")
    )
  }

  func getSnapshot(in context: Context, completion: @escaping (BaristaStatusEntry) -> Void) {
    let summary = BaristaSharedStore.loadWidgetSummary() ?? WidgetSummary()
    completion(BaristaStatusEntry(date: Date(), summary: summary))
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<BaristaStatusEntry>) -> Void) {
    Task {
      var summary = BaristaSharedStore.loadWidgetSummary() ?? WidgetSummary()
      if BaristaSharedStore.loadConfig().isConfigured {
        let client = BaristaClient()
        if let snap = try? await client.snapshot(force: false) {
          let waiting = snap.report.agents.filter { !$0.needs.isEmpty || $0.status == "waiting" }
          let working = snap.report.agents.filter { $0.status == "working" }
          let totalNeeds = waiting.count + snap.report.review.count
          summary = WidgetSummary(
            hostname: snap.hostname,
            updatedAt: Date(),
            needsCount: totalNeeds,
            workingCount: working.count,
            waitingCount: waiting.count,
            shownCount: snap.shown.count,
            headline: waiting.first?.displayTitle ?? snap.report.review.first?.title ?? (working.isEmpty ? "All clear" : "\(working.count) running"),
            detail: waiting.first?.needs ?? snap.report.review.first?.reason ?? "No agents waiting",
            todayTokens: snap.report.tokens.today.total
          )
          BaristaSharedStore.saveWidgetSummary(summary)
        }
      }
      let next = Calendar.current.date(byAdding: .minute, value: 15, to: Date()) ?? Date().addingTimeInterval(900)
      completion(Timeline(entries: [BaristaStatusEntry(date: Date(), summary: summary)], policy: .after(next)))
    }
  }
}

struct BaristaStatusWidgetView: View {
  @Environment(\.widgetFamily) private var family
  let entry: BaristaStatusEntry

  var body: some View {
    switch family {
    case .accessoryCircular:
      ZStack {
        AccessoryWidgetBackground()
        VStack(spacing: 1) {
          Text("\(entry.summary.needsCount)")
            .font(.headline.bold())
          Text("NEEDS").font(.system(size: 8, weight: .semibold))
        }
      }
      .widgetURL(URL(string: "barista://hub")!)

    case .accessoryRectangular:
      VStack(alignment: .leading, spacing: 2) {
        Text("Barista · \(entry.summary.hostname)")
          .font(.caption2.bold())
        Text(entry.summary.headline).font(.caption.weight(.medium)).lineLimit(1)
        Text("\(entry.summary.needsCount) waiting · \(entry.summary.workingCount) live")
          .font(.caption2).foregroundStyle(.secondary)
      }
      .widgetURL(URL(string: "barista://hub")!)

    case .accessoryInline:
      Text(entry.summary.needsCount > 0 ? "Barista: \(entry.summary.needsCount) need you" : "Barista: All clear")
        .widgetURL(URL(string: "barista://hub")!)

    case .systemMedium:
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 6) {
          HStack {
            Label(entry.summary.hostname, systemImage: "square.grid.2x2")
              .font(.caption.bold())
              .foregroundStyle(.secondary)
            Spacer()
            if entry.summary.needsCount > 0 {
              Text("\(entry.summary.needsCount) need you")
                .font(.caption2.bold())
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(Capsule().fill(.orange.opacity(0.2)))
                .foregroundStyle(.orange)
            }
          }
          Text(entry.summary.headline)
            .font(.headline)
            .lineLimit(1)
          Text(entry.summary.detail)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(2)
          Spacer(minLength: 0)
          HStack(spacing: 10) {
            Link(destination: URL(string: "barista://dispatch")!) {
              Label("Dispatch", systemImage: "paperplane.fill")
                .font(.caption2.bold())
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.mini)

            Link(destination: URL(string: "barista://files")!) {
              Label("Files", systemImage: "folder")
                .font(.caption2.bold())
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
          }
        }
      }
      .padding(4)
      .widgetURL(URL(string: "barista://hub")!)

    default:
      VStack(alignment: .leading, spacing: 6) {
        HStack {
          Image(systemName: "square.grid.2x2").foregroundStyle(Color.accentColor)
          Spacer()
          Text("\(entry.summary.needsCount)")
            .font(.title2.bold())
            .foregroundStyle(entry.summary.needsCount > 0 ? .orange : .primary)
        }
        Text(entry.summary.headline).font(.subheadline.bold()).lineLimit(2)
        Spacer(minLength: 0)
        Text("\(entry.summary.workingCount) live · \(entry.summary.shownCount) shown")
          .font(.caption2).foregroundStyle(.secondary)
      }
      .widgetURL(URL(string: "barista://hub")!)
    }
  }
}

@main
struct BaristaWidgetsBundle: WidgetBundle {
  var body: some Widget {
    BaristaStatusWidget()
  }
}

struct BaristaStatusWidget: Widget {
  let kind = "BaristaStatusWidget"

  var body: some WidgetConfiguration {
    StaticConfiguration(kind: kind, provider: BaristaTimelineProvider()) { entry in
      BaristaStatusWidgetView(entry: entry)
        .containerBackground(.fill.tertiary, for: .widget)
    }
    .configurationDisplayName("Barista Hub")
    .description("Track waiting agents, approvals, and jump into dispatch or Mac files.")
    .supportedFamilies([
      .systemSmall,
      .systemMedium,
      .accessoryCircular,
      .accessoryRectangular,
      .accessoryInline,
    ])
  }
}
