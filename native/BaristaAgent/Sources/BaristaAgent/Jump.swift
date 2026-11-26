import AppKit
import SwiftUI

/// A folder ⌘K can go to. `weight` orders folders before a query does:
/// zoxide's frecency score, or a fixed weight for places and repos.
struct JumpCandidate: Equatable, Identifiable {
  let url: URL
  let weight: Double
  var id: URL { url }
}

enum JumpRanking {
  /// Each whitespace-separated token must be found in the path under Home,
  /// at worst as letters in order. A token in the folder's own name counts
  /// most, so `oos core` finds `oracle-of-secrets/Core`.
  static func score(_ candidate: JumpCandidate, tokens: [String]) -> Double? {
    let path = (candidate.url.path as NSString).abbreviatingWithTildeInPath.lowercased()
    let name = candidate.url.lastPathComponent.lowercased()
    var total = 0.0
    for token in tokens {
      if name.hasPrefix(token) { total += 5 }
      else if name.contains(token) { total += 3 }
      else if path.contains(token) { total += 1.5 }
      else if isSubsequence(token, of: path) { total += 0.5 }
      else { return nil }
    }
    return total + log1p(max(candidate.weight, 0)) * 0.5 - Double(candidate.url.pathComponents.count) * 0.05
  }

  static func rank(_ candidates: [JumpCandidate], query: String, limit: Int = 40) -> [JumpCandidate] {
    let tokens = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
    return candidates
      .compactMap { candidate in score(candidate, tokens: tokens).map { (candidate, $0) } }
      .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.url.path < $1.0.url.path }
      .prefix(limit)
      .map(\.0)
  }

  /// Each folder once, at the highest weight any source gave it.
  static func merge(_ lists: [[JumpCandidate]]) -> [JumpCandidate] {
    var best: [URL: Double] = [:]
    for candidate in lists.joined() {
      let url = candidate.url.standardizedFileURL
      best[url] = max(best[url] ?? -.infinity, candidate.weight)
    }
    return best.map { JumpCandidate(url: $0.key, weight: $0.value) }
  }

  private static func isSubsequence(_ needle: String, of haystack: String) -> Bool {
    var rest = haystack[...]
    for character in needle {
      guard let index = rest.firstIndex(of: character) else { return false }
      rest = rest[rest.index(after: index)...]
    }
    return true
  }

  /// `zoxide query --list --score` lines: a right-aligned score, a space, a path.
  static func parseZoxide(_ output: String) -> [JumpCandidate] {
    output.split(separator: "\n").compactMap { line in
      let parts = line.drop { $0 == " " }.split(separator: " ", maxSplits: 1)
      guard parts.count == 2, let score = Double(parts[0]) else { return nil }
      return JumpCandidate(url: URL(fileURLWithPath: String(parts[1])), weight: score)
    }
  }
}

/// The folders ⌘K offers: dock and standard places, zoxide's list, and every
/// repo under ~/src. Shared by all browsers and read again after five minutes.
final class JumpIndex: ObservableObject {
  static let shared = JumpIndex()
  @Published private(set) var candidates: [JumpCandidate] = []
  private var loadedAt: Date?
  private var loading = false

  func refresh(places: [URL]) {
    guard !loading, loadedAt.map({ -$0.timeIntervalSinceNow > 300 }) ?? true else { return }
    loading = true
    DispatchQueue.global(qos: .userInitiated).async {
      let found = Self.load(places: places)
      DispatchQueue.main.async {
        self.candidates = found
        self.loadedAt = Date()
        self.loading = false
      }
    }
  }

