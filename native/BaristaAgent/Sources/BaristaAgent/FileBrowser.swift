import AppKit
import Combine
import QuickLookUI
import SwiftUI
import UniformTypeIdentifiers

/// Barista Files: a file browser built to tile. Each browser is one ordinary
/// window that yabai manages; its tabs are drawn inside it, and macOS window
/// tabbing is off, so tabs never turn into extra windows for the tiler.
final class BrowserController {
  static let shared = BrowserController()
  static let titleSuffix = " - Barista Files"
  private static let frameName = "Barista Files"

  /// Folders the dock shows, added under the standard places.
  var dockPlaces: () -> [(name: String, url: URL)] = { [] }

  private var windows: [NSWindow] = []
  private var states: [ObjectIdentifier: BrowserState] = [:]
  private var keyMonitor: Any?
  private var menuActions: [AnyObject] = []
  private var closeObservers: [ObjectIdentifier: NSObjectProtocol] = [:]

  /// The browser `window` shows, if it is one.
  func state(in window: NSWindow) -> BrowserState? { states[ObjectIdentifier(window)] }

  /// The browser windows, oldest first.
  var browserWindows: [NSWindow] { windows }

  /// Opens `url` in a new tab of the front browser, or a new browser when
  /// there is none or `newWindow`. Optionally places a torn-out window near
  /// `screenOrigin`. A file or package opens its folder with it selected.
  func open(_ url: URL, newWindow: Bool = false, at screenOrigin: NSPoint? = nil) {
    // The dock agent hands browsing to Barista Files.app when it's installed.
    if screenOrigin == nil,
       FilesApp.forward(FilesApp.request("browse", [("path", url.path), ("new", newWindow ? "1" : nil)])) {
      return
    }
    var isFolder: ObjCBool = false
    let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder)
    let browses = exists && isFolder.boolValue && !NSWorkspace.shared.isFilePackage(atPath: url.path)
    let folder = browses ? url : url.deletingLastPathComponent()
    let select = exists && !browses ? url : nil
    open(destination: .folder(folder), fallbackFolder: folder, selecting: select, newWindow: newWindow, at: screenOrigin)
  }

  /// Opens a `TabDestination` (folder, Hub, Infra, or Smart View) in the front
  /// browser or a new browser window.
  func open(destination: TabDestination, fallbackFolder: URL = FileManager.default.homeDirectoryForCurrentUser,
            customTitle: String? = nil, isPinned: Bool = false, selecting: URL? = nil,
            newWindow: Bool = false, at screenOrigin: NSPoint? = nil) {
    if !newWindow, let window = windows.last(where: { $0.isVisible }) ?? windows.last,
       let state = states[ObjectIdentifier(window)] {
      state.newTab(destination: destination, fallbackFolder: fallbackFolder, customTitle: customTitle, selecting: selecting)
      present(window)
      return
    }
    let state: BrowserState
    if windows.isEmpty, screenOrigin == nil, !newWindow,
       var restored = BrowserState.restoredTabs(fallback: fallbackFolder, pinnedOnly: true) {
      if let matching = restored.tabs.first(where: { $0.destination == destination }) {
        restored.select(matching.id)
      } else {
        let newID = restored.open(destination)
        if let customTitle, !customTitle.isEmpty { restored.rename(newID, title: customTitle) }
      }
      state = BrowserState(tabs: restored, selecting: selecting)
    } else {
      let tab = BrowserTab(destination: destination, fallbackFolder: fallbackFolder,
                           isPinned: isPinned, customTitle: customTitle)
      state = BrowserState(tabs: BrowserTabs(tabs: [tab]), selecting: selecting)
    }
    openWindow(state: state, screenOrigin: screenOrigin)
  }

  private func openWindow(state: BrowserState, screenOrigin: NSPoint? = nil) {
    state.tabsPersistenceEnabled = true
    state.onTabsChanged = { [weak self] in self?.persistPrimaryTabs() }
    state.places = { [weak self] in self?.dockPlaces() ?? [] }
    let window = BrowserWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 600),
                               styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                               backing: .buffered, defer: false)
    window.watch(state)
    state.onQuickLook = { [weak window] in window?.toggleQuickLook() }
    state.undoManager = window.undoManager
    window.isReleasedWhenClosed = false
    window.tabbingMode = .disallowed
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    // An empty toolbar only makes the title bar 44 points, centering the
    // window buttons on the browser's own toolbar; clicks still reach it.
    let toolbar = NSToolbar(identifier: "BaristaFiles")
    toolbar.allowsUserCustomization = false
    window.toolbar = toolbar
    window.toolbarStyle = .unifiedCompact
    window.titlebarSeparatorStyle = .none
    let theme = SidebarPreferences.shared.resolvedTheme
    window.backgroundColor = theme.surfaceNSColor ?? .controlBackgroundColor
    window.appearance = theme.colorScheme.flatMap { NSAppearance(named: $0 == .dark ? .darkAqua : .aqua) }
    window.acceptsMouseMovedEvents = true
    window.minSize = NSSize(width: 600, height: 300)
    let host = NSHostingView(rootView: BrowserView(state: state))
    // Otherwise SwiftUI lays the whole window out again on every change to
    // work out its smallest size, a third of a folder change's main-thread time.
    host.sizingOptions = []
    window.contentView = host
    state.onTitle = { [weak window] name in window?.title = name + Self.titleSuffix }
    state.onCloseWindow = { [weak window] in window?.performClose(nil) }
    state.onWindowMenu = { [weak window] in
      window.map {
        AgentWindows.showWindowMenu(for: $0, defaultSizeApp: FilesApp.isStandalone ? "Barista Files" : "barista-agent")
      }
    }
    state.reload()
    if let screenOrigin {
      let screen = NSScreen.screens.first { $0.frame.contains(screenOrigin) } ?? NSScreen.main
      let frame = ViewerPreferences.shared.allowFullHeight ? screen?.frame : screen?.visibleFrame
      var origin = NSPoint(x: screenOrigin.x - 140, y: screenOrigin.y - window.frame.height + 24)
      if let visible = frame {
        origin.x = min(max(origin.x, visible.minX), max(visible.minX, visible.maxX - window.frame.width))
        origin.y = min(max(origin.y, visible.minY), max(visible.minY, visible.maxY - window.frame.height))
      }
      window.setFrameOrigin(origin)
    } else if !window.setFrameUsingName(Self.frameName) {
      window.center()
    }
    // The first browser keeps its frame across launches; one opened beside it cascades.
    if screenOrigin == nil, !window.setFrameAutosaveName(Self.frameName), let last = windows.last {
      window.setFrameTopLeftPoint(window.cascadeTopLeft(from: NSPoint(x: last.frame.minX, y: last.frame.maxY)))
    }
    windows.append(window)
    states[ObjectIdentifier(window)] = state
    persistPrimaryTabs()
    closeObservers[ObjectIdentifier(window)] = NotificationCenter.default.addObserver(
      forName: NSWindow.willCloseNotification, object: window, queue: .main
    ) { [weak self] note in
      guard let self, let closing = note.object as? NSWindow else { return }
      self.closeObservers.removeValue(forKey: ObjectIdentifier(closing)).map(NotificationCenter.default.removeObserver)
      self.windows.removeAll { $0 === closing }
      self.states[ObjectIdentifier(closing)] = nil
      if self.windows.isEmpty, let monitor = self.keyMonitor {
        NSEvent.removeMonitor(monitor)
        self.keyMonitor = nil
      }
      AgentWindows.closed(closing)
      PerformanceController.shared.refreshActivity()
    }
    present(window)
    PerformanceController.shared.refreshActivity()
  }

  private func persistPrimaryTabs() {
    guard let primary = windows.first, let state = states[ObjectIdentifier(primary)] else { return }
    FileMetadataStore.shared.saveTabs(state.serializedTabs())
  }

  /// The front browser as it was left, or a new one honoring Startup Mode & Startup Folder.
  func show() {
    if !FilesApp.isStandalone, let app = FilesApp.installedURL {
      // Reopening the app shows its front window, or opens the configured startup surface.
      let configuration = NSWorkspace.OpenConfiguration()
      configuration.activates = true
      NSWorkspace.shared.openApplication(at: app, configuration: configuration)
      return
    }
    guard let window = windows.last(where: { $0.isVisible }) ?? windows.last else {
      let prefs = SidebarPreferences.shared
      let startup = prefs.startupFolderURL
      switch prefs.startupMode {
      case .restoreSession:
        if let restored = BrowserState.restoredTabs(fallback: startup) {
          openWindow(state: BrowserState(tabs: restored))
        } else {
          open(startup)
        }
      case .startupFolder:
        open(startup)
      case .aiMediaLab:
        openWindow(state: BrowserState(tabs: BrowserTabs(destination: .studio, fallbackFolder: startup)))
      case .agentHub:
        openWindow(state: BrowserState(tabs: BrowserTabs(destination: .hub, fallbackFolder: startup)))
      }
      return
    }
    if window.isMiniaturized { window.deminiaturize(nil) }
    present(window)
  }

  /// Shows the user `url` for an agent: its folder in a new tab with it
  /// selected and the preview open, under a banner with `note`, and lists
  /// it under Shown to You in the hub.
  func show(_ url: URL, note: String?, from: String?) {
    _ = try? ShownItems.record(path: url.path, note: note, from: from)
    open(url)
    guard let window = windows.last(where: { $0.isVisible }), let state = states[ObjectIdentifier(window)] else { return }
    state.showPreview = true
    state.notice = BrowserNotice(from: from ?? "An agent", note: note, url: url)
  }

  /// The agent hub in the front browser, or a new one.
  func showHub() {
    if FilesApp.forward(FilesApp.request("hub")) { return }
    if windows.isEmpty { open(FileManager.default.homeDirectoryForCurrentUser) }
    guard let window = windows.last(where: { $0.isVisible }) ?? windows.last,
          let state = states[ObjectIdentifier(window)] else { return }
    state.openHubTab()
    present(window)
  }

  /// Infra & Trainings in the front browser, or a new one.
  func showInfra() {
    if FilesApp.forward(FilesApp.request("infra")) { return }
    if windows.isEmpty { open(FileManager.default.homeDirectoryForCurrentUser) }
    guard let window = windows.last(where: { $0.isVisible }) ?? windows.last,
          let state = states[ObjectIdentifier(window)] else { return }
    state.openInfraTab()
    present(window)
  }

  /// AFS Explorer in the front browser, or a new one.
  func showAFS() {
    if FilesApp.forward(FilesApp.request("afs")) { return }
    if windows.isEmpty { open(FileManager.default.homeDirectoryForCurrentUser) }
    guard let window = windows.last(where: { $0.isVisible }) ?? windows.last,
          let state = states[ObjectIdentifier(window)] else { return }
    state.openAFSTab()
    present(window)
  }

  /// AI Media Studio in the front browser, or a new one.
  func showStudio() {
    if FilesApp.forward(FilesApp.request("studio")) { return }
    if windows.isEmpty { open(FileManager.default.homeDirectoryForCurrentUser) }
    guard let window = windows.last(where: { $0.isVisible }) ?? windows.last,
          let state = states[ObjectIdentifier(window)] else { return }
    state.openStudioTab()
    present(window)
  }

  /// The browser window frontmost under `screenPoint`, if any.
  func browser(at screenPoint: NSPoint) -> (window: NSWindow, state: BrowserState)? {
    let number = NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0)
    guard let window = windows.first(where: { $0.windowNumber == number && $0.isVisible }),
          let state = states[ObjectIdentifier(window)] else { return nil }
    return (window, state)
  }

  /// Whether `screenPoint` is in `window`'s listing, below its toolbar and tab strip.
  func isBelowTabStrip(_ screenPoint: NSPoint, in window: NSWindow) -> Bool {
    let state = states[ObjectIdentifier(window)]
    let uiScale = SidebarPreferences.shared.uiScale
    let tabsVisible = state.map { $0.showTabBar || $0.tabs.tabs.count > 1 } ?? true
    let top = BrowserView.toolbarHeight(uiScale: uiScale)
      + (tabsVisible ? BrowserView.tabStripHeight(uiScale: uiScale) : 0)
    return screenPoint.y < window.frame.maxY - top - TabTearOut.threshold * 2
  }

  func focus(_ window: NSWindow) { present(window) }

  private func present(_ window: NSWindow) {
    installKeys()
    AgentWindows.bringForward(window)
  }

  /// Finder's shortcuts for tabs and navigation. Keys that edit text pass
  /// through while the search field has focus.
  private func installKeys() {
    guard keyMonitor == nil else { return }
    keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, let window = event.window, let state = self.states[ObjectIdentifier(window)] else {
        return event
      }
      // Caps Lock, keypad, and fn bits would make every pattern below miss.
      let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
      let typing = window.firstResponder is NSText
      let key = event.charactersIgnoringModifiers ?? ""
      if let place = BrowserState.goPlaces.first(where: { flags == [.command, $0.modifiers] && key.lowercased() == $0.key }) {
        self.go(state, to: place.url)
        return nil
      }
      switch (flags, event.keyCode, key) {
      case ([], 53, _) where (state.hubShown || state.infraShown || state.afsShown || state.studioShown) && !typing:
        if state.hubShown { state.hubShown = false }
        if state.infraShown { state.infraShown = false }
        if state.afsShown { state.afsShown = false }
        if state.studioShown { state.studioShown = false }
      case (.command, _, "r") where state.hubShown && !typing:
        HubModel.shared.refresh(force: true)
      case (.command, _, "r") where state.afsShown && !typing:
        Task { @MainActor in AFSExplorerModel.shared.refresh(force: true) }
      case (.command, _, "r") where state.studioShown && !typing:
        AIMediaLibraryStore.shared.refresh()
      // Virtual dashboard is active: never let file-listing or file-mutation keys hit hidden rows behind it.
      case _ where (state.hubShown || state.infraShown || state.afsShown || state.studioShown) && !typing
        && (flags.isEmpty && ([36, 49, 51, 76, 115, 116, 119, 121, 123, 124, 125, 126].contains(event.keyCode) || Self.typesToSelect(key))
            || flags == .shift && Self.typesToSelect(key)
            || flags == .command && ([51, 125].contains(event.keyCode) || ["a", "c", "d", "e", "i", "o", "r", "v", "y"].contains(key))
            || flags == [.command, .option] && ["v", "c", "d"].contains(key)
            || flags == [.command, .control] && ["a", "n"].contains(key)
            || flags == [.command, .shift] && ([51].contains(event.keyCode) || key.lowercased() == "n")):
        return event
      // The board has no file selection for these to act on.
      case _ where state.boardShown && !typing
        && (flags.isEmpty && [36, 49, 76, 123, 124, 125, 126].contains(event.keyCode)
            || flags == .command && ([51, 125].contains(event.keyCode) || ["a", "c", "d", "o", "r"].contains(key))):
        return event
      case (.command, _, "t"): state.newTab(at: state.tabs.selected.location)
      case ([.command, .shift], _, "t"), ([.command, .shift], _, "T"): state.reopenClosedTab()
      case ([.command, .option], _, "t"), ([.command, .option], _, "T"): state.showTabBar.toggle()
      case ([.command, .shift], _, "v"), ([.command, .shift], _, "V"): state.showViewBar.toggle()
      case (.command, _, "b") where !typing: state.toggleStarSelectionOrCurrent()
      case (.command, _, "w"): state.closeTab(state.tabs.selectedID)
      case ([.command, .option, .shift], _, "d"), ([.command, .option, .shift], _, "D"): state.storageSheetFolder = state.location
      case (.command, _, "n"):
        let target: URL
        switch SidebarPreferences.shared.newWindowMode {
        case .startupFolder: target = SidebarPreferences.shared.startupFolderURL
        case .currentFolder: target = state.tabs.selected.location
        case .home: target = FileManager.default.homeDirectoryForCurrentUser
        }
        self.open(target, newWindow: true)
      case (.command, _, "["): state.back()
      case (.command, _, "]"): state.forward()
      case (.command, _, "f"): state.focusSearch += 1
      case ([.command, .shift], _, "f"), ([.command, .shift], _, "F"):
        state.scope = .contents
        state.focusSearch += 1
      case (.command, _, "r") where !typing: state.revealSelection()
      case ([.command, .shift], _, "."), ([.command, .shift], _, ">"): state.hidden.toggle(); state.reload()
      case (.control, 48, _): state.selectNeighborTab(1)
      case ([.control, .shift], 48, _): state.selectNeighborTab(-1)
      case (.command, _, _) where Int(key).map({ (1...9).contains($0) }) == true:
        state.select(tab: state.tabs.tabs[min(Int(key)! - 1, state.tabs.tabs.count - 1)].id)
      // Finder's ⌘1–⌘3, moved under ⌥ because ⌘1–⌘9 pick tabs here.
      case ([.command, .option], _, _) where Int(key).map({ (1...BrowserLayout.allCases.count).contains($0) }) == true:
        state.hubShown = false
        state.infraShown = false
        state.afsShown = false
        state.studioShown = false
        state.layout = BrowserLayout.allCases[Int(key)! - 1]
      case (.command, 126, _): state.up()
      case (.command, 125, _), (.command, _, "o"): state.openSelection()
      case ([], 36, _) where !typing, ([], 76, _) where !typing: state.renameSelection()
      case ([], 123...126, _) where !typing && (state.layout == .icons || state.layout == .gallery):
        state.moveSelection(keyCode: event.keyCode)
      // A list that has focus moves (and ⇧-extends) on its own; until one
      // is clicked, as in a new window, the arrows still move the selection.
      case ([], 125...126, _) where !typing && !(window.firstResponder is NSTableView):
        state.moveSelection(keyCode: event.keyCode)
      case ([], 124, _) where !typing && state.layout == .columns && state.selectedFolder != nil:
        state.enterSelectedFolder()
      case ([], 123, _) where !typing && state.layout == .columns: state.up()
      case ([], 49, _) where !typing: state.onQuickLook?()
      case ([.command, .shift], _, "p"), ([.command, .shift], _, "P"): state.showPreview.toggle()
      case ([.command, .shift], _, "n"), ([.command, .shift], _, "N"): state.newFolder()
      case (.command, _, "k"), ([.command, .shift], _, "g"), ([.command, .shift], _, "G"): state.jumping = true
      case ([.command, .shift], _, "e"), ([.command, .shift], _, "E"): state.toggleAFS()
      case ([.command, .shift], _, "m"), ([.command, .shift], _, "M"): state.toggleStudio()
      case ([.command, .shift], _, "i"), ([.command, .shift], _, "I"): state.toggleInfra()
      case ([.command, .shift], _, "j"), ([.command, .shift], _, "J"): state.toggleHub()
      case (.command, _, "i") where !typing: state.getInfo()
      case (.command, 51, _) where !typing: state.trashSelection()
      case (.command, _, "a") where !typing: state.selection = Set(state.shown.map(\.url))
      case (.command, _, "c") where !typing && !state.selection.isEmpty: state.copySelection()
      case (.command, _, "d") where !typing && !state.selection.isEmpty: state.duplicateSelection()
      case ([.command, .control], _, "a") where !typing && !state.boardShown && !state.selection.isEmpty:
        state.makeAliasSelection()
      case (.command, _, "v") where !typing: state.paste(move: false)
      case ([.command, .option], _, "v") where !typing: state.paste(move: true)
      case (.command, _, "y") where !typing: state.onQuickLook?()
      case ([.command, .option], _, "s"): state.showSidebar.toggle()
      case ([.command, .option], _, "c") where !typing: state.copyPathnames()
      case ([.command, .control], _, "n") where !typing: state.newFolderWithSelection()
      case (.command, _, "e") where !typing: state.ejectSelectionOrShown()
      case (.command, _, "="), ([.command, .shift], _, "+"), ([.command, .shift], _, "="), (.command, 69, _):
        SidebarPreferences.shared.stepUIScale(1)
      case (.command, _, "-"), (.command, 78, _):
        SidebarPreferences.shared.stepUIScale(-1)
      case (.command, _, "0"), (.command, 82, _):
        SidebarPreferences.shared.resetUIScale()
      case ([.command, .option], _, "="), ([.command, .option, .shift], _, "+"),
           ([.command, .option, .shift], _, "="), ([.command, .option], 69, _):
        state.stepIconSize(1)
      case ([.command, .option], _, "-"), ([.command, .option], 78, _):
        state.stepIconSize(-1)
      case ([.command, .option], _, "0") where state.layout.showsIcons && !state.boardShown && !state.hubShown && !state.infraShown && !state.afsShown && !state.studioShown,
           ([.command, .option], 82, _) where state.layout.showsIcons && !state.boardShown && !state.hubShown && !state.infraShown && !state.afsShown && !state.studioShown:
        state.resetIconSize()
      case ([.command, .option], _, "0") where state.workspace != nil,
           ([.command, .option], 82, _) where state.workspace != nil:
        state.hubShown = false
        state.infraShown = false
        state.afsShown = false
        state.studioShown = false
        state.showBoard.toggle()
      case ([.command, .option], _, "0"), ([.command, .option], 82, _):
        NSSound.beep()
      case ([], 115, _) where !typing: state.selectFirst()
      case ([], 119, _) where !typing: state.selectLast()
      case ([], 116, _) where !typing: state.pageSelection(up: true)
      case ([], 121, _) where !typing: state.pageSelection(up: false)
      case ([.command, .shift], 51, _) where !typing: self.emptyTrash(from: window)
      case ([], _, _) where !typing && !state.boardShown && Self.typesToSelect(key),
           ([.shift], _, _) where !typing && !state.boardShown && Self.typesToSelect(key):
        state.typeSelect(key)
      default: return event
      }
      return nil
    }
    installMenusIfNeeded()
  }

  /// A printable character, which type-to-select takes; Space stays Quick Look.
  private static func typesToSelect(_ key: String) -> Bool {
    guard key.count == 1, key != " ", let scalar = key.unicodeScalars.first else { return false }
    return !CharacterSet.controlCharacters.contains(scalar) && !(0xF700...0xF8FF).contains(scalar.value)
  }

  private func go(_ state: BrowserState, to url: URL) {
    guard FileManager.default.fileExists(atPath: url.path) else { return NSSound.beep() }
    state.go(to: url)
  }

  private func emptyTrash(from window: NSWindow) {
    let alert = NSAlert()
    alert.messageText = "Empty the Trash?"
    alert.informativeText = "Items in the Trash are deleted immediately. You can't undo this."
    alert.alertStyle = .warning
    alert.addButton(withTitle: "Empty Trash")
    alert.addButton(withTitle: "Cancel")
    alert.beginSheetModal(for: window) { response in
      guard response == .alertFirstButtonReturn else { return }
      let finder = Process()
      finder.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
      finder.arguments = ["-e", "tell application \"Finder\" to empty trash"]
      try? finder.run()
    }
  }

  /// The key window's browser, for menu commands.
  private var frontState: BrowserState? {
    NSApp.keyWindow.flatMap { states[ObjectIdentifier($0)] }
  }

  /// Go and View menus in the menu bar, where a browser's shortcuts can be
  /// looked up. The key monitor answers them first; these are for the mouse.
  /// Shortcuts that also edit text (⌘⌫, ⌘E, ⌘I) are left to the monitor,
  /// which knows when a field has focus.
  func installMenusIfNeeded() {
    guard let main = NSApp.mainMenu, main.item(withTitle: "Go") == nil else { return }
    func item(_ title: String, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command,
              enabled: @escaping (BrowserState) -> Bool = { _ in true },
              _ run: @escaping (BrowserState) -> Void) -> NSMenuItem {
      let action = MenuAction(enabled) { [weak self] in if let state = self?.frontState { run(state) } }
      menuActions.append(action)
      let item = NSMenuItem(title: title, action: #selector(MenuAction.invoke), keyEquivalent: key)
      item.keyEquivalentModifierMask = modifiers
      item.target = action
      return item
    }
    let up = String(Character(UnicodeScalar(NSUpArrowFunctionKey)!))
    let view = NSMenu(title: "View")
    for (index, layout) in BrowserLayout.allCases.enumerated() {
      view.addItem(item(layout.title, "\(index + 1)", [.command, .option]) {
        $0.hubShown = false
        $0.infraShown = false
        $0.afsShown = false
        $0.studioShown = false
        $0.layout = layout
      })
    }
    view.addItem(.separator())
    let iconSizeEnabled: (BrowserState) -> Bool = {
      $0.layout.showsIcons && !$0.boardShown && !$0.hubShown && !$0.infraShown && !$0.afsShown && !$0.studioShown
    }
    view.addItem(item("Larger Icons", "=", [.command, .option], enabled: iconSizeEnabled) { $0.stepIconSize(1) })
    view.addItem(item("Smaller Icons", "-", [.command, .option], enabled: iconSizeEnabled) { $0.stepIconSize(-1) })
    view.addItem(item("Reset Icon Size", "0", [.command, .option], enabled: iconSizeEnabled) { $0.resetIconSize() })
    view.addItem(.separator())
    let sort = NSMenu(title: "Sort By")
    for key in FileSortKey.allCases {
      sort.addItem(item(key.title) { state in
        if state.sortKey == key { state.ascending.toggle() } else { state.sortKey = key; state.ascending = key.ascendsByDefault }
      })
    }
    let sortHolder = NSMenuItem(title: "Sort By", action: nil, keyEquivalent: "")
    sortHolder.submenu = sort
    view.addItem(sortHolder)
    view.addItem(item("Use as Defaults") { $0.useAsDefaults() })
    view.addItem(.separator())
    view.addItem(item("Show or Hide Sidebar", "s", [.command, .option]) { $0.showSidebar.toggle() })
    view.addItem(item("Show or Hide Preview", "p", [.command, .shift]) { $0.showPreview.toggle() })
    view.addItem(item("Show or Hide Filter Bar", "v", [.command, .shift]) { $0.showViewBar.toggle() })
    view.addItem(item("Always Show Tab Bar", "t", [.command, .option]) { $0.showTabBar.toggle() })
    view.addItem(item("Show or Hide Hidden Files", ".", [.command, .shift]) { $0.hidden.toggle(); $0.reload() })
    view.addItem(item("Calculate All Sizes") { $0.measuringSizes.toggle() })
    let go = NSMenu(title: "Go")
    go.addItem(item("Back", "[") { $0.back() })
    go.addItem(item("Forward", "]") { $0.forward() })
    go.addItem(item("Enclosing Folder", up) { $0.up() })
    go.addItem(.separator())
    for place in BrowserState.goPlaces {
      go.addItem(item(place.title, place.key, [.command, place.modifiers]) { [weak self] in self?.go($0, to: place.url) })
    }
    go.addItem(.separator())
    go.addItem(item("Go to Folder…", "g", [.command, .shift]) { $0.jumping = true })
    go.addItem(item("Infra & Trainings", "i", [.command, .shift]) { $0.toggleInfra() })
    go.addItem(item("AFS Explorer", "e", [.command, .shift]) { $0.toggleAFS() })
    go.addItem(item("AI Media Studio", "m", [.command, .shift]) { $0.toggleStudio() })
    go.addItem(item("Agent Hub", "j", [.command, .shift]) { $0.toggleHub() })
    go.addItem(.separator())
    go.addItem(item("New Tab", "t") { $0.newTab(at: $0.location) })
    go.addItem(item("Reopen Closed Tab", "T", [.command, .shift],
                      enabled: { !$0.tabs.recentlyClosed.isEmpty }) { $0.reopenClosedTab() })
    go.addItem(item("Star / Unstar Selection", "b", .command) { $0.toggleStarSelectionOrCurrent() })
    go.addItem(item("New Folder with Selection", "n", [.command, .control]) { $0.newFolderWithSelection() })
    go.addItem(.separator())
    go.addItem(item("Toggle Double-Click: Default / Last Used", "d", [.command, .option]) { _ in
      ViewerPreferences.shared.toggleDoubleClickMode()
    })
    // Rebind shared View Zoom items so Barista Files zooms its UI while Viewer keeps picture zoom.
    if let existingView = main.item(withTitle: "View")?.submenu {
      for entry in existingView.items {
        let step: Int? = entry.action == #selector(MenuHandler.zoomIn) ? 1
          : entry.action == #selector(MenuHandler.zoomOut) ? -1
          : entry.action == #selector(MenuHandler.actualSize) ? 0
          : nil
        if let step {
          let action = ZoomMenuAction(step)
          menuActions.append(action)
          entry.target = action
          entry.action = #selector(ZoomMenuAction.invoke)
          if step == 0 { entry.title = "Actual UI Size" }
        }
      }
      existingView.addItem(.separator())
      for entry in view.items {
        view.removeItem(entry)
        existingView.addItem(entry)
      }
    } else {
      let zoomView = NSMenu(title: "View")
      for (title, key, step) in [("Zoom In", "=", 1), ("Zoom Out", "-", -1), ("Actual UI Size", "0", 0)] {
        let action = ZoomMenuAction(step)
        menuActions.append(action)
        let zoomItem = NSMenuItem(title: title, action: #selector(ZoomMenuAction.invoke), keyEquivalent: key)
        zoomItem.keyEquivalentModifierMask = .command
        zoomItem.target = action
        zoomView.addItem(zoomItem)
      }
      zoomView.addItem(.separator())
      for entry in view.items {
        view.removeItem(entry)
        zoomView.addItem(entry)
      }
      let holder = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
      holder.submenu = zoomView
      main.addItem(holder)
    }
    let goHolder = NSMenuItem(title: "Go", action: nil, keyEquivalent: "")
    goHolder.submenu = go
    if let windowIndex = main.items.firstIndex(where: { $0.title == "Window" }) {
      main.insertItem(goHolder, at: windowIndex)
    } else {
      main.addItem(goHolder)
    }
  }
}

/// A menu item's action, run on the front browser.
private final class MenuAction: NSObject, NSMenuItemValidation {
  let run: () -> Void
  let enabled: (BrowserState) -> Bool
  init(_ enabled: @escaping (BrowserState) -> Bool = { _ in true }, _ run: @escaping () -> Void) {
    self.enabled = enabled
    self.run = run
  }
  @objc func invoke() { run() }
  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    guard let window = NSApp.keyWindow, let state = BrowserController.shared.state(in: window) else {
      return false
    }
    return enabled(state)
  }
}

