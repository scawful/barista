import AppKit
import SwiftUI

enum BaristaHubSection: String, CaseIterable, Identifiable {
  case hub
  case infra
  case afs

  var id: String { rawValue }

  var title: String {
    switch self {
    case .hub: return "Agent Hub"
    case .infra: return "Infra & Trainings"
    case .afs: return "AFS Explorer"
    }
  }

  var symbol: String {
    switch self {
    case .hub: return "sparkles"
    case .infra: return "cpu"
    case .afs: return "square.stack.3d.up"
    }
  }
}

/// Standalone Barista Hub app identity & URL router (`barista-hub://` + legacy `barista-files://hub|infra|afs|agents`).
enum HubApp {
  static let bundleID = "dev.barista.files"
  static let scheme = "barista-files"
  static let isStandalone = Bundle.main.bundleIdentifier == bundleID

  static var isRunningTests: Bool { NSClassFromString("XCTestCase") != nil }

  static var installedURL: URL? {
    guard !isRunningTests else { return nil }
    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) { return url }
    let homeApp = URL(fileURLWithPath: NSHomeDirectory() + "/Applications/Barista Files.app")
    return FileManager.default.fileExists(atPath: homeApp.path) ? homeApp : nil
  }

  static func request(_ action: String, _ query: [(String, String?)] = []) -> URL {
    SuiteHandoff.requestURL(scheme: scheme, action: action, query: query)
  }

  @discardableResult
  static func forward(_ url: URL) -> Bool {
    guard !isStandalone, let app = installedURL else { return false }
    let cfg = NSWorkspace.OpenConfiguration()
    cfg.activates = true
    NSWorkspace.shared.open([url], withApplicationAt: app, configuration: cfg) { _, error in
      if let error { DockStore.log("Barista Hub: \(error.localizedDescription)") }
    }
    return true
  }
}

@MainActor
final class BaristaHubState: ObservableObject {
  @Published var section: BaristaHubSection = .hub
}

/// Manages the dedicated Barista Hub window (`Agent Hub`, `Infra & Trainings`, `AFS Explorer`).
@MainActor
final class BaristaHubController: NSObject, NSWindowDelegate {
  static let shared = BaristaHubController()
  nonisolated static let titleSuffix = " — Barista Hub"

  let state = BaristaHubState()
  private var window: NSWindow?

  func show(section: BaristaHubSection? = nil) {
    if let section { state.section = section }
    AgentWindows.installMainMenu()
    if let existing = window {
      existing.title = "\(state.section.title)\(Self.titleSuffix)"
      AgentWindows.bringForward(existing)
      return
    }

    let root = BaristaHubShellView(state: state)
    let hosting = NSHostingController(rootView: root)
    let win = NSWindow(contentViewController: hosting)
    win.title = "\(state.section.title)\(Self.titleSuffix)"
    win.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
    win.titleVisibility = .hidden
    win.titlebarAppearsTransparent = true
    win.toolbarStyle = .unifiedCompact
    win.setContentSize(NSSize(width: 1120, height: 760))
    win.minSize = NSSize(width: 720, height: 480)
    win.center()
    win.isReleasedWhenClosed = false
    win.delegate = self
    window = win
    AgentWindows.bringForward(win)
  }

  func showHub() { show(section: .hub) }
  func showInfra() { show(section: .infra) }
  func showAFS() { show(section: .afs) }

  func owns(_ win: NSWindow) -> Bool {
    window === win
  }

  func windowWillClose(_ notification: Notification) {
    if let closed = notification.object as? NSWindow, closed === window {
      window = nil
      AgentWindows.closed(closed)
    }
  }
}

private struct BaristaHubShellView: View {
  @ObservedObject var state: BaristaHubState
  @ObservedObject private var hub = HubModel.shared
  @ObservedObject private var infra = InfraModel.shared
  @ObservedObject private var afs = AFSExplorerModel.shared
  @ObservedObject private var sidebarPrefs = SidebarPreferences.shared