  private static func load(places: [URL]) -> [JumpCandidate] {
    var lists = [
      places.map { JumpCandidate(url: $0, weight: 20) },
      FileMetadataStore.shared.frecencyCandidates(limit: 80),
    ]
    let trainingRunsDir = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("src/training/runs", isDirectory: true)
    if let runs = try? FileManager.default.contentsOfDirectory(
      at: trainingRunsDir,
      includingPropertiesForKeys: [.isDirectoryKey],
      options: [.skipsHiddenFiles]
    ) {
      let runDirs = runs.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
      lists.append(runDirs.map { JumpCandidate(url: $0, weight: 15) })
    }
    if let zoxide = Tool.find("zoxide"), let output = Tool.output(zoxide, ["query", "--list", "--score"]) {
      lists.append(JumpRanking.parseZoxide(output))
    }
    let src = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("src")
    if let fd = Tool.find("fd"),
       let output = Tool.output(fd, ["--hidden", "--max-depth", "5", "--glob", ".git", src.path]) {
      lists.append(output.split(separator: "\n").map {
        JumpCandidate(url: URL(fileURLWithPath: String($0)).deletingLastPathComponent(), weight: 5)
      })
    }
    return JumpRanking.merge(lists).filter { FileManager.default.fileExists(atPath: $0.url.path) }
  }

  /// Folders browsed here count in zoxide, as `cd` does in the shell.
  /// Off the main thread: starting a process there would hold up the
  /// folder it was asked for.
  static func remember(_ url: URL) {
    DispatchQueue.global(qos: .utility).async {
      var isFolder: ObjCBool = false
      guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue,
            let zoxide = Tool.find("zoxide") else { return }
      launch(zoxide, ["add", url.path], quiet: true)
    }
  }
}

/// An executable command surfaced in the ⌘K palette (directly via `>` or top matches).
struct JumpCommand: Identifiable {
  let id: String
  let title: String
  let subtitle: String
  let symbol: String
  let shortcut: String?
  let keywords: [String]
  let action: (BrowserState) -> Void

  func matchScore(tokens: [String]) -> Double? {
    if tokens.isEmpty { return 1.0 }
    let titleLower = title.lowercased()
    let subtitleLower = subtitle.lowercased()
    let haystack = ([titleLower, subtitleLower] + keywords.map { $0.lowercased() }).joined(separator: " ")
    var score = 0.0
    for token in tokens {
      if titleLower.hasPrefix(token) { score += 6 }
      else if titleLower.contains(token) { score += 4 }
      else if haystack.contains(token) { score += 2 }
      else { return nil }
    }
    return score
  }