/// Routes View menu Zoom In / Zoom Out / Actual Size to Viewer media zoom or Barista Files UI Zoom.
private final class ZoomMenuAction: NSObject, NSMenuItemValidation {
  let step: Int
  init(_ step: Int) { self.step = step }

  @objc func invoke() {
    guard let window = NSApp.keyWindow else { return }
    if let media = ViewerController.shared.media(in: window) {
      if step == 0 { media.magnify(to: 1) } else { media.magnify(by: step) }
    } else if ViewerController.shared.isMarkdown(in: window) {
      if step == 0 {
        SidebarPreferences.shared.resetMarkdownFontSize()
      } else {
        SidebarPreferences.shared.stepMarkdownFontSize(Double(step))
      }
    } else if BrowserController.shared.state(in: window) != nil || AgentChatController.owns(window) {
      if step == 0 {
        SidebarPreferences.shared.resetUIScale()
      } else {
        SidebarPreferences.shared.stepUIScale(step)
      }
    } else {
      NSSound.beep()
    }
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    let window = NSApp.keyWindow
    let isMedia = window.flatMap { ViewerController.shared.media(in: $0) } != nil
    let isMarkdown = window.map { ViewerController.shared.isMarkdown(in: $0) } == true
    let isBrowser = window.flatMap { BrowserController.shared.state(in: $0) } != nil
      || window.map(AgentChatController.owns) == true
    if step == 0 {
      menuItem.title = isMarkdown ? "Actual Text Size" : (isBrowser && !isMedia ? "Actual UI Size" : "Actual Size")
    }
    return isMedia || isMarkdown || isBrowser
  }
}

/// A banner over the listing: who showed the user what, and why.
struct BrowserNotice: Equatable {
  let from: String
  let note: String?
  let url: URL
}

/// Shared sidebar section identifiers used for collapse/expand persistence.
enum BrowserSidebarSections {
  static let collapsedDefaultsKey = "BaristaFilesCollapsedSections"
  static let allKeys: [String] = [
    "Smart", "Favorites", "iCloud", "Locations", "Collections", "Tags", "Repository",
  ]
}

/// One browser window's tabs, listing, and selection.
final class BrowserState: ObservableObject {
  @Published var tabs: BrowserTabs
  @Published private(set) var entries: [FileEntry]?
  /// The folder's first listing is taking a while.
  @Published private(set) var loading = false
  @Published var selection: Set<URL> = []
  @Published var sortKey = FileSortKey.name { didSet { sortChanged { $0.sortKey = sortKey } } }
  @Published var ascending = true { didSet { sortChanged { $0.ascending = ascending } } }
  /// Points per icon in the icon view, one of `FolderView.iconSizes`.
  @Published var iconSize = FolderView.fallback.iconSize ?? 64 { didSet { remember { $0.iconSize = iconSize } } }
  /// How pictures and movies sit in the icon view and the gallery's strip.
  @Published var iconShape = IconShape(rawValue: BaristaDefaults.shared.string(forKey: IconShape.defaultsKey) ?? "")
    ?? .natural {
    didSet { BaristaDefaults.shared.set(iconShape.rawValue, forKey: IconShape.defaultsKey) }
  }
  /// Icons grow and shrink with the window, so a window tiled narrow keeps
  /// a few columns and a wide one fills with bigger icons. `iconSize` is
  /// then the size at `IconLayout.referenceWidth`.
  @Published var iconsFollowWidth = BaristaDefaults.shared.bool(forKey: "BaristaFilesIconsFollowWidth") {
    didSet { BaristaDefaults.shared.set(iconsFollowWidth, forKey: "BaristaFilesIconsFollowWidth") }
  }
  /// The agent hub in place of the listing, kept in sync with `tabs.selected.destination`.
  @Published var hubShown = false {
    didSet {
      guard !syncingDestination, hubShown != oldValue else { return }
      if hubShown {
        navigateCurrentTab(to: .hub)
      } else if tabs.selected.destination == .hub {
        leaveVirtualTab()
      }
    }
  }
  /// Infra & Trainings in place of the listing, kept in sync with `tabs.selected.destination`.
  @Published var infraShown = false {
    didSet {
      guard !syncingDestination, infraShown != oldValue else { return }
      if infraShown {
        navigateCurrentTab(to: .infra)
      } else if tabs.selected.destination == .infra {
        leaveVirtualTab()
      }
    }
  }
  /// AFS Explorer in place of the listing, kept in sync with `tabs.selected.destination`.
  @Published var afsShown = false {
    didSet {
      guard !syncingDestination, afsShown != oldValue else { return }
      if afsShown {
        navigateCurrentTab(to: .afs)
      } else if tabs.selected.destination == .afs {
        leaveVirtualTab()
      }
    }
  }
  /// AI Media Studio in place of the listing, kept in sync with `tabs.selected.destination`.
  @Published var studioShown = false {
    didSet {
      guard !syncingDestination, studioShown != oldValue else { return }
      if studioShown {
        navigateCurrentTab(to: .studio)
      } else if tabs.selected.destination == .studio {
        leaveVirtualTab()
      }
    }
  }
  /// SQLite-backed Smart View (`Starred`, `Recent`, `Annotated`), kept in sync with `tabs.selected.destination`.
  @Published var smartView: BrowserSmartView? = nil {
    didSet {
      guard !syncingDestination, smartView != oldValue else { return }
      if let smartView {
        navigateCurrentTab(to: .smart(smartView))
      } else if case .smart = tabs.selected.destination {
        leaveVirtualTab()
      }
    }
  }
  /// What an agent asked to show, as a banner over the listing.
  @Published var notice: BrowserNotice?
  /// Going to a folder clears it; only a change re-sorts the rows. Clearing
  /// it leaves a tag's files for this folder's.
  @Published var query = "" {
    didSet {
      guard query != oldValue else { return }
      if query.isEmpty && scope == .tags { scope = .folder }
      search()
    }
  }
  @Published var scope = SearchScope.folder { didSet { if scope != oldValue { search() } } }
  /// fd or rg is running for the query.
  @Published private(set) var searching = false
  /// Why a deep search's results are partial or missing.
  @Published private(set) var searchNote: String?
  @Published var hidden = false
  @Published var showSidebar = BaristaDefaults.shared.object(forKey: "BaristaFilesShowSidebar") as? Bool ?? true {
    didSet { BaristaDefaults.shared.set(showSidebar, forKey: "BaristaFilesShowSidebar") }
  }
  @Published var showPreview = BaristaDefaults.shared.object(forKey: "BaristaFilesShowPreview") as? Bool ?? true {
    didSet { BaristaDefaults.shared.set(showPreview, forKey: "BaristaFilesShowPreview") }
  }
  /// Picking one in a folder makes the folder always open that way.
  @Published var layout = BrowserLayout.list {
    didSet {
      guard !applyingView else { return }
      if hubShown || infraShown || afsShown || studioShown {
        syncingDestination = true
        hubShown = false
        infraShown = false
        afsShown = false
        studioShown = false
        syncingDestination = false
        if tabs.selected.destination == .hub || tabs.selected.destination == .infra || tabs.selected.destination == .afs || tabs.selected.destination == .studio {
          tabs.navigate(to: .folder(tabs.selected.location))
          reload()
        }
      }
      showBoard = false
      remember { $0.layout = layout }
    }
  }
  /// The shown folder as a board, when it has a tasks file at its top.
  @Published private(set) var workspace: Workspace?
  let workspaceDrafts = WorkspaceDrafts()
  /// The board in place of the listing; on again in each workspace you enter.
  @Published var showBoard = true
  /// The task or page the board's preview shows.
  @Published private(set) var picked: FileEntry?
  /// Finder's Calculate All Sizes: folders get their size, so sorting by
  /// size ranks what's taking the space.
  @Published var measuringSizes = false { didSet { if measuringSizes != oldValue { measureSizes() } } }
  /// Folders still being measured.
  @Published private(set) var sizesPending = 0
  /// The biggest shown size, which the size bars are drawn against.
  @Published private(set) var largestSize: Int64 = 0
  /// Free space on the shown folder's volume.
  @Published private(set) var available: Int64?
  /// Icons per row in the icon view, for the up and down arrows.
  var gridColumns = 1
  @Published private(set) var shown: [FileEntry] = []
  /// Bumped to move focus to the search field.
  @Published var focusSearch = 0
  /// The entry whose name is being edited in place.
  @Published var renaming: URL?
  /// Bumped to give the list keyboard focus, as after Return ends a rename.
  @Published var focusList = 0
  /// A failed file operation, shown as an alert.
  @Published var problem: String?
  /// The repo holding the shown folder, and its worktrees.
  @Published private(set) var git: GitStatus?
  @Published private(set) var worktrees: [GitWorktree] = []
  /// The nearest AFS `.context` folder, shown when nothing is selected.
  @Published private(set) var contextRoot: URL?
  @Published var jumping = false
  @Published var deduping = false
  @Published var showTabBar = BaristaDefaults.shared.object(forKey: "BaristaFilesAlwaysShowTabBar") as? Bool ?? false {
    didSet { BaristaDefaults.shared.set(showTabBar, forKey: "BaristaFilesAlwaysShowTabBar") }
  }
  @Published var showViewBar = BaristaDefaults.shared.object(forKey: "BaristaFilesShowFilterBar") as? Bool ?? false {
    didSet { BaristaDefaults.shared.set(showViewBar, forKey: "BaristaFilesShowFilterBar") }
  }
  @Published var kindFilter = BrowserKindFilter.all {
    didSet {
      guard !restoringTabState, kindFilter != oldValue else { return }
      refreshShown()
      settleSelection(final: true)
    }
  }
  /// A row selected for you (going up, back, or revealing), scrolled into view.
  @Published private(set) var scrollTarget: URL?
  /// What Get Info is showing; empty when it's closed.
  @Published var inspecting: [URL] = []
  /// Active password-protection sheet for locking or removing a FolderVault.
  @Published var vaultSheetAction: FolderVaultSheet.Action?
  /// Active Storage & True Duplicates sheet target folder.
  @Published var storageSheetFolder: URL?
  private static var lastSidebarRefreshAt: Date = .distantPast

  /// Refreshes sidebar mounts, favorites, and collections at most once per 3s off the hot click path.
  static func refreshSidebarMonitorsIfStale(force: Bool = false) {
    let now = Date()
    guard force || now.timeIntervalSince(lastSidebarRefreshAt) >= 3.0 else { return }
    lastSidebarRefreshAt = now
    VolumeMonitor.shared.refresh()
    PlacesMonitor.shared.refresh()
    CollectionStore.shared.refresh()
  }
  /// Enabled for real browser windows; false in bare `BrowserState(location:)` tests.
  var tabsPersistenceEnabled = false
  var onTabsChanged: (() -> Void)?
  var places: () -> [(name: String, url: URL)] = { [] }
  var onTitle: ((String) -> Void)?
  var onCloseWindow: (() -> Void)?
  var onWindowMenu: (() -> Void)?
  var onQuickLook: (() -> Void)?
  /// The window's, where Move to Trash leaves its Undo.
  weak var undoManager: UndoManager?
  private var watcher: FileWatcher?
  /// The folder whose view is applied, and the layout the window had
  /// before it, which the folder keeps unless it has its own.
  private var viewedFolder: String?
  private var inheritedLayout: BrowserLayout?
  /// Set while a folder's view is applied, so applying it isn't saved as a choice.
  private var applyingView = false
  private var syncingDestination = false
  private var restoringTabState = false
  /// What Finder recorded, by folder, as last read. Every visit reads it
  /// again off the main thread; this answers until then.
  private static var finderViews: [String: FolderView.Finder] = [:]
  /// The folder (and hidden setting) the rows list, which trails `location`
  /// while a listing loads.
  private var listedFolder: String?
  private var generation = 0
  private var reloadScheduled = false
  /// Selected by the next listing; nil keeps whatever is still there.
  private var pendingSelection: Set<URL>?
  /// A deep search's rows; nil while the folder filter applies.
  private var results: [FileEntry]?
  private var searchRun: ToolRun?
  private var searchWork: DispatchWorkItem?
  /// Where a shift-click's range starts in the icon view.
  private var anchor: URL?
  /// What type-to-select has heard so far, and when it last heard a key.
  private var typed = ""
  private var typedAt = Date.distantPast
  /// Folder sizes by path, for the folder they were measured in.
  private var measured: [String: Int64] = [:]
  private var measuredIn: String?
  private var measuring: Set<String> = []
  private var sizeRuns: [SizeRun] = []

  private let views: FolderViews

  init(location: URL, selecting: URL? = nil, views: FolderViews = .shared) {
    tabs = BrowserTabs(location)
    pendingSelection = selecting.map { [$0] }
    self.views = views
    layout = views.defaults.layout ?? .list
  }

  init(tabs: BrowserTabs, selecting: URL? = nil, views: FolderViews = .shared) {
    self.tabs = tabs
    pendingSelection = selecting.map { [$0] }
    self.views = views
    layout = views.defaults.layout ?? .list
    syncFromSelectedTab()
  }

  var location: URL { tabs.selected.location }

  func reload() {
    reloadScheduled = false
    generation += 1
    let token = generation
    let destination = tabs.selected.destination
    let hidden = self.hidden

    switch destination {
    case .hub, .infra, .afs, .studio:
      watcher = nil
      loading = false
      git = nil
      worktrees = []
      contextRoot = nil
      workspace = nil
      available = nil
      Self.refreshSidebarMonitorsIfStale()
      onTitle?(tabs.displayTitle(for: tabs.selected))
      return

    case .smart(let smart):
      watcher = nil
      git = nil
      worktrees = []
      contextRoot = nil
      workspace = nil
      available = nil
      stopMeasuring()
      measured = [:]
      measuredIn = nil
      onTitle?(tabs.displayTitle(for: tabs.selected))
      let smartURLs: [URL]
      switch smart {
      case .starred: smartURLs = FileMetadataStore.shared.starredURLs
      case .recent: smartURLs = FileMetadataStore.shared.recentURLs()
      case .annotated: smartURLs = FileMetadataStore.shared.annotatedURLs
      }
      let existing = smartURLs.filter { FileManager.default.fileExists(atPath: $0.path) }
      let listedKey = "smart|\(smart.rawValue)"
      if existing.isEmpty {
        loading = false
        show([], listed: listedKey, final: true)
        return
      }
      loading = true
      DispatchQueue.global(qos: .userInitiated).async {
        let listing = FileListing.ranked(existing.map { FileListing.entry($0) })
        DispatchQueue.main.async { [weak self] in
          guard let self, self.generation == token, self.tabs.selected.destination == .smart(smart) else { return }
          self.loading = false
          self.show(listing, listed: listedKey, final: true)
        }
      }
      return

    case .folder(let folder):
      applyView(for: folder)
      onTitle?(tabs.displayTitle(for: tabs.selected))
      // Until git and the context are read again, the old ones must not show
      // against a folder outside them.
      if let root = git?.root, !folder.isWithin(root) {
        git = nil
        worktrees = []
      }
      if let context = contextRoot, !folder.isWithin(context.deletingLastPathComponent()) { contextRoot = nil }
      if measuredIn != folder.path {
        stopMeasuring()
        measured = [:]
        measuredIn = folder.path
      }
      Self.refreshSidebarMonitorsIfStale()
      watcher = FileWatcher(url: folder) { [weak self] in self?.scheduleReload() }
      if isDeepSearch { search() }
      let listed = "\(hidden)|\(folder.path)"
      if listed != listedFolder {
        if let cached = ListingCache.shared.entries(for: folder, hidden: hidden) {
          show(cached, listed: listed, final: false)
        } else {
          // A quick listing replaces the last folder's rows at once; a slow
          // one (a big folder, a network mount) must not leave them up.
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self, self.generation == token, self.listedFolder != listed else { return }
            self.loading = true
            self.show([], listed: nil, final: false)
          }
        }
      }
      DispatchQueue.global(qos: .userInitiated).async {
        let listing = FileListing.load(folder, hidden: hidden)
        let workspace = Workspace.load(folder)
        let finder = FolderView.Finder.readCached(folder)
        // With the listing, so a folder change draws once, not twice; a
        // network mount's free space waits until after it.
        let local = (try? folder.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal != false
        let context = AFSContext.find(from: folder)
        var available = local ? Volume.available(at: folder) : nil
        DispatchQueue.main.async { [weak self, available] in
          guard let self, self.generation == token else { return }
          if let listing { ListingCache.shared.store(listing, for: folder, hidden: hidden) }
          self.finderRead(finder, for: folder)
          self.loading = false
          self.show(listing, listed: listed, final: true)
          self.show(workspace)
          if self.available != available { self.available = available }
          if self.contextRoot != context { self.contextRoot = context }
          if self.measuringSizes { self.measureSizes() }
        }
        // After the listing is shown: git should never hold it up, and on a
        // network mount it would read the whole tree over the wire.
        let inspected = local ? Git.inspect(folder) : nil
        if !local { available = Volume.available(at: folder) }
        DispatchQueue.main.async { [weak self, available] in
          guard let self, self.generation == token else { return }
          if self.available != available { self.available = available }
          if self.git != inspected?.status { self.git = inspected?.status }
          if self.worktrees != inspected?.worktrees ?? [] { self.worktrees = inspected?.worktrees ?? [] }
        }
      }
    }
  }

