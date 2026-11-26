import AppKit
import BaristaControlPanelCore
import Combine
import SwiftUI

struct Toast: Identifiable, Equatable {
  enum Kind { case success, info, error }
  let id = UUID()
  var kind: Kind
  var message: String
  var detail: String?

  var symbol: String {
    switch kind {
    case .success: return "checkmark.circle.fill"
    case .info: return "info.circle.fill"
    case .error: return "exclamationmark.triangle.fill"
    }
  }
}

/// A thing in the Style preview that opens an inspector.
enum Element: Hashable {
  case bar
  case item(String)
  case popup
  case dock

  var title: String {
    switch self {
    case .bar: return "Bar"
    case let .item(id): return BarLayout.item(id)?.title ?? id
    case .popup: return "Popup menu"
    case .dock: return "Dock"
    }
  }
}

/// A process the bar depends on, from one `ps` sample.
struct ProcessState: Equatable {
  var pid: Int
  var elapsed: TimeInterval
}

/// What the toolbar status line and System health read.
struct BarStatus: Equatable {
  var sampled = false
  var processes: [String: ProcessState] = [:]
  var layout: String?

  func process(_ name: String) -> ProcessState? { processes[name] }
}

/// App state: state.json and dock.json, the selected surface, the Style
/// inspector, status polling, undo, toasts, and the commands surfaces run.
@MainActor
final class AppModel: ObservableObject {
  static let shared = AppModel()

  let paths: BaristaPaths
  let state: ConfigStore
  let dock: ConfigStore

  @Published var surface: Surface = .style
  @Published var inspected: Element?
  @Published var inspectorShown = false
  @Published var layoutSelection: String?
  @Published var toast: Toast?
  @Published private(set) var busy: Set<String> = []
  @Published private(set) var themes: [Theme] = []
  @Published private(set) var status = BarStatus()
  @Published private(set) var lastReload: Date?
  @Published private(set) var lastApplied: Date?

  static let watchedProcesses = ["sketchybar", "yabai", "skhd", "barista-agent", "widget_manager"]

  private var toastTask: Task<Void, Never>?
  private var reloadTask: Task<Void, Never>?
  private var timers: [Timer] = []
  private var cancellables: Set<AnyCancellable> = []
  private weak var undoManager: UndoManager?

  private init() {
    let paths = BaristaPaths()
    self.paths = paths
    state = ConfigStore(name: "state.json", file: JSONFileStore(url: paths.stateURL, backupDirectory: paths.backupDir))
    dock = ConfigStore(name: "dock.json", file: JSONFileStore(url: paths.dockURL, backupDirectory: paths.backupDir))
    surface = Self.launchSurface()
    if let element = Self.argument("--inspect").flatMap(Self.element(named:)) {
      inspected = element
      inspectorShown = true
    }
    layoutSelection = Self.argument("--select").flatMap { BarLayout.item($0)?.id }
    themes = ThemeCatalog.themes(in: paths.config("themes"))
    wire()
    startPolling()
  }

  // MARK: Launch arguments

  /// `--tab NAME` (a surface or an Objective-C tab id), then `BARISTA_CONTROL_TAB`, then Style.
  static func launchSurface() -> Surface {
    let requested = argument("--tab") ?? ProcessInfo.processInfo.environment["BARISTA_CONTROL_TAB"]
    return requested.flatMap(Surface.from(tab:)) ?? .style
  }

  nonisolated static func argument(_ flag: String, in arguments: [String] = CommandLine.arguments) -> String? {
    for (index, argument) in arguments.enumerated() {
      if argument == flag, index + 1 < arguments.count { return arguments[index + 1] }
      if argument.hasPrefix(flag + "=") { return String(argument.dropFirst(flag.count + 1)) }
    }
    return nil
  }

  /// `--inspect bar|popup|dock|<item id>` opens the inspector on launch.
  static func element(named name: String) -> Element? {
    switch name {
    case "bar": return .bar
    case "popup": return .popup
    case "dock": return .dock
    default: return BarLayout.item(name) == nil ? nil : .item(name)
    }
  }

  /// A second launch handed over its `--tab`.
  func handOff(tab: String) {
    if let surface = Surface.from(tab: tab) { self.surface = surface }
  }

  // MARK: Saving, reloading, undo

  private func wire() {
    for store in [state, dock] {
      store.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
      store.onError = { [weak self, name = store.name] message in self?.show(.error, "\(name): \(message)") }
      store.onUndoStep = { [weak self, weak store] label in
        guard let self, let store else { return }
        self.registerUndo(on: store, label: label)
      }
    }
    state.onSaved = { [weak self] outcome in self?.saved(outcome, reload: outcome.reloadRequested) }
    dock.onSaved = { [weak self] outcome in self?.saved(outcome, reload: false) }
  }

  private func saved(_ outcome: ConfigStore.SaveOutcome, reload: Bool) {
    guard outcome.wrote else { return }
    lastApplied = Date()
    if let backup = outcome.newBackup {
      show(.info, "Saved a backup before the first change", detail: BaristaPaths.abbreviate(backup.path))
    }
    if reload { reloadBar(quiet: true) }
  }