  static func catalog(for state: BrowserState) -> [JumpCommand] {
    var commands: [JumpCommand] = [
      JumpCommand(id: "toggle-sidebar", title: state.showSidebar ? "Hide Sidebar" : "Show Sidebar",
                  subtitle: "View", symbol: "sidebar.left", shortcut: "⌥⌘S", keywords: ["sidebar", "pane"]) {
        $0.showSidebar.toggle()
      },
      JumpCommand(id: "toggle-preview", title: state.showPreview ? "Hide Preview" : "Show Preview",
                  subtitle: "View", symbol: "sidebar.right", shortcut: "⇧⌘P", keywords: ["preview", "inspector"]) {
        $0.showPreview.toggle()
      },
      JumpCommand(id: "toggle-filter-bar", title: state.showViewBar ? "Hide Filter Bar" : "Show Filter Bar",
                  subtitle: "View", symbol: "line.3.horizontal.decrease.circle", shortcut: "⇧⌘V",
                  keywords: ["filter", "view bar", "toolbar"]) {
        $0.showViewBar.toggle()
      },
      JumpCommand(id: "open-infra", title: "Open Infra & Trainings",
                  subtitle: "Workspace", symbol: "cpu", shortcut: "⇧⌘I",
                  keywords: ["gpu", "cluster", "training", "ollama", "vast", "runs"]) {
        $0.openInfraTab()
      },
      JumpCommand(id: "open-afs", title: "AFS Explorer",
                  subtitle: "Workspace", symbol: "square.stack.3d.up", shortcut: "⇧⌘E",
                  keywords: ["afs", "hivemind", "knowledge", "memory", "scratchpad", "proposals", "tasks", "sessions"]) {
        $0.openAFSTab()
      },
      JumpCommand(id: "open-hub", title: "Open Agent Hub",
                  subtitle: "Workspace", symbol: "sparkles", shortcut: "⇧⌘J",
                  keywords: ["agents", "hub", "handoffs", "afs"]) {
        $0.openHubTab()
      },
      JumpCommand(id: "open-chat", title: "Open Agent Chat",
                  subtitle: "Agents", symbol: "bubble.left.and.bubble.right", shortcut: "⌥⌘J",
                  keywords: ["chat", "sessions", "messages"]) { _ in
        Task { @MainActor in AgentChatController.shared.show() }
      },
      JumpCommand(id: "star-current", title: FileMetadataStore.shared.isStarred(state.location) ? "Unstar Current Folder" : "Star Current Folder",
                  subtitle: "Metadata", symbol: "star.fill", shortcut: "⌘B",
                  keywords: ["bookmark", "favorite", "star"]) {
        $0.toggleStarSelectionOrCurrent()
      },
      JumpCommand(id: "pin-tab", title: state.tabs.selected.isPinned ? "Unpin Tab" : "Pin Tab",
                  subtitle: "Tabs", symbol: "pin.fill", shortcut: nil,
                  keywords: ["pin", "tab", "lock"]) {
        $0.togglePinTab($0.tabs.selectedID)
      },
      JumpCommand(id: "reopen-tab", title: "Reopen Closed Tab",
                  subtitle: "Tabs", symbol: "arrow.uturn.backward", shortcut: "⇧⌘T",
                  keywords: ["undo", "reopen", "closed", "tab"]) {
        $0.reopenClosedTab()
      },
      JumpCommand(id: "terminal-here", title: "Open Terminal Here",
                  subtitle: "Tools", symbol: "terminal", shortcut: nil,
                  keywords: ["ghostty", "shell", "zsh", "cli"]) {
        ActionRunner.openTerminal("cd " + ActionRunner.shellQuote($0.location.path), arguments: [])
      },
    ]

    if let cursor = PopoverController.editors.first(where: { $0.name == "Cursor" }) ?? PopoverController.editors.first {
      commands.append(JumpCommand(id: "open-editor", title: "Open in \(cursor.name)",
                                  subtitle: "Tools", symbol: "curlybraces", shortcut: nil,
                                  keywords: ["cursor", "editor", "ide", cursor.name.lowercased()]) {
        NSWorkspace.shared.open([$0.location], withApplicationAt: cursor.app, configuration: NSWorkspace.OpenConfiguration())
      })
    }

    commands.append(contentsOf: [
      JumpCommand(id: "smart-starred", title: "Show Starred",
                  subtitle: "Smart View", symbol: "star.fill", shortcut: nil,
                  keywords: ["bookmarks", "favorites", "starred"]) {
        $0.openSmartView(.starred)
      },
      JumpCommand(id: "smart-recent", title: "Show Recent",
                  subtitle: "Smart View", symbol: "clock.arrow.circlepath", shortcut: nil,
                  keywords: ["history", "recent", "visited"]) {
        $0.openSmartView(.recent)
      },
      JumpCommand(id: "smart-notes", title: "Show Annotated Notes",
                  subtitle: "Smart View", symbol: "note.text", shortcut: nil,
                  keywords: ["notes", "annotated", "tags"]) {
        $0.openSmartView(.annotated)
      },
      JumpCommand(id: "collapse-sidebar", title: "Collapse All Sidebar Sections",
                  subtitle: "Sidebar", symbol: "chevron.right.square", shortcut: nil,
                  keywords: ["collapse", "fold", "sidebar", "sections"]) { _ in
        BaristaDefaults.shared.set(
          BrowserSidebarSections.allKeys.joined(separator: "\n"),
          forKey: BrowserSidebarSections.collapsedDefaultsKey
        )
      },
      JumpCommand(id: "expand-sidebar", title: "Expand All Sidebar Sections",
                  subtitle: "Sidebar", symbol: "chevron.down.square", shortcut: nil,
                  keywords: ["expand", "unfold", "sidebar", "sections"]) { _ in
        BaristaDefaults.shared.set("", forKey: BrowserSidebarSections.collapsedDefaultsKey)
      },
      JumpCommand(id: "calc-sizes", title: state.measuringSizes ? "Hide Folder Sizes" : "Calculate Folder Sizes",
                  subtitle: "View", symbol: "scalemass", shortcut: nil,
                  keywords: ["size", "disk", "measure", "folders"]) {
        $0.measuringSizes.toggle()
      },
    ])

    let themePresets: [BaristaThemePreset] = [
      .system, .barista, .mocha, .tokyoNight, .rosePine, .nord, .espresso, .strawberryMatcha,
      .kanagawa, .gruvbox, .whiteCoffee,
    ]
    for preset in themePresets {
      commands.append(JumpCommand(id: "theme-\(preset.rawValue)",
                                  title: "Switch Theme: \(preset.title)",
                                  subtitle: "Theme", symbol: "paintpalette", shortcut: nil,
                                  keywords: ["theme", "color", "palette", preset.title.lowercased(), preset.rawValue.lowercased()]) { _ in
        SidebarPreferences.shared.themePreset = preset
      })
    }
    return commands
  }
}

