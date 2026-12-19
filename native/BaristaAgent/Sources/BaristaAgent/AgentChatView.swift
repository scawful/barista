import AppKit
import BaristaCore
import SwiftUI

// MARK: - Metrics

/// Agent Chat's sizes at the current UI zoom. Every number the views use comes
/// from here, so ⌘+ and ⌘- scale all of it (DESIGN.md, rule 1). The zoom and
/// the sidebar text size are Barista Files' (`SidebarPreferences`).
struct ChatMetrics: Equatable {
  var scale: CGFloat = 1
  /// Barista Files' sidebar text size, before zoom.
  var sidebarFont: CGFloat = 12

  func s(_ value: CGFloat) -> CGFloat { (value * scale).rounded() }
  var text: CGFloat { 13 * scale }
  var small: CGFloat { 11 * scale }
  var tiny: CGFloat { 10 * scale }
  var title: CGFloat { 14 * scale }
  var header: CGFloat { 10.5 * scale }
  var row: CGFloat { sidebarFont * scale }
  var rowAvatar: CGFloat { (row * 1.5).rounded() }
  var avatar: CGFloat { s(26) }
  var pad: CGFloat { s(14) }
  var gap: CGFloat { s(8) }
  var toolbarHeight: CGFloat { BrowserView.toolbarHeight(uiScale: Double(scale)) }
  var barHeight: CGFloat { s(32) }
  var statusHeight: CGFloat { s(26) }
  var headerHeight: CGFloat { s(44) }
}

private struct ChatMetricsKey: EnvironmentKey {
  static let defaultValue = ChatMetrics()
}

extension EnvironmentValues {
  var chatMetrics: ChatMetrics {
    get { self[ChatMetricsKey.self] }
    set { self[ChatMetricsKey.self] = newValue }
  }
}

// MARK: - Window content

/// Agent Chat: a Barista Files-style window with a toolbar row, a sidebar of
/// sessions and channels, the current view (Chat, Board, Review, Fleet), an
/// inspector, and a status bar.
struct AgentChatView: View {
  @ObservedObject var model: AgentChatModel
  @ObservedObject private var prefs = SidebarPreferences.shared
  @AppStorage(AgentChatKeys.showSidebar, store: BaristaDefaults.shared) private var showSidebar = true
  @AppStorage(AgentChatKeys.showInspector, store: BaristaDefaults.shared) private var showInspector = true
  @AppStorage(AgentChatKeys.sidebarWidth, store: BaristaDefaults.shared) private var sidebarWidth = 260.0
  @AppStorage(AgentChatKeys.inspectorWidth, store: BaristaDefaults.shared) private var inspectorWidth = 280.0
  // Read here so a change in Settings redraws the lists.
  @AppStorage(AgentChatKeys.hiddenProviders, store: BaristaDefaults.shared) private var hiddenProviders = ""
  @AppStorage(AgentChatKeys.idleDays, store: BaristaDefaults.shared) private var idleDays = AgentChatKeys.defaultIdleDays

  private static let sidebarWidths: ClosedRange<Double> = 200...420
  private static let inspectorWidths: ClosedRange<Double> = 220...420
  /// The narrowest the current view gets, at 100% zoom.
  private static let minContent: CGFloat = 400
  static var surface: Color { SidebarPreferences.shared.resolvedTheme.elevatedSurface }

  var body: some View {
    let metrics = ChatMetrics(scale: CGFloat(prefs.uiScale), sidebarFont: CGFloat(prefs.fontSize))
    let theme = prefs.resolvedTheme
    VStack(spacing: 0) {
      AgentChatToolbar(model: model, showSidebar: $showSidebar, showInspector: $showInspector)
      Divider()
      GeometryReader { geometry in
        let total = geometry.size.width
        // Widths are kept at 100% zoom and grow with it, so zoomed text fits.
        // The conversation keeps its room; the inspector gives way first.
        let scale = metrics.scale
        let side = showSidebar ? min(sidebarWidth * scale, total * 0.34) : 0
        let room = total - side - Self.minContent * scale
        let inspector = showInspector && hasInspector ? min(inspectorWidth * scale, room) : 0
        let inspecting = inspector >= Self.inspectorWidths.lowerBound * scale
        HStack(spacing: 0) {
          if showSidebar {
            AgentChatSidebar(model: model).frame(width: side)
              .background(theme.sidebarSurface)
            PaneHandle(width: scaled($sidebarWidth, scale), range: Self.range(Self.sidebarWidths, scale), direction: 1)
          }
          content.frame(maxWidth: .infinity, maxHeight: .infinity)
          if inspecting {
            PaneHandle(width: scaled($inspectorWidth, scale), range: Self.range(Self.inspectorWidths, scale), direction: -1)
            AgentChatInspector(model: model).frame(width: inspector)
          }
        }
      }
      Divider()
      AgentChatStatusBar(model: model)
    }
    .ignoresSafeArea(edges: .top)
    .scrollContentBackground(.hidden)
    .background(theme.surface)
    .tint(theme.accent)
    .preferredColorScheme(theme.colorScheme)
    .background(ChatWindowThemeBridge(theme: theme))
    .environment(\.chatMetrics, metrics)
    .onAppear { model.start() }
  }

  /// A stored 100% width, read and dragged at the current zoom.
  private func scaled(_ width: Binding<Double>, _ scale: CGFloat) -> Binding<Double> {
    Binding(get: { width.wrappedValue * scale }, set: { width.wrappedValue = $0 / scale })
  }

  private static func range(_ base: ClosedRange<Double>, _ scale: CGFloat) -> ClosedRange<Double> {
    (base.lowerBound * scale)...(base.upperBound * scale)
  }

  private var hasInspector: Bool {
    guard model.mode == .chat, case .session? = model.selection else { return false }
    return true
  }

  @ViewBuilder private var content: some View {
    switch model.mode {
    case .chat: AgentChatDetail(model: model)
    case .board: AgentBoardView(model: model)
    case .review: AgentReviewView(model: model)
    case .fleet: AgentFleetView(model: model)
    }
  }
}

// MARK: - Toolbar

private struct AgentChatToolbar: View {
  @ObservedObject var model: AgentChatModel
  @Binding var showSidebar: Bool
  @Binding var showInspector: Bool
  @ObservedObject private var prefs = SidebarPreferences.shared
  @AppStorage(AgentChatKeys.showNotes, store: BaristaDefaults.shared) private var showNotes = false
  @AppStorage(AgentChatKeys.boardGrouping, store: BaristaDefaults.shared) private var grouping = BoardGrouping.status.rawValue
  @FocusState private var searchFocused: Bool
  @State private var width: CGFloat = 1000
  @Environment(\.chatMetrics) private var m