  /// `sketchybar --reload`, debounced (0.35 s) so a slider drag reloads once.
  func reloadBar(quiet: Bool = false) {
    reloadTask?.cancel()
    reloadTask = Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(350))
      guard !Task.isCancelled else { return }
      let result = await SketchyBar.reload()
      if result.ok {
        lastReload = Date()
        if !quiet { show(.success, "Bar reloaded") }
      } else {
        show(.error, "sketchybar --reload failed", detail: result.summary())
      }
    }
  }

  /// Saves queued edits before quitting and reloads the bar if they need it.
  func flushForTermination() {
    var needsReload = false
    state.onSaved = { needsReload = needsReload || $0.reloadRequested }
    state.saveNow()
    dock.saveNow()
    guard needsReload else { return }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: SketchyBar.binary())
    process.arguments = ["--reload"]
    try? process.run()
    process.waitUntilExit()
  }

  func saveNow() {
    state.saveNow()
    dock.saveNow()
  }

  /// The window's undo manager runs the stores' undo steps (Edit ▸ Undo, ⌘Z).
  func attach(undoManager: UndoManager?) {
    self.undoManager = undoManager
  }

  private func registerUndo(on store: ConfigStore, label: String) {
    guard let undoManager else { return }
    undoManager.registerUndo(withTarget: self) { model in
      MainActor.assumeIsolated { model.step(store, undo: true) }
    }
    undoManager.setActionName(label)
  }

  /// Undoes (or redoes) one store step and registers its reverse.
  private func step(_ store: ConfigStore, undo: Bool) {
    guard let label = undo ? store.undo() : store.redo() else { return }
    undoManager?.registerUndo(withTarget: self) { model in
      MainActor.assumeIsolated { model.step(store, undo: !undo) }
    }
    undoManager?.setActionName(label)
  }

  var undoTitle: String? { state.undoLabel.map { "Undo \($0)" } }

  func undoLast() {
    if let undoManager, undoManager.canUndo { undoManager.undo() } else { state.undo() }
  }

  // MARK: Style

  var themeName: String { state.string("appearance.theme", default: "default") }
  var currentTheme: Theme? { themes.first { $0.name == themeName } }

  func setToken(_ token: StyleToken, _ value: StyleValue) {
    state.apply(token.patches(value, state: state.root), undo: token.title, group: "token." + token.rawValue)
  }

  func resetToken(_ token: StyleToken) {
    state.apply(token.resetPatches(theme: currentTheme, state: state.root), undo: "Reset \(token.title)",
                group: "reset." + token.rawValue)
  }

  func tokenMatchesTheme(_ token: StyleToken) -> Bool {
    token.isThemeValue(theme: currentTheme, state: state.root)
  }

  func applyTheme(_ theme: Theme) {
    state.apply(StyleToken.applyTheme(theme, state: state.root), undo: "Theme \(theme.title ?? theme.name)",
                group: "theme")
  }

  func inspect(_ element: Element?) {
    inspected = element
    if element != nil { inspectorShown = true }
  }

  // MARK: Layout

  var zones: [BarZone: [String]] { BarLayout.zones(from: state.root) }

  func move(_ id: String, to zone: BarZone, before: String?) {
    let moved = BarLayout.move(id, to: zone, before: before, in: zones)
    guard moved != zones else { return }
    let title = BarLayout.item(id)?.title ?? id
    state.set(BarLayout.stateKey, BarLayout.isDefault(moved) ? nil : BarLayout.json(moved), reload: false,
              undo: "Move \(title)")
  }

  func resetLayout() {
    state.set(BarLayout.stateKey, nil, reload: false, undo: "Reset Layout")
  }

  func setVisible(_ item: BarItem, _ visible: Bool) {
    guard let toggle = item.toggle else { return }
    state.set(toggle, .bool(visible), undo: visible ? "Show \(item.title)" : "Hide \(item.title)")
  }

  // MARK: Status

  private func startPolling() {
    let files = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.state.reloadIfChangedOnDisk()
        self.dock.reloadIfChangedOnDisk()
      }
    }
    let health = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.sampleStatus() }
    }
    timers = [files, health]
    sampleStatus()
  }

  func sampleStatus() {
    Task { @MainActor in await refreshStatus() }
  }

  /// One `ps` sample plus the current Space's yabai layout.
  func refreshStatus() async {
    do {
      async let ps = Shell.run("/bin/ps", ["-axo", "pid=,etime=,comm="])
      var next = BarStatus(sampled: true)
      if let yabai = Shell.which("yabai") {
        let space = await Shell.run(yabai, ["-m", "query", "--spaces", "--space"])
        if space.ok, let parsed = try? JSONParser.parse(space.output) {
          next.layout = parsed.value[["type"]]?.stringValue
        }
      }
      next.processes = Self.parseProcesses(await ps.output, names: Self.watchedProcesses)
      if next != status { status = next }
    }
  }

  /// `pid etime comm` lines; `comm` is a full path, matched by its last component.
  static func parseProcesses(_ output: String, names: [String]) -> [String: ProcessState] {
    var found: [String: ProcessState] = [:]
    for line in output.split(separator: "\n") {
      let fields = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
      guard fields.count == 3, let pid = Int(fields[0]) else { continue }
      let name = (String(fields[2]) as NSString).lastPathComponent
      guard names.contains(name), found[name] == nil else { continue }
      found[name] = ProcessState(pid: pid, elapsed: elapsed(String(fields[1])))
    }
    return found
  }

  /// `[[dd-]hh:]mm:ss` to seconds.
  static func elapsed(_ text: String) -> TimeInterval {
    var days = 0.0
    var rest = Substring(text)
    if let dash = rest.firstIndex(of: "-") {
      days = Double(rest[..<dash]) ?? 0
      rest = rest[rest.index(after: dash)...]
    }
    let parts = rest.split(separator: ":").compactMap { Double($0) }
    let seconds = parts.reversed().enumerated().reduce(0.0) { $0 + $1.element * pow(60, Double($1.offset)) }
    return days * 86_400 + seconds
  }

  static func duration(_ seconds: TimeInterval) -> String {
    let minutes = Int(seconds / 60)
    if minutes < 1 { return "just now" }
    if minutes < 60 { return "\(minutes)m" }
    let hours = minutes / 60
    if hours < 48 { return "\(hours)h \(minutes % 60)m" }
    return "\(hours / 24)d"
  }

  // MARK: Toasts

  func show(_ kind: Toast.Kind, _ message: String, detail: String? = nil) {
    let toast = Toast(kind: kind, message: message, detail: detail?.isEmpty == true ? nil : detail)
    withAnimation(.spring(duration: 0.3)) { self.toast = toast }
    toastTask?.cancel()
    toastTask = Task { @MainActor in
      try? await Task.sleep(for: .seconds(kind == .error ? 6 : 2.6))
      guard !Task.isCancelled, self.toast?.id == toast.id else { return }
      withAnimation(.easeOut(duration: 0.25)) { self.toast = nil }
    }
  }

  func dismissToast() {
    withAnimation(.easeOut(duration: 0.2)) { toast = nil }
  }

  // MARK: Commands

  func isBusy(_ id: String) -> Bool { busy.contains(id) }

  /// Runs a command, marks `id` busy while it runs, and reports the result.
  func perform(_ id: String, success: String, _ work: @escaping () async -> ShellResult) {
    guard !busy.contains(id) else { return }
    busy.insert(id)
    Task { @MainActor in
      let result = await work()
      busy.remove(id)
      if result.ok {
        let summary = result.summary(limit: 160)
        show(.success, success, detail: summary.isEmpty ? nil : summary)
      } else {
        show(.error, "\(success) failed", detail: result.summary())
      }
      sampleStatus()
    }
  }

  var configDir: URL { paths.configDir }
  var scriptsDir: URL { paths.scriptsDir(state: state.root) }

  func configFile(_ relative: String) -> URL { paths.config(relative) }

  func runConfigScript(_ id: String, _ relative: String, _ arguments: [String] = [], success: String) {
    let url = configFile(relative)
    perform(id, success: success) { await Shell.bash(url, arguments) }
  }

  /// Starts something without waiting (an app, a launcher script, a shortcut's command).
  func launch(_ executable: String, _ arguments: [String] = [], title: String) {
    if let error = Shell.launch(executable, arguments) {
      show(.error, "\(title) failed", detail: error)
    } else {
      show(.info, "\(title) started")
    }
  }

  func open(_ url: URL) {
    if !NSWorkspace.shared.open(url) {
      show(.error, "Could not open \(BaristaPaths.abbreviate(url.path))")
    }
  }

  func reveal(_ url: URL) {
    NSWorkspace.shared.activateFileViewerSelecting([url])
  }

  func copy(_ text: String, label: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    show(.success, "Copied \(label)")
  }

  // MARK: Look

  /// The bar's accent (`submenu_hover_color`, opaque) tints the panel.
  var accent: Color {
    (StyleToken.accent.value(in: state.root).color ?? RGBA(hex: "0xFFCBA6F7")!).color
  }

  /// The accent as the panel's tint: in light appearance a pastel accent is
  /// darkened so button labels and switches keep their contrast.
  func tint(for scheme: ColorScheme) -> Color {
    guard scheme == .light, let base = StyleToken.accent.value(in: state.root).color?.nsColor,
          let rgb = base.usingColorSpace(.sRGB) else { return accent }
    let luminance = 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent
    guard luminance > 0.5 else { return accent }
    return Color(nsColor: rgb.blended(withFraction: min(0.6, luminance - 0.15), of: .black) ?? rgb)
  }

  /// A Nerd Font for glyphs: the bar's icon font when installed.
  var glyphFontName: String {
    let families = Set(FontMenu.families)
    let preferred = state.string("appearance.font_icon")
    for name in [preferred, "Hack Nerd Font", "Hack Nerd Font Mono", "Symbols Nerd Font", "Symbols Nerd Font Mono",
                 "JetBrainsMono Nerd Font"] where !name.isEmpty && families.contains(name) {
      return name
    }
    return NSFont.systemFont(ofSize: 13).familyName ?? "Helvetica"
  }
}
