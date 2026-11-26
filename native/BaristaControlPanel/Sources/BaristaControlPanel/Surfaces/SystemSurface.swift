import AppKit
import BaristaControlPanelCore
import SwiftUI

/// System: health at a glance, maintenance, launch agents, logs, paths, and
/// (last, collapsed) the raw state.json.
struct SystemSurface: View {
  @EnvironmentObject var model: AppModel

  var body: some View {
    Scrolling {
      VStack(alignment: .leading, spacing: 16) {
        HealthGrid()
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 440), spacing: 16, alignment: .top)], alignment: .leading,
                  spacing: 16) {
          MaintenanceCard()
          LaunchAgentsCard()
        }
        LogsCard()
        PathsCard()
        RawStateCard()
      }
      .padding(20)
    }
    .onAppear { model.sampleStatus() }
  }
}

// MARK: Health

private struct HealthGrid: View {
  @EnvironmentObject var model: AppModel
  @ObservedObject private var load = LoadMonitor.shared

  private let processes: [(name: String, title: String)] = [
    ("sketchybar", "SketchyBar"), ("yabai", "yabai"), ("skhd", "skhd"), ("barista-agent", "Barista agent"),
    ("widget_manager", "Widget daemon"),
  ]

  var body: some View {
    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
      ForEach(processes, id: \.name) { process in
        let state = model.status.process(process.name)
        Tile(title: process.title, symbol: state == nil ? "xmark.circle" : "checkmark.circle.fill",
             tint: model.status.sampled ? (state == nil ? .red : .green) : .gray,
             value: state == nil ? (model.status.sampled ? "Not running" : "…") : "Running",
             detail: state.map { "pid \($0.pid) · up \(AppModel.duration($0.elapsed))" })
      }
      Tile(title: "CPU", symbol: "cpu", tint: .accentColor,
           value: load.current.map { String(format: "%.0f%%", $0.cpuBusy) } ?? "…",
           detail: load.current.map { String(format: "user %.0f%% · system %.0f%%", $0.cpuUser, $0.cpuSystem) },
           fraction: load.current.map { $0.cpuBusy / 100 })
      Tile(title: "Memory", symbol: "memorychip", tint: .accentColor,
           value: load.current.map { String(format: "%.0f%%", $0.memoryFraction * 100) } ?? "…",
           detail: load.current.map {
             String(format: "%.1f of %.0f GB", Double($0.memoryUsed) / 1_073_741_824, Double($0.memoryTotal) / 1_073_741_824)
           },
           fraction: load.current?.memoryFraction)
    }
  }
}

/// Samples CPU and memory every 2 s once System has been shown.
@MainActor
final class LoadMonitor: ObservableObject {
  static let shared = LoadMonitor()

  @Published private(set) var current: SystemLoad?
  private let sampler = SystemLoadSampler()
  private var timer: Timer?

  private init() {
    _ = sampler.sample()
    timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.current = self?.sampler.sample() }
    }
    Task { @MainActor in await prime() }
  }

  /// A first reading 0.4 s after the counters were primed.
  func prime() async {
    try? await Task.sleep(for: .milliseconds(400))
    current = sampler.sample()
  }
}

private struct Tile: View {
  let title: String
  let symbol: String
  let tint: Color
  let value: String
  var detail: String?
  var fraction: Double?

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 6) {
        Image(systemName: symbol).foregroundStyle(tint)
        Text(title).font(.callout).foregroundStyle(.secondary)
      }
      Text(value).font(.title3.weight(.semibold))
      ProgressView(value: min(max(fraction ?? 0, 0), 1))
        .progressViewStyle(.linear)
        .opacity(fraction == nil ? 0 : 1)
      Text(detail ?? " ").font(.caption).foregroundStyle(.secondary).lineLimit(1)
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.background.secondary))
    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator.opacity(0.7), lineWidth: 0.5))
  }
}

// MARK: Maintenance

private struct MaintenanceCard: View {
  @EnvironmentObject var model: AppModel

  var body: some View {
    Card("Maintenance", symbol: "wrench.adjustable") {
      FlowLayout(spacing: 8) {
        ActionButton("Reload bar", symbol: "arrow.clockwise") { model.reloadBar() }
        ActionButton("Rebuild and restart", symbol: "hammer", id: "rebuild") {
          model.runConfigScript("rebuild", "bin/rebuild_sketchybar.sh", success: "Rebuilt SketchyBar")
        }
        ActionButton("Recover bar", symbol: "bandage", id: "recover") {
          model.runConfigScript("recover", "bin/recover_sketchybar.sh", success: "Recovered SketchyBar")
        }
        ActionButton("Restart yabai", symbol: "rectangle.3.group", id: "yabai") {
          model.perform("yabai", success: "yabai restarted") {
            guard let yabai = Shell.which("yabai") else { return ShellResult(status: 127, output: "yabai not found") }
            return await Shell.run(yabai, ["--restart-service"])
          }
        }
        ActionButton("Reload skhd", symbol: "keyboard", id: "skhd") {
          model.perform("skhd", success: "skhd reloaded") {
            guard let skhd = Shell.which("skhd") else { return ShellResult(status: 127, output: "skhd not found") }
            return await Shell.run(skhd, ["--reload"])
          }
        }
      }
      .padding(.vertical, 4)
      Row("Undo history", detail: "Edits in this window; ⌘Z steps back") {
        Text("\(model.state.undoSteps.count) steps").foregroundStyle(.secondary)
      }
      Row("Session backup", detail: model.state.canRevert ? "Taken before this session's first save" : "None yet: nothing saved") {
        Button("Restore") { restore() }
          .disabled(!model.state.canRevert)
      }
    }
  }