  var body: some View {
    let uiScale = prefs.uiScale
    let compact = width < 900
    HStack(spacing: m.gap) {
      Button { showSidebar.toggle() } label: { Image(systemName: "sidebar.left") }
        .buttonStyle(ChromeButtonStyle.toolbar(uiScale: uiScale, active: showSidebar))
        .help("Sidebar (⌥⌘S)")
      modePills(compact: compact)
      Spacer(minLength: 8)
      searchField.frame(width: m.s(compact ? 140 : 200))
      providerMenu
      Button {
        Task { await model.refresh(force: true); await model.loadDetail(quiet: true) }
      } label: { Image(systemName: "arrow.clockwise") }
        .help("Refresh (⌘R)")
      moreMenu
      Button { showInspector.toggle() } label: { Image(systemName: "sidebar.right") }
        .buttonStyle(ChromeButtonStyle.toolbar(uiScale: uiScale, active: showInspector && model.mode == .chat))
        .disabled(model.mode != .chat)
        .help("Inspector (⌥⌘I)")
    }
    .buttonStyle(ChromeButtonStyle.toolbar(uiScale: uiScale))
    // Clear of the window buttons, as in Barista Files.
    .padding(.leading, 80)
    .padding(.trailing, 10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .frame(height: m.toolbarHeight)
    .background { WindowDragArea() }
    .background(Color.primary.opacity(0.015))
    .clipped()
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    .onChange(of: model.searchFocusRequest) { _, _ in searchFocused = true }
  }

  private func modePills(compact: Bool) -> some View {
    let waiting = model.reviews.count + model.handoffs.count
    return HStack(spacing: m.s(2)) {
      ForEach(AgentChatMode.allCases) { mode in
        let active = model.mode == mode
        ViewBarPillButton(
          title: compact && !active ? "" : mode.title,
          symbol: mode.symbol,
          active: active,
          uiScale: prefs.uiScale,
          help: mode == .review && waiting > 0 ? "Review (⌘3): \(waiting) waiting" : "\(mode.title) (⌘\(mode.number))"
        ) { model.mode = mode }
        .overlay(alignment: .topTrailing) {
          if mode == .review && waiting > 0 {
            Circle().fill(Color.orange).frame(width: m.s(6), height: m.s(6)).offset(x: -m.s(1), y: m.s(1))
          }
        }
      }
    }
    .padding(.horizontal, m.s(3))
    .padding(.vertical, m.s(2))
    .background(Color.primary.opacity(0.05), in: Capsule())
    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
    .fixedSize()
  }

  private var searchField: some View {
    HStack(spacing: m.s(4)) {
      Image(systemName: "magnifyingglass")
        .font(.system(size: max(11, m.small)))
        .foregroundStyle(.secondary)
      TextField("Search", text: $model.search)
        .textFieldStyle(.plain)
        .font(.system(size: max(11, 12.5 * m.scale)))
        .focused($searchFocused)
        .onExitCommand { model.search = "" }
      if !model.search.isEmpty {
        Button { model.search = "" } label: {
          Image(systemName: "xmark.circle.fill")
            .font(.system(size: max(11, m.small)))
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
      }
    }
    .padding(.horizontal, m.s(8))
    .padding(.vertical, max(4, m.s(5)))
    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    .help("Search sessions (⌘F); Escape clears")
  }

  private var providerMenu: some View {
    let style = ChromeButtonStyle.toolbar(uiScale: prefs.uiScale)
    let filtered = !model.providerFilter.isEmpty
    return Menu {
      Picker("Provider", selection: $model.providerFilter) {
        ForEach(AgentProviderStyle.filters, id: \.key) { Text($0.name).tag($0.key) }
      }
      .pickerStyle(.inline)
      .labelsHidden()
      Divider()
      Button("Choose Shown Providers…") { SettingsWindowController.shared.show(tab: .agents) }
    } label: {
      ScaledSymbol.image(filtered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle",
                         pointSize: style.symbol, weight: .medium)
        .foregroundStyle(filtered ? Color.accentColor : Color.secondary)
        .frame(width: style.size.width, height: style.size.height)
        .contentShape(Rectangle())
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .fixedSize()
    .help(filtered ? "Showing \(AgentProviderStyle.of(model.providerFilter).name) only" : "Filter by Provider")
  }

  private var moreMenu: some View {
    let style = ChromeButtonStyle.toolbar(uiScale: prefs.uiScale)
    return Menu {
      Toggle("Show System Notes", isOn: $showNotes)
      if model.mode == .board {
        Picker("Group Board By", selection: $grouping) {
          ForEach(BoardGrouping.allCases) { Text($0.title).tag($0.rawValue) }
        }
      }
      Divider()
      ChatZoomMenu()
      ChatTextSizeMenu()
      Menu("Theme") {
        ForEach(BaristaThemePreset.allCases) { preset in
          Button {
            prefs.themePreset = preset
          } label: {
            if prefs.themePreset == preset {
              Label(preset.title, systemImage: "checkmark")
            } else {
              Text(preset.title)
            }
          }
        }
        Divider()
        Button("Theme Settings…") { SettingsWindowController.shared.show(tab: .files) }
      }
      Divider()
      Button("Open Barista Files") { model.showInFiles(NSHomeDirectory()) }
      Button("Agent Chat Settings…") { SettingsWindowController.shared.show(tab: .agents) }
    } label: {
      ScaledSymbol.image("ellipsis.circle", pointSize: style.symbol, weight: .medium)
        .frame(width: style.size.width, height: style.size.height)
        .contentShape(Rectangle())
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .fixedSize()
    .help("View Options")
  }
}

// MARK: - Status bar

private struct AgentChatStatusBar: View {
  @ObservedObject var model: AgentChatModel
  @ObservedObject private var prefs = SidebarPreferences.shared
  @Environment(\.chatMetrics) private var m

  var body: some View {
    HStack(spacing: m.s(6)) {
      connection.fixedSize()
      if let folder = selectedFolder {
        Button { model.showInFiles(folder) } label: {
          Label(AgentChatModel.shortPath(folder), systemImage: "folder")
            .lineLimit(1)
            .truncationMode(.middle)
        }
        .buttonStyle(.plain)
        .help("Show in Barista Files")
        .layoutPriority(-1)
      }
      Spacer(minLength: 8)
      Text(model.banner ?? summary)
        .lineLimit(1)
        .foregroundStyle(model.banner == nil ? Color.secondary : Color.primary)
      zoomControl.fixedSize()
    }
    .font(.system(size: m.small))
    .foregroundStyle(.secondary)
    .padding(.horizontal, m.s(8))
    .frame(height: m.statusHeight)
    .animation(.easeOut(duration: 0.2), value: model.banner)
  }

  private var connection: some View {
    HStack(spacing: m.s(5)) {
      Circle().fill(model.connected ? Color.green : Color.red).frame(width: m.s(7), height: m.s(7))
      Text(model.connected ? (model.snapshot?.hostname ?? "Connected") : "Offline")
      if model.loading { ProgressView().controlSize(.mini) }
      if !model.connected {
        Button("Start Hub") { model.startHub() }.buttonStyle(.link)
      }
    }
    .help(model.connected ? "Live through Pocket Hub on port \(AgentChatConnection.port())"
          : (model.connectionError ?? "Pocket Hub is not reachable"))
  }

  private var selectedFolder: String? {
    guard model.mode == .chat, case .session(let id)? = model.selection,
          let cwd = model.session(id)?.cwd, !cwd.isEmpty else { return nil }
    return cwd
  }

  private var summary: String {
    var parts: [String] = []
    if !model.needsYou.isEmpty { parts.append("\(model.needsYou.count) need you") }
    parts.append("\(model.working.count) working")
    parts.append("\(model.idle.count) idle")
    if model.unreadCount > 0 { parts.append("\(model.unreadCount) unread") }
    return parts.joined(separator: ", ")
  }

  private var zoomControl: some View {
    let uiScale = prefs.uiScale
    let small = ChromeButtonStyle.small(uiScale: uiScale)
    return HStack(spacing: 1) {
      Button { prefs.stepUIScale(-1) } label: { Image(systemName: "minus") }
        .buttonStyle(small)
        .disabled(!prefs.canZoomOutUI)
        .help("Zoom Out (⌘-)")
      ViewBarPillButton(title: "\(prefs.uiScalePercent)%", active: uiScale != SidebarPreferences.defaultUIScale,
                        uiScale: uiScale, monospaced: true, help: "Actual Size (⌘0)") { prefs.resetUIScale() }
      Button { prefs.stepUIScale(1) } label: { Image(systemName: "plus") }
        .buttonStyle(small)
        .disabled(!prefs.canZoomInUI)
        .help("Zoom In (⌘+)")
    }
    .padding(.horizontal, m.s(3))
    .padding(.vertical, 1)
    .background(Color.primary.opacity(0.05), in: Capsule())
  }
}

// MARK: - Shared pieces

/// A rounded tile with a white symbol: provider avatars and row icons.
struct ChatIconTile: View {
  let symbol: String
  let tint: Color
  let size: CGFloat

  var body: some View {
    RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
      .fill(tint.gradient)
      .frame(width: size, height: size)
      .overlay(
        Image(systemName: symbol)
          .font(.system(size: size * 0.48, weight: .semibold))
          .foregroundStyle(.white)
      )
  }
}

struct ProviderAvatar: View {
  let app: String
  var size: CGFloat = 26

  var body: some View {
    let style = AgentProviderStyle.of(app)
    ChatIconTile(symbol: style.symbol, tint: style.color, size: size)
      .help(style.name)
  }
}

/// A count in a capsule, sized so one digit is never cramped.
struct ChatCountBadge: View {
  let count: Int
  var tint: Color = .accentColor
  var filled = false
  @Environment(\.chatMetrics) private var m

  var body: some View {
    Text("\(count)")
      .font(.system(size: m.tiny, weight: .bold).monospacedDigit())
      .foregroundStyle(filled ? Color.white : tint)
      .padding(.horizontal, m.s(6))
      .padding(.vertical, max(1, m.s(1.5)))
      .frame(minWidth: m.s(18))
      .background(Capsule().fill(filled ? tint : tint.opacity(0.16)))
      .fixedSize()
  }
}

/// A status word in a capsule; never truncates.
struct ChatStatusPill: View {
  let text: String
  var tint: Color = .secondary
  @Environment(\.chatMetrics) private var m

  var body: some View {
    Text(text)
      .font(.system(size: m.small, weight: .semibold))
      .lineLimit(1)
      .padding(.horizontal, m.s(8))
      .padding(.vertical, max(2, m.s(3)))
      .foregroundStyle(tint)
      .background(Capsule().fill(tint.opacity(0.15)))
      .fixedSize()
  }
}

/// The sidebar mark behind the shown row, as in Barista Files.
private struct ChatRowMark: View {
  let marked: Bool

  var body: some View {
    RoundedRectangle(cornerRadius: 6, style: .continuous)
      .fill(marked ? Color.accentColor.opacity(0.18) : Color.clear)
      .padding(.horizontal, 6)
  }
}

private struct ChatSectionHeader: View {
  let title: String
  var count = 0
  var tint: Color = .secondary
  @Environment(\.chatMetrics) private var m

  var body: some View {
    HStack(spacing: m.s(6)) {
      Text(title)
        .font(.system(size: m.header, weight: .semibold))
        .foregroundStyle(.secondary)
        .textCase(.uppercase)
      if count > 0 { ChatCountBadge(count: count, tint: tint) }
    }
    .padding(.top, m.s(6))
  }
}

private struct StatusDot: View {
  var color: Color = .green
  @Environment(\.chatMetrics) private var m

  var body: some View {
    Circle().fill(color).frame(width: m.s(7), height: m.s(7))
  }
}

/// Session status words and colors, one place.
enum SessionStatus {
  static func text(_ agent: AgentSessionEntry) -> String {
    AgentChatModel.needsAttention(agent) ? "Needs you" : (agent.status.isEmpty ? "Idle" : agent.status.capitalized)
  }

  static func tint(_ agent: AgentSessionEntry) -> Color {
    AgentChatModel.needsAttention(agent) ? .orange : agent.status.lowercased() == "working" ? .green : .secondary
  }

  static func tooltip(_ agent: AgentSessionEntry) -> String {
    [AgentProviderStyle.of(agent.app).name, text(agent), AgentChatModel.shortPath(agent.cwd)]
      .filter { !$0.isEmpty }.joined(separator: " · ")
  }
}

/// UI zoom, shared with Barista Files.
struct ChatZoomMenu: View {
  @ObservedObject private var prefs = SidebarPreferences.shared

  var body: some View {
    Menu("UI Zoom (\(prefs.uiScalePercent)%)") {
      Button("Zoom In (⌘+)") { prefs.stepUIScale(1) }.disabled(!prefs.canZoomInUI)
      Button("Zoom Out (⌘-)") { prefs.stepUIScale(-1) }.disabled(!prefs.canZoomOutUI)
      Button("Actual Size (⌘0)") { prefs.resetUIScale() }.disabled(prefs.uiScale == SidebarPreferences.defaultUIScale)
    }
  }
}

/// Sidebar text size, shared with Barista Files' `fontSizeMenu`.
struct ChatTextSizeMenu: View {
  @ObservedObject private var prefs = SidebarPreferences.shared

  var body: some View {
    Menu("Sidebar Text Size (\(Int(prefs.fontSize)) pt)") {
      Button("Small (11 pt)") { prefs.fontSize = 11 }
      Button("Medium (13 pt)") { prefs.fontSize = 13 }
      Button("Large (15 pt)") { prefs.fontSize = 15 }
      Divider()
      Button("Increase Text Size") { prefs.stepFontSize(by: 1) }
      Button("Decrease Text Size") { prefs.stepFontSize(by: -1) }
      Button("Reset Text Size (12 pt)") { prefs.fontSize = 12 }
    }
  }
}

/// A session's actions: sidebar rows, board cards, and run rows share it.
private struct ChatSessionMenu: View {
  @ObservedObject var model: AgentChatModel
  let agent: AgentSessionEntry

  var body: some View {
    Button("Open Conversation") { model.openConversation(agent) }
    Button("Bring \(AgentProviderStyle.of(agent.app).name) Forward") { model.focus(agent) }
    Divider()
    Button("Show Folder in Barista Files") { model.showInFiles(agent.cwd) }.disabled(agent.cwd.isEmpty)
    if !agent.path.isEmpty {
      Button("Show Transcript in Barista Files") { model.showInFiles(agent.path) }
    }
    Button("Copy Folder Path") { model.copy(agent.cwd) }.disabled(agent.cwd.isEmpty)
    Button("Copy Session ID") { model.copy(agent.sessionID) }.disabled(agent.sessionID.isEmpty)
    if agent.isManaged {
      Divider()
      Button("Stop Run", role: .destructive) { Task { await model.stopRun(agent) } }
    }
    Divider()
    ChatZoomMenu()
    ChatTextSizeMenu()
  }
}

// MARK: - Sidebar

private struct AgentChatSidebar: View {
  @ObservedObject var model: AgentChatModel
  @AppStorage(AgentChatKeys.toggledSections, store: BaristaDefaults.shared) private var toggled = ""
  @State private var showAllChannels = false
  @Environment(\.chatMetrics) private var m

  /// Sections that start closed; the rest start open.
  private static let closedByDefault: Set<String> = ["Idle"]
  private static let channelLimit = 7

  var body: some View {
    List {
      if !model.configured || (!model.connected && model.snapshot == nil) {
        ChatHubOfflineRow(model: model)
      }
      let waiting = model.reviews.count + model.handoffs.count
      if !model.needsYou.isEmpty || waiting > 0 {
        Section(isExpanded: expanded("Needs you")) {
          if waiting > 0 { reviewRow(waiting) }
          ForEach(model.needsYou) { ChatSessionRow(model: model, agent: $0) }
        } header: {
          ChatSectionHeader(title: "Needs you", count: model.needsYou.count + waiting, tint: .orange)
        }
      }
      if !model.working.isEmpty {
        Section(isExpanded: expanded("Working")) {
          ForEach(model.working) { ChatSessionRow(model: model, agent: $0) }
        } header: {
          ChatSectionHeader(title: "Working", count: model.working.count, tint: .green)
        }
      }
      Section(isExpanded: expanded("Messages")) {
        let channels = model.channels
        ForEach(channels.prefix(showAllChannels ? channels.count : Self.channelLimit), id: \.id) { channel in
          ChatChannelRow(model: model, id: channel.id, title: channel.title, unread: channel.unread)
        }
        if channels.count > Self.channelLimit {
          Button(showAllChannels ? "Show Fewer" : "Show \(channels.count - Self.channelLimit) More") {
            showAllChannels.toggle()
          }
          .buttonStyle(.plain)
          .font(.system(size: m.small))
          .foregroundStyle(.secondary)
        }
      } header: {
        ChatSectionHeader(title: "Messages", count: model.unreadCount, tint: .accentColor)
      }
      if !model.threads.isEmpty {
        Section(isExpanded: expanded("Chats")) {
          ForEach(model.threads) { ChatThreadRow(model: model, thread: $0) }
        } header: {
          ChatSectionHeader(title: "Chats")
        }
      }
      if !model.idle.isEmpty {
        Section(isExpanded: expanded("Idle")) {
          ForEach(model.idle) { ChatSessionRow(model: model, agent: $0) }
        } header: {
          ChatSectionHeader(title: "Idle", count: model.idle.count)
        }
      }
    }
    .listStyle(.sidebar)
    .font(.system(size: m.row))
    .environment(\.sidebarRowSize, m.row < 12 ? .small : (m.row > 14 ? .large : .medium))
    .contextMenu {
      ChatZoomMenu()
      ChatTextSizeMenu()
    }
  }

  private func reviewRow(_ count: Int) -> some View {
    let shown = model.mode == .review
    return HStack(spacing: m.gap) {
      ChatIconTile(symbol: "checkmark.seal.fill", tint: .orange, size: m.rowAvatar)
      Text("Review queue").lineLimit(1).fontWeight(shown ? .semibold : .regular)
      Spacer(minLength: m.s(4))
      ChatCountBadge(count: count, tint: .orange, filled: true)
    }
    .padding(.vertical, m.s(2))
    .contentShape(Rectangle())
    .listRowBackground(ChatRowMark(marked: shown))
    .onTapGesture { model.mode = .review }
    .help("Approvals, docs to review, and open handoffs (⌘3)")
  }

  private func expanded(_ section: String) -> Binding<Bool> {
    let defaultOpen = !Self.closedByDefault.contains(section)
    return Binding {
      toggled.split(separator: "\n").contains(Substring(section)) ? !defaultOpen : defaultOpen
    } set: { open in
      var flipped = Set(toggled.split(separator: "\n").map(String.init))
      if open == defaultOpen { flipped.remove(section) } else { flipped.insert(section) }
      toggled = flipped.sorted().joined(separator: "\n")
    }
  }
}

private struct ChatSessionRow: View {
  @ObservedObject var model: AgentChatModel
  let agent: AgentSessionEntry
  @Environment(\.chatMetrics) private var m

  var body: some View {
    let shown = model.mode == .chat && model.selection == .session(agent.id)
    HStack(spacing: m.gap) {
      ProviderAvatar(app: agent.app, size: m.rowAvatar)
      VStack(alignment: .leading, spacing: m.s(2)) {
        Text(agent.displayTitle).lineLimit(1).fontWeight(shown ? .semibold : .regular)
        if !agent.needs.isEmpty {
          Text(agent.needs).font(.system(size: m.small)).foregroundStyle(.orange).lineLimit(1)
        }
      }
      Spacer(minLength: m.s(4))
      Text(RelativeTime.short(agent.updated))
        .font(.system(size: m.tiny).monospacedDigit())
        .foregroundStyle(.tertiary)
      if agent.status.lowercased() == "working" { StatusDot(color: .green) }
    }
    .padding(.vertical, m.s(2))
    .contentShape(Rectangle())
    .listRowBackground(ChatRowMark(marked: shown))
    .onTapGesture { model.open(.session(agent.id)) }
    .help(SessionStatus.tooltip(agent))
    .contextMenu { ChatSessionMenu(model: model, agent: agent) }
  }
}

private struct ChatChannelRow: View {
  @ObservedObject var model: AgentChatModel
  let id: String
  let title: String
  let unread: Int
  @Environment(\.chatMetrics) private var m

  var body: some View {
    let shown = model.mode == .chat && model.selection == .channel(id)
    HStack(spacing: m.gap) {
      if id == "all" {
        ChatIconTile(symbol: "bubble.left.and.bubble.right.fill", tint: .accentColor, size: m.rowAvatar)
      } else {
        ProviderAvatar(app: title, size: m.rowAvatar)
      }
      Text(title).lineLimit(1).fontWeight(unread > 0 || shown ? .semibold : .regular)
      Spacer(minLength: m.s(4))
      if unread > 0 { ChatCountBadge(count: unread, filled: true) }
    }
    .padding(.vertical, m.s(2))
    .contentShape(Rectangle())
    .listRowBackground(ChatRowMark(marked: shown))
    .onTapGesture { model.open(.channel(id)) }
    .help(id == "all" ? "Every AFS message" : "Messages from and to \(title)")
    .contextMenu {
      ChatZoomMenu()
      ChatTextSizeMenu()
    }
  }
}

private struct ChatThreadRow: View {
  @ObservedObject var model: AgentChatModel
  let thread: ChatThreadEntry
  @Environment(\.chatMetrics) private var m

  var body: some View {
    let shown = model.mode == .chat && model.selection == .chat(thread.id)
    HStack(spacing: m.gap) {
      ProviderAvatar(app: thread.provider, size: m.rowAvatar)
      Text(thread.title.isEmpty ? "Chat" : thread.title).lineLimit(1).fontWeight(shown ? .semibold : .regular)
      Spacer(minLength: m.s(4))
      Text(RelativeTime.short(thread.updatedAt))
        .font(.system(size: m.tiny).monospacedDigit())
        .foregroundStyle(.tertiary)
    }
    .padding(.vertical, m.s(2))
    .contentShape(Rectangle())
    .listRowBackground(ChatRowMark(marked: shown))
    .onTapGesture { model.open(.chat(thread.id)) }
    .help([thread.provider, thread.model].filter { !$0.isEmpty }.joined(separator: " · "))
  }
}

private struct ChatHubOfflineRow: View {
  @ObservedObject var model: AgentChatModel
  @Environment(\.chatMetrics) private var m

  var body: some View {
    HStack(spacing: m.gap) {
      Image(systemName: "bolt.horizontal.circle").foregroundStyle(.orange)
      Text("Pocket Hub offline").lineLimit(1)
      Spacer(minLength: m.s(4))
      Button("Start") { model.startHub() }.controlSize(.small)
    }
    .padding(.vertical, m.s(2))
    .help(model.configured ? (model.connectionError ?? "Waiting for 127.0.0.1:\(AgentChatConnection.port())")
          : "No token in ~/.local/state/barista/pocket_hub.token")
  }
}

// MARK: - Chat view

private struct AgentChatDetail: View {
  @ObservedObject var model: AgentChatModel

  var body: some View {
    switch model.selection {
    case .session(let id)?:
      if let agent = model.session(id) {
        SessionConversation(model: model, agent: agent)
      } else {
        ContentUnavailableView("Session ended", systemImage: "moon.zzz")
      }
    case .channel(let id)?:
      ChannelConversation(model: model, channel: id)
    case .chat?:
      ThreadConversation(model: model)
    case nil:
      ContentUnavailableView("No conversation", systemImage: "bubble.left.and.text.bubble.right")
    }
  }
}

/// The bar over a conversation or review item: who, what, status, actions.
private struct ConversationHeader<Actions: View>: View {
  var app = ""
  var symbol = ""
  var symbolTint: Color = .accentColor
  let title: String
  var status = ""
  var statusTint: Color = .secondary
  var detail = ""
  @ViewBuilder var actions: Actions
  @ObservedObject private var prefs = SidebarPreferences.shared
  @Environment(\.chatMetrics) private var m

  var body: some View {
    HStack(spacing: m.gap) {
      if !app.isEmpty {
        ProviderAvatar(app: app, size: m.s(24))
      } else if !symbol.isEmpty {
        ChatIconTile(symbol: symbol, tint: symbolTint, size: m.s(24))
      }
      Text(title)
        .font(.system(size: m.title, weight: .semibold))
        .lineLimit(1)
        .layoutPriority(1)
        .help(detail.isEmpty ? title : detail)
      if !status.isEmpty { ChatStatusPill(text: status, tint: statusTint) }
      Spacer(minLength: m.gap)
      HStack(spacing: 2) { actions }
        .buttonStyle(ChromeButtonStyle.toolbar(uiScale: prefs.uiScale))
    }
    .padding(.horizontal, m.pad)
    .frame(height: m.headerHeight)
  }
}

extension ConversationHeader where Actions == EmptyView {
  init(app: String = "", symbol: String = "", title: String, status: String = "",
       statusTint: Color = .secondary, detail: String = "") {
    self.init(app: app, symbol: symbol, title: title, status: status, statusTint: statusTint,
              detail: detail, actions: { EmptyView() })
  }
}

private struct SessionConversation: View {
  @ObservedObject var model: AgentChatModel
  let agent: AgentSessionEntry
  @State private var route: SteerRoute = .afs

  var body: some View {
    let style = AgentProviderStyle.of(agent.app)
    VStack(spacing: 0) {
      ConversationHeader(app: agent.app, title: agent.displayTitle, status: SessionStatus.text(agent),
                         statusTint: SessionStatus.tint(agent), detail: SessionStatus.tooltip(agent)) {
        Button { model.focus(agent) } label: { Image(systemName: "arrow.up.forward.app") }
          .help("Bring \(style.name) Forward")
        Button { model.showInFiles(agent.cwd) } label: { Image(systemName: "folder") }
          .disabled(agent.cwd.isEmpty)
          .help("Show Folder in Barista Files")
        if agent.isManaged {
          Button { Task { await model.stopRun(agent) } } label: { Image(systemName: "stop.circle") }
            .help("Stop Run")
        }
      }
      Divider()
      if agent.isManaged {
        LogView(text: model.runLog, loading: model.detailLoading, error: model.detailError)
      } else {
        TranscriptView(lines: model.transcript, app: agent.app, loading: model.detailLoading, error: model.detailError)
      }
      Composer(model: model, placeholder: agent.isManaged ? "Reply to this run" : "Message \(style.name)",
               routes: agent.isManaged ? [] : (model.canDirect(agent) ? SteerRoute.allCases : [.afs, .dispatch]),
               route: $route)
    }
    .onAppear { route = model.defaultRoute(for: agent) }
    .onChange(of: agent.id) { _, _ in route = model.defaultRoute(for: agent) }
  }
}

private struct ChannelConversation: View {
  @ObservedObject var model: AgentChatModel
  let channel: String
  @State private var route: SteerRoute = .afs
  @Environment(\.chatMetrics) private var m

  var body: some View {
    let list = model.channelMessages(channel)
    VStack(spacing: 0) {
      if channel == "all" {
        ConversationHeader(symbol: "bubble.left.and.bubble.right.fill", title: "All agents",
                           detail: "AFS message bus · \(list.count) messages")
      } else {
        ConversationHeader(app: channel, title: channel, detail: "AFS messages from and to \(channel)")
      }
      Divider()
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: m.s(6)) {
            ForEach(Array(list.enumerated()), id: \.element.id) { index, message in
              let mine = model.isMine(message)
              MessageBubble(
                mine: mine,
                sender: message.fromAgent,
                time: message.timestamp,
                text: message.text,
                header: index == 0 || list[index - 1].fromAgent != message.fromAgent,
                detail: [message.msgType, message.toRaw.isEmpty ? "" : "to \(message.toRaw)"]
                  .filter { !$0.isEmpty }.joined(separator: " · "),
                unread: !message.acked && !mine,
                onAck: { Task { await model.ack(message) } })
              .id(message.id)
            }
          }
          .padding(m.pad)
        }
        .onAppear { proxy.scrollTo(list.last?.id, anchor: .bottom) }
        .onChange(of: list.count) { _, _ in withAnimation { proxy.scrollTo(list.last?.id, anchor: .bottom) } }
      }
      Composer(model: model, placeholder: channel == "all" ? "Message all agents" : "Message \(channel)",
               routes: [], route: $route)
    }
  }
}

private struct ThreadConversation: View {
  @ObservedObject var model: AgentChatModel
  @State private var route: SteerRoute = .afs
  @Environment(\.chatMetrics) private var m

