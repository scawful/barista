import AppKit
import BaristaControlPanelCore
import SwiftUI
import UniformTypeIdentifiers

/// Something the panel can run: a skhd shortcut, a launcher workflow, or a tool.
struct Trigger: Identifiable {
  enum Kind: String, CaseIterable { case shortcut = "Shortcuts", launcher = "Launchers", tool = "Tools" }
  enum Action { case shell(String), script(URL, [String]), executable(URL) }

  let id: String
  let kind: Kind
  let title: String
  let group: String
  /// A key combo (`⌘⌥P`), when there is one.
  let keys: String?
  /// What runs, shown under the title.
  let detail: String
  let available: Bool
  let note: String?
  var conflicts: [String] = []
  let action: Action?

  func matches(_ query: String) -> Bool {
    let needle = query.trimmingCharacters(in: .whitespaces)
    guard !needle.isEmpty else { return true }
    return [title, group, keys ?? "", detail, kind.rawValue].contains { $0.localizedCaseInsensitiveContains(needle) }
  }
}

/// Builds the trigger list once per visit and on Refresh.
@MainActor
final class TriggerCatalog: ObservableObject {
  static let shared = TriggerCatalog()

  @Published private(set) var triggers: [Trigger] = []
  @Published private(set) var shortcuts: [Shortcut] = []
  @Published private(set) var source: ShortcutSource = .none
  @Published private(set) var loading = false

  /// Workflow cases that need an argument or only print help.
  private static let hiddenWorkflows: Set<String> = ["open-path", "help"]

  func load(_ model: AppModel) {
    Task { @MainActor in await reload(model) }
  }

  func reload(_ model: AppModel) async {
    guard !loading else { return }
    loading = true
    let configDir = model.configDir
    let workflowScript = model.configFile("scripts/open_local_workflow.sh")
    do {
      let loaded = await ShortcutCatalog.load(configDir: configDir)
      shortcuts = loaded.shortcuts
      source = loaded.source
      var list: [Trigger] = []
      let conflicts = ShortcutCatalog.conflicts(loaded.shortcuts)
      for shortcut in loaded.shortcuts {
        let others = (conflicts[shortcut.combo] ?? []).filter { $0.action != shortcut.action }.map(\.desc)
        list.append(Trigger(
          id: "shortcut." + shortcut.id, kind: .shortcut, title: shortcut.desc, group: shortcut.section,
          keys: shortcut.symbol.isEmpty ? shortcut.combo : shortcut.symbol,
          detail: shortcut.command.isEmpty ? shortcut.action : shortcut.command,
          available: shortcut.available,
          note: shortcut.available ? nil : "needs \(shortcut.requires ?? "a missing tool")",
          conflicts: others,
          action: shortcut.command.isEmpty ? nil : .shell(shortcut.command)))
      }
      let script = (try? String(contentsOf: workflowScript, encoding: .utf8)) ?? ""
      for name in LauncherCatalog.workflows(script: script) where !Self.hiddenWorkflows.contains(name) {
        list.append(Trigger(
          id: "workflow." + name, kind: .launcher, title: LauncherCatalog.title(name), group: "Workflows", keys: nil,
          detail: "open_local_workflow.sh \(name)", available: true, note: nil,
          action: .script(workflowScript, [name])))
      }
      for tool in Self.tools {
        let url = configDir.appendingPathComponent(tool.path)
        guard FileManager.default.isExecutableFile(atPath: url.path) else { continue }
        list.append(Trigger(
          id: "tool." + tool.path, kind: .tool, title: tool.title, group: "Tools", keys: nil, detail: tool.path,
          available: true, note: nil,
          action: url.pathExtension == "sh" ? .script(url, []) : .executable(url)))
      }
      triggers = list
      loading = false
    }
  }

  private static let tools: [(title: String, path: String)] = [
    ("Help Center", "bin/help_center"),
    ("Icon Browser", "bin/icon_browser"),
    ("Oracle Agent Manager", "bin/open_oracle_agent_manager.sh"),
    ("Health Check", "bin/barista-health-check.sh"),
  ]
}

/// Keys: every shortcut, launcher, and tool in one searchable list.
struct KeysSurface: View {
  @EnvironmentObject var model: AppModel
  @ObservedObject private var catalog = TriggerCatalog.shared
  @State private var query = ""
  @State private var filter: Filter = .all

  enum Filter: String, CaseIterable, Identifiable {
    case all = "All", shortcuts = "Shortcuts", launchers = "Launchers", conflicts = "Conflicts"
    var id: String { rawValue }
  }

  var body: some View {
    VStack(spacing: 0) {
      header
      Divider()
      if catalog.loading && catalog.triggers.isEmpty {
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if visible.isEmpty {
        ContentUnavailableView.search(text: query)
      } else {
        Scrolling {
          VStack(alignment: .leading, spacing: 0) {
            ForEach(groups, id: \.name) { group in
              Text(group.name)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 4)
              ForEach(Array(group.triggers.enumerated()), id: \.element.id) { index, trigger in
                TriggerRow(trigger: trigger)
                  .padding(.horizontal, 16)
                  .padding(.vertical, 5)
                  .background(index.isMultiple(of: 2) ? Color.primary.opacity(0.04) : .clear)
              }
            }
          }
          .padding(.bottom, 16)
        }
      }
    }
    .onAppear { if catalog.triggers.isEmpty { catalog.load(model) } }
  }