  /// A build or an agent can write hundreds of files in a burst; each would
  /// start a listing and a git status. At most one reload per 0.2 s follows,
  /// and a steady stream of writes can't hold it off.
  private func scheduleReload() {
    guard !reloadScheduled else { return }
    reloadScheduled = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
      guard let self, self.reloadScheduled else { return }
      self.reload()
    }
  }

  var isDeepSearch: Bool { scope != .folder && !query.trimmingCharacters(in: .whitespaces).isEmpty }

  /// The folder filter applies at once; fd and rg start after a pause in
  /// typing, and each keystroke stops the run before it.
  private func search() {
    searchRun?.cancel()
    searchRun = nil
    searchWork?.cancel()
    guard isDeepSearch else {
      results = nil
      searching = false
      searchNote = nil
      refreshShown()
      return
    }
    guard let command = FileSearch.command(scope, query: query, in: location, everything: hidden) else {
      results = []
      searching = false
      searchNote = "\(scope.tool ?? "") isn't installed"
      refreshShown()
      return
    }
    let run = ToolRun()
    // A tag's files can be anywhere; their names start from Home.
    let root = scope == .tags ? FileManager.default.homeDirectoryForCurrentUser : location
    searchRun = run
    searching = true
    let work = DispatchWorkItem {
      guard let output = run.lines(command.tool, command.arguments, limit: FileSearch.limit) else { return }
      let found = FileSearch.entries(output.lines, root: root)
      DispatchQueue.main.async { [weak self] in
        guard let self, self.searchRun === run else { return }
        self.results = found
        self.searching = false
        self.searchNote = output.complete ? nil : "Showing the first \(FileSearch.limit)"
        self.refreshShown()
        self.settleSelection()
      }
    }
    searchWork = work
    DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.2, execute: work)
  }

  /// `listing` as the rows: a remembered one (`final` false) until the
  /// folder's own arrives.
  private func show(_ listing: [FileEntry]?, listed: String?, final: Bool) {
    entries = listing.map { $0.map(withMeasuredSize) }
    listedFolder = listed
    refreshShown()
    // Search results are the rows then; their own run settles the selection.
    if !isDeepSearch { settleSelection(final: final) }
  }

  /// Once new rows are shown: select what an action asked for (a renamed or
  /// made file, the folder you came up from), else keep what's still there.
  /// Remembered rows can lack a file just made, so until the real listing
  /// they only take a request they can meet in full.
  private func settleSelection(final: Bool = true) {
    if let pending = pendingSelection {
      // By path: the folder you came up from is a tab's standardized
      // location, without the trailing `/` its row's URL has.
      let wanted = Set(pending.map(\.standardizedFileURL.path))
      let found = shown.map(\.url).filter { wanted.contains($0.standardizedFileURL.path) }
      guard final || found.count == wanted.count else {
        selection = selection.intersection(shown.map(\.url))
        return
      }
      selection = Set(found)
      pendingSelection = nil
      scrollTarget = selectedURLs.first
    } else {
      selection = selection.intersection(shown.map(\.url))
    }
  }

  /// Goes to the same place in another worktree, or its top when that
  /// folder isn't there.
  func switchTo(_ worktree: GitWorktree) {
    guard let root = git?.root else { return go(to: worktree.path) }
    let relative = PopoverController.relativePath(location, from: root)
    let same = relative.hasPrefix("/") ? worktree.path : worktree.path.appendingPathComponent(relative)
    var isFolder: ObjCBool = false
    let exists = FileManager.default.fileExists(atPath: same.path, isDirectory: &isFolder) && isFolder.boolValue
    go(to: exists ? same : worktree.path)
  }

  private func refreshShown() {
    let base = results ?? FileListing.filtered(entries ?? [], query: query)
    let filtered = kindFilter == .all ? base : base.filter { kindFilter.matches($0) }
    shown = FileListing.sorted(filtered, by: sortKey, ascending: ascending, foldersFirst: SidebarPreferences.shared.foldersFirst)
    largestSize = shown.compactMap(\.size).max() ?? 0
  }

  /// The shown folder's view, when the shown folder changes (or `again`,
  /// when what Finder recorded for it did).
  private func applyView(for folder: URL, again: Bool = false) {
    if !again {
      guard folder.path != viewedFolder else { return }
      inheritedLayout = viewedFolder == nil ? nil : layout
      viewedFolder = folder.path
    }
    let view = views.view(
      for: folder,
      current: inheritedLayout,
      finder: Self.finderViews[folder.path],
      inheritDSStore: SidebarPreferences.shared.inheritDSStore
    )
    let resorts = (view.sortKey ?? sortKey) != sortKey || (view.ascending ?? ascending) != ascending
    applyingView = true
    if let new = view.layout, new != layout { layout = new }
    if let new = view.sortKey, new != sortKey { sortKey = new }
    if let new = view.ascending, new != ascending { ascending = new }
    if let new = view.iconSize, new != iconSize { iconSize = new }
    if !again, let savedFilter = views.saved(for: folder)?.kindFilter, savedFilter != kindFilter {
      kindFilter = savedFilter
    }
    applyingView = false
    if resorts { refreshShown() }
  }

  /// Resets the current folder's Barista view override so it cleanly inherits Finder's `.DS_Store` or defaults.
  func resetFolderViewToFinder() {
    guard !tabs.selected.destination.isVirtual else { return }
    views.reset(for: location)
    kindFilter = .all
    applyView(for: location, again: true)
  }

  /// Saves the active kind filter & hidden state as a custom Barista view rule for this folder.
  func saveCustomFilterForCurrentFolder() {
    guard !tabs.selected.destination.isVirtual else { return }
    views.update(location) {
      $0.layout = layout
      $0.sortKey = sortKey
      $0.ascending = ascending
      $0.iconSize = iconSize
      $0.kindFilter = kindFilter
      $0.showHidden = hidden
      $0.foldersFirst = SidebarPreferences.shared.foldersFirst
    }
  }

  var currentFolderUsesDSStore: Bool {
    guard !tabs.selected.destination.isVirtual, SidebarPreferences.shared.inheritDSStore else { return false }
    return views.saved(for: location) == nil && (Self.finderViews[location.path]?.hasDSStoreData == true)
  }

  private func finderRead(_ finder: FolderView.Finder, for folder: URL) {
    let known = Self.finderViews[folder.path]
    Self.finderViews[folder.path] = finder
    if known != finder && viewedFolder == folder.path { applyView(for: folder, again: true) }
  }

  private func sortChanged(_ change: (inout FolderView) -> Void) {
    guard !applyingView else { return }
    refreshShown()
    remember(change)
  }

  /// A view choice made in the shown folder, kept for it.
  private func remember(_ change: (inout FolderView) -> Void) {
    guard !applyingView, !tabs.selected.destination.isVirtual else { return }
    views.update(location, change)
  }

  /// `steps` of `FolderView.iconSizes` bigger, or smaller when negative; icons only.
  func stepIconSize(_ steps: Int) {
    guard layout == .icons, !boardShown, !hubShown, !infraShown, !afsShown, !studioShown else { return NSSound.beep() }
    let size = FolderView.iconSize(iconSize, steppedBy: steps)
    if size != iconSize { iconSize = size }
  }

  /// Back to the default icon size.
  func resetIconSize() {
    iconSize = FolderView.fallback.iconSize ?? 64
  }

  /// Finder's View → Use as Defaults: folders without a choice of their
  /// own, and new windows, look like this one.
  func useAsDefaults() {
    views.defaults = FolderView(layout: layout, sortKey: sortKey, ascending: ascending, iconSize: iconSize)
  }

  private func withMeasuredSize(_ entry: FileEntry) -> FileEntry {
    guard entry.isFolder else { return entry }
    var sized = entry
    sized.size = measured[entry.url.path]
    return sized
  }

  /// Measures the shown folders not yet measured, one after another; a
  /// reload while that runs adds only what's new.
  private func measureSizes() {
    guard measuringSizes else {
      stopMeasuring()
      entries = entries?.map { entry in
        var unsized = entry
        if entry.isFolder { unsized.size = nil }
        return unsized
      }
      refreshShown()
      return
    }
    let folders = (entries ?? []).filter(\.isFolder).map(\.url.path)
      .filter { measured[$0] == nil && !measuring.contains($0) }
    guard !folders.isEmpty else { return }
    measuring.formUnion(folders)
    sizesPending = measuring.count
    let run = SizeRun()
    sizeRuns.append(run)
    DispatchQueue.global(qos: .utility).async {
      for path in folders {
        guard let size = FolderSize.measure([URL(fileURLWithPath: path)], cancelled: { run.cancelled }) else { return }
        DispatchQueue.main.async { [weak self] in self?.record(path, bytes: size.bytes) }
      }
    }
  }

  private func record(_ path: String, bytes: Int64) {
    guard measuring.remove(path) != nil else { return }
    measured[path] = bytes
    sizesPending = measuring.count
    entries = entries?.map(withMeasuredSize)
    refreshShown()
  }

  private func stopMeasuring() {
    sizeRuns.forEach { $0.cancel() }
    sizeRuns = []
    measuring = []
    sizesPending = 0
  }

  /// The biggest folders first, as a disk-usage tool shows them. Not kept
  /// as the folder's sort: it's a one-off look.
  func showLargest(in folder: URL) {
    go(to: folder)
    applyingView = true
    sortKey = .size
    ascending = false
    applyingView = false
    refreshShown()
    measuringSizes = true
  }

  // MARK: - Destination & Tab Management

  private func syncFromSelectedTab() {
    syncingDestination = true
    defer { syncingDestination = false }
    switch tabs.selected.destination {
    case .folder:
      hubShown = false
      infraShown = false
      afsShown = false
      studioShown = false
      smartView = nil
    case .hub:
      hubShown = true
      infraShown = false
      afsShown = false
      studioShown = false
      smartView = nil
    case .infra:
      hubShown = false
      infraShown = true
      afsShown = false
      studioShown = false
      smartView = nil
    case .afs:
      hubShown = false
      infraShown = false
      afsShown = true
      studioShown = false
      smartView = nil
    case .studio:
      hubShown = false
      infraShown = false
      afsShown = false
      studioShown = true
      smartView = nil
    case .smart(let view):
      hubShown = false
      infraShown = false
      afsShown = false
      studioShown = false
      smartView = view
    }
  }

  /// A reveal can still be waiting for a folder's first complete listing.
  /// Preserve it when leaving a tab, including when that tab is being closed.
  private func snapshotActiveTab() -> BrowserTabs {
    var next = tabs
    next.selected.savedSelection = pendingSelection ?? selection
    next.selected.savedKindFilter = kindFilter
    return next
  }

  private func saveActiveTabState() {
    tabs = snapshotActiveTab()
  }

  private func restoreActiveTabState() {
    restoringTabState = true
    kindFilter = tabs.selected.savedKindFilter
    restoringTabState = false
    let saved = tabs.selected.savedSelection
    pendingSelection = saved.isEmpty ? nil : saved
    selection = saved
  }

  private func navigateCurrentTab(to destination: TabDestination) {
    saveActiveTabState()
    notice = nil
    tabs.navigate(to: destination)
    syncFromSelectedTab()
    persistTabsIfEnabled()
    reload()
  }

  private func leaveVirtualTab() {
    navigateCurrentTab(to: .folder(tabs.selected.location))
  }

  private func persistTabsIfEnabled() {
    guard tabsPersistenceEnabled else { return }
    if let onTabsChanged {
      onTabsChanged()
    } else {
      FileMetadataStore.shared.saveTabs(serializedTabs())
    }
  }

  func serializedTabs() -> [SavedTabRecord] {
    tabs.tabs.map { tab in
      let kind: String
      let path: String
      switch tab.destination {
      case .folder(let url):
        kind = "folder"
        path = url.standardizedFileURL.path
      case .hub:
        kind = "hub"
        path = ""
      case .infra:
        kind = "infra"
        path = ""
      case .afs:
        kind = "afs"
        path = ""
      case .studio:
        kind = "studio"
        path = ""
      case .smart(let smart):
        kind = "smart"
        path = smart.rawValue
      }
      return SavedTabRecord(
        kind: kind,
        path: path,
        pinned: tab.isPinned,
        customTitle: tab.customTitle ?? "",
        selected: tab.id == tabs.selectedID
      )
    }
  }

  static func restoredTabs(fallback location: URL, pinnedOnly: Bool = false) -> BrowserTabs? {
    let saved = FileMetadataStore.shared.loadSavedTabs()
    let filtered = pinnedOnly ? saved.filter(\.pinned) : saved
    guard !filtered.isEmpty else { return nil }
    var built: [BrowserTab] = []
    var selectedID: UUID?
    for record in filtered {
      let tab: BrowserTab?
      let title = record.customTitle.isEmpty ? nil : record.customTitle
      switch record.kind {
      case "folder":
        guard FileManager.default.fileExists(atPath: record.path) else { continue }
        tab = BrowserTab(URL(fileURLWithPath: record.path), isPinned: record.pinned, customTitle: title)
      case "hub":
        tab = BrowserTab(destination: .hub, fallbackFolder: location, isPinned: record.pinned, customTitle: title)
      case "infra":
        tab = BrowserTab(destination: .infra, fallbackFolder: location, isPinned: record.pinned, customTitle: title)
      case "afs":
        tab = BrowserTab(destination: .afs, fallbackFolder: location, isPinned: record.pinned, customTitle: title)
      case "studio":
        tab = BrowserTab(destination: .studio, fallbackFolder: location, isPinned: record.pinned, customTitle: title)
      case "smart":
        tab = BrowserSmartView(rawValue: record.path).map {
          BrowserTab(destination: .smart($0), fallbackFolder: location, isPinned: record.pinned, customTitle: title)
        }
      default:
        tab = nil
      }
      if let tab {
        built.append(tab)
        if record.selected { selectedID = tab.id }
      }
    }
    guard !built.isEmpty else { return nil }
    return BrowserTabs(tabs: built, selectedID: selectedID)
  }

  func openHubTab(inNewTab: Bool = false) {
    if inNewTab {
      newTab(destination: .hub)
    } else if let existing = tabs.tabs.first(where: { $0.destination == .hub }) {
      select(tab: existing.id)
    } else {
      hubShown = true
    }
  }

  func toggleHub() {
    if hubShown {
      if tabs.selected.canNavigateBack { back() } else { hubShown = false }
    } else {
      openHubTab()
    }
  }

  func openInfraTab(inNewTab: Bool = false) {
    if inNewTab {
      newTab(destination: .infra)
    } else if let existing = tabs.tabs.first(where: { $0.destination == .infra }) {
      select(tab: existing.id)
    } else {
      infraShown = true
    }
  }

  func toggleInfra() {
    if infraShown {
      if tabs.selected.canNavigateBack { back() } else { infraShown = false }
    } else {
      openInfraTab()
    }
  }

  func openAFSTab(inNewTab: Bool = false) {
    if inNewTab {
      newTab(destination: .afs)
    } else if let existing = tabs.tabs.first(where: { $0.destination == .afs }) {
      select(tab: existing.id)
    } else {
      afsShown = true
    }
  }

  func toggleAFS() {
    if afsShown {
      if tabs.selected.canNavigateBack { back() } else { afsShown = false }
    } else {
      openAFSTab()
    }
  }

  func openStudioTab(inNewTab: Bool = false) {
    KinoHandoff.open(AIMediaStudioQueue.shared.stagedURLs)
  }

  func toggleStudio() {
    if studioShown {
      if tabs.selected.canNavigateBack { back() } else { studioShown = false }
    } else {
      openStudioTab()
    }
  }

  func openSmartView(_ view: BrowserSmartView, inNewTab: Bool = false) {
    if inNewTab {
      newTab(destination: .smart(view))
    } else {
      smartView = view
    }
  }

  func toggleStarSelectionOrCurrent() {
    let targets = selectedURLs
    if !targets.isEmpty {
      let allStarred = targets.allSatisfy { FileMetadataStore.shared.isStarred($0) }
      targets.forEach { FileMetadataStore.shared.setStarred(!allStarred, for: $0) }
    } else if !tabs.selected.destination.isVirtual {
      FileMetadataStore.shared.toggleStar(location)
    }
    if smartView != nil { reload() }
  }

  func go(to url: URL, selecting: URL? = nil) {
    saveActiveTabState()
    notice = nil
    tabs.go(to: url)
    syncFromSelectedTab()
    query = ""
    restoringTabState = true
    kindFilter = .all
    restoringTabState = false
    selection = []
    pendingSelection = selecting.map { [$0] }
    persistTabsIfEnabled()
    reload()
    JumpIndex.remember(url)
    FileMetadataStore.shared.recordVisit(url)
  }

  /// A search result shown in its own folder, as Finder's ⌘R does.
  func revealSelection() {
    guard let url = selectedURLs.first, selection.count == 1 else { return }
    go(to: url.deletingLastPathComponent(), selecting: url)
  }

  func back() {
    saveActiveTabState()
    notice = nil
    let previousFolder = tabs.selected.destination.folderURL
    tabs.back()
    syncFromSelectedTab()
    restoreActiveTabState()
    pendingSelection = previousFolder.map { [$0] }
    query = ""
    persistTabsIfEnabled()
    reload()
  }

  func forward() {
    saveActiveTabState()
    notice = nil
    tabs.forward()
    syncFromSelectedTab()
    restoreActiveTabState()
    query = ""
    persistTabsIfEnabled()
    reload()
  }

  /// Up selects the folder you came from, as Finder does.
  func up() {
    notice = nil
    guard let parent = tabs.selected.parent else { return }
    go(to: parent, selecting: location)
  }

  func newTab(at url: URL, selecting: URL? = nil) {
    newTab(destination: .folder(url), fallbackFolder: url, selecting: selecting)
  }

  func newTab(destination: TabDestination, fallbackFolder: URL? = nil,
              customTitle: String? = nil, selecting: URL? = nil) {
    saveActiveTabState()
    notice = nil
    let id = tabs.open(destination)
    if let customTitle, !customTitle.isEmpty { tabs.rename(id, title: customTitle) }
    syncFromSelectedTab()
    restoringTabState = true
    kindFilter = .all
    restoringTabState = false
    selection = []
    pendingSelection = selecting.map { [$0] }
    query = ""
    persistTabsIfEnabled()
    reload()
    if tabsPersistenceEnabled, case .folder(let folder) = destination {
      FileMetadataStore.shared.recordVisit(folder)
    }
  }

  func acceptTornTab(destination: TabDestination, fallbackFolder: URL, customTitle: String?) {
    newTab(destination: destination, fallbackFolder: fallbackFolder, customTitle: customTitle)
  }

  /// Only reload when the selected tab changes. Closing background tabs
  /// should leave the active query, selection and scroll position alone.
  private func closeTabs(_ close: (inout BrowserTabs) -> Bool) {
    var next = snapshotActiveTab()
    guard close(&next) else { return }
    let switched = next.selectedID != tabs.selectedID
    tabs = next
    if switched {
      notice = nil
      syncFromSelectedTab()
      restoreActiveTabState()
      query = ""
      reload()
    }
    persistTabsIfEnabled()
  }

  func removeTransferredTab(_ id: UUID) {
    closeTabs { $0.close(id, force: true) }
  }

  /// The search filters one folder's listing, so it ends whenever the shown
  /// folder changes.
  func select(tab id: UUID) {
    saveActiveTabState()
    notice = nil
    tabs.select(id)
    syncFromSelectedTab()
    restoreActiveTabState()
    query = ""
    persistTabsIfEnabled()
    reload()
  }

  func selectNeighborTab(_ offset: Int) {
    saveActiveTabState()
    notice = nil
    tabs.selectNeighbor(offset)
    syncFromSelectedTab()
    restoreActiveTabState()
    query = ""
    persistTabsIfEnabled()
    reload()
  }

  func closeTab(_ id: UUID) {
    if tabs.tabs.count <= 1 {
      onCloseWindow?()
      return
    }
    if tabs.tabs.first(where: { $0.id == id })?.isPinned == true {
      NSSound.beep()
      return
    }
    closeTabs { $0.close(id) }
  }

  func reopenClosedTab() {
    saveActiveTabState()
    guard tabs.reopenClosedTab() != nil else { return }
    notice = nil
    syncFromSelectedTab()
    restoreActiveTabState()
    query = ""
    persistTabsIfEnabled()
    reload()
  }

  func reopenClosedTab(at index: Int) {
    saveActiveTabState()
    guard tabs.reopenClosedTab(at: index) != nil else { return }
    notice = nil
    syncFromSelectedTab()
    restoreActiveTabState()
    query = ""
    persistTabsIfEnabled()
    reload()
  }

  func togglePinTab(_ id: UUID) {
    tabs.togglePin(id)
    persistTabsIfEnabled()
  }

  func renameTab(_ id: UUID, title: String?) {
    tabs.rename(id, title: title)
    if id == tabs.selectedID {
      onTitle?(tabs.displayTitle(for: tabs.selected))
    }
    persistTabsIfEnabled()
  }

  func duplicateTab(_ id: UUID) {
    saveActiveTabState()
    tabs.duplicate(id)
    syncFromSelectedTab()
    restoreActiveTabState()
    query = ""
    persistTabsIfEnabled()
    reload()
  }

  func closeOtherTabs(keeping id: UUID) {
    closeTabs { $0.closeOthers(keeping: id) }
  }

  func closeTabsToRight(of id: UUID) {
    closeTabs { $0.closeRight(of: id) }
  }

  func moveTab(_ id: UUID, before targetID: UUID) {
    tabs.move(id, before: targetID)
    persistTabsIfEnabled()
  }

  func moveTab(_ id: UUID, to destination: Int) {
    tabs.move(id, to: destination)
    persistTabsIfEnabled()
  }

  func detachTab(_ id: UUID, at screenPoint: NSPoint? = nil) {
    guard tabs.tabs.count > 1, let tab = tabs.tabs.first(where: { $0.id == id }) else { return }
    let dest = tab.destination
    let fallback = tab.location
    let title = tab.customTitle
    removeTransferredTab(id)
    BrowserController.shared.open(destination: dest, fallbackFolder: fallback, customTitle: title,
                                  newWindow: true, at: screenPoint)
  }

  func downloadICloud(_ urls: [URL]) {
    do {
      try FileOperations.downloadICloud(urls)
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.reload() }
    } catch {
      problem = error.localizedDescription
    }
  }

  func evictICloud(_ urls: [URL]) {
    do {
      try FileOperations.evictICloud(urls)
      reload()
    } catch {
      problem = error.localizedDescription
    }
  }

  /// An alias stands for what it points to, as in Finder.
  private func resolvingAlias(_ entry: FileEntry) -> FileEntry {
    guard !entry.isEvictedICloud else { return entry }
    return FileOperations.aliasTarget(entry.url).map { FileListing.entry($0) } ?? entry
  }

  /// A folder browses; an evicted iCloud file downloads first; otherwise opens
  /// in Barista's app, Viewer, or system default.
  func open(_ entry: FileEntry) { open(resolvingAlias(entry), rules: OpenRules.load()) }

  private func open(_ entry: FileEntry, rules: [OpenRule]) {
    if entry.isEvictedICloud {
      downloadICloud([entry.url])
      return
    }
    if entry.isFolder {
      go(to: entry.url)
    } else {
      FileMetadataStore.shared.recordVisit(entry.url)
      if ViewerPreferences.shared.doubleClickMode == .lastUsed,
         let last = LastUsedApps.lastChoice(for: entry.url) {
        switch last {
        case .baristaViewer:
          if ViewerController.shared.open(entry.url) { return }
        case .app(let app):
          openDocument(entry.url, with: app)
          return
        }
      }
      if let app = OpenRules.app(for: entry.url, in: rules) {
        openDocument(entry.url, with: app)
      } else if ViewerController.shared.open(entry.url) {
        LastUsedApps.recordBaristaViewer(for: entry.url)
      } else if !NSWorkspace.shared.open(entry.url) {
        problem = "Couldn’t open “\(entry.url.lastPathComponent)”. Choose another app in Open With."
      }
    }
  }

  func openSelection() {
    let selected = shown.filter { selection.contains($0.url) }.map(resolvingAlias)
    let downloads = selected.filter(\.isEvictedICloud).map(\.url)
    if !downloads.isEmpty { downloadICloud(downloads) }
    let chosen = selected.filter { !$0.isEvictedICloud }
    let rules = OpenRules.load()
    if chosen.count == 1, let entry = chosen.first {
      open(entry, rules: rules)
      return
    }
    // Each opens after the selected tab, so the last goes in first.
    let folders = chosen.filter(\.isFolder)
    for folder in folders.reversed() {
      tabs.open(folder.url, select: false)
      FileMetadataStore.shared.recordVisit(folder.url)
    }
    if !folders.isEmpty { persistTabsIfEnabled() }
    let files = chosen.filter { !$0.isFolder }
    // Several pictures and movies share one viewer window as tiles.
    let tiled = files.filter { OpenRules.app(for: $0.url, in: rules) == nil && ViewerKind.of($0.url)?.isMedia == true }
      .map(\.url)
    if tiled.count > 1, ViewerController.shared.open(tiled) {
      let opened = Set(tiled)
      files.filter { !opened.contains($0.url) }.forEach { open($0, rules: rules) }
      tiled.forEach { FileMetadataStore.shared.recordVisit($0) }
    } else {
      files.forEach { open($0, rules: rules) }
    }
  }

  /// The toolbar and context menu offer exactly the same local media in
  /// listing order. Cloud placeholders have an explicit download action.
  static func localMediaURLs(_ entries: [FileEntry]) -> [URL] {
    entries.compactMap { entry in
      guard !entry.isFolder, !entry.isEvictedICloud, ViewerKind.of(entry.url)?.isMedia == true else { return nil }
      return entry.url
    }
  }

  /// ⌘Z puts the files back where they were, selected.
  func trashSelection() {
    let urls = Array(selection)
    guard !urls.isEmpty else { return }
    FileOperations.trash(urls, undo: undoManager, target: self) { [weak self] _, restored, problem in
      guard let self else { return }
      if let problem { self.problem = problem }
      if !restored.isEmpty { self.pendingSelection = Set(restored) }
      // The watcher sees the shown folder only; search results can be deeper.
      self.scheduleReload()
    }
  }

  /// Copies the files themselves, so ⌘V in Finder or an editor pastes them.
  func copySelection() {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.writeObjects(Array(selection) as [NSURL])
  }

  /// The selection in list order.
  var selectedURLs: [URL] { shown.map(\.url).filter { selection.contains($0) } }

  /// The selection's info, or the shown folder's when nothing is selected.
  func getInfo() {
    let urls = selectedURLs
    inspecting = urls.isEmpty ? [location] : urls
  }

  /// Makes an untitled folder and starts naming it.
  func newFolder() {
    do {
      let folder = try FileOperations.makeFolder(in: location)
      query = ""
      pendingSelection = [folder]
      renaming = folder
      reload()
    } catch {
      problem = error.localizedDescription
    }
  }

  var boardShown: Bool { workspace != nil && showBoard }

  private func show(_ loaded: Workspace?) {
    if loaded?.root != workspace?.root {
      showBoard = true
      picked = nil
    }
    workspace = loaded
    // Read again, so a file changed under the preview shows the change.
    if let picked, FileManager.default.fileExists(atPath: picked.url.path) {
      pick(picked.url, line: picked.line)
    } else {
      picked = nil
    }
  }

  /// 1-based `line`, which a text preview scrolls to.
  func pick(_ url: URL, line: Int? = nil) {
    var entry = FileListing.entry(url)
    entry.line = line
    picked = entry
  }

  func move(_ tasks: [WorkspaceTask], to target: TaskState) {
    do {
      try TaskFile.set(tasks.filter { $0.state != target }, to: target)
    } catch {
      problem = error.localizedDescription
    }
    reload()
  }

  /// The previous board can remain visible during an asynchronous folder switch.
  func capture(_ title: String, in shelf: Workspace.Shelf, for tasksFile: URL) -> Bool {
    guard let workspace, workspace.root == location, workspace.tasksFile == tasksFile,
          Workspace.tasksFile(in: location) == tasksFile else {
      problem = "Return to the original board to save this draft."
      return false
    }
    do {
      if shelf == .tasks {
        try workspace.capture(task: title)
      } else {
        let url = try workspace.capture(page: title, in: shelf)
        pick(url)
        Editor.edit(url, line: 3)
      }
      reload()
      return true
    } catch {
      problem = "\(error.localizedDescription)\n\nYour draft is still here. Click + or press Return to retry."
      return false
    }
  }

  func makeWorkspace() {
    do {
      try Workspace.make(in: location)
      showBoard = true
    } catch {
      problem = error.localizedDescription
    }
    reload()
  }

  func beginRename(_ url: URL) {
    selection = [url]
    renaming = url
  }

  /// Return renames the one selected item, as in Finder; ⌘O opens it.
  func renameSelection() {
    guard selection.count == 1, let url = selection.first else { return }
    beginRename(url)
  }

  /// A click in the icon view: ⌘ toggles, ⇧ extends from the last click.
  func click(_ url: URL, modifiers: NSEvent.ModifierFlags) {
    let urls = shown.map(\.url)
    if modifiers.contains(.command) {
      selection.formSymmetricDifference([url])
      anchor = url
    } else if modifiers.contains(.shift), let anchor, let from = urls.firstIndex(of: anchor),
              let to = urls.firstIndex(of: url) {
      selection = Set(urls[min(from, to)...max(from, to)])
    } else {
      selection = [url]
      anchor = url
    }
  }

  /// How many icons an up or down arrow skips: a grid's row, a list's one,
  /// and the gallery's strip is a single row that only ← and → move along.
  private var arrowColumns: Int {
    switch layout {
    case .icons: return gridColumns
    case .gallery: return max(1, shown.count)
    case .list, .columns: return 1
    }
  }

  /// An arrow key: across the icon grid, along the gallery's strip, or along a list.
  func moveSelection(keyCode: UInt16) {
    let urls = shown.map(\.url)
    let current = selectedURLs.last.flatMap { urls.firstIndex(of: $0) }
    guard let index = BrowserLayout.step(from: current, count: urls.count,
                                         columns: arrowColumns, keyCode: keyCode)
    else { return }
    selection = [urls[index]]
    anchor = urls[index]
    scrollTarget = urls[index]
  }

  func selectFirst() {
    guard let first = shown.first?.url else { return }
    selection = [first]
    anchor = first
    scrollTarget = first
  }

  func selectLast() {
    guard let last = shown.last?.url else { return }
    selection = [last]
    anchor = last
    scrollTarget = last
  }

  func pageSelection(up: Bool) {
    let urls = shown.map(\.url)
    guard !urls.isEmpty else { return }
    let step = max(1, (layout == .icons ? gridColumns : 1) * 4)
    let current = selectedURLs.last.flatMap { urls.firstIndex(of: $0) } ?? (up ? urls.count - 1 : 0)
    let next = up ? max(0, current - step) : min(urls.count - 1, current + step)
    selection = [urls[next]]
    anchor = urls[next]
    scrollTarget = urls[next]
  }

  /// The one selected folder, which the column view previews and → enters.
  var selectedFolder: URL? {
    guard selection.count == 1 else { return nil }
    return shown.first { selection.contains($0.url) && $0.isFolder }?.url
  }

  func enterSelectedFolder() {
    if let folder = selectedFolder { go(to: folder) }
  }

  /// By path: a folder's row ends in `/`, and the URL a new folder was made
  /// at doesn't.
  func isRenaming(_ url: URL) -> Bool {
    renaming.map { $0.standardizedFileURL.path == url.standardizedFileURL.path } ?? false
  }

  /// Ends the edit for `url` once: Return and losing focus both commit.
  func commitRename(_ url: URL, to name: String) {
    guard isRenaming(url) else { return }
    renaming = nil
    do {
      pendingSelection = [try FileOperations.rename(url, to: name)]
      reload()
    } catch {
      problem = error.localizedDescription
    }
  }

  func duplicateSelection() {
    perform(selectedURLs, operation: FileOperations.duplicate)
  }

  /// An alias of each beside it, selected, as Finder's Make Alias (⌃⌘A).
  func makeAliasSelection() {
    perform(selectedURLs, operation: FileOperations.makeAlias)
  }

  /// The files with the tag `name`, as a sidebar tag shows them.
  func showTag(_ name: String) {
    scope = .tags
    query = name
  }

  func toggleTag(_ tag: FinderTag, on urls: [URL]) {
    TagCatalog.shared.add(tag)
    changeTags { try FinderTags.toggle(tag, on: urls) }
  }

  func removeTags(from urls: [URL]) {
    changeTags { try urls.forEach { try FinderTags.write([], to: $0) } }
  }

  /// Runs a tag change off the main thread, then lists the rows again to show it.
  private func changeTags(_ change: @escaping () throws -> Void) {
    DispatchQueue.global(qos: .userInitiated).async {
      var failure: String?
      do { try change() } catch { failure = error.localizedDescription }
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        if let failure { self.problem = failure }
        self.reload()
      }
    }
  }

  /// Zips the selection beside it and selects the archive.
  func compressSelection() {
    let urls = selectedURLs
    // One archive holds them all, so the operation runs once.
    perform(Array(urls.prefix(1)), operation: { _ in try FileOperations.compress(urls) })
  }

  static let fileURLsOnly: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]

  var canPaste: Bool {
    NSPasteboard.general.canReadObject(forClasses: [NSURL.self], options: Self.fileURLsOnly)
      || NSPasteboard.general.availableType(from: [.png, .tiff, .string]) != nil
  }

  /// Files on the clipboard (copied here or in Finder) copy into this
  /// folder, or move with `move` (⌥⌘V). Copying this folder's own files
  /// duplicates them. Without files, a copied picture, link, or text is
  /// saved here as a new file.
  func paste(move: Bool) {
    let pasteboard = NSPasteboard.general
    let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: Self.fileURLsOnly) as? [URL] ?? []
    if urls.isEmpty {
      guard let content = PastedContent.fromClipboard(pasteboard) else { return NSSound.beep() }
      let target = location
      perform([target], operation: { _ in try content.save(in: target, name: nil) })
      return
    }
    let copied = pasteboard.changeCount
    let target = location
    perform(urls, operation: { url in
      if url.deletingLastPathComponent().standardizedFileURL.path == target.path {
        return move ? url : try FileOperations.duplicate(url)
      }
      return try FileOperations.place(url, in: target, move: move)
    }, then: {
      // Moved files are gone from where the clipboard says, as after Finder's move.
      if move && pasteboard.changeCount == copied { pasteboard.clearContents() }
    })
  }

  /// Runs `operation` on each URL off the main thread, then selects what it
  /// made (or `selecting`) and reports what failed; `then` runs when nothing did.
  private func perform(_ urls: [URL], selecting: URL? = nil, operation: @escaping (URL) throws -> URL,
                       then: (() -> Void)? = nil) {
    guard !urls.isEmpty else { return }
    DispatchQueue.global(qos: .userInitiated).async {
      var made: [URL] = []
      var failures: [String] = []
      for url in urls {
        do { made.append(try operation(url)) } catch { failures.append(error.localizedDescription) }
      }
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        if failures.isEmpty { then?() } else { self.problem = failures.joined(separator: "\n") }
        if let selecting { self.pendingSelection = [selecting] } else if !made.isEmpty { self.pendingSelection = Set(made) }
        self.reload()
      }
    }
  }

  /// Search results come from many folders, so a drop on them has no one
  /// place to go; a row dragged a little and let go would move out of its own.
  var acceptsDrops: Bool { !isDeepSearch && !tabs.selected.destination.isVirtual }

  /// Files dropped on any view; `destination` defaults to `location`, and
  /// holding `Option` copies/duplicates instead of moving.
  func drop(_ providers: [NSItemProvider], into destination: URL? = nil, forceCopy: Bool? = nil) -> Bool {
    let dest = destination ?? location
    guard destination != nil || acceptsDrops else { return false }
    let copyHeld = forceCopy ?? NSEvent.modifierFlags.contains(.option)
    var urls: [URL] = []
    var pasted: [(PastedContent, String?)] = []
    let group = DispatchGroup()
    for provider in providers {
      group.enter()
      if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
          DispatchQueue.main.async {
            if let url { urls.append(url) }
            group.leave()
          }
        }
      } else {
        // A picture, link, or text from another app becomes a new file.
        let name = provider.suggestedName
        PastedContent.load(provider) { content in
          DispatchQueue.main.async {
            if let content { pasted.append((content, name)) }
            group.leave()
          }
        }
      }
    }
    group.notify(queue: .main) { [weak self] in
      guard let self else { return }
      if !urls.isEmpty { self.receive(DragTransfer.resolve(loaded: urls), into: dest, copy: copyHeld) }
      for (content, name) in pasted {
        self.perform([dest], operation: { _ in try content.save(in: dest, name: name) })
      }
    }
    return true
  }

  /// Dropped files move within a volume and copy across volumes, or copy/duplicate
  /// all selected files when `copy` (Option key) is requested.
  func receive(_ urls: [URL], into destination: URL? = nil, copy: Bool? = nil) {
    let target = (destination ?? location).standardizedFileURL
    guard destination != nil || acceptsDrops else { return }
    let forceCopy = copy ?? NSEvent.modifierFlags.contains(.option)
    func volume(_ url: URL) -> AnyHashable? {
      (try? url.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? AnyHashable
    }
    let here = volume(target)
    var unique: [URL] = []
    var seen = Set<String>()
    for url in urls.map(\.standardizedFileURL) where seen.insert(url.path).inserted {
      unique.append(url)
    }
    let transfers = unique.filter { url in
      let sameFolder = url.deletingLastPathComponent().standardizedFileURL.path == target.path
      return forceCopy || !sameFolder
    }
    perform(transfers, operation: { url in
      let sameFolder = url.deletingLastPathComponent().standardizedFileURL.path == target.path
      if sameFolder {
        return try FileOperations.duplicate(url)
      }
      let shouldMove = !forceCopy && here != nil && volume(url) == here
      return try FileOperations.place(url, in: target, move: shouldMove)
    })
  }

  /// Ejects `volume`, leaving it first when it's shown, as Finder does.
  func eject(_ volume: Volume) {
    VolumeMonitor.eject(volume, done: { [weak self] in
      guard let self, self.location.isWithin(volume.url) else { return }
      self.go(to: FileManager.default.homeDirectoryForCurrentUser)
    }, failed: { [weak self] in self?.problem = $0 })
  }

  /// Mounts a remote, or remounts one whose server stopped answering, and
  /// opens it.
  func connect(_ remote: RemoteMount) {
    VolumeMonitor.shared.connect(remote, done: { [weak self] in self?.go(to: remote.url) },
                                 failed: { [weak self] in self?.problem = $0 })
  }

  /// ⌘E: the selected volumes, else the one the shown folder is on.
  func ejectSelectionOrShown() {
    let volumes = VolumeMonitor.shared.volumes
    let picked = volumes.filter { volume in selection.contains { $0.standardizedFileURL.path == volume.url.path } }
    let targets = picked.isEmpty ? Volume.holding(location, in: volumes).map { [$0] } ?? [] : picked
    targets.filter(\.canEject).forEach(eject)
  }

  /// Finder's Copy as Pathname (⌥⌘C): the selection, or the shown folder.
  func copyPathnames() {
    let urls = selectedURLs.isEmpty ? [location] : selectedURLs
    copyText(urls.map(\.path).joined(separator: "\n"))
  }

  /// Finder's New Folder with Selection (⌃⌘N): the selected items go into a
  /// new folder, which is then named.
  func newFolderWithSelection() {
    let urls = selectedURLs
    guard !urls.isEmpty, !isDeepSearch else { return }
    do {
      let folder = try FileOperations.makeFolder(in: location, named: "New Folder With Items")
      perform(urls, selecting: folder, operation: { try FileOperations.place($0, in: folder, move: true) },
              then: { [weak self] in self?.renaming = folder })
    } catch {
      problem = error.localizedDescription
    }
  }

  /// Typing a name selects the first row it starts, as in Finder; a pause
  /// of a second starts a new name.
  func typeSelect(_ characters: String) {
    let now = Date()
    typed = now.timeIntervalSince(typedAt) > 1 ? characters : typed + characters
    typedAt = now
    guard let match = shown.first(where: { $0.name.lowercased().hasPrefix(typed.lowercased()) }) else { return }
    selection = [match.url]
    anchor = match.url
    scrollTarget = match.url
  }

  /// Finder's Go menu: shortcut, title, and place. ⌘ is implied.
  static let goPlaces: [(key: String, modifiers: NSEvent.ModifierFlags, title: String, url: URL)] = {
    let home = FileManager.default.homeDirectoryForCurrentUser
    return [
      ("c", .shift, "Computer", URL(fileURLWithPath: "/Volumes")),
      ("h", .shift, "Home", home),
      ("d", .shift, "Desktop", home.appendingPathComponent("Desktop")),
      ("o", .shift, "Documents", home.appendingPathComponent("Documents")),
      ("l", .option, "Downloads", home.appendingPathComponent("Downloads")),
      ("a", .shift, "Applications", URL(fileURLWithPath: "/Applications")),
      ("u", .shift, "Utilities", URL(fileURLWithPath: "/Applications/Utilities")),
      ("l", .shift, "Library", home.appendingPathComponent("Library")),
      ("i", .control, "iCloud Drive", home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")),
    ]
  }()
}

// MARK: Views

private enum BrowserViewSegment: Hashable {
  case board
  case layout(BrowserLayout)
}

struct BrowserView: View {
  @ObservedObject var state: BrowserState
  @ObservedObject private var volumes = VolumeMonitor.shared
  @ObservedObject private var places = PlacesMonitor.shared
  @ObservedObject private var sidebarPrefs = SidebarPreferences.shared
  @ObservedObject private var collections = CollectionStore.shared
  @ObservedObject private var tags = TagCatalog.shared
  @ObservedObject private var hub = HubModel.shared
  @ObservedObject private var metadata = FileMetadataStore.shared
  @ObservedObject private var vault = FolderVaultStore.shared
  /// Keeps visited virtual workspaces warm-mounted so mode switching is <16ms instant.
  @State private var visitedVirtual: Set<String> = []
  /// The collection row files are being dragged over.
  @State private var collectionTarget: String?
  @State private var tabDrag: (id: UUID, translation: CGSize)?
  /// The tab being carried out of the strip, dimmed until the drag ends.
  @State private var tornOut: UUID?
  @State private var tabFrames: [UUID: CGRect] = [:]
  @State private var hoveredTabID: UUID?
  @FocusState private var searchFocused: Bool
  /// In a narrow window, the search field's own row under the toolbar.
  @State private var searchRow = false
  @AppStorage("BaristaFilesSidebarWidth", store: BaristaDefaults.shared) private var sidebarWidth = 180.0
  @AppStorage("BaristaFilesPreviewWidth", store: BaristaDefaults.shared) private var previewWidth = 320.0
  /// Sidebar sections closed by their header's chevron, one per line.
  @AppStorage(BrowserSidebarSections.collapsedDefaultsKey, store: BaristaDefaults.shared) private var collapsedSections = ""
  @State private var width: CGFloat = 1000
  static var surface: Color { SidebarPreferences.shared.resolvedTheme.surface }
  private static let sidebarWidths: ClosedRange<Double> = 180...540
  private static let previewWidths: ClosedRange<Double> = 240...920

  var body: some View {
    let theme = sidebarPrefs.resolvedTheme
    VStack(spacing: 0) {
      toolbar
      if state.showTabBar || state.tabs.tabs.count > 1 { tabStrip }
      if state.showViewBar { viewBar }
      if tight && (searchRow || !state.query.isEmpty) {
        searchField.padding(.horizontal, sidebarPrefs.scaled(10)).padding(.vertical, sidebarPrefs.scaled(5))
      }
      if !state.query.isEmpty, !state.hubShown, !state.infraShown, !state.afsShown, !state.studioShown { scopeBar }
      if let notice = state.notice, !state.hubShown, !state.infraShown, !state.afsShown, !state.studioShown { noticeBar(notice) }
      Divider()
      GeometryReader { geometry in
        // A tiled window can be narrow: the panes give way so the list keeps room.
        let total = geometry.size.width
        let side = state.showSidebar ? min(sidebarWidth, total * 0.35) : 0
        let showingPreview = state.showPreview && !state.hubShown && !state.infraShown && !state.afsShown && !state.studioShown
        let preview = showingPreview ? min(previewWidth, max(160, total - side - 320)) : 0
        HStack(spacing: 0) {
          if state.showSidebar {
            sidebar
              .frame(width: side)
              .background(theme.sidebarSurface)
            PaneHandle(width: $sidebarWidth, range: Self.sidebarWidths, direction: 1)
          }
          listing.frame(maxWidth: .infinity)
          if showingPreview {
            PaneHandle(width: $previewWidth, range: Self.previewWidths, direction: -1)
            BrowserPreview(entry: selectedEntry, state: state)
              .frame(width: preview)
          }
        }
      }
      if !state.boardShown, !state.hubShown, !state.infraShown, !state.afsShown, !state.studioShown, !state.selection.isEmpty { selectionActionBar }
      Divider()
      statusBar
    }
    .ignoresSafeArea(edges: .top)
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    // One surface under the sidebar, list, and preview.
    .scrollContentBackground(.hidden)
    .background(theme.surface)
    .tint(theme.accent)
    .preferredColorScheme(theme.colorScheme)
    .baristaScaledUI(sidebarPrefs.uiScale)
    .overlay(alignment: .bottom) {
      if sidebarPrefs.showZoomHUD {
        HStack(spacing: 6) {
          Image(systemName: "magnifyingglass")
          Text("UI Zoom \(sidebarPrefs.uiScalePercent)%")
            .fontWeight(.semibold).monospacedDigit()
          Text("· ⌘0 to reset")
            .foregroundStyle(.secondary)
        }
        .font(.caption)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
        .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
        .padding(.bottom, 34)
        .transition(.opacity.combined(with: .scale(scale: 0.94)))
        .allowsHitTesting(false)
      }
    }
    .animation(.easeOut(duration: 0.16), value: sidebarPrefs.showZoomHUD)
    .onChange(of: state.focusSearch) {
      if tight { searchRow = true }
      DispatchQueue.main.async { searchFocused = true }
    }
    .onChange(of: state.hubShown) { _, shown in if shown { visitedVirtual.insert("hub") } }
    .onChange(of: state.infraShown) { _, shown in if shown { visitedVirtual.insert("infra") } }
    .onChange(of: state.afsShown) { _, shown in if shown { visitedVirtual.insert("afs") } }
    .onChange(of: state.studioShown) { _, shown in if shown { visitedVirtual.insert("studio") } }
    .onAppear {
      BrowserState.refreshSidebarMonitorsIfStale(force: true)
      if state.hubShown { visitedVirtual.insert("hub") }
      if state.infraShown { visitedVirtual.insert("infra") }
      if state.afsShown { visitedVirtual.insert("afs") }
      if state.studioShown { visitedVirtual.insert("studio") }
      if state.hubShown {
        hub.appeared()
      } else {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
          tags.refresh()
          hub.appeared()
        }
      }
    }
    .sheet(isPresented: $state.jumping) { JumpView(state: state) }
    .sheet(isPresented: $state.deduping) { DedupeSheetView(state: state) }
    .sheet(isPresented: Binding(get: { state.storageSheetFolder != nil }, set: { if !$0 { state.storageSheetFolder = nil } })) {
      if let folder = state.storageSheetFolder {
        FolderStorageSheet(
          folder: folder,
          onRefresh: { state.reload() },
          onReveal: { url in
            state.go(to: url.deletingLastPathComponent(), selecting: url)
          }
        )
      }
    }
    .sheet(isPresented: Binding(get: { state.vaultSheetAction != nil }, set: { if !$0 { state.vaultSheetAction = nil } })) {
      if let action = state.vaultSheetAction {
        FolderVaultSheet(action: action) {
          state.reload()
        }
      }
    }
    .sheet(isPresented: Binding(get: { !state.inspecting.isEmpty }, set: { if !$0 { state.inspecting = [] } })) {
      GetInfoView(urls: state.inspecting, repo: state.git?.root) { state.inspecting = [] }
    }
    .alert("Barista Files", isPresented: Binding(get: { state.problem != nil },
                                                 set: { if !$0 { state.problem = nil } })) {
      Button("OK", role: .cancel) {}
    } message: {
      Text(state.problem ?? "")
    }
  }

  private var selectedEntry: FileEntry? {
    if state.boardShown { return state.picked }
    return state.selection.count == 1 ? state.shown.first { state.selection.contains($0.url) } : nil
  }

  /// The toolbar and tab strip above the listing, in points.
  static let chromeHeight: CGFloat = 74

  static func toolbarHeight(uiScale: Double) -> CGFloat {
    max(48, (48 * CGFloat(uiScale)).rounded())
  }

  static func tabStripHeight(uiScale: Double) -> CGFloat {
    max(34, (36 * CGFloat(uiScale)).rounded())
  }

  static func viewBarHeight(uiScale: Double) -> CGFloat {
    max(38, (40 * CGFloat(uiScale)).rounded())
  }

  /// Under this width (scaled by `uiScale`) the search field gets its own row and the view
  /// picker folds into a menu, so the sidebar button never moves even when zoomed in.
  private var tight: Bool { width < max(680, 720 * CGFloat(sidebarPrefs.uiScale)) }

  /// The toolbar: navigation pinned at the left beside the window buttons,
  /// then the folder, view, sort, and search. A narrow window folds the
  /// right-hand controls before anything slides under the window buttons.
  private var toolbar: some View {
    let uiScale = sidebarPrefs.uiScale
    let compact = width < max(820, 880 * CGFloat(uiScale))
    let tight = self.tight
    let buttonStyle = ChromeButtonStyle.toolbar(uiScale: uiScale)
    let smallChrome = buttonStyle.size
    let symbolSize = buttonStyle.symbol
    let pickerControlSize: ControlSize = uiScale >= 1.25 ? .large : (uiScale < 0.9 ? .small : .regular)
    return HStack(spacing: sidebarPrefs.scaled(8).rounded()) {
      HStack(spacing: 2) {
        Button { state.showSidebar.toggle() } label: { Image(systemName: "sidebar.left") }
          .buttonStyle(ChromeButtonStyle.toolbar(uiScale: uiScale, active: state.showSidebar))
          .help("Sidebar (⌥⌘S)")
        Divider().frame(height: sidebarPrefs.scaled(16).rounded()).padding(.horizontal, 2)
        Button(action: state.back) { Image(systemName: "chevron.left") }
          .disabled(!state.tabs.selected.canGoBack).help("Back (⌘[)")
        Button(action: state.forward) { Image(systemName: "chevron.right") }
          .disabled(!state.tabs.selected.canGoForward).help("Forward (⌘])")
        Button(action: state.up) { Image(systemName: "arrow.up") }
          .disabled(state.tabs.selected.parent == nil).help("Enclosing Folder (⌘↑)")
      }
      .fixedSize()

      FolderTitle(destination: state.tabs.selected.destination, location: state.location,
                  maxWidth: tight ? 120 : compact ? 180 : 300,
                  uiScale: CGFloat(uiScale)) { state.go(to: $0) }

      Spacer(minLength: 8)

      let segment = Binding<BrowserViewSegment?> {
        if state.hubShown || state.infraShown || state.afsShown || state.studioShown { return nil }
        if state.boardShown { return .board }
        return .layout(state.layout)
      } set: { picked in
        state.hubShown = false
        state.infraShown = false
        state.afsShown = false
        state.studioShown = false
        switch picked {
        case .board: state.showBoard = true
        case .layout(let layout): state.layout = layout
        case nil: break
        }
      }
      HStack(spacing: sidebarPrefs.scaled(6).rounded()) {
        if tight {
          Menu {
            Picker("View", selection: segment) {
              if state.workspace != nil {
                Label("Board", systemImage: "checklist").tag(BrowserViewSegment?.some(.board))
              }
              ForEach(BrowserLayout.allCases) {
                Label($0.title, systemImage: $0.symbol).tag(BrowserViewSegment?.some(.layout($0)))
              }
            }
            .pickerStyle(.inline)
          } label: {
            let sym = state.hubShown ? "sparkles"
              : (state.infraShown ? "cpu"
                 : (state.afsShown ? "square.stack.3d.up"
                    : (state.studioShown ? "camera.aperture"
                       : (state.boardShown ? "checklist" : state.layout.symbol))))
            ScaledSymbol.image(sym, pointSize: symbolSize)
              .frame(width: smallChrome.width, height: smallChrome.height)
              .contentShape(Rectangle())
          }
          .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
          .help(state.hubShown ? "Agent Hub"
                : (state.infraShown ? "Infra & Trainings"
                   : (state.afsShown ? "AFS Explorer"
                      : (state.studioShown ? "AI Media Studio" : "View: \(state.layout.title)"))))
        } else {
          Picker("View", selection: segment) {
            if state.workspace != nil {
              Image(systemName: "checklist").accessibilityLabel("Board").help("View as Board")
                .tag(BrowserViewSegment?.some(.board))
            }
            ForEach(BrowserLayout.allCases) {
              Image(systemName: $0.symbol).help("View \($0.title)").tag(BrowserViewSegment?.some(.layout($0)))
            }
          }
          .pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(pickerControlSize)
          .help(BrowserLayout.pickerHelp(board: state.workspace != nil))
        }

        Menu {
          ForEach(FileSortKey.allCases) { key in
            Button {
              if state.sortKey == key {
                state.ascending.toggle()
              } else {
                state.sortKey = key
                state.ascending = key.ascendsByDefault
              }
            } label: {
              if state.sortKey == key {
                Label("\(key.title) (\(state.ascending ? "Ascending" : "Descending"))", systemImage: "checkmark")
              } else {
                Text(key.title)
              }
            }
          }
          Divider()
          Button(state.ascending ? "Sort Descending" : "Sort Ascending") { state.ascending.toggle() }
        } label: {
          ScaledSymbol.image("arrow.up.arrow.down", pointSize: symbolSize)
            .frame(width: smallChrome.width, height: smallChrome.height)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Sort by \(state.sortKey.title)")
      }

      HStack(spacing: 4) {
        if tight {
          Button {
            searchRow.toggle()
            if searchRow { DispatchQueue.main.async { searchFocused = true } } else { state.query = "" }
          } label: { Image(systemName: "magnifyingglass") }
            .buttonStyle(ChromeButtonStyle.toolbar(uiScale: uiScale, active: searchRow || !state.query.isEmpty))
            .help("Search (⌘F)")
        } else {
          searchField.frame(width: min(380, max(160, sidebarPrefs.scaled(compact ? 148 : 210).rounded())))
        }

        if !compact {
          Button(action: state.newFolder) { Image(systemName: "folder.badge.plus") }
            .disabled(state.tabs.selected.destination.isVirtual)
            .help("New Folder (⇧⌘N)")
        }

        Button { state.showViewBar.toggle() } label: {
          Image(systemName: state.kindFilter != .all
                ? "line.3.horizontal.decrease.circle.fill"
                : "line.3.horizontal.decrease.circle")
        }
        .buttonStyle(ChromeButtonStyle.toolbar(uiScale: uiScale, active: state.showViewBar || state.kindFilter != .all))
        .help("Filter & Actions Bar (⇧⌘V)")

        Menu {
          Button("Jump to Folder… (⌘K)") { state.jumping = true }
          Button {
            state.storageSheetFolder = state.location
          } label: {
            Label("Storage & True Duplicates… (⇧⌥⌘D)", systemImage: "internaldrive")
          }
          .disabled(state.tabs.selected.destination.isVirtual)
          Button("New Folder (⇧⌘N)") { state.newFolder() }
            .disabled(state.tabs.selected.destination.isVirtual)
          Button("New Tab (⌘T)") { state.newTab(at: state.location) }
          Button("Reopen Closed Tab (⇧⌘T)") { state.reopenClosedTab() }
            .disabled(state.tabs.recentlyClosed.isEmpty)
          if !state.hubShown && !state.infraShown && !state.afsShown && !state.studioShown {
            let folderStarred = metadata.isStarred(state.location)
            Button(state.selection.isEmpty
                   ? (folderStarred ? "Unstar Current Folder (⌘B)" : "Star Current Folder (⌘B)")
                   : "Star / Unstar Selection (⌘B)") {
              state.toggleStarSelectionOrCurrent()
            }
            Divider()
            Button("Set Current Folder as Startup Folder") {
              sidebarPrefs.setStartupFolder(state.location)
            }
            if let existingVault = vault.record(covering: state.location) {
              if !vault.isLocked(existingVault) {
                Button("Lock Protected Folder Now") {
                  vault.lock(existingVault)
                  state.reload()
                }
              }
              Button("Remove Password Protection…") {
                state.vaultSheetAction = .remove(existingVault)
              }
            } else {
              Button("Password-Protect Current Folder…") {
                state.vaultSheetAction = .protect(state.location)
              }
            }
            Divider()
            Button("Save Filter & View for This Folder") { state.saveCustomFilterForCurrentFolder() }
            Button("Use This View as Default for All Folders") { state.useAsDefaults() }
            Button("Reset Folder View to Finder .DS_Store") { state.resetFolderViewToFinder() }
          }
          Divider()
          Toggle("Show Hidden Files", isOn: Binding(get: { state.hidden }, set: { _ in
            state.hidden.toggle()
            state.reload()
          }))
          Toggle("Always Show Tab Bar (⌥⌘T)", isOn: $state.showTabBar)
          Toggle("Show Filter Bar (⇧⌘V)", isOn: $state.showViewBar)
          Toggle("Calculate Folder Sizes", isOn: $state.measuringSizes)
          Menu("UI Zoom (\(sidebarPrefs.uiScalePercent)%)") {
            Button("Zoom In (⌘+)") { sidebarPrefs.stepUIScale(1) }.disabled(!sidebarPrefs.canZoomInUI)
            Button("Zoom Out (⌘-)") { sidebarPrefs.stepUIScale(-1) }.disabled(!sidebarPrefs.canZoomOutUI)
            Button("Actual UI Size (⌘0)") { sidebarPrefs.resetUIScale() }.disabled(sidebarPrefs.uiScale == 1.0)
            Divider()
            ForEach(SidebarPreferences.zoomPresets, id: \.label) { preset in
              Button(preset.label) { sidebarPrefs.uiScale = preset.scale }
            }
          }
          Menu("Theme (\(sidebarPrefs.themePreset.title))") {
            ForEach(BaristaThemePreset.allCases) { preset in
              Button {
                sidebarPrefs.themePreset = preset
              } label: {
                if sidebarPrefs.themePreset == preset {
                  Label(preset.title, systemImage: "checkmark")
                } else {
                  Text(preset.title)
                }
              }
            }
            Divider()
            Picker("Appearance", selection: $sidebarPrefs.appearanceMode) {
              ForEach(BaristaAppearanceMode.allCases) { mode in
                Text(mode.title).tag(mode)
              }
            }
            Divider()
            Button("Theme & Text Size Settings…") { SettingsWindowController.shared.show(tab: .files) }
          }
          if state.layout.showsIcons && !state.boardShown {
            Divider()
            Button("Larger Icons") { state.stepIconSize(1) }
            Button("Smaller Icons") { state.stepIconSize(-1) }
            Button("Reset Icon Size") { state.resetIconSize() }
            Toggle("Icons Follow Window Width", isOn: $state.iconsFollowWidth)
          }
          if state.layout == .icons || state.layout == .gallery {
            Picker("Picture Thumbnails", selection: $state.iconShape) {
              ForEach(IconShape.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
            }
          }
          if tight {
            Divider()
            Button("Window: Float, Tile, Level, Size…") { state.onWindowMenu?() }
          }
        } label: {
          ScaledSymbol.image("ellipsis.circle", pointSize: symbolSize)
            .frame(width: smallChrome.width, height: smallChrome.height)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More Actions & View Options")

        Button { state.showPreview.toggle() } label: { Image(systemName: "sidebar.right") }
          .buttonStyle(ChromeButtonStyle.toolbar(uiScale: uiScale, active: state.showPreview))
          .help("Preview Pane (⇧⌘P); Space opens Quick Look")
        if !tight {
          Button { state.onWindowMenu?() } label: { Image(systemName: "macwindow") }
            .help("Window: float or tile, level, size (yabai)")
        }
      }
      .fixedSize()
    }
    .buttonStyle(buttonStyle)
    // Clear of the window buttons, aligned vertically in the titlebar header.
    .padding(.leading, 80)
    .padding(.trailing, 10)
    // Wider than the window, the row is cut at the right; centered, it
    // would push the sidebar button under the window buttons.
    .frame(maxWidth: .infinity, alignment: .leading)
    .frame(height: Self.toolbarHeight(uiScale: uiScale))
    .clipped()
    .background(Color.primary.opacity(0.015))
  }

  private var searchField: some View {
    HStack(spacing: sidebarPrefs.scaled(6)) {
      Image(systemName: "magnifyingglass")
        .font(.system(size: max(12, sidebarPrefs.scaled(13))))
        .foregroundStyle(.secondary)
      TextField("Search", text: $state.query)
        .textFieldStyle(.plain)
        .font(.system(size: max(12, sidebarPrefs.scaled(13.5))))
        .focused($searchFocused)
        .onExitCommand {
          state.query = ""
          searchRow = false
        }
      if !state.query.isEmpty {
        Button { state.query = "" } label: {
          Image(systemName: "xmark.circle.fill")
            .font(.system(size: max(12, sidebarPrefs.scaled(13))))
            .foregroundStyle(.secondary)
            .frame(width: max(24, sidebarPrefs.scaled(24)), height: max(24, sidebarPrefs.scaled(24)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
      }
    }
    .padding(.horizontal, sidebarPrefs.scaled(10))
    .frame(minHeight: max(30, sidebarPrefs.scaled(32).rounded()))
    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.10)))
    .help("Search (⌘F); ⇧⌘F searches file contents; Escape clears")
  }

  /// An agent's note about what it opened, until dismissed or the folder changes.
  private func noticeBar(_ notice: BrowserNotice) -> some View {
    HStack(spacing: sidebarPrefs.scaled(8)) {
      Image(systemName: "sparkles").foregroundStyle(Color.accentColor)
      Text(notice.from).fontWeight(.semibold)
      Text(notice.note ?? "wants you to look at \(notice.url.lastPathComponent)")
        .lineLimit(2).foregroundStyle(.secondary)
      Spacer(minLength: 8)
      if ViewerKind.of(notice.url) != nil {
        Button("Open") { ViewerController.shared.open([notice.url]) }
          .controlSize(sidebarPrefs.uiScale >= 1.25 ? .regular : .small)
      }
      Button { state.notice = nil } label: { Image(systemName: "xmark") }
        .buttonStyle(.borderless).help("Dismiss")
    }
    .font(.system(size: sidebarPrefs.scaled(12)))
    .padding(.horizontal, sidebarPrefs.scaled(12))
    .padding(.vertical, sidebarPrefs.scaled(6))
    .background(Color.accentColor.opacity(0.1))
  }

  private var scopeBar: some View {
    HStack(spacing: sidebarPrefs.scaled(8)) {
      Text("Search").foregroundStyle(.secondary)
      Picker("Search", selection: $state.scope) {
        ForEach(SearchScope.allCases) { Text($0.title).tag($0) }
      }
      .pickerStyle(.segmented).labelsHidden().fixedSize()
      .controlSize(sidebarPrefs.uiScale >= 1.25 ? .regular : .small)
      .help("Subfolders matches names with fd; Contents matches text with rg. Both skip what .gitignore "
            + "ignores unless hidden files are shown. Tags finds the files with that tag anywhere, with Spotlight.")
      if state.searching { ProgressView().controlSize(.small) }
      Spacer()
      if let note = state.searchNote { Text(note).foregroundStyle(.secondary) }
    }
    .font(.system(size: sidebarPrefs.scaled(12)))
    .padding(.horizontal, sidebarPrefs.scaled(10))
    .frame(height: sidebarPrefs.scaled(26).rounded())
  }

  private func tabSymbol(for tab: BrowserTab) -> String {
    switch tab.destination {
    case .folder(let url):
      return sidebarPrefs.symbol(for: url)
    case .hub, .infra, .afs, .studio, .smart:
      return tab.destination.symbol
    }
  }

  private var tabStrip: some View {
    let uiScale = sidebarPrefs.uiScale
    let theme = sidebarPrefs.resolvedTheme
    let tabs = state.tabs.tabs
    let selectedID = state.tabs.selectedID
    let trailingReserve = sidebarPrefs.scaled(68).rounded()

    return GeometryReader { geometry in
      let availableWidth = max(0, geometry.size.width - trailingReserve)
      let pinnedTotal = tabs.filter(\.isPinned).reduce(CGFloat(0)) { partial, tab in
        partial + (tab.customTitle != nil ? sidebarPrefs.scaled(86) : sidebarPrefs.scaled(42))
      }
      let unpinnedCount = tabs.filter { !$0.isPinned }.count
      let separatorsWidth = CGFloat(max(0, tabs.count - 1))
      let remainingWidth = max(0, availableWidth - pinnedTotal - separatorsWidth - 12)
      let minRegular = sidebarPrefs.scaled(108)
      let maxRegular = sidebarPrefs.scaled(230)
      let regularWidth: CGFloat = unpinnedCount > 0
        ? min(maxRegular, max(minRegular, floor(remainingWidth / CGFloat(unpinnedCount))))
        : minRegular

      HStack(spacing: 4) {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 0) {
            ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
              let tabWidth = tab.isPinned
                ? (tab.customTitle != nil ? sidebarPrefs.scaled(86) : sidebarPrefs.scaled(42))
                : regularWidth
              tabItemView(index: index, tab: tab, width: tabWidth, theme: theme)
              if index < tabs.count - 1,
                 tab.id != selectedID,
                 tabs[index + 1].id != selectedID {
                Rectangle()
                  .fill(Color.primary.opacity(0.09))
                  .frame(width: 1, height: sidebarPrefs.scaled(14).rounded())
                  .padding(.horizontal, 1)
              }
            }
            Color.clear
              .frame(minWidth: 20, maxWidth: .infinity, minHeight: sidebarPrefs.scaled(22))
              .contentShape(Rectangle())
              .onTapGesture(count: 2) { state.newTab(at: state.location) }
              .help("Double-click to open a new tab (⌘T)")
          }
          .frame(minWidth: max(0, availableWidth), alignment: .leading)
          .padding(.horizontal, 6)
          .coordinateSpace(name: "tabStrip")
        }

        HStack(spacing: 4) {
          Button { state.newTab(at: state.location) } label: {
            Image(systemName: "plus")
          }
          .buttonStyle(ChromeButtonStyle(size: CGSize(width: max(26, sidebarPrefs.scaled(28).rounded()),
                                                      height: max(24, sidebarPrefs.scaled(26).rounded())),
                                         symbol: sidebarPrefs.scaled(12.5)))
          .help("New Tab (⌘T)")

          Menu {
            ForEach(tabs) { tab in
              Button {
                state.select(tab: tab.id)
              } label: {
                let prefix = tab.isPinned ? "📌 " : ""
                let title = prefix + state.tabs.displayTitle(for: tab)
                if tab.id == selectedID {
                  Label(title, systemImage: "checkmark")
                } else {
                  Label(title, systemImage: tabSymbol(for: tab))
                }
              }
            }
            Divider()
            if let lastClosed = state.tabs.recentlyClosed.last {
              Button("Reopen “\(state.tabs.displayTitle(for: lastClosed))” (⇧⌘T)") {
                state.reopenClosedTab()
              }
            } else {
              Button("Reopen Closed Tab (⇧⌘T)") { state.reopenClosedTab() }
                .disabled(true)
            }
            if !state.tabs.recentlyClosed.isEmpty {
              Menu("Recently Closed") {
                ForEach(Array(state.tabs.recentlyClosed.enumerated().reversed()), id: \.offset) { offset, closedTab in
                  Button {
                    state.reopenClosedTab(at: offset)
                  } label: {
                    Label(state.tabs.displayTitle(for: closedTab), systemImage: tabSymbol(for: closedTab))
                  }
                }
              }
            }
          } label: {
            ScaledSymbol.image("chevron.down", pointSize: sidebarPrefs.scaled(11.5), weight: .semibold)
              .frame(width: max(26, sidebarPrefs.scaled(28).rounded()), height: max(24, sidebarPrefs.scaled(26).rounded()))
              .contentShape(Rectangle())
          }
          .menuStyle(.borderlessButton)
          .menuIndicator(.hidden)
          .fixedSize()
          .help("Open Tabs & Recently Closed")
        }
        .padding(.trailing, 6)
      }
    }
    .font(.system(size: sidebarPrefs.scaled(12)))
    .frame(height: Self.tabStripHeight(uiScale: uiScale))
    .background(Color.primary.opacity(0.025))
  }

  /// Toggleable top Filter & Actions Bar: kind filters, git/project actions, icon sizing, and quick toggles.
  private var viewBar: some View {
    let uiScale = sidebarPrefs.uiScale
    let smallStyle = ChromeButtonStyle.small(uiScale: uiScale)
    let pillFont = Font.system(size: sidebarPrefs.scaled(11), weight: .medium)
    let showsListingControls = !state.hubShown && !state.infraShown && !state.afsShown && !state.studioShown && !state.boardShown
    let showKinds = showsListingControls && sidebarPrefs.viewBarShowKindFilters
    let showGit = showsListingControls && sidebarPrefs.viewBarShowGitActions
    let showIcons = showsListingControls && state.layout.showsIcons && sidebarPrefs.viewBarShowIconSizing
    let showQuick = showsListingControls && sidebarPrefs.viewBarShowQuickToggles

    return VStack(spacing: 0) {
      Divider().opacity(0.55)
      HStack(spacing: sidebarPrefs.scaled(6)) {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: sidebarPrefs.scaled(8)) {
            if showKinds {
              HStack(spacing: sidebarPrefs.scaled(3)) {
                ForEach(BrowserKindFilter.allCases) { filter in
                  ViewBarPillButton(
                    title: filter.title,
                    symbol: filter.symbol,
                    active: state.kindFilter == filter,
                    uiScale: uiScale,
                    help: "Show \(filter.title) Items"
                  ) {
                    state.kindFilter = filter
                  }
                }
              }
            }

            if showGit {
              if showKinds { viewBarDivider }
              viewBarGitAndProjectActions(uiScale: uiScale, smallStyle: smallStyle)
            }

            if showIcons {
              if showKinds || showGit { viewBarDivider }
              HStack(spacing: sidebarPrefs.scaled(4)) {
                Button { state.stepIconSize(-1) } label: { Image(systemName: "minus") }
                  .buttonStyle(smallStyle)
                  .disabled(state.iconSize <= (FolderView.iconSizes.first ?? 32))
                  .help("Smaller Icons (⌥⌘-)")

                Slider(value: Binding(get: { Double(FolderView.iconStep(of: state.iconSize)) },
                                      set: { state.iconSize = FolderView.iconSizes[Int($0.rounded())] }),
                       in: 0...Double(FolderView.iconSizes.count - 1), step: 1)
                  .controlSize(sidebarPrefs.uiScale >= 1.25 ? .regular : .small)
                  .frame(width: sidebarPrefs.scaled(96).rounded())
                  .help("Icon size: \(Int(state.iconSize)) pt (⌥⌘- and ⌥⌘+, or pinch)")

                Button { state.stepIconSize(1) } label: { Image(systemName: "plus") }
                  .buttonStyle(smallStyle)
                  .disabled(state.iconSize >= (FolderView.iconSizes.last ?? 512))
                  .help("Larger Icons (⌥⌘+ or ⌥⌘=)")

                ViewBarPillButton(
                  title: "\(Int(state.iconSize)) pt",
                  active: false,
                  uiScale: uiScale,
                  monospaced: true,
                  help: "Reset Icon Size to 64 pt (⌥⌘0)"
                ) {
                  state.resetIconSize()
                }

                Button { state.iconsFollowWidth.toggle() } label: {
                  Image(systemName: "arrow.left.and.right")
                }
                .buttonStyle(ChromeButtonStyle.small(uiScale: uiScale, active: state.iconsFollowWidth))
                .help("Auto-Fit Icons to Window Width")
              }
            }

            Spacer(minLength: sidebarPrefs.scaled(6))

            if showQuick {
              if showKinds || showGit || showIcons { viewBarDivider }
              HStack(spacing: sidebarPrefs.scaled(3)) {
                Button {
                  state.hidden.toggle()
                  state.reload()
                } label: {
                  Image(systemName: state.hidden ? "eye.fill" : "eye")
                }
                .buttonStyle(ChromeButtonStyle.small(uiScale: uiScale, active: state.hidden))
                .help(state.hidden ? "Hide Hidden Files (⇧⌘.)" : "Show Hidden Files (⇧⌘.)")

                Button { state.measuringSizes.toggle() } label: {
                  Image(systemName: state.measuringSizes ? "scalemass.fill" : "scalemass")
                }
                .buttonStyle(ChromeButtonStyle.small(uiScale: uiScale, active: state.measuringSizes))
                .help(state.measuringSizes ? "Hide Folder Sizes" : "Calculate Folder Sizes")

                Button { state.showPreview.toggle() } label: {
                  Image(systemName: "sidebar.right")
                }
                .buttonStyle(ChromeButtonStyle.small(uiScale: uiScale, active: state.showPreview))
                .help("Preview Pane (⇧⌘P)")

                Button { state.ascending.toggle() } label: {
                  HStack(spacing: sidebarPrefs.scaled(3)) {
                    Image(systemName: state.ascending ? "arrow.up" : "arrow.down")
                    Text(state.sortKey.title).font(pillFont)
                  }
                  .padding(.horizontal, sidebarPrefs.scaled(6))
                  .frame(height: smallStyle.size.height)
                }
                .buttonStyle(ChromeButtonStyle(size: CGSize(width: 0, height: smallStyle.size.height),
                                               symbol: smallStyle.symbol, weight: .medium, flexibleWidth: true))
                .help("Sort by \(state.sortKey.title) (\(state.ascending ? "Ascending" : "Descending")) — click to reverse")
              }
            } else if !showsListingControls && !state.hubShown && !state.infraShown && !state.afsShown && !state.studioShown && sidebarPrefs.viewBarShowQuickToggles {
              viewBarDivider
              Button { state.showPreview.toggle() } label: {
                Image(systemName: "sidebar.right")
              }
              .buttonStyle(ChromeButtonStyle.small(uiScale: uiScale, active: state.showPreview))
              .help("Preview Pane (⇧⌘P)")
            }
          }
          .padding(.leading, sidebarPrefs.scaled(10))
          .frame(minWidth: max(0, width - sidebarPrefs.scaled(42)),
                 minHeight: Self.viewBarHeight(uiScale: uiScale),
                 maxHeight: Self.viewBarHeight(uiScale: uiScale),
                 alignment: .leading)
        }

        Menu {
          viewBarCustomizeMenuItems
        } label: {
          ScaledSymbol.image("slider.horizontal.3", pointSize: smallStyle.symbol, weight: .medium)
            .frame(width: smallStyle.size.width, height: smallStyle.size.height)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.trailing, sidebarPrefs.scaled(8))
        .help("Customize Filter & Actions Bar")
      }
      .frame(height: Self.viewBarHeight(uiScale: uiScale))
      .background(Color.primary.opacity(0.025))
      .contextMenu { viewBarCustomizeMenuItems }
    }
  }

  @ViewBuilder
  private func viewBarGitAndProjectActions(uiScale: Double, smallStyle: ChromeButtonStyle) -> some View {
    HStack(spacing: sidebarPrefs.scaled(4)) {
      if let git = state.git {
        let count = git.changeCount
        let label = "\(git.branch ?? "detached") · \(count == 0 ? "clean" : "\(count) changed")"
        Menu {
          if !state.worktrees.isEmpty {
            Section("Worktrees") {
              ForEach(state.worktrees, id: \.path) { worktree in
                let branch = worktree.branch ?? worktree.path.lastPathComponent
                let current = worktree.path.path == git.root.path
                Button {
                  state.switchTo(worktree)
                } label: {
                  if current {
                    Label(branch, systemImage: "checkmark")
                  } else {
                    Text(branch)
                  }
                }
              }
            }
            Divider()
          }
          Button("Open Repo Root") { state.go(to: git.root) }
          if let branch = git.branch {
            Button("Copy Branch Name") { copyText(branch) }
          }
          if let lazygit = Tool.find("lazygit") {
            Button("Open lazygit") {
              ActionRunner.openTerminal("cd " + ActionRunner.shellQuote(git.root.path) + " && "
                                        + ActionRunner.shellQuote(lazygit), arguments: [])
            }
          }
        } label: {
          HStack(spacing: sidebarPrefs.scaled(4)) {
            ScaledSymbol.image("arrow.triangle.branch", pointSize: sidebarPrefs.scaled(11), weight: .medium)
            Text(label)
              .font(.system(size: sidebarPrefs.scaled(11.5), weight: .medium))
              .lineLimit(1)
          }
          .padding(.horizontal, sidebarPrefs.scaled(8))
          .padding(.vertical, max(3, sidebarPrefs.scaled(4)))
          .foregroundStyle(count > 0 ? Color.orange : sidebarPrefs.resolvedTheme.accent)
          .background(Color.primary.opacity(0.06), in: Capsule())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Git repository status & worktrees")
      }

      if !state.tabs.selected.destination.isVirtual {
        let isStarred = metadata.isStarred(state.location)
        Button {
          FileMetadataStore.shared.toggleStar(state.location)
        } label: {
          Image(systemName: isStarred ? "star.fill" : "star")
            .foregroundStyle(isStarred ? Color.yellow : Color.secondary)
        }
        .buttonStyle(ChromeButtonStyle.small(uiScale: uiScale, active: isStarred))
        .help(isStarred ? "Unstar Current Folder (⌘B)" : "Star Current Folder (⌘B)")

        Button {
          ActionRunner.openTerminal("cd " + ActionRunner.shellQuote(state.location.path), arguments: [])
        } label: {
          Image(systemName: "terminal")
        }
        .buttonStyle(smallStyle)
        .help("Open Terminal Here")

        if let editor = PopoverController.editors.first(where: { $0.name == "Cursor" }) ?? PopoverController.editors.first {
          Button {
            NSWorkspace.shared.open([state.location], withApplicationAt: editor.app,
                                    configuration: NSWorkspace.OpenConfiguration())
          } label: {
            Image(systemName: "curlybraces")
          }
          .buttonStyle(smallStyle)
          .help("Open in \(editor.name)")
        }
      }
    }
  }

  @ViewBuilder
  private var viewBarCustomizeMenuItems: some View {
    Toggle("Kind Filters", isOn: $sidebarPrefs.viewBarShowKindFilters)
    Toggle("Git & Project Actions", isOn: $sidebarPrefs.viewBarShowGitActions)
    Toggle("Quick Toggles", isOn: $sidebarPrefs.viewBarShowQuickToggles)
    Toggle("Icon Sizing", isOn: $sidebarPrefs.viewBarShowIconSizing)
    Divider()
    Button("Hide Filter Bar (⇧⌘V)") { state.showViewBar = false }
  }

  private var viewBarDivider: some View {
    Divider().frame(height: sidebarPrefs.scaled(15).rounded()).padding(.horizontal, sidebarPrefs.scaled(1))
  }

  @ViewBuilder
  private func tabItemView(index: Int, tab: BrowserTab, width: CGFloat, theme: ResolvedAppTheme) -> some View {
    let selected = tab.id == state.tabs.selectedID
    let hovered = hoveredTabID == tab.id
    let dragging = tabDrag?.id == tab.id
    let symbol = tabSymbol(for: tab)
    let title = state.tabs.displayTitle(for: tab)
    let fillColor: Color = selected
      ? (theme.isCustomSurface ? theme.elevatedSurface : Color.primary.opacity(0.11))
      : hovered ? Color.primary.opacity(0.05) : Color.clear
    let iconColor: Color = selected ? theme.accent : Color.secondary

    HStack(spacing: sidebarPrefs.scaled(4)) {
      Image(systemName: symbol)
        .font(.system(size: sidebarPrefs.scaled(10.5)))
        .foregroundStyle(iconColor)
      if !tab.isPinned || tab.customTitle != nil {
        Text(title)
          .fontWeight(selected ? .semibold : .regular)
          .lineLimit(1)
          .truncationMode(.middle)
      }
      if !tab.isPinned {
        Spacer(minLength: 0)
      }
      if tab.isPinned {
        Image(systemName: "pin.fill")
          .font(.system(size: sidebarPrefs.scaled(8)))
          .foregroundStyle(selected ? theme.accent : Color.secondary.opacity(0.75))
      } else if state.tabs.tabs.count > 1 && (selected || hovered) {
        let closeSize = max(20, sidebarPrefs.scaled(20).rounded())
        Button { state.closeTab(tab.id) } label: {
          Image(systemName: "xmark")
            .font(.system(size: sidebarPrefs.scaled(10), weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: closeSize, height: closeSize)
            .background(hovered ? Color.primary.opacity(0.10) : .clear, in: Circle())
            .contentShape(Circle())
        }
        .buttonStyle(.borderless)
      }
    }
    .padding(.horizontal, tab.isPinned ? sidebarPrefs.scaled(7) : sidebarPrefs.scaled(9))
    .padding(.vertical, sidebarPrefs.scaled(3))
    .frame(width: width)
    .frame(minHeight: sidebarPrefs.scaled(22))
    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(fillColor))
    .overlay(alignment: .bottom) {
      if selected {
        Capsule().fill(theme.accent).frame(height: 1.5).padding(.horizontal, tab.isPinned ? 6 : 8)
      }
    }
    .overlay {
      MiddleClickMonitor {
        if !tab.isPinned { state.closeTab(tab.id) }
      }
    }
    .background(GeometryReader { proxy in
      Color.clear.onAppear { tabFrames[tab.id] = proxy.frame(in: .named("tabStrip")) }
        .onChange(of: proxy.frame(in: .named("tabStrip"))) { _, frame in tabFrames[tab.id] = frame }
    })
    .offset(x: dragging ? (tabDrag?.translation.width ?? 0) : 0)
    .opacity(tornOut == tab.id ? 0.35 : 1)
    .zIndex(dragging ? 10 : 0)
    .contentShape(Rectangle())
    .help((tab.destination.isVirtual ? title : (tab.location.path as NSString).abbreviatingWithTildeInPath)
          + (state.tabs.tabs.count > 1 ? " (middle-click closes, drag up or down to detach)" : ""))
    .onHover { over in hoveredTabID = over ? tab.id : (hoveredTabID == tab.id ? nil : hoveredTabID) }
    .onTapGesture { state.select(tab: tab.id) }
    .onDrop(of: [.fileURL], isTargeted: nil) { providers in
      guard case .folder(let folderURL) = tab.destination else { return false }
      return state.drop(providers, into: folderURL)
    }
    .gesture(tabDragGesture(tab: tab))
    .contextMenu {
      Button(tab.isPinned ? "Unpin Tab" : "Pin Tab") { state.togglePinTab(tab.id) }
      Button("Rename Tab…") { promptRenameTab(tab) }
      Button("Reopen Closed Tab (⇧⌘T)") { state.reopenClosedTab() }
        .disabled(state.tabs.recentlyClosed.isEmpty)
      Divider()
      Button("New Tab Here") { state.newTab(at: tab.location) }
      Button("Duplicate Tab") { state.duplicateTab(tab.id) }
      Button("Move Tab to New Window") { state.detachTab(tab.id) }
        .disabled(state.tabs.tabs.count <= 1)
      Button("Open in New Window") {
        BrowserController.shared.open(destination: tab.destination, fallbackFolder: tab.location,
                                      customTitle: tab.customTitle, newWindow: true)
      }
      Divider()
      Button("Close Tab") { state.closeTab(tab.id) }
        .disabled(state.tabs.tabs.count <= 1 || tab.isPinned)
      Button("Close Other Tabs") { state.closeOtherTabs(keeping: tab.id) }
        .disabled(state.tabs.tabs.filter { $0.id != tab.id && !$0.isPinned }.isEmpty)
      Button("Close Tabs to the Right") { state.closeTabsToRight(of: tab.id) }
        .disabled(index >= state.tabs.tabs.count - 1)
      Divider()
      Button("Copy Folder Path") { copyText(tab.location.path) }
        .disabled(tab.destination.isVirtual)
    }
  }

  private func promptRenameTab(_ tab: BrowserTab) {
    let alert = NSAlert()
    alert.messageText = "Rename Tab"
    alert.informativeText = "Leave blank to use the default title (\(tab.destination.defaultTitle))."
    alert.alertStyle = .informational

    let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
    input.stringValue = tab.customTitle ?? ""
    input.placeholderString = tab.destination.defaultTitle
    alert.accessoryView = input
    alert.addButton(withTitle: "Rename")
    alert.addButton(withTitle: "Reset")
    alert.addButton(withTitle: "Cancel")

    let response = alert.runModal()
    if response == .alertFirstButtonReturn {
      state.renameTab(tab.id, title: input.stringValue)
    } else if response == .alertSecondButtonReturn {
      state.renameTab(tab.id, title: nil)
    }
  }

  private func tabDragGesture(tab: BrowserTab) -> some Gesture {
    DragGesture(minimumDistance: 10, coordinateSpace: .named("tabStrip"))
      .onChanged { value in
        guard tornOut == nil else { return }
        // Off the strip, the tab comes loose and AppKit carries it from here.
        if state.tabs.tabs.count > 1, abs(value.translation.height) > TabTearOut.threshold,
           TabTearOut.begin(state: state, tab: tab, title: state.tabs.displayTitle(for: tab),
                            symbol: tabSymbol(for: tab),
                            onEnd: { tornOut = nil }) {
          tabDrag = nil
          tornOut = tab.id
          return
        }
        tabDrag = (tab.id, value.translation)
        guard abs(value.translation.height) <= TabTearOut.threshold, let currentFrame = tabFrames[tab.id] else { return }
        let movedMidX = currentFrame.midX + value.translation.width
        for (targetIdx, candidate) in state.tabs.tabs.enumerated() where candidate.id != tab.id {
          if let targetFrame = tabFrames[candidate.id],
             movedMidX >= targetFrame.minX && movedMidX <= targetFrame.maxX {
            if let currentIdx = state.tabs.tabs.firstIndex(where: { $0.id == tab.id }), currentIdx != targetIdx {
              state.moveTab(tab.id, to: targetIdx)
            }
            break
          }
        }
      }
      .onEnded { _ in tabDrag = nil }
  }

  /// Whether a sidebar section is open; the closed ones are remembered.
  private func expanded(_ section: String) -> Binding<Bool> {
    Binding {
      !collapsedSections.split(separator: "\n").contains(Substring(section))
    } set: { open in
      var closed = Set(collapsedSections.split(separator: "\n").map(String.init))
      if open { closed.remove(section) } else { closed.insert(section) }
      collapsedSections = closed.sorted().joined(separator: "\n")
    }
  }

  /// The agent hub's row, above the places: what agents are doing and what
  /// waits on you, with a count of the things that do.
  private var hubRow: some View {
    let waiting = hub.needs.count
    return Label {
      HStack {
        Text("Agent Hub").lineLimit(1).fontWeight(state.hubShown ? .semibold : .regular)
        Spacer(minLength: 4)
        if waiting > 0 {
          Text("\(waiting)")
            .font(.system(size: sidebarPrefs.scaled(10), weight: .bold)).monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, sidebarPrefs.scaled(6)).padding(.vertical, sidebarPrefs.scaled(1))
            .background(Color.orange, in: Capsule())
            .help("\(waiting) waiting on you")
        }
      }
    } icon: {
      Image(systemName: "sparkles").foregroundStyle(sidebarPrefs.resolvedTheme.accent)
    }
    .contentShape(Rectangle())
    .listRowBackground(rowMark(state.hubShown))
    .onTapGesture {
      state.openHubTab(inNewTab: NSEvent.modifierFlags.contains(.command))
    }
    .help("Agents, handoffs, docs to review, AFS activity, and token use (⇧⌘J)")
    .contextMenu {
      Button("Open in New Tab") { state.newTab(destination: .hub) }
      Divider()
      fontSizeMenu
    }
  }

  /// Opens the Agent Chat window, which shares this app's zoom and chrome.
  private var agentChatRow: some View {
    Label {
      Text("Agent Chat").lineLimit(1)
    } icon: {
      Image(systemName: "bubble.left.and.bubble.right").foregroundStyle(sidebarPrefs.resolvedTheme.accent)
    }
    .contentShape(Rectangle())
    .onTapGesture { Task { @MainActor in AgentChatController.shared.show() } }
    .help("Read and steer every agent session (⌥⌘J)")
  }

  private var sidebar: some View {
    let accent = sidebarPrefs.resolvedTheme.accent
    let starredCount = metadata.starredURLs.count
    let notesCount = metadata.annotatedURLs.count
    let collectionPlaces = CollectionPlace.list(collections)
    return List {
      hubRow
      agentChatRow
      InfraSidebarRowHost(state: state)
      AFSSidebarRowHost(state: state) { fontSizeMenu }
      StudioSidebarRowHost(state: state) { fontSizeMenu }
      Section(isExpanded: expanded("Smart")) {
        smartRow(.starred, count: starredCount, tint: .yellow)
        smartRow(.recent, count: nil, tint: accent)
        smartRow(.annotated, count: notesCount, tint: .orange)
      } header: {
        SidebarSectionHeader(
          title: "Smart",
          symbol: "tray.full",
          count: starredCount + notesCount,
          isExpanded: expanded("Smart"),
          uiScale: sidebarPrefs.uiScale,
          accent: accent
        )
      }
      Section(isExpanded: expanded("Favorites")) {
        ForEach(places.favorites, id: \.url) { place in placeRow(place) }
      } header: {
        SidebarSectionHeader(
          title: "Favorites",
          symbol: "star.fill",
          count: places.favorites.count,
          isExpanded: expanded("Favorites"),
          uiScale: sidebarPrefs.uiScale,
          accent: accent
        )
      }
      if !places.iCloudPlaces.isEmpty {
        Section(isExpanded: expanded("iCloud")) {
          ForEach(places.iCloudPlaces, id: \.url) { place in placeRow(place) }
        } header: {
          SidebarSectionHeader(
            title: "iCloud",
            symbol: "icloud",
            count: places.iCloudPlaces.count,
            isExpanded: expanded("iCloud"),
            uiScale: sidebarPrefs.uiScale,
            accent: accent
          )
        }
      }
      if !volumes.volumes.isEmpty || !volumes.offline.isEmpty {
        Section(isExpanded: expanded("Locations")) {
          ForEach(volumes.volumes) { volume in volumeRow(volume) }
          ForEach(volumes.offline) { remote in remoteRow(remote) }
        } header: {
          SidebarSectionHeader(
            title: "Locations",
            symbol: "internaldrive",
            count: volumes.volumes.count + volumes.offline.count,
            isExpanded: expanded("Locations"),
            uiScale: sidebarPrefs.uiScale,
            accent: accent
          )
        }
      }
      Section(isExpanded: expanded("Collections")) {
        ForEach(collectionPlaces, id: \.name) { place in collectionRow(place) }
      } header: {
        SidebarSectionHeader(
          title: "Media Groups",
          symbol: "photo.on.rectangle.angled",
          count: collectionPlaces.count,
          isExpanded: expanded("Collections"),
          uiScale: sidebarPrefs.uiScale,
          accent: accent
        ) {
          Button {
            collections.refresh()
            if let name = CollectionPrompt.name("New Media Group", value: collections.uniqueName("Favorites")) {
              collections.refresh()
              _ = collections.create(name)
            }
          } label: {
            Image(systemName: "plus.circle")
              .font(.system(size: sidebarPrefs.scaled(11)))
              .foregroundStyle(.secondary)
          }
          .buttonStyle(.borderless)
          .help("New Media Group")
        }
      }
      Section(isExpanded: expanded("Tags")) {
        ForEach(tags.tags, id: \.name) { tag in tagRow(tag) }
      } header: {
        SidebarSectionHeader(
          title: "Tags",
          symbol: "tag",
          count: tags.tags.count,
          isExpanded: expanded("Tags"),
          uiScale: sidebarPrefs.uiScale,
          accent: accent
        )
      }
      // Last, so entering or leaving a repo never moves the places above.
      if let git = state.git {
        Section(isExpanded: expanded("Repository")) {
          repoRow(git)
          if state.worktrees.count > 1 {
            ForEach(state.worktrees, id: \.path) { worktree in
              // Agent branches share prefixes (`claude/`, `codex/`); the
              // rest is what tells them apart in a narrow sidebar.
              let name = worktree.branch.map { ($0 as NSString).lastPathComponent } ?? worktree.path.lastPathComponent
              let isCurrent = worktree.path.path == git.root.path
              Label(name, systemImage: isCurrent ? "arrow.triangle.branch" : "arrow.triangle.turn.up.right.diamond")
                .lineLimit(1)
                .fontWeight(isCurrent ? .semibold : .regular)
                .help("\(worktree.branch ?? "Detached HEAD") at "
                      + "\((worktree.path.path as NSString).abbreviatingWithTildeInPath); "
                      + "opens the same folder there")
                .contentShape(Rectangle())
                .onTapGesture { state.switchTo(worktree) }
                .contextMenu { RepoMenu(root: worktree.path, branch: worktree.branch) }
            }
          }
        } header: {
          SidebarSectionHeader(
            title: "Repository",
            symbol: "shippingbox",
            count: max(1, state.worktrees.count),
            isExpanded: expanded("Repository"),
            uiScale: sidebarPrefs.uiScale,
            accent: accent
          )
        }
      }
    }
    .listStyle(.sidebar)
    .font(.system(size: sidebarPrefs.scaled(CGFloat(sidebarPrefs.fontSize))))
    .environment(\.sidebarRowSize, {
      let effective = sidebarPrefs.scaled(CGFloat(sidebarPrefs.fontSize))
      return effective < 12 ? .small : (effective > 14 ? .large : .medium)
    }())
    .contextMenu {
      Button("Collapse All Sections") {
        collapsedSections = BrowserSidebarSections.allKeys.joined(separator: "\n")
      }
      Button("Expand All Sections") {
        collapsedSections = ""
      }
      Divider()
      fontSizeMenu
    }
  }

  private func smartRow(_ view: BrowserSmartView, count: Int?, tint: Color) -> some View {
    let active = state.smartView == view
    let title = view == .annotated ? "Notes" : view.title
    return HStack(spacing: sidebarPrefs.scaled(6)) {
      Label {
        Text(title)
          .lineLimit(1)
          .fontWeight(active ? .semibold : .regular)
      } icon: {
        Image(systemName: view.symbol)
          .foregroundStyle(tint)
      }
      Spacer(minLength: 4)
      if let count, count > 0 {
        Text("\(count)")
          .font(.system(size: sidebarPrefs.scaled(10), weight: .semibold).monospacedDigit())
          .foregroundStyle(.secondary)
          .padding(.horizontal, sidebarPrefs.scaled(6))
          .padding(.vertical, 1)
          .background(Color.primary.opacity(0.08), in: Capsule())
      }
    }
    .contentShape(Rectangle())
    .listRowBackground(rowMark(active))
    .onTapGesture {
      state.openSmartView(view, inNewTab: NSEvent.modifierFlags.contains(.command))
    }
    .help(view == .starred ? "Starred files & folders (⌘B)"
          : (view == .recent ? "Recently visited folders & files" : "Files with inline notes or color tags"))
    .contextMenu {
      Button("Open in New Tab") { state.newTab(destination: .smart(view)) }
      Divider()
      fontSizeMenu
    }
  }

  /// Behind the sidebar row for the shown folder.
  private func currentMark(_ url: URL) -> some View {
    rowMark(!state.tabs.selected.destination.isVirtual
            && state.location.resolvingSymlinksInPath().standardizedFileURL.path
            == url.resolvingSymlinksInPath().standardizedFileURL.path)
  }

  private func rowMark(_ marked: Bool) -> some View {
    RoundedRectangle(cornerRadius: 6, style: .continuous)
      .fill(marked ? Color.accentColor.opacity(0.18) : Color.clear)
      .padding(.horizontal, 6)
  }

  /// A tag's files, found with Spotlight wherever they are.
  private func tagRow(_ tag: FinderTag) -> some View {
    let current = state.scope == .tags && state.query.caseInsensitiveCompare(tag.name) == .orderedSame
    return Label {
      Text(tag.name).lineLimit(1)
    } icon: {
      Image(systemName: tag.nsColor == nil ? "circle" : "circle.fill")
        .foregroundStyle(tag.nsColor.map { Color(nsColor: $0) } ?? .secondary)
    }
    .fontWeight(current ? .semibold : .regular)
    .help("Files tagged \(tag.name), found with Spotlight")
    .contentShape(Rectangle())
    .listRowBackground(rowMark(current))
    .onTapGesture { state.showTag(tag.name) }
    .contextMenu { fontSizeMenu }
  }

  private func repoRow(_ git: GitStatus) -> some View {
    let count = git.changeCount
    let parts = [git.branch ?? "detached",
                 count == 0 ? "clean" : "\(count) changed",
                 git.ahead > 0 ? "↑\(git.ahead)" : nil,
                 git.behind > 0 ? "↓\(git.behind)" : nil].compactMap { $0 }
    return VStack(alignment: .leading, spacing: 1) {
      Label(git.root.lastPathComponent, systemImage: "shippingbox")
        .fontWeight(state.location.path == git.root.path ? .semibold : .regular)
      Text(parts.joined(separator: " · "))
        .font(.system(size: sidebarPrefs.scaled(10.5)))
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
    .help((git.root.path as NSString).abbreviatingWithTildeInPath)
    .contentShape(Rectangle())
    .listRowBackground(currentMark(git.root))
    .onTapGesture { state.go(to: git.root) }
    .contextMenu {
      RepoMenu(root: git.root, branch: git.branch)
      Divider()
      fontSizeMenu
    }
  }

  private func volumeRow(_ volume: Volume) -> some View {
    let home = FileManager.default.homeDirectoryForCurrentUser
    // The startup volume's own folders are mostly the system's; Home is where yours are.
    let largest = volume.isStartup ? home : volume.url
    // A dead SSHFS mount the `mounts` tool made can be made again.
    let remote = volume.responding ? nil : volumes.remote(for: volume)
    let reconnecting = remote.map { volumes.connecting.contains($0.name) } ?? false
    let detail = reconnecting ? "Reconnecting…"
      : remote != nil ? "Not responding; click to reconnect"
      : !volume.responding ? "Not responding"
      : volume.total > 0 ? "\(Self.bytes(volume.available)) free" : "Network"
    return VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: 4) {
        Label(volume.name, systemImage: volume.symbol)
          .fontWeight(state.location.path == volume.url.standardizedFileURL.path ? .semibold : .regular)
          .lineLimit(1)
        Spacer(minLength: 2)
        if reconnecting {
          ProgressView().controlSize(.mini)
        } else if let remote {
          Button { state.connect(remote) } label: {
            Image(systemName: "arrow.clockwise").font(.system(size: sidebarPrefs.scaled(10)))
          }
            .buttonStyle(.borderless).foregroundStyle(.secondary).help("Reconnect to \(remote.source)")
        }
        if volume.canEject {
          Button { state.eject(volume) } label: {
            Image(systemName: "eject.fill").font(.system(size: sidebarPrefs.scaled(10)))
          }
            .buttonStyle(.borderless).foregroundStyle(.secondary).help("Eject \(volume.name) (⌘E)")
        }
      }
      if volume.total > 0 {
        ProgressView(value: volume.fraction)
          .controlSize(.small)
          .tint(volume.fraction > 0.9 ? .red : volume.fraction > 0.75 ? .orange : .accentColor)
      }
      Text(detail)
        .font(.system(size: sidebarPrefs.scaled(10.5)))
        .foregroundStyle(volume.responding ? .secondary : Color.orange)
        .lineLimit(1)
    }
    .help(volume.total > 0 ? "\(Self.bytes(volume.used)) of \(Self.bytes(volume.total)) used; right-click to find the largest folders"
          : (volume.url.path as NSString).abbreviatingWithTildeInPath)
    .contentShape(Rectangle())
    .listRowBackground(currentMark(volume.url))
    .onTapGesture {
      if let remote { state.connect(remote) } else { state.go(to: volume.url) }
    }
    .contextMenu {
      if let remote {
        Button("Reconnect") { state.connect(remote) }.disabled(reconnecting)
        Divider()
      }
      if volume.total > 0 && volume.responding {
        Button(volume.isStartup ? "Show Largest Folders in Home" : "Show Largest Folders") {
          state.showLargest(in: largest)
        }
      }
      Button("Get Info") { state.inspecting = [volume.url] }
      Button("Copy Path") { copyText(volume.url.path) }
      if volume.canEject {
        Divider()
        Button(volume.isLocal ? "Eject" : "Disconnect") { state.eject(volume) }
      }
      Divider()
      fontSizeMenu
    }
  }

  /// A remote the `mounts` tool knows that isn't mounted: a click connects.
  private func remoteRow(_ remote: RemoteMount) -> some View {
    let busy = volumes.connecting.contains(remote.name)
    return VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: 4) {
        Label(remote.title, systemImage: "network").lineLimit(1)
        Spacer(minLength: 2)
        if busy {
          ProgressView().controlSize(.mini)
        } else {
          Button { state.connect(remote) } label: {
            Image(systemName: "link").font(.system(size: sidebarPrefs.scaled(10)))
          }
            .buttonStyle(.borderless).foregroundStyle(.secondary).help("Connect to \(remote.source)")
        }
      }
      Text(busy ? "Connecting…" : remote.source)
        .font(.system(size: sidebarPrefs.scaled(10.5)))
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
    .opacity(busy ? 1 : 0.7)
    .help("\(remote.source) isn't connected; click to connect")
    .contentShape(Rectangle())
    .onTapGesture { state.connect(remote) }
    .contextMenu {
      Button("Connect") { state.connect(remote) }.disabled(busy)
      Button("Copy Address") { copyText(remote.source) }
      Divider()
      fontSizeMenu
    }
  }

  static func bytes(_ count: Int64) -> String { ByteCountFormatter.string(fromByteCount: count, countStyle: .file) }

  /// A click opens the collection's gallery, or brings its window forward.
  private func collectionRow(_ place: CollectionPlace) -> some View {
    let targeted = Binding<Bool> {
      collectionTarget == place.name
    } set: { over in
      if over { collectionTarget = place.name } else if collectionTarget == place.name { collectionTarget = nil }
    }
    return HStack(spacing: 4) {
      Label(place.name, systemImage: place.symbol).lineLimit(1)
      Spacer(minLength: 2)
      if place.made {
        Text("\(place.count)")
          .font(.system(size: sidebarPrefs.scaled(10.5)))
          .monospacedDigit()
          .foregroundStyle(.secondary)
      }
    }
    .help(place.made ? "\(place.count) item\(place.count == 1 ? "" : "s"); drop pictures or movies here to add them"
          : "Made when the first picture or movie is added; drop one here")
    .contentShape(Rectangle())
    .listRowBackground(rowMark(collectionTarget == place.name))
    .onTapGesture { ViewerController.shared.openCollection(place.name) }
    .onDrop(of: [.fileURL], isTargeted: targeted) { drop($0, on: place.name) }
    .contextMenu {
      Button("Open") { ViewerController.shared.openCollection(place.name) }
      Button("Open in Free Board") { ViewerController.shared.openCollection(place.name, mode: .free) }
      Menu("Open in Display Pattern") {
        ForEach(GalleryLayout.allCases) { layout in
          Button(layout.title) { ViewerController.shared.openCollection(place.name, mode: .gallery, layout: layout) }
        }
      }
      Button("Open as Tiles") { ViewerController.shared.openCollection(place.name, mode: .tiles) }
      Divider()
      Button("Rename Collection…") {
        if let name = CollectionPrompt.name("Rename Collection", value: place.name) {
          ViewerController.shared.renameCollection(place.name, to: name)
        }
      }.disabled(!place.made)
      Button("Delete Collection…") {
        if CollectionPrompt.confirmDelete(place.name) { ViewerController.shared.deleteCollection(place.name) }
      }.disabled(!place.made)
      Divider()
      fontSizeMenu
    }
  }

  /// The pictures and movies dropped on a collection's row join it; a drop
  /// with none beeps.
  private func drop(_ providers: [NSItemProvider], on name: String) -> Bool {
    var found: [Int: URL] = [:]
    let group = DispatchGroup()
    for (index, provider) in providers.enumerated() {
      group.enter()
      _ = provider.loadObject(ofClass: URL.self) { url, _ in
        DispatchQueue.main.async {
          if let url { found[index] = url }
          group.leave()
        }
      }
    }
    group.notify(queue: .main) {
      let media = CollectionPlace.media(found.keys.sorted().compactMap { found[$0] })
      guard !media.isEmpty else { return NSSound.beep() }
      // The file may have been edited since it was read; don't write over that.
      collections.refresh()
      collections.add(media, to: name)
    }
    return true
  }

  private func placeRow(_ place: Place) -> some View {
    let symbol = sidebarPrefs.symbol(for: place.url)
    let protectedRec = vault.record(for: place.url)
    let isVaultLocked = protectedRec.map { vault.isLocked($0) } ?? false
    let active = !state.tabs.selected.destination.isVirtual
      && state.location.resolvingSymlinksInPath().standardizedFileURL.path
      == place.url.resolvingSymlinksInPath().standardizedFileURL.path
    let iconColor: Color = isVaultLocked ? .orange
      : (active ? sidebarPrefs.resolvedTheme.accent
         : (place.symbol == "icloud" || ICloudSupport.isUbiquitous(place.url)
            ? .cyan : sidebarPrefs.resolvedTheme.accent.opacity(0.85)))
    return Label {
      HStack(spacing: 4) {
        Text(place.name)
          .lineLimit(1)
          .fontWeight(active ? .semibold : .regular)
        if protectedRec != nil {
          Spacer(minLength: 2)
          Image(systemName: isVaultLocked ? "lock.fill" : "lock.open.fill")
            .font(.system(size: max(9, sidebarPrefs.scaled(9))))
            .foregroundStyle(isVaultLocked ? .orange : .mint)
        }
      }
    } icon: {
      Image(systemName: isVaultLocked ? "lock.fill" : symbol)
        .foregroundStyle(iconColor)
    }
    .help((place.url.path as NSString).abbreviatingWithTildeInPath + " (⌘-click for new tab)")
    .contentShape(Rectangle())
    .listRowBackground(currentMark(place.url))
    .onTapGesture {
      if NSEvent.modifierFlags.contains(.command) {
        state.newTab(at: place.url)
      } else {
        state.go(to: place.url)
      }
    }
    .onDrop(of: [.fileURL], isTargeted: nil) { providers in
      state.drop(providers, into: place.url)
    }
    .contextMenu {
      Button("Open in New Tab") { state.newTab(at: place.url) }
      Button("Open in New Window") { BrowserController.shared.open(place.url, newWindow: true) }
      Button("Set as Startup Folder") { sidebarPrefs.setStartupFolder(place.url) }
      Button("Get Info") { state.inspecting = [place.url] }
      Button("Copy Path") { copyText(place.url.path) }
      Divider()
      if let rec = protectedRec {
        if !vault.isLocked(rec) {
          Button("Lock Folder Now") { vault.lock(rec); state.reload() }
        }
        Button("Remove Password Protection…") { state.vaultSheetAction = .remove(rec) }
      } else {
        Button("Password-Protect Folder…") { state.vaultSheetAction = .protect(place.url) }
      }
      Divider()
      iconCustomizationMenu(for: place.url, current: symbol)
      fontSizeMenu
    }
  }

  @ViewBuilder
  private func iconCustomizationMenu(for url: URL, current: String) -> some View {
    Menu {
      ForEach(SidebarPreferences.presetIcons, id: \.category) { section in
        Menu(section.category) {
          ForEach(section.icons, id: \.self) { icon in
            Button {
              sidebarPrefs.setIcon(icon, for: url)
            } label: {
              Label(icon, systemImage: icon)
            }
          }
        }
      }
      Divider()
      Button("Custom Symbol Name…") {
        SidebarPreferences.promptForCustomIcon(for: url, current: current) { chosen in
          if let chosen { sidebarPrefs.setIcon(chosen, for: url) }
        }
      }
      let path = url.standardizedFileURL.path
      let tilde = (path as NSString).abbreviatingWithTildeInPath
      if sidebarPrefs.customIcons[path] != nil || sidebarPrefs.customIcons[tilde] != nil || sidebarPrefs.customIcons[url.lastPathComponent] != nil {
        Divider()
        Button("Reset Icon to Default") {
          sidebarPrefs.setIcon(nil, for: url)
        }
      }
    } label: {
      Label("Change Icon", systemImage: "paintbrush")
    }
  }

  private var fontSizeMenu: some View {
    Menu {
      Button("Small (11 pt)") { sidebarPrefs.fontSize = 11 }
      Button("Medium (13 pt)") { sidebarPrefs.fontSize = 13 }
      Button("Large (15 pt)") { sidebarPrefs.fontSize = 15 }
      Divider()
      Button("Increase Text Size") { sidebarPrefs.stepFontSize(by: 1) }
      Button("Decrease Text Size") { sidebarPrefs.stepFontSize(by: -1) }
      Button("Reset Text Size (12 pt)") { sidebarPrefs.fontSize = 12 }
    } label: {
      Label("Sidebar Text Size (\(Int(sidebarPrefs.fontSize)) pt)", systemImage: "textformat.size")
    }
  }

  @MainActor @ViewBuilder
  private var listing: some View {
    let activeVirtual: String? = state.hubShown ? "hub"
      : (state.infraShown ? "infra"
         : (state.afsShown ? "afs"
            : (state.studioShown ? "studio" : nil)))

    ZStack {
      // Base file / vault layer (hidden cleanly while a virtual workspace is frontmost)
      if activeVirtual == nil {
        fileListingLayer
      }

      // Lazy-retained virtual workspaces: allocated on first visit, kept warm for <16ms switching
      if visitedVirtual.contains("hub") || activeVirtual == "hub" {
        HubView(state: state)
          .opacity(activeVirtual == "hub" ? 1 : 0)
          .allowsHitTesting(activeVirtual == "hub")
      }
      if visitedVirtual.contains("infra") || activeVirtual == "infra" {
        InfraDesktopView { url in state.go(to: url) }
          .opacity(activeVirtual == "infra" ? 1 : 0)
          .allowsHitTesting(activeVirtual == "infra")
      }
      if visitedVirtual.contains("afs") || activeVirtual == "afs" {
        AFSExplorerView { url in state.go(to: url) }
          .opacity(activeVirtual == "afs" ? 1 : 0)
          .allowsHitTesting(activeVirtual == "afs")
      }
      if visitedVirtual.contains("studio") || activeVirtual == "studio" {
        AIMediaStudioView { url in state.go(to: url) }
          .opacity(activeVirtual == "studio" ? 1 : 0)
          .allowsHitTesting(activeVirtual == "studio")
      }
    }
  }

  @MainActor @ViewBuilder
  private var fileListingLayer: some View {
    let coveringVault = state.tabs.selected.destination.isVirtual ? nil : vault.record(covering: state.location)
    if let rec = coveringVault, vault.isLocked(rec) {
      LockedFolderGateView(record: rec) {
        state.reload()
      }
    } else {
      VStack(spacing: 0) {
        if let rec = coveringVault {
          HStack(spacing: 8) {
            Image(systemName: "lock.open.fill").foregroundStyle(.mint)
            Text("Protected Folder Unlocked (\(rec.mode.shortTitle))")
              .font(.caption.weight(.semibold))
            Text("· Auto-relock: \(rec.autoRelock.title)")
              .font(.caption2).foregroundStyle(.secondary)
            Spacer()
            Button {
              vault.lock(rec)
              state.reload()
            } label: {
              Label("Lock Now", systemImage: "lock.fill")
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .controlSize(sidebarPrefs.controlSize)
          }
          .padding(.horizontal, 12)
          .padding(.vertical, 6)
          .background(Color.mint.opacity(0.10))
          Divider()
        }

        if state.entries == nil {
          Text(FileManager.default.fileExists(atPath: state.location.path)
               ? "Barista can't read this folder. Allow it in System Settings → Privacy & Security → Files and Folders."
               : "This folder was moved or deleted.")
            .foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if state.boardShown, let workspace = state.workspace {
          WorkspaceBoard(state: state, workspace: workspace, drafts: state.workspaceDrafts)
        } else {
          switch state.layout {
          case .list: FileTable(state: state).overlay { emptyNote }
          case .icons: IconGrid(state: state).overlay { emptyNote }
          case .columns: ColumnBrowser(state: state)
          case .gallery: GalleryBrowser(state: state).overlay { emptyNote }
          }
        }
      }
    }
  }

  @ViewBuilder
  private var emptyNote: some View {
    if state.shown.isEmpty && !state.loading && !state.searching {
      let filtered = state.kindFilter != .all
      VStack(spacing: sidebarPrefs.scaled(6)) {
        Image(systemName: !state.query.isEmpty ? "magnifyingglass" : (filtered ? state.kindFilter.symbol : "folder"))
          .font(.system(size: sidebarPrefs.scaled(28), weight: .light))
        Text(!state.query.isEmpty ? "No Matches" : (filtered ? "No \(state.kindFilter.title) Items" : "Empty Folder"))
          .font(.system(size: sidebarPrefs.scaled(13), weight: .semibold))
        if !state.query.isEmpty {
          Text(state.scope == .contents ? "Nothing here contains “\(state.query)”."
               : state.scope == .tags ? "Spotlight finds nothing tagged “\(state.query)”."
               : "No names here match “\(state.query)”.")
            .font(.system(size: sidebarPrefs.scaled(12)))
        } else if filtered {
          Text("No \(state.kindFilter.title.lowercased()) items match the active View Bar filter.")
            .font(.system(size: sidebarPrefs.scaled(12)))
        }
      }
      .foregroundStyle(.tertiary)
      .allowsHitTesting(false)
    }
  }

  @ViewBuilder
  private var selectionActionBar: some View {
    let chosen = state.shown.filter { state.selection.contains($0.url) }
    let mediaURLs = BrowserState.localMediaURLs(chosen)
    let evictedURLs = chosen.filter(\.isEvictedICloud).map(\.url)
    if mediaURLs.count > 1 || !evictedURLs.isEmpty {
      Divider()
      HStack(spacing: sidebarPrefs.scaled(8)) {
        if mediaURLs.count > 1 {
          Text("\(mediaURLs.count) media items")
            .font(.system(size: sidebarPrefs.scaled(11), weight: .medium))
            .foregroundStyle(.secondary)
          Button("Mosaic Gallery") {
            ViewerController.shared.openBatch(mediaURLs, title: state.location.lastPathComponent,
                                              mode: .gallery, layout: .mosaic)
          }
          Button("Free Board") {
            ViewerController.shared.openBatch(mediaURLs, title: state.location.lastPathComponent, mode: .free)
          }
          Button("Tiles") { ViewerController.shared.open(mediaURLs) }
          Button {
            KinoHandoff.open(mediaURLs)
          } label: {
            Label("Open in Kino (\(mediaURLs.count))", systemImage: "film.stack")
          }
          .help("Open selected media in standalone Kino studio")
          Menu("Add to Favorites / Group") {
            ForEach(CollectionMenu.names(collections), id: \.self) { name in
              Button(name) {
                collections.refresh()
                _ = collections.add(mediaURLs, to: name)
              }
            }
          }
        }
        if !evictedURLs.isEmpty {
          Button("Download from iCloud (\(evictedURLs.count))") {
            state.downloadICloud(evictedURLs)
          }
        }
        Spacer(minLength: 0)
      }
      .buttonStyle(.bordered)
      .controlSize(sidebarPrefs.uiScale >= 1.25 ? .regular : .small)
      .padding(.horizontal, sidebarPrefs.scaled(10))
      .padding(.vertical, sidebarPrefs.scaled(5))
      .background(Color.primary.opacity(0.03))
    }
  }

  /// The path on the left, counts and sizes on the right. A narrow window
  /// drops free space before the path loses folders.
  private var statusBar: some View {
    let uiScale = sidebarPrefs.uiScale
    return HStack(spacing: sidebarPrefs.scaled(6)) {
      if state.hubShown || state.infraShown || state.afsShown || state.studioShown {
        Label(state.hubShown ? "Agent Hub" : (state.infraShown ? "Infra & Trainings" : (state.afsShown ? "AFS Explorer" : "AI Media Studio")),
              systemImage: state.hubShown ? "sparkles" : (state.infraShown ? "cpu" : (state.afsShown ? "square.stack.3d.up" : "camera.aperture")))
          .fontWeight(.medium)
      } else if let smart = state.smartView {
        Label(smart == .annotated ? "Smart · Notes" : "Smart · \(smart.title)",
              systemImage: smart.symbol)
          .fontWeight(.medium)
      } else {
        PathBar(location: state.location, uiScale: CGFloat(uiScale),
                go: { state.go(to: $0) },
                openInNewTab: { state.newTab(at: $0) })
          .layoutPriority(-1)
      }
      Spacer(minLength: 8)
      ViewThatFits(in: .horizontal) {
        statusDetails(available: true)
        statusDetails(available: false)
      }
      if sidebarPrefs.uiScale != SidebarPreferences.defaultUIScale {
        Button { sidebarPrefs.resetUIScale() } label: {
          Text("\(sidebarPrefs.uiScalePercent)%")
            .font(sidebarPrefs.monoFont(11.5, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .frame(minHeight: max(24, sidebarPrefs.scaled(26)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("UI Zoom \(sidebarPrefs.uiScalePercent)% — click or press ⌘0 to reset")
      }
    }
    .font(.system(size: max(11.5, sidebarPrefs.scaled(12))))
    .foregroundStyle(.secondary)
    .lineLimit(1)
    .padding(.horizontal, sidebarPrefs.scaled(10))
    .frame(height: max(30, sidebarPrefs.scaled(32).rounded()))
  }

  private func statusDetails(available: Bool) -> some View {
    HStack(spacing: sidebarPrefs.scaled(6)) {
      if state.hubShown {
        let waiting = hub.needs.count
        Text(waiting > 0 ? "\(waiting) waiting" : "Ready")
      } else if state.infraShown {
        Text("Cluster & Runs")
      } else if state.afsShown {
        AFSStatusDetailsView()
      } else if state.studioShown {
        Text("\(AIMediaLibraryStore.shared.items.count) items · Local AI Studio")
      } else if state.boardShown, let workspace = state.workspace {
        let open = workspace.tasks.filter { $0.state != .done }.count
        Text("\(open) open task\(open == 1 ? "" : "s") · \(workspace.notes.count) notes · \(workspace.ideas.count) ideas")
      } else if state.loading {
        ProgressView().controlSize(.mini)
        Text("Loading…")
      } else {
        Text(statusSummary(available: available))
      }
      if state.sizesPending > 0 {
        ProgressView().controlSize(.mini)
        Text("measuring \(state.sizesPending)")
          .help("Measuring \(state.sizesPending) folder\(state.sizesPending == 1 ? "" : "s")")
      }
      if !state.boardShown && !state.hubShown && !state.infraShown && !state.afsShown && !state.studioShown {
        Button { state.measuringSizes.toggle() } label: {
          Image(systemName: state.measuringSizes ? "scalemass.fill" : "scalemass")
        }
        .buttonStyle(ChromeButtonStyle(
          size: CGSize(width: max(28, sidebarPrefs.scaled(28).rounded()), height: max(26, sidebarPrefs.scaled(26).rounded())),
          symbol: sidebarPrefs.scaled(13),
          active: state.measuringSizes))
        .help(state.measuringSizes ? "Hide Folder Sizes"
              : "Calculate Sizes: measures every folder shown, so sorting by Size ranks what takes the space")
      }
    }
    .fixedSize()
  }

  /// Finder's one line: "9 items, 2 selected, 41.99 GB available".
  private func statusSummary(available: Bool) -> String {
    let count = state.shown.count
    let noun = state.isDeepSearch ? "result" : "item"
    var parts = ["\(count) \(noun)\(count == 1 ? "" : "s")"]
    if state.kindFilter != .all { parts.append("kind: \(state.kindFilter.title)") }
    if !state.selection.isEmpty { parts.append("\(state.selection.count) selected") }
    if state.measuringSizes && state.sizesPending == 0 {
      parts.append("\(Self.bytes(state.shown.compactMap(\.size).reduce(0, +))) in all")
    }
    if state.hidden { parts.append("hidden shown") }
    if available, let free = state.available { parts.append("\(Self.bytes(free)) available") }
    return parts.joined(separator: ", ")
  }
}

/// The line between two panes, dragged to resize the pane on one side;
/// `direction` is 1 when that pane is to its left, -1 when to its right.
struct PaneHandle: View {
  @Binding var width: Double
  let range: ClosedRange<Double>
  let direction: Double
  @ObservedObject private var sidebarPrefs = SidebarPreferences.shared
  @State private var start: Double?
  @State private var hovering = false

  var body: some View {
    let active = hovering || start != nil
    let accent = sidebarPrefs.resolvedTheme.accent
    Rectangle()
      .fill(active ? accent.opacity(0.9) : Color(nsColor: .separatorColor))
      .frame(width: active ? 2 : 1)
      .shadow(color: active ? accent.opacity(0.45) : .clear, radius: 3)
      .overlay {
        // Wider than the line, so it's easy to grab.
        Color.clear.frame(width: 8).contentShape(Rectangle())
          .onHover { inside in
            hovering = inside
            if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
          }
          .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { drag in
              let base = start ?? width
              start = base
              width = min(max(base + direction * drag.translation.width, range.lowerBound), range.upperBound)
              NSCursor.resizeLeftRight.set()
            }
            .onEnded { _ in start = nil })
      }
      .zIndex(1)
  }
}

/// The shown folder and those around it, from the top of the disk down.
private func enclosingFolders(of location: URL) -> [URL] {
  let components = location.pathComponents
  return components.indices.map { index in
    URL(fileURLWithPath: NSString.path(withComponents: Array(components.prefix(index + 1))))
  }
}

/// Finder's path bar, along the bottom: each enclosing folder as a button,
/// so any of them is one click away.
private struct PathBar: View {
  let location: URL
  var uiScale: CGFloat = 1.0
  let go: (URL) -> Void
  var openInNewTab: ((URL) -> Void)? = nil
  @ObservedObject private var metadata = FileMetadataStore.shared
  @State private var hoveredPath: String?

  var body: some View {
    let urls = enclosingFolders(of: location)
    // A narrow window drops folders from the top, never breaks a name; the
    // dropped ones wait behind a … menu.
    ViewThatFits(in: .horizontal) {
      bar(urls, showing: urls.count)
      bar(urls, showing: 4)
      bar(urls, showing: 2)
      bar(urls, showing: 1)
    }
    .buttonStyle(.borderless)
  }

  private func bar(_ urls: [URL], showing count: Int) -> some View {
    let dropped = urls.dropLast(count)
    return HStack(spacing: (3 * uiScale).rounded()) {
      if !dropped.isEmpty {
        Menu {
          ForEach(dropped.reversed(), id: \.self) { url in
            Button(DisplayNames.name(of: url)) { go(url) }
          }
        } label: {
          Text("…")
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("Enclosing folders")
        Image(systemName: "chevron.compact.right").foregroundStyle(.tertiary)
      }
      ForEach(Array(urls.suffix(count).enumerated()), id: \.offset) { offset, url in
        if offset > 0 { Image(systemName: "chevron.compact.right").foregroundStyle(.tertiary) }
        let hovered = hoveredPath == url.path
        let starred = metadata.isStarred(url)
        Button { go(url) } label: {
          HStack(spacing: (3 * uiScale).rounded()) {
            FileIcon(url: url, points: (14 * uiScale).rounded())
            Text(DisplayNames.name(of: url)).lineLimit(1).fixedSize()
          }
          .padding(.horizontal, (4 * uiScale).rounded())
          .padding(.vertical, 1)
          .background(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
              .fill(hovered ? Color.primary.opacity(0.08) : Color.clear)
          )
        }
        .foregroundStyle(url == location ? .primary : .secondary)
        .fontWeight(url == location ? .medium : .regular)
        .onHover { over in hoveredPath = over ? url.path : (hoveredPath == url.path ? nil : hoveredPath) }
        .help((url.path as NSString).abbreviatingWithTildeInPath)
        .contextMenu {
          if let openInNewTab {
            Button("Open in New Tab") { openInNewTab(url) }
          }
          Button("Copy Path") { copyText(url.path) }
          Button(starred ? "Unstar Folder" : "Star Folder") {
            FileMetadataStore.shared.toggleStar(url)
          }
          Button("Terminal Here") {
            ActionRunner.openTerminal("cd " + ActionRunner.shellQuote(url.path), arguments: [])
          }
        }
      }
    }
  }
}

/// The shown folder's name in the toolbar; clicking it lists the folders
/// above, as Finder's title does.
/// A toolbar or status bar button: a bigger target than a borderless
/// button's symbol, lit while the pointer is over it.
// Shared `ChromeButtonStyle` and `ViewBarPillButton` live in `BaristaChrome.swift`.

private struct FolderTitle: View {
  let destination: TabDestination
  let location: URL
  /// A long name truncates in the middle past this width.
  var maxWidth: CGFloat = 300
  var uiScale: CGFloat = 1.0
  let go: (URL) -> Void
  @State private var hovering = false

  private var displayTitle: String {
    switch destination {
    case .hub, .infra, .afs, .studio, .smart:
      return destination.defaultTitle
    case .folder(let url):
      if url.standardizedFileURL.path == ICloudSupport.driveURL.path {
        return "iCloud Drive"
      }
      return DisplayNames.name(of: url)
    }
  }

  var body: some View {
    let fontSize = max(12, 13.5 * uiScale)
    let titleFont = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
    return Menu {
      if destination.isVirtual {
        Button { go(location) } label: {
          Label("Back to \(DisplayNames.name(of: location))", systemImage: "folder")
        }
        Divider()
      }
      ForEach(enclosingFolders(of: location).dropLast().reversed(), id: \.self) { url in
        Button { go(url) } label: {
          Text(url.standardizedFileURL.path == ICloudSupport.driveURL.path ? "iCloud Drive" : DisplayNames.name(of: url))
        }
      }
    } label: {
      HStack(spacing: max(5, (6 * uiScale).rounded())) {
        if destination.isVirtual {
          ScaledSymbol.image(destination.symbol, pointSize: max(13, (14.5 * uiScale).rounded()), weight: .semibold)
            .foregroundStyle(SidebarPreferences.shared.resolvedTheme.accent)
        } else {
          FileIcon(url: location, points: max(14, (16.5 * uiScale).rounded()))
        }
        // Measured, because the menu sizes its label to fit and won't truncate it.
        let natural = (displayTitle as NSString).size(withAttributes: [.font: titleFont]).width
        Text(displayTitle).font(Font(titleFont)).lineLimit(1)
          .truncationMode(.middle)
          .frame(width: min(maxWidth * uiScale, ceil(natural) + 4), alignment: .leading)
        ScaledSymbol.image("chevron.down", pointSize: max(9, (10 * uiScale).rounded()), weight: .semibold)
          .foregroundStyle(.secondary)
      }
      .padding(.horizontal, max(8, (8 * uiScale).rounded()))
      .padding(.vertical, max(4, (5 * uiScale).rounded()))
      .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
        .fill(hovering ? Color.primary.opacity(0.07) : Color.clear))
      .onHover { hovering = $0 }
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .fixedSize()
    .help(destination.isVirtual ? destination.defaultTitle : (location.path as NSString).abbreviatingWithTildeInPath)
  }
}

private struct TableNameCell: View {
  @ObservedObject var state: BrowserState
  @ObservedObject private var metadata = FileMetadataStore.shared
  let entry: FileEntry
  let uiScale: CGFloat
  let fontSize: CGFloat
  @State private var dropTargeted = false

  var body: some View {
    let iconSize = max(14, (fontSize * 1.23).rounded())
    let meta = metadata.records[FileMetadataStore.normalize(entry.url)]
    HStack(spacing: (6 * uiScale).rounded()) {
      FileIcon(url: entry.url, points: iconSize, modified: entry.modified)
      if state.isRenaming(entry.url) {
        // The on-disk name: a localized name can hide the extension.
        RenameField(state: state, entry: entry)
          .font(.system(size: fontSize))
      } else {
        Text(entry.name)
          .font(.system(size: fontSize))
          .lineLimit(1)
          .truncationMode(.middle)
          .layoutPriority(1)
        TagDots(tags: entry.tags, size: (8 * uiScale).rounded())
        if let match = entry.match {
          Text(match)
            .font(.system(size: max(10, fontSize - 1)))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .help(entry.line.map { "Line \($0): \(match)" } ?? match)
        }
      }
      if let meta, meta.starred || !meta.note.isEmpty {
        Spacer(minLength: 4)
        if meta.starred {
          Image(systemName: "star.fill")
            .font(.system(size: max(9, fontSize - 2)))
            .foregroundStyle(.yellow)
            .help("Starred")
        }
        if !meta.note.isEmpty {
          Image(systemName: "note.text")
            .font(.system(size: max(9, fontSize - 2)))
            .foregroundStyle(.orange)
            .help(meta.note)
        }
      }
      if let mark = state.git?.mark(for: entry.url, isFolder: entry.isFolder) {
        Spacer(minLength: 4)
        Text(mark.letter)
          .font(.system(size: max(10, fontSize - 2), weight: .bold, design: .monospaced))
          .foregroundStyle(mark.color)
          .help(mark.help)
      }
      if entry.isEvictedICloud {
        Spacer(minLength: 4)
        Image(systemName: "icloud.and.arrow.down")
          .font(.system(size: max(10, fontSize - 2)))
          .foregroundStyle(Color.accentColor)
          .help("In iCloud — Open or click Download to fetch locally")
      }
    }
    .padding(.horizontal, (4 * uiScale).rounded())
    .padding(.vertical, 1)
    .background(dropTargeted ? Color.accentColor.opacity(0.18) : Color.clear,
                in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    .modifier(FolderDrop(entry: entry, state: state, targeted: $dropTargeted))
  }
}

private struct FileTable: View {
  @ObservedObject var state: BrowserState
  @ObservedObject private var sidebarPrefs = SidebarPreferences.shared
  @FocusState private var focused: Bool
  /// Which columns show, in what order and how wide, for every list.
  @AppStorage("BaristaFilesColumns", store: BaristaDefaults.shared) private var savedColumns = Data()
  @State private var columns = TableColumnCustomization<FileEntry>()
  @State private var dropTargeted = false

  /// Read from the state, so a table made again (after an unreadable folder)
  /// shows the sort the list still has.
  private var order: Binding<[KeyPathComparator<FileEntry>]> {
    Binding {
      let order: SortOrder = state.ascending ? .forward : .reverse
      switch state.sortKey {
      case .name: return [KeyPathComparator(\FileEntry.name, order: order)]
      case .modified: return [KeyPathComparator(\FileEntry.modified, order: order)]
      case .created: return [KeyPathComparator(\FileEntry.created, order: order)]
      case .added: return [KeyPathComparator(\FileEntry.added, order: order)]
      case .size: return [KeyPathComparator(\FileEntry.sortableSize, order: order)]
      case .kind: return [KeyPathComparator(\FileEntry.kind, order: order)]
      }
    } set: { comparators in
      guard let first = comparators.first else { return }
      let ascending = first.order == .forward
      let key: FileSortKey
      switch first.keyPath {
      case \FileEntry.modified: key = .modified
      case \FileEntry.created: key = .created
      case \FileEntry.added: key = .added
      case \FileEntry.sortableSize: key = .size
      case \FileEntry.kind: key = .kind
      default: key = .name
      }
      // The table calls this from its sort delegate, where re-sorting its rows
      // is reentrant. Each assignment re-sorts, so only a change is assigned.
      DispatchQueue.main.async {
        if state.ascending != ascending { state.ascending = ascending }
        if state.sortKey != key { state.sortKey = key }
      }
    }
  }

  var body: some View {
    ScrollViewReader { proxy in
      table
        .focused($focused)
        .onChange(of: state.scrollTarget) { scroll(proxy) }
        .onChange(of: state.focusList) { focused = true }
        // A new window's listing can land before the table is shown. The
        // list takes the keys, so arrows work without a click first.
        .onAppear {
          if let saved = try? JSONDecoder().decode(TableColumnCustomization<FileEntry>.self, from: savedColumns) {
            columns = saved
          }
          scroll(proxy)
          focused = true
        }
        .onChange(of: columns) { savedColumns = (try? JSONEncoder().encode(columns)) ?? savedColumns }
    }
  }

  private func scroll(_ proxy: ScrollViewProxy) {
    guard let target = state.scrollTarget else { return }
    // The target arrives with the listing; its row isn't laid out yet.
    // Centered only up and down: `.center` also centers the row across, which
    // scrolls the Name column out of sight when the columns are wider than
    // the table (the preview open, say).
    DispatchQueue.main.async { proxy.scrollTo(target, anchor: UnitPoint(x: 0, y: 0.5)) }
  }

  private var table: some View {
    let uiScale = CGFloat(sidebarPrefs.uiScale)
    let listFontSize = CGFloat(sidebarPrefs.listFontSize) * uiScale
    let rowFont = Font.system(size: listFontSize)
    let rowHeight = max(28, (listFontSize * 2.15).rounded())
    return Table(of: FileEntry.self, selection: $state.selection, sortOrder: order, columnCustomization: $columns) {
      TableColumn("Name", value: \.name) { entry in
        TableNameCell(state: state, entry: entry, uiScale: uiScale, fontSize: listFontSize)
      }
      // Without its own minimum, Name is the column that gives way in a
      // narrow window; these minimums add up to about the list's.
      .width(min: (150 * uiScale).rounded(), ideal: (280 * uiScale).rounded())
      .customizationID("name")
      .disabledCustomizationBehavior(.visibility)
      TableColumn("Date Modified", value: \.modified) { entry in dateText(entry.modified, font: rowFont) }
        .width(min: (90 * uiScale).rounded(), ideal: (150 * uiScale).rounded())
        .customizationID("modified")
      TableColumn("Date Created", value: \.created) { entry in dateText(entry.created, font: rowFont) }
        .width(min: (90 * uiScale).rounded(), ideal: (150 * uiScale).rounded())
        .customizationID("created")
        .defaultVisibility(.hidden)
      TableColumn("Date Added", value: \.added) { entry in dateText(entry.added, font: rowFont) }
        .width(min: (90 * uiScale).rounded(), ideal: (150 * uiScale).rounded())
        .customizationID("added")
        .defaultVisibility(.hidden)
      TableColumn("Size", value: \.sortableSize) { entry in
        Text(entry.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "--")
          .font(rowFont)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(alignment: .leading) {
            if state.measuringSizes, let size = entry.size, state.largestSize > 0 {
              GeometryReader { geometry in
                RoundedRectangle(cornerRadius: 2).fill(Color.accentColor.opacity(0.25))
                  .frame(width: geometry.size.width * CGFloat(size) / CGFloat(state.largestSize))
              }
            }
          }
      }
      .width(min: (50 * uiScale).rounded(), ideal: (70 * uiScale).rounded())
      .customizationID("size")
      TableColumn("Kind", value: \.kind) { entry in
        Text(entry.kind).font(rowFont).foregroundStyle(.secondary).lineLimit(1)
      }
      .width(min: (60 * uiScale).rounded(), ideal: (120 * uiScale).rounded())
      .customizationID("kind")
    } rows: {
      ForEach(state.shown) { entry in
        TableRow(entry).itemProvider {
          let batch = DragTransfer.begin(for: entry.url, selection: state.selection, in: state.shown)
          return NSItemProvider(object: (batch.first ?? entry.url) as NSURL)
        }
      }
    }
    .font(rowFont)
    .environment(\.defaultMinListRowHeight, rowHeight)
    .contextMenu(forSelectionType: URL.self) { urls in
      EntryMenu(state: state, urls: urls)
    } primaryAction: { urls in
      state.selection = urls
      state.openSelection()
    }
    .alternatingRowBackgrounds(.disabled)
    .onDrop(of: DropContent.types, isTargeted: $dropTargeted) { providers in state.drop(providers) }
    .overlay {
      TableScaleConfigurator(uiScale: sidebarPrefs.uiScale, rowHeight: rowHeight,
                             rowCount: state.shown.count, location: state.location)
        .allowsHitTesting(false)
    }
    .overlay { if dropTargeted && state.acceptsDrops { DropHighlight() } }
  }

  private static let dateStyle = Date.FormatStyle.dateTime.year().month().day().hour().minute()

  /// A volume that keeps no creation or added date answers nothing.
  private func dateText(_ date: Date, font: Font) -> some View {
    Text(date == .distantPast ? "--" : date.formatted(Self.dateStyle)).font(font).foregroundStyle(.secondary)
  }
}

/// Applies `uiScale` and `listFontSize` directly to SwiftUI `Table`'s underlying AppKit `NSTableView`
/// row height and column header cells.
private struct TableScaleConfigurator: NSViewRepresentable {
  let uiScale: Double
  let rowHeight: CGFloat
  let rowCount: Int
  let location: URL

  func makeNSView(context: Context) -> NSView { NSView(frame: .zero) }

  func updateNSView(_ view: NSView, context: Context) {
    let scale = CGFloat(uiScale)
    let targetRowHeight = rowHeight
    DispatchQueue.main.async {
      guard let root = Self.rootContainer(for: view),
            let tableView = Self.findTableView(in: root, matching: view) else { return }
      if abs(tableView.rowHeight - targetRowHeight) > 0.5 {
        tableView.rowHeight = targetRowHeight
        tableView.tile()
      }
      let headerSize = max(10, 11.5 * scale)
      let headerFont = NSFont.systemFont(ofSize: headerSize, weight: .medium)
      var updatedHeader = false
      for column in tableView.tableColumns {
        if abs((column.headerCell.font?.pointSize ?? 0) - headerSize) > 0.25 {
          column.headerCell.font = headerFont
          updatedHeader = true
        }
      }
      if updatedHeader {
        tableView.headerView?.needsDisplay = true
      }
    }
  }

  private static func rootContainer(for view: NSView) -> NSView? {
    if let contentView = view.window?.contentView { return contentView }
    var current: NSView? = view
    while let parent = current?.superview { current = parent }
    return current
  }

  private static func findTableView(in root: NSView, matching probe: NSView) -> NSTableView? {
    let probeRect = probe.bounds.isEmpty ? nil : probe.convert(probe.bounds, to: root)
    var stack = [root]
    while let node = stack.popLast() {
      if let tableView = node as? NSTableView, tableView.headerView != nil {
        if let probeRect {
          if tableView.convert(tableView.bounds, to: root).intersects(probeRect) {
            return tableView
          }
        } else {
          return tableView
        }
      }
      stack.append(contentsOf: node.subviews)
    }
    return nil
  }
}

/// The right-click menu for `urls`, or for the shown folder when the click
/// was on empty space.
struct EntryMenu: View {
  @ObservedObject var state: BrowserState
  let urls: Set<URL>

  var body: some View {
    if urls.isEmpty {
      folderMenu
    } else {
      let entries = state.shown.filter { urls.contains($0.url) }
      let sorted = entries.map(\.url)
      let single = urls.count == 1 ? urls.first : nil
      // As the listing decided: an app or other package opens, it isn't browsed.
      let singleFolder = single.flatMap { url in entries.first?.isFolder == true ? url : nil }
      Button("Open") {
        state.selection = urls
        state.openSelection()
      }
      .keyboardShortcut("o")
      if let singleFolder {
        Button("Open in New Tab") { state.newTab(at: singleFolder) }
      } else if let single, entries.first?.isEvictedICloud == false {
        OpenWithMenu(state: state, url: single)
      }
      let mediaItems = sorted.filter { ViewerKind.of($0)?.isMedia == true }
      if !mediaItems.isEmpty {
        Button(mediaItems.count > 1 ? "Open \(mediaItems.count) Items in Kino" : "Open in Kino") {
          KinoHandoff.open(mediaItems)
        }
      }
      let mediaURLs = BrowserState.localMediaURLs(entries)
      let evicted = entries.filter(\.isEvictedICloud).map(\.url)
      let inCloud = entries.filter { $0.isInICloud && !$0.isEvictedICloud }.map(\.url)
      if mediaURLs.count > 1 {
        Menu("Open Media Batch") {
          Button("Display Gallery (Mosaic Pattern)") {
            ViewerController.shared.openBatch(mediaURLs, title: state.location.lastPathComponent,
                                              mode: .gallery, layout: .mosaic)
          }
          Button("Display Gallery (Justified)") {
            ViewerController.shared.openBatch(mediaURLs, title: state.location.lastPathComponent,
                                              mode: .gallery, layout: .justified)
          }
          Button("Free Board Mode") {
            ViewerController.shared.openBatch(mediaURLs, title: state.location.lastPathComponent, mode: .free)
          }
          Button("Tiles Window") { ViewerController.shared.open(mediaURLs) }
          Button("Separate Windows") { mediaURLs.forEach { _ = ViewerController.shared.open($0) } }
        }
      }
      if mediaURLs.count == 1, let target = mediaURLs.first {
        Button("AI Enhance & Upscale…") {
          _ = ViewerController.shared.openAndEnhance(target)
        }
      }
      if !mediaURLs.isEmpty {
        AddToCollectionMenu(urls: { mediaURLs }, done: { _ in })
      }
      if !evicted.isEmpty {
        Button("Download from iCloud Now") { state.downloadICloud(evicted) }
      }
      if !inCloud.isEmpty {
        Button("Remove Local Download") { state.evictICloud(inCloud) }
      }
      if let single, state.smartView != nil || single.deletingLastPathComponent().standardizedFileURL.path != state.location.path {
        Button("Show in Enclosing Folder") {
          state.selection = [single]
          state.revealSelection()
        }
      }
      let allStarred = !sorted.isEmpty && sorted.allSatisfy { FileMetadataStore.shared.isStarred($0) }
      Button(allStarred ? "Unstar" : "Star") {
        sorted.forEach { FileMetadataStore.shared.setStarred(!allStarred, for: $0) }
        if state.smartView != nil { state.reload() }
      }
      .keyboardShortcut("b")
      Button("Quick Look") {
        state.selection = urls
        state.onQuickLook?()
      }
      .keyboardShortcut("y")
      Button("Get Info") { state.inspecting = sorted }.keyboardShortcut("i")
      Divider()
      if let single {
        Button("Rename") { state.beginRename(single) }.keyboardShortcut(.return, modifiers: [])
      }
      Button("Duplicate") {
        state.selection = urls
        state.duplicateSelection()
      }
      .keyboardShortcut("d")
      Button("Make Alias") {
        state.selection = urls
        state.makeAliasSelection()
      }
      .keyboardShortcut("a", modifiers: [.command, .control])
      if !state.isDeepSearch {
        Button("New Folder with Selection") {
          state.selection = urls
          state.newFolderWithSelection()
        }
        .keyboardShortcut("n", modifiers: [.command, .control])
        Button(single.map { "Compress “\($0.lastPathComponent)”" } ?? "Compress \(urls.count) Items") {
          state.selection = urls
          state.compressSelection()
        }
      }
      if let singleFolder {
        Divider()
        if let rec = FolderVaultStore.shared.record(for: singleFolder) {
          if !FolderVaultStore.shared.isLocked(rec) {
            Button("Lock Folder Now") {
              FolderVaultStore.shared.lock(rec)
              state.reload()
            }
          }
          Button("Remove Password Protection…") {
            state.vaultSheetAction = .remove(rec)
          }
        } else {
          Button("Password-Protect Folder…") {
            state.vaultSheetAction = .protect(singleFolder)
          }
        }
        Button("Set as Startup Folder") {
          SidebarPreferences.shared.setStartupFolder(singleFolder)
        }
        Button("Storage & True Duplicates…") {
          state.storageSheetFolder = singleFolder
        }
      }
      Divider()
      ToolButtons(urls: sorted, directory: singleFolder ?? state.location)
      Divider()
      // ⌘C here, then ⌘V or Move Items Here (⌥⌘V) in another folder.
      Button("Copy") {
        state.selection = urls
        state.copySelection()
      }
      .keyboardShortcut("c")
      TagsMenu(state: state, urls: sorted)
      // AirDrop, Mail, Messages, and the rest, as a submenu.
      ShareLink(items: sorted)
      Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(sorted) }
      Button("Copy Path") { copyText(sorted.map(\.path).joined(separator: "\n")) }
        .keyboardShortcut("c", modifiers: [.command, .option])
      Button("Copy Relative Path") {
        let root = FileOperations.repoRoot(of: state.location) ?? state.location
        copyText(sorted.map { PopoverController.relativePath($0, from: root) }.joined(separator: "\n"))
      }
      Button("Add to Shelf") { NotificationCenter.default.post(name: .browserAddToShelf, object: sorted) }
      Divider()
      Button("Move to Trash") {
        state.selection = urls
        state.trashSelection()
      }
      .keyboardShortcut(.delete)
    }
  }

  /// Right-click on the list's empty space: the shown folder itself.
  @ViewBuilder
  private var folderMenu: some View {
    Button("New Folder") { state.newFolder() }.keyboardShortcut("n", modifiers: [.command, .shift])
    Button("Storage & True Duplicates…") { state.storageSheetFolder = state.location }
      .keyboardShortcut("d", modifiers: [.command, .option, .shift])
    Button("Paste") { state.paste(move: false) }.disabled(!state.canPaste).keyboardShortcut("v")
    Button("Move Items Here") { state.paste(move: true) }.disabled(!state.canPaste)
      .keyboardShortcut("v", modifiers: [.command, .option])
    Button("Get Info") { state.inspecting = [state.location] }
    if !state.tabs.selected.destination.isVirtual {
      let starred = FileMetadataStore.shared.isStarred(state.location)
      Button(starred ? "Unstar Current Folder" : "Star Current Folder") {
        FileMetadataStore.shared.toggleStar(state.location)
      }
      .keyboardShortcut("b")
      Button("Set as Startup Folder") {
        SidebarPreferences.shared.setStartupFolder(state.location)
      }
      if let rec = FolderVaultStore.shared.record(covering: state.location) {
        if !FolderVaultStore.shared.isLocked(rec) {
          Button("Lock Folder Now") {
            FolderVaultStore.shared.lock(rec)
            state.reload()
          }
        }
        Button("Remove Password Protection…") { state.vaultSheetAction = .remove(rec) }
      } else {
        Button("Password-Protect This Folder…") { state.vaultSheetAction = .protect(state.location) }
      }
      Divider()
      Button("Save Filter & View for This Folder") { state.saveCustomFilterForCurrentFolder() }
      Button("Reset View to Finder .DS_Store") { state.resetFolderViewToFinder() }
    }
    if state.workspace == nil {
      Button("Make Workspace Here") { state.makeWorkspace() }
        .help("Adds tasks.org and notes and ideas folders, and shows them as a board")
    }
    Divider()
    Picker("View", selection: $state.layout) {
      ForEach(BrowserLayout.allCases) { Text($0.title).tag($0) }
    }
    Picker("Sort By", selection: $state.sortKey) {
      ForEach(FileSortKey.allCases) { Text($0.title).tag($0) }
    }
    Toggle("Calculate All Sizes", isOn: $state.measuringSizes)
    Button("Use as Defaults") { state.useAsDefaults() }
      .help("Folders you haven't set a view for, and new windows, look like this one")
    Divider()
    ToolButtons(urls: [state.location], directory: state.location)
    Divider()
    Button("Copy Path") { copyText(state.location.path) }
  }
}

/// Open in each installed editor, and a terminal in `directory`.
private struct ToolButtons: View {
  let urls: [URL]
  let directory: URL

  var body: some View {
    ForEach(PopoverController.editors, id: \.app) { editor in
      Button("Open in \(editor.name)") {
        NSWorkspace.shared.open(urls, withApplicationAt: editor.app, configuration: NSWorkspace.OpenConfiguration())
      }
    }
    Button("Terminal Here") {
      ActionRunner.openTerminal("cd " + ActionRunner.shellQuote(directory.path), arguments: [])
    }
    if urls.count == 1, let rom = urls.first, ROMApp.isROM(rom) {
      ForEach(ROMApp.installed, id: \.title) { app in
        Button(app.title) { app.open(rom) }
      }
    }
  }
}

/// A repository or worktree in the sidebar: its editors, a terminal, and
/// lazygit at its top, and its branch to paste into a prompt.
private struct RepoMenu: View {
  let root: URL
  let branch: String?

  var body: some View {
    ToolButtons(urls: [root], directory: root)
    if let lazygit = Tool.find("lazygit") {
      Button("lazygit") {
        ActionRunner.openTerminal("cd " + ActionRunner.shellQuote(root.path) + " && "
                                  + ActionRunner.shellQuote(lazygit), arguments: [])
      }
    }
    Divider()
    if let branch { Button("Copy Branch Name") { copyText(branch) } }
    Button("Copy Path") { copyText(root.path) }
  }
}

/// SNES tools that declare no document types, so Open With never lists them.
struct ROMApp {
  let title: String
  let bundleID: String
  let arguments: (URL) -> [String]

  static let all = [
    ROMApp(title: "Open in yaze", bundleID: "com.scawful.yaze") { ["--rom_file", $0.path] },
    ROMApp(title: "Play in Mesen2 OOS", bundleID: "ca.mesen.oos") { [$0.path] },
  ]

  static var installed: [ROMApp] { all.filter { $0.app != nil } }

  static func isROM(_ url: URL) -> Bool { ["sfc", "smc"].contains(url.pathExtension.lowercased()) }

  var app: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) }

  /// A new instance with the ROM as its argument: a running one would ignore
  /// launch arguments.
  func open(_ rom: URL) {
    guard let app else { return }
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.arguments = arguments(rom)
    configuration.createsNewApplicationInstance = true
    NSWorkspace.shared.openApplication(at: app, configuration: configuration) { _, error in
      if let error { DockStore.log("could not open \(rom.path) with \(app.path): \(error)") }
    }
  }
}

/// The name being edited in place: Return renames, Escape keeps the old
/// name, and clicking away renames, as in Finder.
struct RenameField: View {
  let state: BrowserState
  let entry: FileEntry
  @State private var text: String
  @FocusState private var focused: Bool

  init(state: BrowserState, entry: FileEntry) {
    self.state = state
    self.entry = entry
    // The on-disk name: a localized name can hide the extension.
    _text = State(initialValue: entry.url.lastPathComponent)
  }

  var body: some View {
    TextField("Name", text: $text)
      .textFieldStyle(.plain)
      .focused($focused)
      // Return and Escape hand the keys back to the list; a click elsewhere
      // keeps focus where it went.
      .onSubmit {
        state.commitRename(entry.url, to: text)
        state.focusList += 1
      }
      .onExitCommand {
        state.renaming = nil
        state.focusList += 1
      }
      // Focus leaves while the table is changing its selection; reloading the
      // rows inside that delegate call is reentrant, so the commit waits a turn.
      .onChange(of: focused) {
        guard !focused else { return }
        let url = entry.url, name = text
        DispatchQueue.main.async { state.commitRename(url, to: name) }
      }
      // The row is still being laid out when the field appears, and focus
      // selects the whole name before the stem can be selected.
      .onAppear {
        DispatchQueue.main.async {
          focused = true
          DispatchQueue.main.async {
            guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.string == text else { return }
            editor.setSelectedRange(FileOperations.stem(text, isFolder: entry.isFolder))
          }
        }
      }
  }
}

/// A browser window is the Quick Look panel's controller while it shows the
/// window's selection, and keeps the panel on the selection as it changes.
/// Barista's scroll bars float over what they scroll and fade, whatever the
/// system's Show Scroll Bars setting; folder views show them on hover.
enum OverlayScrollers {
  static func install() {
    guard let method = class_getClassMethod(NSScroller.self, #selector(getter: NSScroller.preferredScrollerStyle))
    else { return }
    let overlay: @convention(block) (AnyObject) -> Int = { _ in NSScroller.Style.overlay.rawValue }
    method_setImplementation(method, imp_implementationWithBlock(overlay))
  }
}

final class BrowserWindow: NSWindow, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
  private weak var state: BrowserState?
  private var selectionWatch: AnyCancellable?
  private var themeWatch: AnyCancellable?
  private weak var hovered: NSScrollView?
  private var hoverFlashedAt = Date.distantPast

  private var previewed: [URL] { state?.selectedURLs ?? [] }

  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
    guard ViewerPreferences.shared.allowFullHeight,
          let screen = screen ?? self.screen ?? NSScreen.main else {
      return super.constrainFrameRect(frameRect, to: screen)
    }
    var rect = frameRect
    let bounds = screen.frame
    let minVisible: CGFloat = 48
    if rect.maxY > bounds.maxY {
      if rect.height <= bounds.height {
        rect.origin.y = bounds.maxY - rect.height
      } else {
        rect.origin.y = bounds.minY
        rect.size.height = bounds.height
      }
    }
    if rect.minY < bounds.minY - rect.height + minVisible {
      rect.origin.y = bounds.minY - rect.height + minVisible
    }
    return rect
  }

  override func sendEvent(_ event: NSEvent) {
    switch event.type {
    case .mouseMoved:
      showScrollers(at: event.locationInWindow)
    case .leftMouseDown:
      // A drag up or down the list selects rows, as in Finder; sideways
      // it still carries the files out.
      var view = contentView?.hitTest(event.locationInWindow)
      while let current = view, !(current is NSTableView) { view = current.superview }
      (view as? NSTableView)?.verticalMotionCanBeginDrag = false
    default:
      break
    }
    super.sendEvent(event)
  }

  /// Overlay scroll bars only show while scrolling; these show while the
  /// pointer moves over what scrolls.
  private func showScrollers(at point: NSPoint) {
    guard let scroll = contentView?.hitTest(point)?.enclosingScrollView else { return }
    let now = Date()
    guard scroll !== hovered || now.timeIntervalSince(hoverFlashedAt) > 0.6 else { return }
    hovered = scroll
    hoverFlashedAt = now
    scroll.flashScrollers()
  }

  func watch(_ state: BrowserState) {
    self.state = state
    // $selection fires before the value changes; read it on the next turn.
    selectionWatch = state.$selection.receive(on: DispatchQueue.main).sink { [weak self] _ in
      guard let self, QLPreviewPanel.sharedPreviewPanelExists(),
            let panel = QLPreviewPanel.shared(), panel.isVisible, panel.dataSource === self else { return }
      panel.reloadData()
    }
    let prefs = SidebarPreferences.shared
    applyWindowTheme(prefs.resolvedTheme)
    themeWatch = Publishers.CombineLatest4(
      prefs.$themePreset, prefs.$accentChoice, prefs.$customAccentHex, prefs.$appearanceMode
    )
    .receive(on: DispatchQueue.main)
    .sink { [weak self] _, _, _, _ in
      self?.applyWindowTheme(SidebarPreferences.shared.resolvedTheme)
    }
  }

  private func applyWindowTheme(_ theme: ResolvedAppTheme) {
    backgroundColor = theme.surfaceNSColor ?? .controlBackgroundColor
    if let scheme = theme.colorScheme {
      appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
    } else {
      appearance = nil
    }
  }

  func toggleQuickLook() {
    guard let panel = QLPreviewPanel.shared() else { return }
    if panel.isVisible {
      panel.orderOut(nil)
    } else if !previewed.isEmpty {
      panel.makeKeyAndOrderFront(nil)
    }
  }

  override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

  override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
    panel.dataSource = self
    panel.delegate = self
  }

  override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
    panel.dataSource = nil
    panel.delegate = nil
  }

  func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previewed.count }

  func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
    let urls = previewed
    return urls.indices.contains(index) ? urls[index] as NSURL : nil
  }

  /// Space closes the panel and arrows move the list's selection, as in Finder.
  func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
    guard event.type == .keyDown else { return false }
    if event.keyCode == 49 {
      panel.orderOut(nil)
      return true
    }
    guard (123...126).contains(event.keyCode), let responder = firstResponder, responder !== self else { return false }
    responder.keyDown(with: event)
    return true
  }
}