  var body: some View {
    let thread = model.thread
    let turns = thread?.messages ?? []
    VStack(spacing: 0) {
      ConversationHeader(app: thread?.provider ?? "local", title: thread?.title ?? "Chat",
                         status: thread?.status.capitalized ?? "",
                         detail: [thread?.provider ?? "", thread?.model ?? ""].filter { !$0.isEmpty }
                           .joined(separator: " · "))
      Divider()
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: m.s(6)) {
            ForEach(Array(turns.enumerated()), id: \.element.id) { index, turn in
              MessageBubble(
                mine: turn.role == "user",
                sender: turn.role == "user" ? "You" : (turn.model.isEmpty ? (thread?.provider ?? "Assistant") : turn.model),
                time: turn.timestamp,
                text: turn.text,
                app: thread?.provider ?? "",
                header: index == 0 || turns[index - 1].role != turn.role)
              .id(turn.id)
            }
            if model.detailLoading { ProgressView().frame(maxWidth: .infinity) }
          }
          .padding(m.pad)
        }
        .onChange(of: turns.count) { _, _ in
          withAnimation { proxy.scrollTo(turns.last?.id, anchor: .bottom) }
        }
      }
      Composer(model: model, placeholder: "Message \(thread?.provider ?? "the model")", routes: [], route: $route)
    }
  }
}