  private func restore() {
    do {
      try model.state.revertToSessionBackup()
      model.reloadBar()
      model.show(.success, "Restored state.json from the session backup")
    } catch {
      model.show(.error, "Restore failed", detail: String(describing: error))
    }
  }
}

// MARK: Launch agents

/// `helpers/launch_agent_manager.sh list`, kept across visits.
@MainActor
final class AgentList: ObservableObject {
  static let shared = AgentList()
  @Published private(set) var agents: [LaunchAgent] = []
  @Published private(set) var loading = false

  func refresh(_ model: AppModel) async {
    loading = true
    let result = await Shell.bash(model.configFile("helpers/launch_agent_manager.sh"), ["list"])
    agents = LaunchAgent.decode(result.output).sorted { $0.label < $1.label }
    loading = false
  }
}

private struct LaunchAgentsCard: View {
  @EnvironmentObject var model: AppModel
  @ObservedObject private var list = AgentList.shared
  @State private var showAll = false
  private var agents: [LaunchAgent] { list.agents }
  private var loading: Bool { list.loading }

  private static let related = ["sketchybar", "yabai", "skhd", "barista"]

  var body: some View {
    Card("Launch agents", symbol: "gearshape.2") {
      HStack(spacing: 8) {
        Toggle("All", isOn: $showAll).toggleStyle(.switch).controlSize(.mini)
        Button { refresh() } label: { Image(systemName: "arrow.clockwise") }
          .buttonStyle(.borderless)
          .disabled(loading)
      }
    } content: {
      let shown = agents.filter { agent in showAll || Self.related.contains { agent.label.localizedCaseInsensitiveContains($0) } }
      if shown.isEmpty {
        Text(loading ? "Loading…" : "No launch agents found").foregroundStyle(.secondary).padding(.vertical, 6)
      }
      ForEach(shown) { agent in
        HStack(spacing: 8) {
          StatusDot(on: agent.running)
          VStack(alignment: .leading, spacing: 1) {
            Text(agent.label).lineLimit(1).truncationMode(.middle)
            Text(agent.stateText).font(.caption).foregroundStyle(.secondary)
          }
          Spacer()
          Group {
            if agent.running {
              Button { act("restart", agent) } label: { Image(systemName: "arrow.triangle.2.circlepath") }
                .help("Restart")
              Button { act("stop", agent) } label: { Image(systemName: "stop.fill") }
                .help("Stop")
            } else {
              Button { act("start", agent) } label: { Image(systemName: "play.fill") }
                .help("Start")
            }
          }
          .buttonStyle(.borderless)
          .disabled(model.isBusy("agent." + agent.label))
        }
        .padding(.vertical, 4)
      }
    }
    .onAppear { if agents.isEmpty { refresh() } }
  }

  private var manager: URL { model.configFile("helpers/launch_agent_manager.sh") }

  private func refresh() {
    Task { @MainActor in await list.refresh(model) }
  }

  private func act(_ command: String, _ agent: LaunchAgent) {
    let url = manager
    model.perform("agent." + agent.label, success: "\(command.capitalized) \(agent.label)") {
      await Shell.bash(url, [command, agent.label])
    }
    Task { @MainActor in
      try? await Task.sleep(for: .seconds(1.5))
      refresh()
    }
  }
}

// MARK: Logs

private struct LogsCard: View {
  @EnvironmentObject var model: AppModel
  @State private var selected: String
  @State private var text: String

  init() {
    let first = Self.logs.first?.path ?? ""
    _selected = State(initialValue: first)
    _text = State(initialValue: first.isEmpty ? "" : Self.tail(first))
  }

  private var logs: [(title: String, path: String)] { Self.logs }

  private static var logs: [(title: String, path: String)] {
    let user = NSUserName()
    let candidates = [
      ("SketchyBar errors", "/opt/homebrew/var/log/sketchybar/sketchybar.err.log"),
      ("SketchyBar output", "/opt/homebrew/var/log/sketchybar/sketchybar.out.log"),
      ("Bar timing", "/opt/homebrew/var/log/sketchybar/perf.log"),
      ("yabai", "/tmp/yabai_\(user).out.log"),
      ("skhd", "/tmp/skhd_\(user).out.log"),
    ]
    return candidates.filter { FileManager.default.fileExists(atPath: $0.1) }
  }