extension Notification.Name {
  /// The browser has no store; the agent delegate adds these URLs to the shelf.
  static let browserAddToShelf = Notification.Name("BrowserAddToShelf")
}

extension FileEntry {
  /// Folders sort below every file when sorting by size.
  var sortableSize: Int64 { size ?? -1 }
}

extension GitMark {
  var color: Color {
    switch self {
    case .modified, .renamed: return .orange
    case .added, .untracked: return .green
    case .deleted, .conflicted: return .red
    case .inside: return .secondary
    }
  }

  var help: String {
    switch self {
    case .modified: return "Modified"
    case .added: return "Added"
    case .deleted: return "Deleted"
    case .renamed: return "Renamed"
    case .untracked: return "Untracked"
    case .conflicted: return "Conflicted"
    case .inside: return "Has changes inside"
    }
  }
}

extension FileOperations {
  /// Moves `urls` to the Trash, then registers Undo on `undo` to put them
  /// back where they were, and Redo to trash them again. `changed` runs on
  /// the main thread with what each step moved, by the paths they left.
  static func trash(_ urls: [URL], undo: UndoManager?, target: AnyObject,
                    changed: @escaping (_ trashed: [URL], _ restored: [URL], _ problem: String?) -> Void) {
    NSWorkspace.shared.recycle(urls) { moved, error in
      DispatchQueue.main.async {
        if let error { DockStore.log("could not move files to the Trash: \(error)") }
        changed(Array(moved.keys), [], error?.localizedDescription)
        guard let undo, !moved.isEmpty else { return }
        // The manager keeps its actions; holding it from them would keep it.
        undo.registerUndo(withTarget: target) { [weak undo] target in
          var restored: [URL] = []
          var failures: [String] = []
          for (original, trashed) in moved {
            do { restored.append(try restore(trashed, to: original)) } catch { failures.append(error.localizedDescription) }
          }
          changed([], restored, failures.isEmpty ? nil : failures.joined(separator: "\n"))
          undo?.registerUndo(withTarget: target) { [weak undo] target in
            trash(restored, undo: undo, target: target, changed: changed)
          }
          undo?.setActionName("Move to Trash")
        }
        undo.setActionName("Move to Trash")
      }
    }
  }
}