// MARK: - Transcript

/// A transcript line split into prose and the tool calls it mentions.
struct TranscriptChunk: Identifiable, Equatable {
  enum Kind: Equatable { case user, assistant, note, tools([String]) }
  let id: String
  let kind: Kind
  let text: String
  let time: String

  /// Folds `[tool: X]` markers into tool rows and merges neighbouring tool rows.
  static func chunks(_ lines: [SessionTranscriptLine]) -> [TranscriptChunk] {
    var out: [TranscriptChunk] = []
    func appendTools(_ tools: [String], id: String, time: String) {
      if case .tools(let previous)? = out.last?.kind {
        let last = out.removeLast()
        out.append(TranscriptChunk(id: last.id, kind: .tools(previous + tools), text: "", time: time))
      } else {
        out.append(TranscriptChunk(id: id, kind: .tools(tools), text: "", time: time))
      }
    }
    for line in lines {
      let role = line.role.lowercased()
      if role == "tool" || role == "system" {
        let body = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if role == "tool", body.hasPrefix("Tools:") {
          let names = body.dropFirst(6).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
          appendTools(names.isEmpty ? ["tool"] : names, id: line.id, time: line.time)
        } else if !body.isEmpty {
          out.append(TranscriptChunk(id: line.id, kind: .note, text: body, time: line.time))
        }
        continue
      }
      var prose: [String] = []
      var tools: [String] = []
      for raw in line.text.components(separatedBy: "\n") {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("[tool:"), trimmed.hasSuffix("]") {
          tools.append(String(trimmed.dropFirst(6).dropLast()).trimmingCharacters(in: .whitespaces))
        } else {
          prose.append(raw)
        }
      }
      let text = prose.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
      if !text.isEmpty {
        let kind: Kind = isHarnessNote(text) ? .note : (role == "user" ? .user : .assistant)
        // Claude writes one transcript line per content block, repeating the text; show it once.
        let repeated = out.last(where: { if case .tools = $0.kind { return false } else { return true } })
          .map { $0.kind == kind && $0.text == text } ?? false
        if !repeated {
          out.append(TranscriptChunk(id: line.id + "-t", kind: kind, text: text, time: line.time))
        }
      }
      if !tools.isEmpty { appendTools(tools, id: line.id + "-x", time: line.time) }
    }
    return out
  }