  var body: some View {
    let theme = sidebarPrefs.resolvedTheme
    HStack(spacing: 0) {
      sidebar(theme: theme)
        .frame(width: max(180, sidebarPrefs.scaled(196)))
        .background(theme.sidebarSurface)
      Divider()
      content
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .background(theme.surface)
    .tint(theme.accent)
    .preferredColorScheme(theme.colorScheme)
    .baristaScaledUI(sidebarPrefs.uiScale)
  }

  private func sidebar(theme: ResolvedAppTheme) -> some View {
    List {
      Section("Barista Hub") {
        ForEach(BaristaHubSection.allCases) { sec in
          let active = state.section == sec
          Button {
            state.section = sec
          } label: {
            HStack(spacing: 8) {
              Image(systemName: sec.symbol)
                .foregroundStyle(active ? theme.accent : .secondary)
                .frame(width: 16)
              Text(sec.title)
                .fontWeight(active ? .semibold : .regular)
                .lineLimit(1)
              Spacer(minLength: 4)
              badge(for: sec)
            }
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .listRowBackground(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
              .fill(active ? theme.accent.opacity(0.18) : Color.clear)
              .padding(.horizontal, 6)
          )
        }

        Button {
          AgentChatController.shared.show()
        } label: {
          HStack(spacing: 8) {
            Image(systemName: "bubble.left.and.bubble.right")
              .foregroundStyle(theme.accent)
              .frame(width: 16)
            Text("Agent Chat").lineLimit(1)
            Spacer(minLength: 0)
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }

      Section("Suite Apps") {
        Button { SuiteHandoff.launchCrate() } label: {
          Label("Crate (Files)", systemImage: "folder")
        }.buttonStyle(.plain)
        Button { SuiteHandoff.launchPrism() } label: {
          Label("Prism (Media)", systemImage: "photo.on.rectangle.angled")
        }.buttonStyle(.plain)
        Button { SuiteHandoff.openInKino([]) } label: {
          Label("Kino (AI Studio)", systemImage: "film.stack")
        }.buttonStyle(.plain)
      }
    }
    .listStyle(.sidebar)
    .scrollContentBackground(.hidden)
    .padding(.top, 24)
  }

  @ViewBuilder
  private func badge(for section: BaristaHubSection) -> some View {
    switch section {
    case .hub:
      if hub.needs.count > 0 {
        Text("\(hub.needs.count)")
          .font(.caption2.weight(.bold).monospacedDigit())
          .foregroundStyle(.white)
          .padding(.horizontal, 6).padding(.vertical, 1)
          .background(Color.orange, in: Capsule())
      }
    case .infra:
      if infra.runningCount > 0 {
        Text("\(infra.runningCount)")
          .font(.caption2.weight(.bold).monospacedDigit())
          .foregroundStyle(.white)
          .padding(.horizontal, 6).padding(.vertical, 1)
          .background(Color.green, in: Capsule())
      }
    case .afs:
      if afs.unackedTotal > 0 {
        Text("\(afs.unackedTotal)")
          .font(.caption2.weight(.bold).monospacedDigit())
          .foregroundStyle(.white)
          .padding(.horizontal, 6).padding(.vertical, 1)
          .background(Color.orange, in: Capsule())
      }
    }
  }

  @ViewBuilder
  private var content: some View {
    switch state.section {
    case .hub:
      HubView(
        onShowInfra: { state.section = .infra },
        onBrowse: { url, reveal, note, from in
          _ = SuiteHandoff.openInCrate(url, reveal: reveal, note: note, from: from)
        }
      )
    case .infra:
      InfraDesktopView { url in _ = SuiteHandoff.openInCrate(url) }
    case .afs:
      AFSExplorerView { url in _ = SuiteHandoff.openInCrate(url) }
    }
  }
}

final class HubAppDelegate: NSObject, NSApplicationDelegate {
  static private(set) var shared: HubAppDelegate?
  let dockSettingsStore = DockStore(passive: true)
  private var pendingURLs: [URL] = []
  private var launched = false

  override init() {
    super.init()
    Self.shared = self
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    launched = true
    AgentWindows.standalone = true
    AgentWindows.installMainMenu()
    if pendingURLs.isEmpty {
      Task { @MainActor in BaristaHubController.shared.showHub() }
    } else {
      let urls = pendingURLs
      pendingURLs = []
      handle(urls)
    }
  }

  func application(_ application: NSApplication, open urls: [URL]) {
    if launched { handle(urls) } else { pendingURLs.append(contentsOf: urls) }
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if !flag {
      Task { @MainActor in BaristaHubController.shared.showHub() }
    }
    return true
  }

  private func handle(_ urls: [URL]) {
    for url in urls {
      if url.isFileURL {
        _ = SuiteHandoff.openInCrate(url)
        continue
      }
      let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
      let action = (comps?.host ?? "").lowercased()
      let items = comps?.queryItems ?? []
      func value(_ name: String) -> String? { items.first { $0.name == name }?.value }

      switch action {
      case "hub", "":
        Task { @MainActor in BaristaHubController.shared.showHub() }
      case "infra":
        Task { @MainActor in BaristaHubController.shared.showInfra() }
      case "afs":
        Task { @MainActor in BaristaHubController.shared.showAFS() }
      case "agents", "chat":
        Task { @MainActor in
          AgentChatController.inProcess = true
          AgentChatController.shared.show()
        }
      case "show":
        if let path = value("path") {
          let target = URL(fileURLWithPath: path).standardizedFileURL
          _ = SuiteHandoff.openInCrate(target, reveal: true, note: value("note"), from: value("from"))
        }
      case "browse", "reveal":
        if let path = value("path") {
          let target = URL(fileURLWithPath: path).standardizedFileURL
          _ = SuiteHandoff.openInCrate(target, newWindow: value("new") == "1", reveal: action == "reveal")
        }
      default:
        Task { @MainActor in BaristaHubController.shared.showHub() }
      }
    }
  }
}