/// Hosts `InfraSidebarRow` so `InfraModel.shared` is accessed on the MainActor inside SwiftUI `body`.
private struct InfraSidebarRowHost: View {
  @ObservedObject var state: BrowserState

  var body: some View {
    InfraSidebarRow(state: state, infra: InfraModel.shared)
  }
}

private struct InfraSidebarRow: View {
  @ObservedObject var state: BrowserState
  @ObservedObject var infra: InfraModel
  @ObservedObject private var sidebarPrefs = SidebarPreferences.shared

  var body: some View {
    let active = state.infraShown
    let running = infra.runningCount
    let pulse = infra.hasActiveTraining || running > 0
    let accent = sidebarPrefs.resolvedTheme.accent
    return Label {
      HStack(spacing: sidebarPrefs.scaled(6)) {
        Text("Infra & Trainings")
          .lineLimit(1)
          .fontWeight(active ? .semibold : .regular)
        Spacer(minLength: 4)
        if pulse {
          Circle()
            .fill(Color.green)
            .frame(width: sidebarPrefs.scaled(7), height: sidebarPrefs.scaled(7))
            .overlay(Circle().stroke(Color.green.opacity(0.35), lineWidth: 2.5))
          if running > 0 {
            Text("\(running)")
              .font(.system(size: sidebarPrefs.scaled(10), weight: .bold).monospacedDigit())
              .foregroundStyle(.white)
              .padding(.horizontal, sidebarPrefs.scaled(6))
              .padding(.vertical, 1)
              .background(Color.green, in: Capsule())
          }
        } else if let count = infra.snapshot?.trainings.count, count > 0 {
          Text("\(count)")
            .font(.system(size: sidebarPrefs.scaled(10), weight: .semibold).monospacedDigit())
            .foregroundStyle(.secondary)
            .padding(.horizontal, sidebarPrefs.scaled(6))
            .padding(.vertical, 1)
            .background(Color.primary.opacity(0.08), in: Capsule())
        }
      }
    } icon: {
      Image(systemName: "cpu")
        .foregroundStyle(pulse ? Color.green : accent)
    }
    .contentShape(Rectangle())
    .listRowBackground(
      RoundedRectangle(cornerRadius: 6, style: .continuous)
        .fill(active ? accent.opacity(0.18) : Color.clear)
        .padding(.horizontal, 6)
    )
    .onTapGesture {
      state.openInfraTab(inNewTab: NSEvent.modifierFlags.contains(.command))
    }
    .help("GPU cluster, Ollama models, Vast.ai instances, and training runs (⇧⌘I)")
    .contextMenu {
      Button("Open in New Tab") { state.newTab(destination: .infra) }
    }
  }
}