  /// Text a harness adds to the user's turn (tool notices, reminders), not typed by the user.
  static func isHarnessNote(_ text: String) -> Bool {
    let known = ["Tool loaded.", "[Request interrupted by user]", "[Request interrupted by user for tool use]"]
    if known.contains(text) { return true }
    return text.hasPrefix("<") || text.hasPrefix("Caveat:") || text.hasPrefix("# Environment update")
      || text.contains("<system-reminder>")
  }

  /// The chunks to draw. Notes show only when asked for; a speaker's name
  /// shows once per run of their messages, with tool rows inside the run.
  static func rows(_ chunks: [TranscriptChunk], notes: Bool) -> [TranscriptRow] {
    var out: [TranscriptRow] = []
    var speaker: Kind?
    for chunk in chunks {
      switch chunk.kind {
      case .note:
        if notes { out.append(TranscriptRow(chunk: chunk, header: false)) }
      case .tools:
        out.append(TranscriptRow(chunk: chunk, header: false))
      case .user, .assistant:
        out.append(TranscriptRow(chunk: chunk, header: chunk.kind != speaker))
        speaker = chunk.kind
      }
    }
    return out
  }
}

struct TranscriptRow: Identifiable, Equatable {
  let chunk: TranscriptChunk
  let header: Bool
  var id: String { chunk.id }
}

private struct TranscriptView: View {
  let lines: [SessionTranscriptLine]
  let app: String
  let loading: Bool
  let error: String?
  @AppStorage(AgentChatKeys.showNotes, store: BaristaDefaults.shared) private var showNotes = false
  @Environment(\.chatMetrics) private var m

  var body: some View {
    let rows = TranscriptChunk.rows(TranscriptChunk.chunks(lines), notes: showNotes)
    let name = AgentProviderStyle.of(app).name
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: m.s(6)) {
          if let error {
            Label(error, systemImage: "exclamationmark.triangle")
              .font(.system(size: m.text))
              .foregroundStyle(.orange)
          } else if rows.isEmpty {
            Text(loading ? "Loading…" : "No messages yet")
              .font(.system(size: m.text))
              .foregroundStyle(.secondary)
              .frame(maxWidth: .infinity)
              .padding(.top, m.s(40))
          }
          ForEach(rows) { row in
            switch row.chunk.kind {
            case .tools(let names):
              ToolRow(names: names)
            case .note:
              Text(row.chunk.text.count > 160 ? String(row.chunk.text.prefix(160)) + "…" : row.chunk.text)
                .font(.system(size: m.tiny))
                .foregroundStyle(.tertiary)
                .lineLimit(2)
                .frame(maxWidth: .infinity)
            case .user:
              MessageBubble(mine: true, sender: "You", time: row.chunk.time, text: row.chunk.text, header: row.header)
            case .assistant:
              MessageBubble(mine: false, sender: name, time: row.chunk.time, text: row.chunk.text,
                            app: app, header: row.header)
            }
          }
          Color.clear.frame(height: 1).id("bottom")
        }
        .padding(m.pad)
      }
      .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
      .onChange(of: rows.count) { _, _ in withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
    }
  }
}

private struct LogView: View {
  let text: String
  let loading: Bool
  let error: String?
  @Environment(\.chatMetrics) private var m

  var body: some View {
    ScrollView {
      Text(error ?? (text.isEmpty ? (loading ? "Loading run output…" : "No output yet") : text))
        .font(.system(size: m.small, design: .monospaced))
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(m.pad)
    }
    .defaultScrollAnchor(.bottom)
  }
}

private struct ToolRow: View {
  let names: [String]
  @State private var open = false
  @Environment(\.chatMetrics) private var m

  var body: some View {
    VStack(alignment: .leading, spacing: m.s(4)) {
      Button { open.toggle() } label: {
        HStack(spacing: m.s(5)) {
          Image(systemName: "wrench.and.screwdriver")
          Text(Self.summary(names)).lineLimit(1)
          Image(systemName: open ? "chevron.up" : "chevron.down")
            .font(.system(size: m.s(8), weight: .semibold))
        }
        .font(.system(size: m.small))
        .foregroundStyle(.secondary)
        .padding(.horizontal, m.s(10))
        .padding(.vertical, m.s(4))
        .background(Capsule().fill(Color.primary.opacity(0.05)))
        .contentShape(Capsule())
      }
      .buttonStyle(.plain)
      .help("\(names.count) tool call\(names.count == 1 ? "" : "s")")
      if open {
        Text(names.joined(separator: " → "))
          .font(.system(size: m.small, design: .monospaced))
          .foregroundStyle(.secondary)
          .textSelection(.enabled)
          .padding(.leading, m.s(12))
      }
    }
    .padding(.leading, m.avatar + m.gap)
  }

  /// "Read, Bash ×2 +3": the first four tools by first use, repeats counted.
  static func summary(_ names: [String]) -> String {
    var counts: [(String, Int)] = []
    for name in names {
      if let index = counts.firstIndex(where: { $0.0 == name }) { counts[index].1 += 1 } else { counts.append((name, 1)) }
    }
    let parts = counts.prefix(4).map { $0.1 > 1 ? "\($0.0) ×\($0.1)" : $0.0 }
    let more = counts.count > 4 ? " +\(counts.count - 4)" : ""
    return parts.joined(separator: ", ") + more
  }
}

private struct MessageBubble: View {
  let mine: Bool
  let sender: String
  let time: String
  let text: String
  var app = ""
  var header = true
  var detail = ""
  var unread = false
  var onAck: (() -> Void)?
  @ObservedObject private var prefs = SidebarPreferences.shared
  @Environment(\.chatMetrics) private var m

  var body: some View {
    HStack(alignment: .top, spacing: m.gap) {
      if mine {
        Spacer(minLength: m.s(80))
      } else if header {
        ProviderAvatar(app: app.isEmpty ? sender : app, size: m.avatar)
      } else {
        Color.clear.frame(width: m.avatar, height: 1)
      }
      VStack(alignment: mine ? .trailing : .leading, spacing: m.s(3)) {
        if header && !mine { nameLine }
        Text(Self.markdown(text))
          .font(.system(size: m.text))
          .lineSpacing(m.s(2))
          .textSelection(.enabled)
          .padding(.horizontal, m.s(12))
          .padding(.vertical, m.s(8))
          .background(
            RoundedRectangle(cornerRadius: m.s(14), style: .continuous)
              .fill(mine ? Color.accentColor.opacity(0.85) : Color.primary.opacity(0.06)))
          .foregroundStyle(mine ? Color.white : Color.primary)
          .help([RelativeTime.full(time), detail].filter { !$0.isEmpty }.joined(separator: " · "))
      }
      if !mine { Spacer(minLength: m.s(80)) }
    }
    .padding(.top, header ? m.s(6) : 0)
    .contextMenu {
      Button("Copy Text") {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
      }
      if unread, let onAck { Button("Mark Done", action: onAck) }
    }
  }

  private var nameLine: some View {
    HStack(spacing: m.s(6)) {
      Text(sender).font(.system(size: m.small, weight: .semibold))
      Text(RelativeTime.short(time)).font(.system(size: m.tiny)).foregroundStyle(.tertiary)
      if unread {
        Circle().fill(Color.accentColor).frame(width: m.s(6), height: m.s(6))
        if let onAck {
          Button(action: onAck) { Image(systemName: "checkmark") }
            .buttonStyle(ChromeButtonStyle.small(uiScale: prefs.uiScale))
            .help("Mark Done")
        }
      }
    }
  }

  static func markdown(_ text: String) -> AttributedString {
    let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
  }
}

// MARK: - Composer

private struct Composer: View {
  @ObservedObject var model: AgentChatModel
  let placeholder: String
  let routes: [SteerRoute]
  @Binding var route: SteerRoute
  @State private var text = ""
  @FocusState private var focused: Bool
  @ObservedObject private var prefs = SidebarPreferences.shared
  @Environment(\.chatMetrics) private var m

  var body: some View {
    VStack(spacing: 0) {
      Divider()
      HStack(alignment: .center, spacing: m.gap) {
        if routes.count > 1 { routeMenu }
        TextField(placeholder, text: $text, axis: .vertical)
          .textFieldStyle(.plain)
          .font(.system(size: m.text))
          .lineLimit(1...8)
          .focused($focused)
          .onSubmit(send)
          .padding(.horizontal, m.s(12))
          .padding(.vertical, m.s(8))
          .background(RoundedRectangle(cornerRadius: m.s(10), style: .continuous).fill(Color.primary.opacity(0.05)))
          .overlay(RoundedRectangle(cornerRadius: m.s(10), style: .continuous)
            .strokeBorder(focused ? Color.accentColor.opacity(0.6) : Color.primary.opacity(0.08)))
        Button(action: send) {
          Image(systemName: model.sending ? "ellipsis" : "arrow.up")
            .font(.system(size: m.s(13), weight: .bold))
            .foregroundStyle(.white)
            .frame(width: m.s(30), height: m.s(30))
            .background(Circle().fill(canSend ? Color.accentColor : Color.secondary.opacity(0.35)))
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!canSend)
        .keyboardShortcut(.return, modifiers: .command)
        .help("Send (Return); ⌥Return adds a line")
      }
      .padding(.horizontal, m.pad)
      .padding(.vertical, m.s(10))
    }
  }