private enum JumpEntry: Identifiable {
  case command(JumpCommand)
  case folder(JumpCandidate)

  var id: String {
    switch self {
    case .command(let cmd): return "cmd:\(cmd.id)"
    case .folder(let candidate): return "url:\(candidate.url.path)"
    }
  }
}

/// ⌘K (or ⇧⌘G): unified folder jumper & command palette.
/// Type `>` for commands; Return goes there, ⌘Return opens in a new tab.
struct JumpView: View {
  @ObservedObject var state: BrowserState
  @ObservedObject private var index = JumpIndex.shared
  @ObservedObject private var metadata = FileMetadataStore.shared
  @ObservedObject private var prefs = SidebarPreferences.shared
  @State private var query = ""
  @State private var highlighted = 0
  @FocusState private var focused: Bool

  private var trimmedQuery: String { query.trimmingCharacters(in: .whitespaces) }

  private var isCommandMode: Bool { trimmedQuery.hasPrefix(">") }

  private var typedFolder: URL? {
    let text = trimmedQuery
    guard text.hasPrefix("/") || text.hasPrefix("~") else { return nil }
    let url = URL(fileURLWithPath: (text as NSString).expandingTildeInPath).standardizedFileURL
    var isFolder: ObjCBool = false
    return FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) && isFolder.boolValue ? url : nil
  }

  private var results: [JumpEntry] {
    let allCommands = JumpCommand.catalog(for: state)
    if isCommandMode {
      let commandQuery = String(trimmedQuery.dropFirst()).trimmingCharacters(in: .whitespaces)
      let tokens = commandQuery.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
      return allCommands
        .compactMap { cmd in cmd.matchScore(tokens: tokens).map { (cmd, $0) } }
        .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.title < $1.0.title }
        .map { .command($0.0) }
    }

    let tabCandidates = state.tabs.tabs.compactMap(\.destination.folderURL).map { JumpCandidate(url: $0, weight: 40) }
    let merged = JumpRanking.merge([tabCandidates, FileMetadataStore.shared.frecencyCandidates(limit: 80), index.candidates])
    var ranked = JumpRanking.rank(merged, query: query)
    if let typed = typedFolder {
      ranked.removeAll { $0.url == typed }
      ranked.insert(JumpCandidate(url: typed, weight: 0), at: 0)
    }

    var combined: [JumpEntry] = []
    if !trimmedQuery.isEmpty {
      let tokens = trimmedQuery.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
      var scoredCommands: [(JumpCommand, Double)] = []
      for cmd in allCommands {
        if let score = cmd.matchScore(tokens: tokens), score >= 4.0 {
          scoredCommands.append((cmd, score))
        }
      }
      scoredCommands.sort { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.title < $1.0.title }
      for item in scoredCommands.prefix(4) {
        combined.append(.command(item.0))
      }
    }
    combined.append(contentsOf: ranked.map { .folder($0) })
    return combined
  }

  var body: some View {
    let results = self.results
    let theme = prefs.resolvedTheme
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Image(systemName: isCommandMode ? "terminal" : "magnifyingglass")
          .foregroundStyle(isCommandMode ? theme.accent : Color.secondary)
        TextField("Jump to a folder or type > for commands", text: $query)
          .textFieldStyle(.plain)
          .font(.title3)
          .focused($focused)
          .onSubmit { choose(results, newTab: NSEvent.modifierFlags.contains(.command)) }
          .onKeyPress(.downArrow) {
            highlighted = min(highlighted + 1, max(results.count - 1, 0))
            return .handled
          }
          .onKeyPress(.upArrow) {
            highlighted = max(highlighted - 1, 0)
            return .handled
          }
          .onExitCommand { state.jumping = false }
          .onChange(of: query) { highlighted = 0 }
      }
      .padding(12)
      Divider()
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(Array(results.enumerated()), id: \.element.id) { offset, entry in
              row(entry, selected: offset == highlighted, theme: theme)
                .id(entry.id)
                .onTapGesture {
                  highlighted = offset
                  choose(results, newTab: NSEvent.modifierFlags.contains(.command))
                }
            }
          }
        }
        .onChange(of: highlighted) {
          if results.indices.contains(highlighted) { proxy.scrollTo(results[highlighted].id) }
        }
      }
      if !isCommandMode && index.candidates.isEmpty {
        Text("Reading zoxide, stars, and ~/src…").font(.caption).foregroundStyle(.secondary).padding(8)
      }
      Divider()
      HStack(spacing: 12) {
        Label("Open", systemImage: "return")
        if !isCommandMode {
          Label("New Tab", systemImage: "command")
        }
        Text("> Commands")
        Spacer()
        Text("Esc Close")
      }
      .font(.caption2)
      .foregroundStyle(.secondary)
      .padding(.horizontal, 12)
      .padding(.vertical, 6)
      .background(Color.primary.opacity(0.025))
    }
    .frame(width: 580, height: 410)
    .background(theme.surface)
    .tint(theme.accent)
    .preferredColorScheme(theme.colorScheme)
    .onAppear {
      let tabFolders = state.tabs.tabs.compactMap(\.destination.folderURL)
      index.refresh(places: PlacesMonitor.shared.favorites.map(\.url) + state.places().map(\.url) + tabFolders)
      DispatchQueue.main.async { focused = true }
    }
  }

  @ViewBuilder
  private func row(_ entry: JumpEntry, selected: Bool, theme: ResolvedAppTheme) -> some View {
    switch entry {
    case .command(let cmd):
      HStack(spacing: 8) {
        Image(systemName: cmd.symbol)
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(theme.accent)
          .frame(width: 18)
        Text(cmd.title).fontWeight(.medium).lineLimit(1)
        Text(cmd.subtitle)
          .font(.caption)
          .foregroundStyle(.secondary)
          .padding(.horizontal, 6)
          .padding(.vertical, 1)
          .background(Color.primary.opacity(0.06), in: Capsule())
        Spacer(minLength: 4)
        if let shortcut = cmd.shortcut {
          Text(shortcut)
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
        }
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 6)
      .background(selected ? theme.accent.opacity(0.24) : Color.clear)
      .contentShape(Rectangle())

    case .folder(let candidate):
      let url = candidate.url
      let starred = metadata.isStarred(url)
      HStack(spacing: 8) {
        FileIcon(url: url, points: 18)
        Text(url.lastPathComponent).fontWeight(.medium).lineLimit(1)
        if starred {
          Image(systemName: "star.fill")
            .font(.system(size: 10))
            .foregroundStyle(.yellow)
        }
        Text((url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
          .foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 5)
      .background(selected ? theme.accent.opacity(0.24) : Color.clear)
      .contentShape(Rectangle())
    }
  }

  private func choose(_ results: [JumpEntry], newTab: Bool) {
    guard results.indices.contains(highlighted) else { return }
    let picked = results[highlighted]
    state.jumping = false
    switch picked {
    case .command(let cmd):
      cmd.action(state)
    case .folder(let candidate):
      let url = candidate.url
      var isDir: ObjCBool = false
      let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
      if exists && !isDir.boolValue {
        let parent = url.deletingLastPathComponent()
        if newTab { state.newTab(at: parent, selecting: url) } else { state.go(to: parent, selecting: url) }
      } else {
        if newTab { state.newTab(at: url) } else { state.go(to: url) }
      }
    }
  }
}