/// Hosts `AFSSidebarRow` so `AFSExplorerModel.shared` is accessed on the MainActor inside SwiftUI `body`.
private struct AFSSidebarRowHost<FontMenu: View>: View {
  @ObservedObject var state: BrowserState
  @ViewBuilder let fontSizeMenu: () -> FontMenu

  var body: some View {
    AFSSidebarRow(state: state, explorer: AFSExplorerModel.shared, fontSizeMenu: fontSizeMenu)
  }
}

private struct StudioSidebarRowHost<FontMenu: View>: View {
  @ObservedObject var state: BrowserState
  @ObservedObject private var library = AIMediaLibraryStore.shared
  @ObservedObject private var sidebarPrefs = SidebarPreferences.shared
  @ViewBuilder let fontSizeMenu: () -> FontMenu

  var body: some View {
    let count = library.items.count
    Label {
      HStack(spacing: sidebarPrefs.scaled(6)) {
        Text("Kino Studio")
          .lineLimit(1)
        Spacer(minLength: 4)
        if count > 0 {
          Text("\(count)")
            .font(.system(size: sidebarPrefs.scaled(10), weight: .semibold).monospacedDigit())
            .foregroundStyle(.secondary)
        }
      }
    } icon: {
      Image(systemName: "film.stack")
        .foregroundStyle(.orange)
    }
    .contentShape(Rectangle())
    .onTapGesture {
      KinoHandoff.open([])
    }
    .help("Launch standalone Kino AI photo, video & LoRA studio")
    .contextMenu {
      Button("Launch Kino") { KinoHandoff.open([]) }
      Button("Browse Kino Studio Renders") { state.go(to: AIMediaLibraryStore.shared.ensureStudioFolder()) }
      Divider()
      fontSizeMenu()
    }
  }
}