  private var routeMenu: some View {
    let style = ChromeButtonStyle.toolbar(uiScale: prefs.uiScale)
    return Menu {
      Picker("Send Through", selection: $route) {
        ForEach(routes) { Label($0.label, systemImage: $0.symbol).tag($0) }
      }
      .pickerStyle(.inline)
    } label: {
      ScaledSymbol.image(route.symbol, pointSize: style.symbol, weight: .medium)
        .foregroundStyle(.secondary)
        .frame(width: style.size.width, height: m.s(30))
        .contentShape(Rectangle())
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .fixedSize()
    .help("\(route.label): \(route.help)")
  }

  private var canSend: Bool {
    !model.sending && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && model.selection != nil
  }

  private func send() {
    guard canSend else { return }
    let outgoing = text
    text = ""
    Task {
      if !(await model.send(outgoing, route: route)) { text = outgoing }
    }
  }
}

// MARK: - Inspector

private struct AgentChatInspector: View {
  @ObservedObject var model: AgentChatModel
  @Environment(\.chatMetrics) private var m

  var body: some View {
    ScrollView {
      if case .session(let id)? = model.selection, let agent = model.session(id) {
        VStack(alignment: .leading, spacing: m.s(18)) {
          InspectorSection(title: "Session") {
            ChatInfoRow(label: "Provider", value: AgentProviderStyle.of(agent.app).name)
            ChatInfoRow(label: "Status", value: SessionStatus.text(agent))
            if !agent.needs.isEmpty { ChatInfoRow(label: "Needs", value: agent.needs) }
            ChatInfoRow(label: "Updated", value: RelativeTime.full(agent.updated ?? ""))
            if !agent.cwd.isEmpty {
              ChatInfoRow(label: "Folder", value: AgentChatModel.shortPath(agent.cwd), mono: true) {
                model.showInFiles(agent.cwd)
              }
            }
            if !agent.sessionID.isEmpty {
              ChatInfoRow(label: "Session", value: agent.sessionID, mono: true) { model.copy(agent.sessionID) }
            }
          }
          if let run = model.run(agent.runID) {
            InspectorSection(title: "Run") {
              ChatInfoRow(label: "Run", value: run.runID, mono: true) { model.copy(run.runID) }
              if !run.model.isEmpty { ChatInfoRow(label: "Model", value: run.model) }
              if !run.mode.isEmpty { ChatInfoRow(label: "Mode", value: run.mode) }
              ChatInfoRow(label: "Started", value: RelativeTime.full(run.startedAt))
              if let code = run.exitCode { ChatInfoRow(label: "Exit", value: "\(code)") }
              if let usage = run.usage {
                ChatInfoRow(label: "Tokens", value: "\(ChatTokenCount.short(Double(usage.promptTokenCount))) in · "
                            + "\(ChatTokenCount.short(Double(usage.candidatesTokenCount))) out")
              }
              if !run.logPath.isEmpty {
                ChatInfoRow(label: "Log", value: AgentChatModel.shortPath(run.logPath), mono: true) {
                  model.showInFiles(run.logPath)
                }
              }
            }
          }
        }
        .padding(m.pad)
      }
    }
  }
}

private struct InspectorSection<Content: View>: View {
  let title: String
  @ViewBuilder var content: Content
  @Environment(\.chatMetrics) private var m

  var body: some View {
    VStack(alignment: .leading, spacing: m.s(7)) {
      Text(title)
        .font(.system(size: m.header, weight: .semibold))
        .foregroundStyle(.secondary)
        .textCase(.uppercase)
      content
    }
  }
}

private struct ChatInfoRow: View {
  let label: String
  let value: String
  var mono = false
  var action: (() -> Void)?
  @Environment(\.chatMetrics) private var m

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: m.gap) {
      Text(label)
        .font(.system(size: m.small))
        .foregroundStyle(.secondary)
        .frame(width: m.s(62), alignment: .leading)
      if let action {
        Button(action: action) { valueText.foregroundStyle(Color.accentColor) }
          .buttonStyle(.plain)
          .help(label == "Folder" || label == "Log" ? "Show in Barista Files" : "Copy")
      } else {
        valueText.textSelection(.enabled)
      }
    }
  }

  private var valueText: some View {
    Text(value)
      .font(mono ? .system(size: m.small, design: .monospaced) : .system(size: m.small))
      .lineLimit(2)
      .truncationMode(.middle)
  }
}

// MARK: - Board

private struct AgentBoardView: View {
  @ObservedObject var model: AgentChatModel
  @ObservedObject private var prefs = SidebarPreferences.shared
  @AppStorage(AgentChatKeys.boardGrouping, store: BaristaDefaults.shared) private var grouping = BoardGrouping.status.rawValue
  @Environment(\.chatMetrics) private var m

  var body: some View {
    let group = BoardGrouping(rawValue: grouping) ?? .status
    let columns = model.boardColumns(group)
    VStack(spacing: 0) {
      HStack(spacing: m.s(3)) {
        ForEach(BoardGrouping.allCases) { option in
          ViewBarPillButton(title: option.title, active: group == option, uiScale: prefs.uiScale,
                            help: "Group by \(option.title)") { grouping = option.rawValue }
        }
        Spacer()
      }
      .padding(.horizontal, m.pad)
      .frame(height: m.barHeight)
      Divider()
      if columns.allSatisfy({ $0.items.isEmpty }) {
        ContentUnavailableView("No sessions", systemImage: "rectangle.split.3x1")
      } else {
        ScrollView(.horizontal) {
          HStack(alignment: .top, spacing: m.s(12)) {
            ForEach(columns) { BoardColumnView(model: model, column: $0) }
          }
          .padding(m.pad)
          .frame(maxHeight: .infinity, alignment: .top)
        }
      }
    }
  }
}

private struct BoardColumnView: View {
  @ObservedObject var model: AgentChatModel
  let column: BoardColumn
  @Environment(\.chatMetrics) private var m

  var body: some View {
    VStack(alignment: .leading, spacing: m.s(8)) {
      HStack(spacing: m.s(6)) {
        if column.app.isEmpty {
          StatusDot(color: column.tint)
        } else {
          ProviderAvatar(app: column.app, size: m.s(16))
        }
        Text(column.title)
          .font(.system(size: m.small, weight: .semibold))
          .lineLimit(1)
        ChatCountBadge(count: column.items.count, tint: column.tint)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, m.s(4))
      ScrollView {
        LazyVStack(spacing: m.s(8)) {
          ForEach(column.items) { BoardCard(model: model, agent: $0) }
        }
        .padding(.bottom, m.s(8))
      }
    }
    .padding(m.s(10))
    // An empty column keeps its header and gives its width to the others.
    .frame(width: column.items.isEmpty ? m.s(150) : m.s(240))
    .frame(maxHeight: .infinity, alignment: .top)
    .background(RoundedRectangle(cornerRadius: m.s(10), style: .continuous).fill(Color.primary.opacity(0.035)))
  }
}

private struct BoardCard: View {
  @ObservedObject var model: AgentChatModel
  let agent: AgentSessionEntry
  @ObservedObject private var prefs = SidebarPreferences.shared
  @State private var hovering = false
  @Environment(\.chatMetrics) private var m

  var body: some View {
    let theme = prefs.resolvedTheme
    Button { model.openConversation(agent) } label: {
      VStack(alignment: .leading, spacing: m.s(6)) {
        HStack(alignment: .top, spacing: m.gap) {
          ProviderAvatar(app: agent.app, size: m.s(20))
          Text(agent.displayTitle)
            .font(.system(size: m.text, weight: .medium))
            .lineLimit(2)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        if !agent.needs.isEmpty {
          Text(agent.needs).font(.system(size: m.small)).foregroundStyle(.orange).lineLimit(2)
        }
        HStack(spacing: m.s(6)) {
          if !agent.folderName.isEmpty {
            Label(agent.folderName, systemImage: "folder").lineLimit(1)
          }
          Spacer(minLength: m.s(4))
          Text(RelativeTime.short(agent.updated)).monospacedDigit()
          if agent.status.lowercased() == "working" { StatusDot(color: .green) }
        }
        .font(.system(size: m.tiny))
        .foregroundStyle(.secondary)
      }
      .padding(m.s(10))
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(RoundedRectangle(cornerRadius: m.s(8), style: .continuous).fill(theme.elevatedSurface))
      .overlay(RoundedRectangle(cornerRadius: m.s(8), style: .continuous)
        .strokeBorder(hovering ? theme.accent.opacity(0.6) : Color.primary.opacity(0.08)))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovering = $0 }
    .help(SessionStatus.tooltip(agent))
    .contextMenu { ChatSessionMenu(model: model, agent: agent) }
  }
}

// MARK: - Review

private struct AgentReviewView: View {
  @ObservedObject var model: AgentChatModel
  @AppStorage(AgentChatKeys.reviewListWidth, store: BaristaDefaults.shared) private var listWidth = 300.0
  @Environment(\.chatMetrics) private var m