  var body: some View {
    let available = logs
    Card("Logs", symbol: "doc.text.magnifyingglass") {
      HStack(spacing: 8) {
        Picker("", selection: $selected) {
          ForEach(available, id: \.path) { Text($0.title).tag($0.path) }
        }
        .labelsHidden()
        .fixedSize()
        Button { load() } label: { Image(systemName: "arrow.clockwise") }
          .buttonStyle(.borderless)
          .help("Reload")
        Button { model.open(URL(fileURLWithPath: selected)) } label: { Image(systemName: "arrow.up.forward.square") }
          .buttonStyle(.borderless)
          .help("Open in the default app")
          .disabled(selected.isEmpty)
      }
    } content: {
      ScrollViewReader { proxy in
        Scrolling {
          Text(text.isEmpty ? "Empty" : text)
            .font(.system(.caption, design: .monospaced))
            .foregroundStyle(text.isEmpty ? .secondary : .primary)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .id("log")
        }
        .frame(height: 220)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
        .onChange(of: text) { _, _ in proxy.scrollTo("log", anchor: .bottom) }
      }
    }
    .onAppear { load() }
    .onChange(of: selected) { _, _ in load() }
  }

  private func load() {
    let path = selected
    guard !path.isEmpty else { text = ""; return }
    Task.detached {
      let tail = Self.tail(path)
      await MainActor.run { text = tail }
    }
  }

  /// The last 150 lines, read from the file's last 96 KB.
  nonisolated static func tail(_ path: String) -> String {
    guard let handle = FileHandle(forReadingAtPath: path) else { return "" }
    defer { try? handle.close() }
    let size = (try? handle.seekToEnd()) ?? 0
    try? handle.seek(toOffset: size > 98_304 ? size - 98_304 : 0)
    let data = (try? handle.readToEnd()) ?? Data()
    let lines = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
    return lines.suffix(150).joined(separator: "\n")
  }
}

// MARK: Paths

private struct PathsCard: View {
  @EnvironmentObject var model: AppModel

  var body: some View {
    let paths: [(String, URL)] = [
      ("Config", model.configDir),
      ("state.json", model.paths.stateURL),
      ("dock.json", model.paths.dockURL),
      ("Scripts", model.scriptsDir),
      ("Themes", model.configFile("themes")),
      ("Backups", model.paths.backupDir),
    ]
    Card("Paths", symbol: "folder") {
      ForEach(paths, id: \.0) { title, url in
        HStack(spacing: 10) {
          Text(title).frame(width: 90, alignment: .leading)
          Text(BaristaPaths.abbreviate(url.path))
            .font(.callout.monospaced())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .textSelection(.enabled)
          Spacer()
          Button { model.reveal(url) } label: { Image(systemName: "magnifyingglass") }
            .help("Show in Finder")
            .disabled(!FileManager.default.fileExists(atPath: url.path))
          Button { model.copy(url.path, label: title) } label: { Image(systemName: "doc.on.doc") }
            .help("Copy path")
        }
        .buttonStyle(.borderless)
        .padding(.vertical, 4)
      }
    }
  }
}

// MARK: Raw state.json

private struct RawStateCard: View {
  @EnvironmentObject var model: AppModel
  @State private var expanded = false
  @State private var draft = ""
  @State private var error: String?

  var body: some View {
    Card("state.json", symbol: "curlybraces") {
      DisclosureGroup(isExpanded: $expanded) {
        VStack(alignment: .leading, spacing: 8) {
          TextEditor(text: $draft)
            .font(.system(.caption, design: .monospaced))
            .frame(height: 340)
            .scrollContentBackground(.hidden)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
          if let error {
            Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.caption)
          }
          HStack {
            Button("Apply") { apply() }
              .keyboardShortcut(.return, modifiers: .command)
            Button("Discard Edits") { reset() }
            Spacer()
            Text("Saves keep key order and formatting; the bar reloads after.").font(.caption).foregroundStyle(.secondary)
          }
        }
        .padding(.top, 8)
      } label: {
        Text("Edit the raw JSON").foregroundStyle(.secondary)
      }
    }
    .onChange(of: expanded) { _, isExpanded in if isExpanded { reset() } }
  }

  private func reset() {
    draft = JSONSerializer.string(model.state.root, style: JSONStyle())
    error = nil
  }

  private func apply() {
    do {
      let parsed = try JSONParser.parse(draft).value
      guard parsed.objectValue != nil else {
        error = "state.json must be an object"
        return
      }
      model.state.replaceRoot(parsed)
      error = nil
      model.show(.success, "Applied state.json")
    } catch {
      self.error = String(describing: error)
    }
  }
}