private struct AFSSidebarRow<FontMenu: View>: View {
  @ObservedObject var state: BrowserState
  @ObservedObject var explorer: AFSExplorerModel
  @ObservedObject private var sidebarPrefs = SidebarPreferences.shared
  @ViewBuilder let fontSizeMenu: () -> FontMenu

  var body: some View {
    let active = state.afsShown
    let unacked = explorer.snapshot == nil ? 0 : explorer.unackedTotal
    let accent = sidebarPrefs.resolvedTheme.accent
    return Label {
      HStack(spacing: sidebarPrefs.scaled(6)) {
        Text("AFS Explorer")
          .lineLimit(1)
          .fontWeight(active ? .semibold : .regular)
        Spacer(minLength: 4)
        if unacked > 0 {
          Text("\(unacked)")
            .font(.system(size: sidebarPrefs.scaled(10), weight: .bold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, sidebarPrefs.scaled(6))
            .padding(.vertical, 1)
            .background(Color.orange, in: Capsule())
            .help("\(unacked) unacked AFS message\(unacked == 1 ? "" : "s")")
        }
      }
    } icon: {
      Image(systemName: "square.stack.3d.up")
        .foregroundStyle(accent)
    }
    .contentShape(Rectangle())
    .listRowBackground(
      RoundedRectangle(cornerRadius: 6, style: .continuous)
        .fill(active ? accent.opacity(0.18) : Color.clear)
        .padding(.horizontal, 6)
    )
    .onTapGesture {
      state.openAFSTab(inNewTab: NSEvent.modifierFlags.contains(.command))
    }
    .help("Native AFS Hivemind, Knowledge, Memory, Scratchpad & Tasks Explorer (⇧⌘E)")
    .contextMenu {
      Button("Open in New Tab") { state.newTab(destination: .afs) }
      Divider()
      fontSizeMenu()
    }
  }
}

private struct AFSStatusDetailsView: View {
  @ObservedObject private var explorer = AFSExplorerModel.shared