  var body: some View {
    if model.reviews.isEmpty && model.handoffs.isEmpty {
      ContentUnavailableView("Nothing to review", systemImage: "checkmark.seal")
    } else {
      GeometryReader { geometry in
        HStack(spacing: 0) {
          list.frame(width: min(listWidth, geometry.size.width * 0.5))
          PaneHandle(width: $listWidth, range: 220...480, direction: 1)
          detail.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
      .onAppear(perform: pickFirst)
      .onChange(of: model.reviews.count + model.handoffs.count) { _, _ in pickFirst() }
    }
  }

  private var list: some View {
    List {
      if !model.reviews.isEmpty {
        Section {
          ForEach(model.reviews) { review in
            ReviewListRow(model: model, key: "review:\(review.id)", title: review.title,
                          symbol: review.isApproval ? "checkmark.shield.fill" : "doc.text.magnifyingglass",
                          tint: review.isApproval ? .orange : .blue, time: review.time, help: review.reason)
          }
        } header: {
          ChatSectionHeader(title: "To review", count: model.reviews.count, tint: .orange)
        }
      }
      if !model.handoffs.isEmpty {
        Section {
          ForEach(model.handoffs) { handoff in
            ReviewListRow(model: model, key: "handoff:\(handoff.id)", title: handoff.title,
                          symbol: "tray.full.fill", tint: .purple, time: handoff.time,
                          help: [handoff.from, handoff.project].filter { !$0.isEmpty }.joined(separator: " · "))
          }
        } header: {
          ChatSectionHeader(title: "Handoffs", count: model.handoffs.count, tint: .purple)
        }
      }
    }
    .listStyle(.sidebar)
    .font(.system(size: m.row))
  }

  @ViewBuilder private var detail: some View {
    let key = model.reviewSelection ?? ""
    if key.hasPrefix("review:"), let review = model.reviews.first(where: { "review:\($0.id)" == key }) {
      ReviewDetail(model: model, review: review)
    } else if key.hasPrefix("handoff:"), let handoff = model.handoffs.first(where: { "handoff:\($0.id)" == key }) {
      HandoffDetail(model: model, handoff: handoff)
    } else {
      ContentUnavailableView("Nothing selected", systemImage: "checkmark.seal")
    }
  }

  private func pickFirst() {
    let keys = model.reviews.map { "review:\($0.id)" } + model.handoffs.map { "handoff:\($0.id)" }
    if let current = model.reviewSelection, keys.contains(current) { return }
    model.reviewSelection = keys.first
  }
}

private struct ReviewListRow: View {
  @ObservedObject var model: AgentChatModel
  let key: String
  let title: String
  let symbol: String
  let tint: Color
  let time: String
  let help: String
  @Environment(\.chatMetrics) private var m

  var body: some View {
    let shown = model.reviewSelection == key
    HStack(spacing: m.gap) {
      ChatIconTile(symbol: symbol, tint: tint, size: m.rowAvatar)
      Text(title.isEmpty ? "Untitled" : title).lineLimit(1).fontWeight(shown ? .semibold : .regular)
      Spacer(minLength: m.s(4))
      Text(RelativeTime.short(time))
        .font(.system(size: m.tiny).monospacedDigit())
        .foregroundStyle(.tertiary)
    }
    .padding(.vertical, m.s(2))
    .contentShape(Rectangle())
    .listRowBackground(ChatRowMark(marked: shown))
    .onTapGesture { model.reviewSelection = key }
    .help(help)
  }
}

/// The path actions every review item has.
private struct PathActions: View {
  @ObservedObject var model: AgentChatModel
  let path: String
  var note: String?

  var body: some View {
    if !path.isEmpty {
      Button { model.showInFiles(path, note: note) } label: { Image(systemName: "folder") }
        .help("Show in Barista Files")
      Button { NSWorkspace.shared.open(URL(fileURLWithPath: (path as NSString).expandingTildeInPath)) } label: {
        Image(systemName: "arrow.up.forward.square")
      }
      .help("Open")
      Button { model.copy(path) } label: { Image(systemName: "doc.on.doc") }
        .help("Copy Path")
    }
  }
}

private struct ReviewDetail: View {
  @ObservedObject var model: AgentChatModel
  let review: ReviewEntry
  @Environment(\.chatMetrics) private var m

  var body: some View {
    VStack(spacing: 0) {
      ConversationHeader(symbol: review.isApproval ? "checkmark.shield.fill" : "doc.text.magnifyingglass",
                         symbolTint: review.isApproval ? .orange : .blue,
                         title: review.title, status: review.isApproval ? "Approval" : "Review",
                         statusTint: .orange, detail: review.reason) {
        PathActions(model: model, path: review.path, note: review.reason)
      }
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: m.s(14)) {
          if !review.reason.isEmpty {
            Text(review.reason).font(.system(size: m.text)).textSelection(.enabled)
          }
          VStack(alignment: .leading, spacing: m.s(5)) {
            if !review.project.isEmpty { ChatInfoRow(label: "Project", value: review.project) }
            if !review.path.isEmpty { ChatInfoRow(label: "Path", value: AgentChatModel.shortPath(review.path), mono: true) }
            ChatInfoRow(label: "Asked", value: RelativeTime.full(review.time))
          }
          if review.isApproval {
            HStack(spacing: m.gap) {
              Button("Approve") { Task { await model.decide(review, approve: true) } }
                .buttonStyle(.borderedProminent)
              Button("Reject") { Task { await model.decide(review, approve: false) } }
            }
            .controlSize(m.scale >= 1.2 ? .large : .regular)
          }
          if !review.path.isEmpty { FilePreview(path: review.path) }
        }
        .padding(m.pad)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }
}

private struct HandoffDetail: View {
  @ObservedObject var model: AgentChatModel
  let handoff: HandoffEntry
  @Environment(\.chatMetrics) private var m

  var body: some View {
    VStack(spacing: 0) {
      ConversationHeader(symbol: "tray.full.fill", symbolTint: .purple, title: handoff.title,
                         status: handoff.status.capitalized, statusTint: .purple, detail: handoff.path) {
        PathActions(model: model, path: handoff.path, note: "Handoff from \(handoff.from)")
      }
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: m.s(14)) {
          VStack(alignment: .leading, spacing: m.s(5)) {
            if !handoff.from.isEmpty { ChatInfoRow(label: "From", value: handoff.from) }
            if !handoff.project.isEmpty { ChatInfoRow(label: "Project", value: handoff.project) }
            if !handoff.path.isEmpty { ChatInfoRow(label: "Path", value: AgentChatModel.shortPath(handoff.path), mono: true) }
            ChatInfoRow(label: "Written", value: RelativeTime.full(handoff.time))
          }
          if !handoff.path.isEmpty { FilePreview(path: handoff.path) }
        }
        .padding(m.pad)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }
}

/// The first part of a text file, read off the main thread.
private struct FilePreview: View {
  let path: String
  @State private var text: String?
  @Environment(\.chatMetrics) private var m

  static let limit = 60_000

  var body: some View {
    Group {
      if let text {
        Text(text)
          .font(.system(size: m.small, design: .monospaced))
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(m.s(12))
          .background(RoundedRectangle(cornerRadius: m.s(8), style: .continuous).fill(Color.primary.opacity(0.04)))
      }
    }
    .task(id: path) { text = await Self.load(path) }
  }

  static func load(_ path: String) async -> String? {
    let limit = Self.limit
    return await Task.detached(priority: .userInitiated) { () -> String? in
      let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
      var isFolder: ObjCBool = false
      guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), !isFolder.boolValue,
            let handle = try? FileHandle(forReadingFrom: url) else { return nil }
      defer { try? handle.close() }
      guard let data = try? handle.read(upToCount: limit * 2), let text = String(data: data, encoding: .utf8) else {
        return nil
      }
      return text.count > limit ? String(text.prefix(limit)) + "\n…" : text
    }.value
  }
}

// MARK: - Fleet

private struct AgentFleetView: View {
  @ObservedObject var model: AgentChatModel
  @Environment(\.chatMetrics) private var m

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: m.s(18)) {
        totals
        if let quota = model.tokenReport?.codexQuota { quotaRow(quota) }
        ChatSectionHeader(title: "Providers")
        LazyVGrid(columns: [GridItem(.adaptive(minimum: m.s(240)), spacing: m.s(12))], spacing: m.s(12)) {
          ForEach(providerKeys, id: \.self) { ProviderCard(model: model, key: $0) }
        }
        if !model.runs.isEmpty {
          ChatSectionHeader(title: "Runs", count: model.runs.count)
          VStack(spacing: 0) {
            ForEach(model.runs) { run in
              RunRow(model: model, run: run)
              if run.id != model.runs.last?.id { Divider() }
            }
          }
          .background(RoundedRectangle(cornerRadius: m.s(10), style: .continuous).fill(Color.primary.opacity(0.035)))
        }
        if let backends = model.snapshot?.report.providers, !backends.isEmpty {
          ChatSectionHeader(title: "Backends")
          LazyVGrid(columns: [GridItem(.adaptive(minimum: m.s(200)), spacing: m.s(8))], alignment: .leading,
                    spacing: m.s(6)) {
            ForEach(backends) { backend in
              HStack(spacing: m.s(6)) {
                StatusDot(color: backend.available ? .green : .secondary)
                Text(backend.displayTitle).lineLimit(1)
                Spacer(minLength: m.s(4))
                if !backend.models.isEmpty {
                  Text("\(backend.models.count)").monospacedDigit().foregroundStyle(.secondary)
                }
              }
              .font(.system(size: m.small))
              .help([backend.detail, backend.models.prefix(8).joined(separator: ", ")]
                .filter { !$0.isEmpty }.joined(separator: "\n"))
            }
          }
        }
      }
      .padding(m.pad)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  /// Providers with sessions or token use, busiest first.
  private var providerKeys: [String] {
    var counts: [String: Int] = [:]
    for agent in model.sessions { counts[AgentProviderStyle.of(agent.app).key, default: 0] += 1 }
    for row in model.tokenReport?.byApp ?? [] where row.week.total > 0 {
      counts[AgentProviderStyle.of(row.app).key, default: 0] += 0
    }
    counts.removeValue(forKey: "you")
    return counts.keys.sorted { (counts[$0] ?? 0, $1) > (counts[$1] ?? 0, $0) }
  }