  private var header: some View {
    HStack(spacing: 10) {
      HStack(spacing: 6) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("", text: $query, prompt: Text("Search keys, commands, launchers"))
          .textFieldStyle(.plain)
          .labelsHidden()
        if !query.isEmpty {
          Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
        }
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 5)
      .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .textBackgroundColor)))
      .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.separator, lineWidth: 0.5))
      .frame(maxWidth: 360)
      Picker("", selection: $filter) {
        ForEach(Filter.allCases) { filter in
          Text(label(filter)).tag(filter)
        }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .fixedSize()
      Spacer()
      Text(catalog.source.rawValue).font(.caption).foregroundStyle(.secondary).lineLimit(1)
      Menu {
        Button("Edit shortcuts.lua") { model.open(model.configFile("modules/shortcuts.lua")) }
        Button("Apply to skhd") { applyToSkhd() }
        Button("Export skhd config…") { export() }
        Divider()
        Button("Refresh") { catalog.load(model) }
      } label: {
        Label("Shortcuts", systemImage: "ellipsis.circle")
      }
      .fixedSize()
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
  }

  private func label(_ filter: Filter) -> String {
    switch filter {
    case .conflicts:
      let count = catalog.triggers.filter { !$0.conflicts.isEmpty }.count
      return count == 0 ? "Conflicts" : "Conflicts (\(count))"
    default: return filter.rawValue
    }
  }

  private var visible: [Trigger] {
    catalog.triggers.filter { trigger in
      switch filter {
      case .all: break
      case .shortcuts: if trigger.kind != .shortcut { return false }
      case .launchers: if trigger.kind == .shortcut { return false }
      case .conflicts: if trigger.conflicts.isEmpty { return false }
      }
      return trigger.matches(query)
    }
  }

  private var groups: [(name: String, triggers: [Trigger])] {
    var order: [String] = []
    var grouped: [String: [Trigger]] = [:]
    for trigger in visible {
      if grouped[trigger.group] == nil { order.append(trigger.group) }
      grouped[trigger.group, default: []].append(trigger)
    }
    return order.map { ($0, grouped[$0]!) }
  }

  /// `lua helpers/generate_shortcuts.lua`, then `skhd --reload`.
  private func applyToSkhd() {
    let configDir = model.configDir
    let generator = model.configFile("helpers/generate_shortcuts.lua")
    model.perform("keys.apply", success: "Shortcuts applied to skhd") {
      guard let lua = Shell.which("lua") else { return ShellResult(status: 127, output: "lua not found") }
      let generated = await Shell.run(lua, [generator.path], environment: ["BARISTA_CONFIG_DIR": configDir.path],
                                      currentDirectory: configDir)
      guard generated.ok else { return generated }
      guard let skhd = Shell.which("skhd") else { return generated }
      return await Shell.run(skhd, ["--reload"])
    }
  }

  private func export() {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "barista_shortcuts.skhdrc"
    panel.allowedContentTypes = [.plainText]
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do {
      try ShortcutCatalog.skhdConfig(catalog.shortcuts).write(to: url, atomically: true, encoding: .utf8)
      model.show(.success, "Exported \(catalog.shortcuts.count) shortcuts", detail: BaristaPaths.abbreviate(url.path))
    } catch {
      model.show(.error, "Export failed", detail: error.localizedDescription)
    }
  }
}

private struct TriggerRow: View {
  @EnvironmentObject var model: AppModel
  let trigger: Trigger

  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: symbol)
        .foregroundStyle(.secondary)
        .frame(width: 18)
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 6) {
          Text(trigger.title).lineLimit(1)
          if let note = trigger.note { TagLabel(text: note, tint: .secondary) }
          if !trigger.conflicts.isEmpty {
            TagLabel(text: "Conflict", tint: .orange)
              .help("Same keys as: " + trigger.conflicts.joined(separator: ", "))
          }
        }
        Text(trigger.detail)
          .font(.caption.monospaced())
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
      }
      Spacer(minLength: 12)
      if let keys = trigger.keys, !keys.isEmpty {
        TagLabel(text: keys, tint: trigger.conflicts.isEmpty ? .primary : .orange, monospaced: true)
      }
      Button {
        run()
      } label: {
        Image(systemName: "play.fill")
      }
      .buttonStyle(.borderless)
      .disabled(trigger.action == nil || !trigger.available)
      .help("Run now")
    }
    .opacity(trigger.available ? 1 : 0.55)
    .padding(.vertical, 2)
    .contextMenu {
      Button("Copy Command") { model.copy(trigger.detail, label: "command") }
      if let keys = trigger.keys { Button("Copy Keys") { model.copy(keys, label: "keys") } }
    }
  }

  private var symbol: String {
    switch trigger.kind {
    case .shortcut: return "command"
    case .launcher: return "arrow.up.forward.app"
    case .tool: return "wrench.and.screwdriver"
    }
  }

  private func run() {
    switch trigger.action {
    case let .shell(command)?: model.launch("/bin/bash", ["-c", command], title: trigger.title)
    case let .script(url, arguments)?: model.launch("/bin/bash", [url.path] + arguments, title: trigger.title)
    case let .executable(url)?: model.launch(url.path, [], title: trigger.title)
    case nil: break
    }
  }
}