  var body: some View {
    if let snapshot = explorer.snapshot {
      let unacked = explorer.unackedTotal
      if unacked > 0 {
        Text("\(snapshot.contexts.count) contexts · \(unacked) unacked")
      } else {
        Text("\(snapshot.contexts.count) contexts · \(snapshot.documents.count) docs")
      }
    } else if explorer.loading {
      Text("Loading AFS…")
    } else {
      Text("Hivemind & Contexts")
    }
  }
}

/// Generous full-width collapsible sidebar section header with animated chevron & collapsed badge.
private struct SidebarSectionHeader<Trailing: View>: View {
  let title: String
  let symbol: String
  var count: Int? = nil
  @Binding var isExpanded: Bool
  let uiScale: Double
  let accent: Color
  @ViewBuilder var trailing: Trailing
  @State private var hovering = false

  var body: some View {
    let scale = CGFloat(uiScale)
    HStack(spacing: (6 * scale).rounded()) {
      Image(systemName: "chevron.right")
        .font(.system(size: (9.5 * scale).rounded(), weight: .semibold))
        .foregroundStyle(.secondary)
        .rotationEffect(.degrees(isExpanded ? 90 : 0))
        .animation(.easeInOut(duration: 0.15), value: isExpanded)
        .frame(width: (10 * scale).rounded())
      Image(systemName: symbol)
        .font(.system(size: (10.5 * scale).rounded(), weight: .semibold))
        .foregroundStyle(hovering ? accent : .secondary)
      Text(title)
        .font(.system(size: (11 * scale).rounded(), weight: .semibold))
        .foregroundStyle(.secondary)
        .textCase(.uppercase)
        .lineLimit(1)
      if !isExpanded, let count, count > 0 {
        Text("\(count)")
          .font(.system(size: (9.5 * scale).rounded(), weight: .bold).monospacedDigit())
          .foregroundStyle(.secondary)
          .padding(.horizontal, (5 * scale).rounded())
          .padding(.vertical, 1)
          .background(Color.primary.opacity(0.08), in: Capsule())
      }
      Spacer(minLength: 4)
      trailing
    }
    .padding(.horizontal, (6 * scale).rounded())
    .frame(minHeight: (28 * scale).rounded())
    .background(
      RoundedRectangle(cornerRadius: 6, style: .continuous)
        .fill(hovering ? Color.primary.opacity(0.06) : Color.clear)
    )
    .contentShape(Rectangle())
    .onHover { hovering = $0 }
    .onTapGesture {
      withAnimation(.easeInOut(duration: 0.16)) {
        isExpanded.toggle()
      }
    }
  }
}

private extension SidebarSectionHeader where Trailing == EmptyView {
  init(title: String, symbol: String, count: Int? = nil,
       isExpanded: Binding<Bool>, uiScale: Double, accent: Color) {
    self.init(title: title, symbol: symbol, count: count, isExpanded: isExpanded,
              uiScale: uiScale, accent: accent, trailing: { EmptyView() })
  }
}

/// Detects middle-clicks (`buttonNumber == 2`) on a view without interfering with SwiftUI left-clicks or drags.
private struct MiddleClickMonitor: NSViewRepresentable {
  let onMiddleClick: () -> Void

  func makeNSView(context: Context) -> MonitorView {
    let view = MonitorView()
    view.onMiddleClick = onMiddleClick
    return view
  }

  func updateNSView(_ nsView: MonitorView, context: Context) {
    nsView.onMiddleClick = onMiddleClick
  }

  final class MonitorView: NSView {
    var onMiddleClick: (() -> Void)?

    override func hitTest(_ point: NSPoint) -> NSView? {
      if let event = NSApp.currentEvent,
         (event.type == .otherMouseDown || event.type == .otherMouseUp),
         event.buttonNumber == 2 {
        return super.hitTest(point)
      }
      return nil
    }

    override func otherMouseDown(with event: NSEvent) {
      guard event.buttonNumber == 2 else { super.otherMouseDown(with: event); return }
    }

    override func otherMouseUp(with event: NSEvent) {
      guard event.buttonNumber == 2 else { super.otherMouseUp(with: event); return }
      let local = convert(event.locationInWindow, from: nil)
      if bounds.contains(local) {
        onMiddleClick?()
      }
    }
  }
}

enum KinoHandoff {
  static var appURL: URL? {
    let cand = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Applications/Kino.app")
    return FileManager.default.fileExists(atPath: cand.path) ? cand : nil
  }

  static func open(_ urls: [URL]) {
    let valid = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
    guard let app = appURL else { return }
    let cfg = NSWorkspace.OpenConfiguration()
    cfg.activates = true
    if valid.isEmpty {
      NSWorkspace.shared.openApplication(at: app, configuration: cfg)
    } else {
      NSWorkspace.shared.open(valid, withApplicationAt: app, configuration: cfg)
    }
  }
}