  private var totals: some View {
    let tokens = model.tokenReport
    return LazyVGrid(columns: [GridItem(.adaptive(minimum: m.s(112)), spacing: m.s(10))], alignment: .leading,
                     spacing: m.s(10)) {
      StatTile(value: "\(model.sessions.count)", label: "Sessions")
      StatTile(value: "\(model.needsYou.count)", label: "Need you", tint: model.needsYou.isEmpty ? .primary : .orange)
      StatTile(value: "\(model.working.count)", label: "Working", tint: model.working.isEmpty ? .primary : .green)
      if let tokens {
        StatTile(value: ChatTokenCount.short(tokens.today.total), label: "Tokens today")
        StatTile(value: ChatTokenCount.short(tokens.week.total), label: "This week")
      }
    }
  }

  private func quotaRow(_ quota: CodexQuotaEntry) -> some View {
    HStack(spacing: m.s(18)) {
      ForEach(quota.activeWindows()) { window in
        QuotaBar(title: "Codex \(window.duration)", used: 100 - window.remaining)
      }
      Spacer(minLength: 0)
    }
  }
}

private struct StatTile: View {
  let value: String
  let label: String
  var tint: Color = .primary
  @Environment(\.chatMetrics) private var m

  var body: some View {
    VStack(alignment: .leading, spacing: m.s(2)) {
      Text(value)
        .font(.system(size: m.s(20), weight: .semibold).monospacedDigit())
        .foregroundStyle(tint)
      Text(label).font(.system(size: m.small)).foregroundStyle(.secondary)
    }
    .lineLimit(1)
    .padding(m.s(12))
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: m.s(10), style: .continuous).fill(Color.primary.opacity(0.035)))
  }
}

private struct QuotaBar: View {
  let title: String
  let used: Double
  @Environment(\.chatMetrics) private var m

  var body: some View {
    HStack(spacing: m.gap) {
      Text(title).foregroundStyle(.secondary)
      ProgressView(value: min(max(used, 0), 100), total: 100)
        .tint(used > 85 ? .orange : .accentColor)
        .frame(width: m.s(120))
      Text("\(Int(used.rounded()))% used").monospacedDigit()
    }
    .font(.system(size: m.small))
    .help("\(title): \(Int(used.rounded()))% used")
  }
}

private struct ProviderCard: View {
  @ObservedObject var model: AgentChatModel
  let key: String
  @State private var hovering = false
  @Environment(\.chatMetrics) private var m

  var body: some View {
    let style = AgentProviderStyle.of(key)
    let list = model.sessions.filter { AgentProviderStyle.of($0.app).key == key }
    let needs = list.filter(AgentChatModel.needsAttention).count
    let working = list.filter { !AgentChatModel.needsAttention($0) && $0.status.lowercased() == "working" }.count
    let tokens = model.tokens(for: key)
    VStack(alignment: .leading, spacing: m.s(10)) {
      HStack(spacing: m.gap) {
        ProviderAvatar(app: key, size: m.s(28))
        Text(style.name).font(.system(size: m.title, weight: .semibold)).lineLimit(1)
        Spacer(minLength: m.s(4))
        Text("\(list.count)")
          .font(.system(size: m.title, weight: .semibold).monospacedDigit())
          .foregroundStyle(.secondary)
          .help("\(list.count) sessions")
      }
      HStack(spacing: m.s(6)) {
        ChatChip(symbol: "exclamationmark.circle.fill", value: needs, tint: .orange, help: "Need you")
        ChatChip(symbol: "circle.fill", value: working, tint: .green, help: "Working")
        ChatChip(symbol: "moon.zzz.fill", value: list.count - needs - working, tint: .secondary, help: "Idle")
        Spacer(minLength: m.s(4))
        if tokens.week > 0 {
          Text("\(ChatTokenCount.short(tokens.today)) · \(ChatTokenCount.short(tokens.week))")
            .font(.system(size: m.small).monospacedDigit())
            .foregroundStyle(.secondary)
            .help("Tokens today · this week")
        }
      }
    }
    .padding(m.s(12))
    .background(RoundedRectangle(cornerRadius: m.s(10), style: .continuous).fill(Color.primary.opacity(0.035)))
    .overlay(RoundedRectangle(cornerRadius: m.s(10), style: .continuous)
      .strokeBorder(hovering ? Color.accentColor.opacity(0.5) : Color.clear))
    .contentShape(Rectangle())
    .onHover { hovering = $0 }
    .onTapGesture {
      model.providerFilter = key
      model.mode = .board
    }
    .help("Show \(style.name) on the Board")
    .contextMenu {
      Button("Show on Board") {
        model.providerFilter = key
        model.mode = .board
      }
      Button("Filter Lists to \(style.name)") { model.providerFilter = key }
      if !model.providerFilter.isEmpty { Button("Show All Providers") { model.providerFilter = "" } }
    }
  }
}

private struct ChatChip: View {
  let symbol: String
  let value: Int
  let tint: Color
  let help: String
  @Environment(\.chatMetrics) private var m

  var body: some View {
    HStack(spacing: m.s(3)) {
      Image(systemName: symbol).font(.system(size: m.s(8)))
      Text("\(value)").monospacedDigit()
    }
    .font(.system(size: m.small, weight: .medium))
    .foregroundStyle(tint)
    .padding(.horizontal, m.s(7))
    .padding(.vertical, m.s(3))
    .background(Capsule().fill(tint.opacity(0.12)))
    .fixedSize()
    .help(help)
  }
}

private struct RunRow: View {
  @ObservedObject var model: AgentChatModel
  let run: ManagedRunEntry
  @ObservedObject private var prefs = SidebarPreferences.shared
  @Environment(\.chatMetrics) private var m

  var body: some View {
    let session = model.sessions.first { $0.runID == run.runID }
    let status = run.status.lowercased()
    HStack(spacing: m.gap) {
      ProviderAvatar(app: run.provider.isEmpty ? run.app : run.provider, size: m.s(20))
      Text(run.title.isEmpty ? run.runID : run.title).lineLimit(1)
      Spacer(minLength: m.s(4))
      if !run.model.isEmpty {
        Text(run.model).foregroundStyle(.secondary).lineLimit(1)
      }
      ChatStatusPill(text: run.status.capitalized,
                     tint: status == "running" ? .green : (run.exitCode ?? 0) != 0 || run.error != nil ? .red : .secondary)
      Text(RelativeTime.short(run.updatedAt)).monospacedDigit().foregroundStyle(.tertiary)
      if run.alive {
        Button { Task { await model.stopRun(id: run.runID) } } label: { Image(systemName: "stop.circle") }
          .buttonStyle(ChromeButtonStyle.small(uiScale: prefs.uiScale))
          .help("Stop Run")
      }
    }
    .font(.system(size: m.small))
    .padding(.horizontal, m.s(12))
    .padding(.vertical, m.s(7))
    .contentShape(Rectangle())
    .onTapGesture { if let session { model.openConversation(session) } }
    .help(run.error ?? AgentChatModel.shortPath(run.cwd))
    .contextMenu {
      if let session { ChatSessionMenu(model: model, agent: session) }
    }
  }
}

// MARK: - Formatting

enum ChatTokenCount {
  /// 845, 12K, 1.2M, 3.4B.
  static func short(_ value: Double) -> String {
    switch value {
    case 1e9...: return String(format: "%.1fB", value / 1e9)
    case 1e6...: return String(format: "%.1fM", value / 1e6)
    case 1e3...: return String(format: "%.0fK", value / 1e3)
    default: return "\(Int(value))"
    }
  }
}

enum RelativeTime {
  /// "now", "5m", "3h", "2d", or the date for older items.
  static func short(_ value: String?) -> String {
    guard let value, let date = HubTime.parse(value) else { return "" }
    let seconds = Date().timeIntervalSince(date)
    switch seconds {
    case ..<60: return "now"
    case ..<3600: return "\(Int(seconds / 60))m"
    case ..<86_400: return "\(Int(seconds / 3600))h"
    case ..<(86_400 * 7): return "\(Int(seconds / 86_400))d"
    default: return date.formatted(.dateTime.month(.abbreviated).day())
    }
  }

  /// The date and time, for tooltips and the inspector.
  static func full(_ value: String) -> String {
    guard let date = HubTime.parse(value) else { return value }
    return date.formatted(date: .abbreviated, time: .shortened)
  }
}

private struct ChatWindowThemeBridge: NSViewRepresentable {
  let theme: ResolvedAppTheme

  func makeNSView(context: Context) -> NSView {
    let view = NSView(frame: .zero)
    apply(to: view)
    return view
  }

  func updateNSView(_ view: NSView, context: Context) {
    apply(to: view)
  }

  private func apply(to view: NSView) {
    DispatchQueue.main.async {
      guard let window = view.window else { return }
      window.backgroundColor = theme.surfaceNSColor ?? .controlBackgroundColor
      if let scheme = theme.colorScheme {
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
      } else {
        window.appearance = nil
      }
    }
  }
}
