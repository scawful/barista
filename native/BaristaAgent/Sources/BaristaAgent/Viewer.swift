import AVFoundation
import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

/// What the viewer shows natively; anything else opens in its default app.
enum ViewerKind: Equatable {
  case markdown, image, video

  var isMedia: Bool { self != .markdown }

  /// Movies AVFoundation can play; an MKV or WebM opens in its own player.
  private static let playable = Set(AVURLAsset.audiovisualTypes().map(\.rawValue))

  static func of(_ url: URL) -> ViewerKind? {
    let ext = url.pathExtension.lowercased()
    if ["md", "markdown", "mdown", "mkd"].contains(ext) { return .markdown }
    guard let type = UTType(filenameExtension: ext) else { return nil }
    if type.conforms(to: .image) { return .image }
    if type.conforms(to: .movie), playable.contains(type.identifier) { return .video }
    return nil
  }

  /// Match file admission across the viewer, Open With and Get Info. A
  /// folder named "images.png" still belongs in the file browser.
  static func readable(_ url: URL) -> ViewerKind? {
    var directory: ObjCBool = false
    guard url.isFileURL, let kind = of(url),
          FileManager.default.fileExists(atPath: url.path, isDirectory: &directory), !directory.boolValue,
          FileManager.default.isReadableFile(atPath: url.path) else { return nil }
    return kind
  }

  /// The other files in `url`'s folder the arrow keys step through, in
  /// Finder's name order: Markdown, or pictures and movies together.
  static func siblings(of url: URL) -> [URL] {
    guard let kind = of(url),
          let urls = try? FileManager.default.contentsOfDirectory(
            at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
    else { return [url] }
    let matching = urls.filter { !$0.hasDirectoryPath && of($0)?.isMedia == kind.isMedia }
      .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    // Directory enumeration can return /private/var for a tile opened at
    // /var. Keep the same URL representation as the tile for navigation.
    return matching.isEmpty ? [url] : matching.map(\.standardizedFileURL)
  }
}

/// Small native windows for Markdown, pictures, and movies, so a file from
/// the dock does not open a whole editor. yabai floats them by title (see
/// `Yabai.ensureViewerRule`); macOS window tabbing is off, so each stays one
/// window to the tiler.
final class ViewerController: NSObject, NSWindowDelegate {
  static let shared = ViewerController()
  static let titleSuffix = " - Barista Viewer"
  static let styleMask: NSWindow.StyleMask = [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView]

  private static let suspendDelay: TimeInterval = 60

  private var windows: [NSWindow] = []
  private var models: [ObjectIdentifier: ViewerModel] = [:]
  private var eventMonitor: Any?
  private var observers: [ObjectIdentifier: [NSObjectProtocol]] = [:]
  private var workspaceObservers: [ObjectIdentifier: NSObjectProtocol] = [:]
  private var suspendTimers: [ObjectIdentifier: DispatchWorkItem] = [:]
  private var chrome: [ObjectIdentifier: AnyCancellable] = [:]
  private var pressure: DispatchSourceMemoryPressure?

  /// The picture or movie the bar acts on in `window`, if it is a viewer.
  func media(in window: NSWindow) -> MediaState? { models[ObjectIdentifier(window)]?.media }

  /// True when `window` is a standalone Markdown viewer.
  func isMarkdown(in window: NSWindow) -> Bool {
    models[ObjectIdentifier(window)]?.isMedia == false
  }

  /// Shows `url` if the viewer handles it; returns false when it doesn't.
  @discardableResult
  func open(_ url: URL) -> Bool { open([url]) }

  /// Shows the files the viewer handles, several pictures and movies as
  /// tiles in one window; returns false when it handles none of them.
  @discardableResult
  func open(_ urls: [URL]) -> Bool {
    var documents: [URL] = []
    var media: [URL] = []
    var seen: Set<URL> = []
    for url in urls {
      let file = url.standardizedFileURL
      guard seen.insert(file).inserted, let kind = ViewerKind.readable(file) else { continue }
      if kind.isMedia { media.append(file) } else { documents.append(file) }
    }
    for file in documents { show([file]) }
    if !media.isEmpty { show(media) }
    return !documents.isEmpty || !media.isEmpty
  }

  private func show(_ urls: [URL]) {
    if urls.count == 1, let window = windows.first(where: { models[ObjectIdentifier($0)]?.shows(urls[0]) == true }) {
      models[ObjectIdentifier(window)]?.focus(urls[0])
      return present(window)
    }
    let model = ViewerModel(urls: urls)
    makeWindow(for: model)
  }

  /// Shows every picture and movie in `folder` as thumbnails, in the window
  /// already showing it if there is one; false when it is not a folder.
  @discardableResult
  func openGallery(_ folder: URL, focus: URL? = nil) -> Bool {
    let folder = folder.standardizedFileURL
    var isFolder: ObjCBool = false
    guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else {
      return false
    }
    if let window = windows.first(where: { models[ObjectIdentifier($0)]?.gallery?.source == .folder(folder) }),
       let model = models[ObjectIdentifier(window)] {
      model.show(.gallery)
      if let focus { model.gallery?.reveal(focus.standardizedFileURL) }
      present(window)
      return true
    }
    let gallery = GalleryModel(folder: folder)
    if let focus { gallery.reveal(focus.standardizedFileURL) }
    makeWindow(for: ViewerModel(gallery: gallery))
    return true
  }

  /// Shows a selection or batch of pictures and movies in one Gallery or Free Board window.
  @discardableResult
  func openBatch(_ urls: [URL], title: String = "Selection", mode: ViewMode = .gallery,
                 layout: GalleryLayout = .justified) -> Bool {
    var seen = Set<URL>()
    let media = urls.map(\.standardizedFileURL).filter {
      seen.insert($0).inserted && ViewerKind.readable($0)?.isMedia == true
    }
    guard !media.isEmpty else { return false }
    let gallery = GalleryModel(selection: title, urls: media, mode: mode, layout: layout)
    makeWindow(for: ViewerModel(gallery: gallery, mode: mode))
    return true
  }

  /// Shows a collection in the chosen mode (or the way it was last shown); false
  /// when there is no such collection. Favorites is made the first time it is asked for.
  @discardableResult
  func openCollection(_ name: String, mode: ViewMode? = nil, layout: GalleryLayout? = nil) -> Bool {
    let store = CollectionStore.shared
    store.refresh()
    if store.collection(named: name) == nil, name.caseInsensitiveCompare(CollectionStore.favorites) == .orderedSame {
      store.create(CollectionStore.favorites)
    }
    guard let name = store.collection(named: name)?.name else { return false }
    if let window = collectionWindow(name) {
      if let layout { models[ObjectIdentifier(window)]?.gallery?.set(layout: layout) }
      if let mode { models[ObjectIdentifier(window)]?.show(mode) }
      present(window)
      return true
    }
    let gallery = GalleryModel(collection: name)
    if let layout { gallery.set(layout: layout) }
    makeWindow(for: ViewerModel(gallery: gallery, mode: mode ?? gallery.mode))
    return true
  }

  /// Renames a collection, and the window showing it as its own Rename
  /// does; the new name, or nil when there is no such collection.
  @discardableResult
  func renameCollection(_ name: String, to new: String) -> String? {
    // The file may have been edited since it was read; don't write over that.
    CollectionStore.shared.refresh()
    guard let window = collectionWindow(name), let model = models[ObjectIdentifier(window)], let gallery = model.gallery
    else { return CollectionStore.shared.rename(name, to: new) }
    gallery.rename(to: new)
    model.retitle()
    return gallery.title
  }

  /// Deletes a collection and closes the window showing it.
  func deleteCollection(_ name: String) {
    CollectionStore.shared.refresh()
    let window = collectionWindow(name)
    CollectionStore.shared.delete(name)
    window?.close()
  }

  private func collectionWindow(_ name: String) -> NSWindow? {
    windows.first { window in
      guard case .collection(let shown)? = models[ObjectIdentifier(window)]?.gallery?.source else { return false }
      return shown.caseInsensitiveCompare(name) == .orderedSame
    }
  }

  private func makeWindow(for model: ViewerModel) {
    Yabai.ensureViewerRule()
    if let data = Yabai.run(["config", "external_bar"]), let setting = String(data: data, encoding: .utf8) {
      Self.barSetting = setting
    }
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.size(for: model)),
                          styleMask: Self.styleMask, backing: .buffered, defer: false)
    window.delegate = self
    window.isReleasedWhenClosed = false
    window.tabbingMode = .disallowed
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    // A picture zoomed out small keeps its window to its edges.
    window.minSize = model.isMedia && model.gallery == nil ? NSSize(width: 96, height: 64)
      : NSSize(width: 320, height: 220)
    let host = DockHostingView(rootView: ViewerView(model: model))
    host.sizingOptions = []
    window.contentView = host
    model.onTitle = { [weak window] title in window?.title = title + Self.titleSuffix }
    model.onTitle?(model.title)
    model.undoManager = window.undoManager
    model.gallery?.undoManager = window.undoManager
    if model.isMedia { dressForMedia(window, model: model, host: host) }
    place(window)
    windows.append(window)
    models[ObjectIdentifier(window)] = model
    observe(window, model: model)
    present(window)
  }

  private func present(_ window: NSWindow) {
    installMonitor()
    AgentWindows.bringForward(window)
  }

  /// A minimized window lets go of its pixels and movies; one out of sight
  /// pauses its movies until it shows again.
  private func observe(_ window: NSWindow, model: ViewerModel) {
    let center = NotificationCenter.default
    let watch = { (name: Notification.Name, action: @escaping (NSWindow, ViewerModel) -> Void) -> NSObjectProtocol in
      center.addObserver(forName: name, object: window, queue: .main) { [weak self] note in
        guard let window = note.object as? NSWindow, let model = self?.models[ObjectIdentifier(window)] else { return }
        action(window, model)
      }
    }
    let id = ObjectIdentifier(window)
    let resumeWindow = { [weak self] (win: NSWindow, mdl: ViewerModel) in
      self?.suspendTimers.removeValue(forKey: ObjectIdentifier(win))?.cancel()
      mdl.resumeVisibleTiles()
    }
    observers[id] = [
      watch(NSWindow.willCloseNotification) { [weak self] window, _ in self?.closed(window) },
      watch(NSWindow.didMiniaturizeNotification) { [weak self] window, model in
        self?.suspendTimers.removeValue(forKey: ObjectIdentifier(window))?.cancel()
        model.tiles.forEach { $0.suspend() }
      },
      watch(NSWindow.didDeminiaturizeNotification) { window, model in resumeWindow(window, model) },
      watch(NSWindow.didBecomeKeyNotification) { window, model in resumeWindow(window, model) },
      watch(NSWindow.didBecomeMainNotification) { window, model in resumeWindow(window, model) },
      watch(NSWindow.didChangeOcclusionStateNotification) { [weak self] window, model in
        let id = ObjectIdentifier(window)
        if window.occlusionState.contains(.visible) {
          resumeWindow(window, model)
        } else {
          // Space animations can briefly occlude every window. Keep the
          // decoded pixels until the grace period expires, avoiding a
          // decode storm on each transition.
          model.tiles.forEach { $0.pause() }
          self?.suspendTimers[id]?.cancel()
          let timer = DispatchWorkItem { [weak self, weak window, weak model] in
            guard let self, let window, let model else { return }
            self.suspendTimers[id] = nil
            guard !window.occlusionState.contains(.visible), !window.isKeyWindow else { return }
            model.tiles.forEach { $0.suspend() }
          }
          self?.suspendTimers[id] = timer
          DispatchQueue.main.asyncAfter(deadline: .now() + Self.suspendDelay, execute: timer)
        }
      },
    ]
    workspaceObservers[id] = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
    ) { [weak self, weak window, weak model] _ in
      guard let self, let window, let model else { return }
      if window.isOnActiveSpace && (window.occlusionState.contains(.visible) || window.isKeyWindow) {
        self.suspendTimers.removeValue(forKey: ObjectIdentifier(window))?.cancel()
        model.resumeVisibleTiles()
      }
    }
    watchMemory()
  }

  private func closed(_ window: NSWindow) {
    let id = ObjectIdentifier(window)
    suspendTimers.removeValue(forKey: id)?.cancel()
    observers.removeValue(forKey: id)?.forEach(NotificationCenter.default.removeObserver)
    if let ws = workspaceObservers.removeValue(forKey: id) {
      NSWorkspace.shared.notificationCenter.removeObserver(ws)
    }
    chrome[id] = nil
    models.removeValue(forKey: id)?.stop()
    windows.removeAll { $0 === window }
    if windows.isEmpty, let monitor = eventMonitor {
      NSEvent.removeMonitor(monitor)
      eventMonitor = nil
    }
    AgentWindows.closed(window)
  }

  /// Under memory pressure, windows in the background drop to a screen's
  /// worth of pixels, and those out of sight suspend immediately until visible.
  private func watchMemory() {
    guard pressure == nil else { return }
    let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
    source.setEventHandler { [weak self, weak source] in
      guard let self, let event = source?.data else { return }
      for window in self.windows where !window.isKeyWindow {
        let hidden = !window.occlusionState.contains(.visible)
        for tile in self.models[ObjectIdentifier(window)]?.tiles ?? [] {
          if hidden || event.contains(.critical) { tile.suspend() } else { tile.shedPixels(to: 1600) }
        }
      }
    }
    source.resume()
    pressure = source
  }

  /// Picture and movie windows are only the picture, with the buttons and
  /// bar showing while the pointer is over it. A movie keeps its shape as
  /// the window resizes; a picture is cropped by the window's edges.
  private func dressForMedia(_ window: NSWindow, model: ViewerModel, host: DockHostingView<ViewerView>) {
    window.backgroundColor = .black
    window.titlebarSeparatorStyle = .none
    let buttons = window.standardWindowButton(.closeButton)?.superview
    buttons?.alphaValue = 0
    chrome[ObjectIdentifier(window)] = model.$showsChrome.removeDuplicates().sink { shown in
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.2
        buttons?.animator().alphaValue = shown ? 1 : 0
      }
    }
    host.onPointer = { [weak model] point in model?.pointer(point) }
    model.onResize = { [weak self, weak window] request, locksShape in
      guard let self, let window else { return }
      self.resize(window, request, locksShape: locksShape)
    }
    // A movie that loaded while the window was made opened at its shape
    // (see `size(for:)`) and keeps it, as `resize` would have it.
    if model.gallery == nil, model.tiles.count == 1, let media = model.media, media.isVideo, let shape = media.size {
      window.contentAspectRatio = shape
    }
    model.onTilesChanged = { [weak self, weak window, weak model] in
      guard let self, let window, let model, model.gallery == nil else { return }
      self.retile(window, count: model.tiles.count)
    }
    model.onEmpty = { [weak window] in window?.close() }
  }

  /// Toggles window zoom between standard/maximized frame and user frame.
  static func toggleMaximize(_ window: NSWindow?) {
    guard let window else { return }
    window.performZoom(nil)
  }

  /// Escape and ⌘W close, ⌘R reloads, ⌘E opens the file in its editor;
  /// picture and movie windows add `mediaKey`'s, a click picks a tile, and
  /// a right- or Control-click opens its menu. Gallery windows add
  /// `galleryKey`'s, and their thumbnails have their own menus.
  private func installMonitor() {
    guard eventMonitor == nil else { return }
    eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) {
      [weak self] event in
      guard let self, let window = event.window, let model = self.models[ObjectIdentifier(window)] else {
        return event
      }
      let browsing = model.mode == .gallery || model.mode == .free
      if event.type == .rightMouseDown || event.type == .leftMouseDown && event.modifierFlags.contains(.control) {
        if browsing { return event }
        return Self.showMenu(event, in: window, model: model) ? nil : event
      }
      if event.type == .leftMouseDown {
        if event.clickCount == 2, let content = window.contentView,
           !model.isMedia || browsing || !model.showsChrome || model.media?.cropping == true {
          let point = content.convert(event.locationInWindow, from: nil)
          let fromTop = content.isFlipped ? point.y : content.bounds.height - point.y
          if fromTop < 38 {
            Self.toggleMaximize(window)
            return nil
          }
        }
        if !browsing { Self.pickTile(event, in: window, model: model) }
        return event
      }
      if let gallery = model.gallery {
        if browsing {
          if Self.galleryKey(event, model: model, gallery: gallery) { return nil }
        } else if Self.mediaKey(event, model: model) {
          return nil
        } else if model.media?.trimming != true, model.media?.cropping != true,
                  Self.galleryKey(event, model: model, gallery: gallery) {
          return nil
        }
      } else if model.isMedia, Self.mediaKey(event, model: model) {
        return nil
      }
      if !model.isMedia {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let rawKey = event.charactersIgnoringModifiers?.lowercased() ?? ""
        switch (flags, event.keyCode, rawKey) {
        case (.command, _, "="), (.command, _, "+"), ([.command, .shift], _, "+"), ([.command, .shift], _, "="), (.command, 69, _):
          SidebarPreferences.shared.stepMarkdownFontSize(1)
          return nil
        case (.command, _, "-"), ([.command, .shift], _, "-"), (.command, 78, _):
          SidebarPreferences.shared.stepMarkdownFontSize(-1)
          return nil
        case (.command, _, "0"), (.command, 82, _):
          SidebarPreferences.shared.resetMarkdownFontSize()
          return nil
        default:
          break
        }
      }
      let command = event.modifierFlags.contains(.command)
      switch (event.keyCode, command, event.charactersIgnoringModifiers?.lowercased()) {
      case (53, _, _) where model.media?.trimming != true, (_, true, "w"):
        window.performClose(nil)
      case (_, true, "r"):
        model.reload()
      case (_, true, "e"):
        NSWorkspace.shared.open(model.url)
      default:
        return event
      }
      return nil
    }
  }

  /// Clicking a tile makes it the one the bar and keys act on; clicks on
  /// the bar leave the choice alone. False for a click on the bar.
  @discardableResult
  private static func pickTile(_ event: NSEvent, in window: NSWindow, model: ViewerModel) -> Bool {
    guard let content = window.contentView else { return false }
    let point = content.convert(event.locationInWindow, from: nil)
    let fromTop = content.isFlipped ? point.y : content.bounds.height - point.y
    guard !(model.showsChrome && fromTop < 38) else { return false }
    if model.tiles.count > 12 {
      guard let tile = MediaTileTarget.tile(at: event.locationInWindow, in: content) else { return false }
      model.focus(tile)
      return true
    }
    let frames = model.frames(in: content.bounds.size)
    if model.tiles.count > 1, let index = frames.firstIndex(where: { $0.contains(CGPoint(x: point.x, y: fromTop)) }) {
      model.focus(model.tiles[index])
    }
    return true
  }

  /// The tile under the pointer's menu; the player keeps its own while trimming.
  private static func showMenu(_ event: NSEvent, in window: NSWindow, model: ViewerModel) -> Bool {
    guard model.isMedia, pickTile(event, in: window, model: model), let media = model.media, !media.trimming,
          let content = window.contentView
    else { return false }
    let menu = MediaMenu.make(model: model, media: media)
    if !media.cropping {
      menu.addItem(.separator())
      menu.addItem(WindowMenu.item(for: window))
    }
    NSMenu.popUpContextMenu(menu, with: event, for: content)
    return true
  }

  /// ←/→ step through the folder's pictures and movies, Space plays, 0 fits,
  /// 1–9 zoom to that multiple, +/− step the zoom, P sharp pixels, I info,
  /// R/⇧R rotate, C crop, ⇧C crop to the view, T trim, ⌘S save, ⇧⌘S save a copy, ⌘C
  /// copy, ⌘Delete moves the file to the Trash. With tiles, Tab/⇧Tab pick
  /// the next, Delete removes it, [ and ]
  /// move it, L changes the layout, F fills tiles or fits them. While
  /// cropping, Return applies and Escape cancels; while trimming the player
  /// has the keys.
  private static func mediaKey(_ event: NSEvent, model: ViewerModel) -> Bool {
    guard let media = model.media, !media.trimming else { return false }
    if media.cropping {
      switch event.keyCode {
      case 53: media.cancelCrop()
      case 36, 76: media.applyCrop()
      default: return false
      }
      return true
    }
    let command = event.modifierFlags.contains(.command)
    let shift = event.modifierFlags.contains(.shift)
    let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
    switch (event.keyCode, command, key) {
    case (48, false, _): model.cycle(shift ? -1 : 1)
    case (51, false, _) where model.tiles.count > 1: model.remove(media)
    // Holding ⌘⌫ trashes one file, not one per key repeat.
    case (51, true, _): if !event.isARepeat { model.trash(media) }
    case (_, false, "[") where model.tiles.count > 1: model.move(media, by: -1)
    case (_, false, "]") where model.tiles.count > 1: model.move(media, by: 1)
    case (_, false, "l") where model.tiles.count > 1: model.cycleLayout()
    case (_, false, "f") where model.tiles.count > 1: model.fills.toggle()
    // ⌘← and ⌘→ always step, even zoomed in, where the bare arrows pan.
    case (123, true, _): media.step(-1)
    case (124, true, _): media.step(1)
    case (123, false, _) where !media.viewIsPartial: media.step(-1)
    case (124, false, _) where !media.viewIsPartial: media.step(1)
    case (123, _, _) where media.viewIsPartial: media.pan(dx: -40, dy: 0)
    case (124, _, _) where media.viewIsPartial: media.pan(dx: 40, dy: 0)
    case (125, _, _) where media.viewIsPartial: media.pan(dx: 0, dy: -40)
    case (126, _, _) where media.viewIsPartial: media.pan(dx: 0, dy: 40)
    case (49, false, _) where media.isVideo: media.togglePlayback()
    case (_, false, "0"): media.fit()
    case (_, true, "0"): media.magnify(to: 1)
    case (_, false, _) where Int(key).map((1...9).contains) == true: media.magnify(to: CGFloat(Int(key) ?? 1))
    case (_, _, "="), (_, _, "+"): media.magnify(by: 1)
    case (_, _, "-"): media.magnify(by: -1)
    case (_, false, "p") where !media.isVideo: media.pixelated.toggle()
    case (_, false, "m"): media.setInteractionMode(.drag)
    case (_, false, "h"): media.setInteractionMode(.pan)
    case (_, false, "i"): media.showsInfo.toggle()
    case (_, false, "r") where !media.isVideo: media.rotate(shift ? -1 : 1)
    case (_, false, "c") where shift: media.cropToView()
    case (_, false, "c"): media.beginCrop()
    case (_, false, "t") where media.isVideo: media.beginTrimming()
    case (_, true, "s") where shift: media.saveCopy()
    case (_, true, "s"): media.save()
    case (_, true, "c"): media.copy()
    default: return false
    }
    return true
  }

  /// In a gallery: the arrows move (⇧ extends the selection), Home and End
  /// jump, Return or Space opens, ⌘A selects all, Delete removes from the
  /// gallery, ⌘Delete moves to the Trash, ⌘C copies, [ and ] move the
  /// selection, L changes the layout, + and − resize, F features, and . brings
  /// back removed items. Escape clears the selection, then closes. Anywhere
  /// in a gallery window ⌘1, ⌘2, ⌘3 show it as a gallery, tiles, or one at a
  /// time, and Escape goes back to the gallery.
  private static func galleryKey(_ event: NSEvent, model: ViewerModel, gallery: GalleryModel) -> Bool {
    let command = event.modifierFlags.contains(.command)
    let shift = event.modifierFlags.contains(.shift)
    let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
    if command, !shift, let mode = ViewMode.allCases.first(where: { $0.key == key }) {
      model.show(mode)
      return true
    }
    guard model.mode == .gallery || model.mode == .free else {
      guard event.keyCode == 53 else { return false }
      model.show(.gallery)
      return true
    }
    let chosen = gallery.selectedOrFocus
    switch (event.keyCode, command, key) {
    case (53, _, _):
      guard !gallery.selection.isEmpty else { return false }
      gallery.clearSelection()
    case (123, _, _): gallery.moveFocus(.left, extend: shift)
    case (124, _, _): gallery.moveFocus(.right, extend: shift)
    case (125, _, _): gallery.moveFocus(.down, extend: shift)
    case (126, _, _): gallery.moveFocus(.up, extend: shift)
    case (115, _, _): gallery.moveToEdge(end: false, extend: shift)
    case (119, _, _): gallery.moveToEdge(end: true, extend: shift)
    case (36, false, _), (76, false, _), (49, false, _): model.open(chosen)
    case (_, true, "a"): gallery.selectAll()
    // Holding ⌘⌫ trashes once, not once per key repeat.
    case (51, true, _), (117, true, _): if !event.isARepeat { model.trash(chosen) }
    case (51, false, _), (117, false, _): gallery.remove(chosen)
    case (_, true, "c"): gallery.copy(chosen)
    case (_, false, "["): gallery.moveSelection(by: -1)
    case (_, false, "]"): gallery.moveSelection(by: 1)
    case (_, false, "l"): gallery.cycleLayout()
    case (_, _, "="), (_, _, "+"): gallery.resize(by: 1)
    case (_, _, "-"): gallery.resize(by: -1)
    case (_, false, "f"): gallery.toggleFeatured(chosen)
    case (_, false, "."): gallery.showHidden()
    default: return false
    }
    return true
  }

  /// yabai's `external_bar`, read as each window opens.
  private static var barSetting = ""

  /// The screen under the pointer, where a new window opens.
  private static var pointerScreen: NSScreen? {
    let pointer = NSEvent.mouseLocation
    return NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main
  }

  /// The part of `screen` a window can use: its visible frame, less the
  /// bar yabai keeps clear, which macOS doesn't count.
  static func room(on screen: NSScreen?) -> NSRect {
    guard let screen else { return NSRect(x: 0, y: 0, width: 1280, height: 800) }
    let bar = Yabai.barInsets(barSetting, onMain: screen == NSScreen.screens.first)
    var frame = screen.frame
    frame.origin.y += bar.bottom
    frame.size.height -= bar.top + bar.bottom
    return screen.visibleFrame.intersection(frame)
  }

  /// A new window's content size. yabai answers `makeWindow` while the run
  /// loop turns, so a movie may have loaded by now; its size has been sent
  /// with no window to take it.
  static func size(for model: ViewerModel, in visible: CGSize? = nil) -> NSSize {
    let visible = visible ?? room(on: pointerScreen).size
    if model.gallery != nil {
      return NSSize(width: min(1200, visible.width * 0.85), height: min(860, visible.height * 0.85))
    }
    guard let media = model.media else {
      return NSSize(width: min(760, visible.width * 0.6), height: min(900, visible.height * 0.8))
    }
    if model.tiles.count > 1 { return tiled(model.tiles.count, in: visible) }
    // Most movies are 16:9; the window takes the movie's shape once it loads.
    if media.isVideo { return natural(media.size ?? NSSize(width: 16, height: 9), in: visible, pixelated: false) }
    return natural(media.size ?? NSSize(width: 640, height: 480), in: visible, pixelated: media.pixelated)
  }

  /// Zoom, or a double-click on the top edge, fits the picture or movie to
  /// the screen at its own shape; nil leaves macOS's whole-screen frame.
  static func zoomFrame(for model: ViewerModel, from frame: NSRect, in visible: NSRect) -> NSRect? {
    guard model.gallery == nil, model.tiles.count == 1, let media = model.media, let shape = media.shape
    else { return nil }
    let content = natural(shape, in: visible.size, pixelated: media.pixelated)
    return self.frame(content, from: frame, in: visible)
  }

  func windowWillUseStandardFrame(_ window: NSWindow, defaultFrame newFrame: NSRect) -> NSRect {
    guard let model = models[ObjectIdentifier(window)] else { return newFrame }
    return Self.zoomFrame(for: model, from: window.frame, in: Self.room(on: window.screen ?? NSScreen.main)) ?? newFrame
  }

  /// Room for `count` tiles about 400 by 300 points each, up to most of the screen.
  static func tiled(_ count: Int, in visible: CGSize) -> CGSize {
    let columns = Int(Double(count).squareRoot().rounded(.up))
    let rows = (count + columns - 1) / columns
    return CGSize(width: min(CGFloat(columns) * 400, visible.width * 0.85),
                  height: min(CGFloat(rows) * 300, visible.height * 0.85))
  }

  /// Several tiles share the window: it stops keeping one picture's shape
  /// and grows to fit them.
  private func retile(_ window: NSWindow, count: Int) {
    guard count > 1 else { return }
    let visible = Self.room(on: window.screen ?? NSScreen.main)
    window.contentResizeIncrements = NSSize(width: 1, height: 1)
    let content = window.contentLayoutRect.size
    let wanted = Self.tiled(count, in: visible.size)
    guard wanted.width > content.width || wanted.height > content.height else { return }
    let size = CGSize(width: max(content.width, wanted.width), height: max(content.height, wanted.height))
    setContent(window, size, in: visible)
  }

  /// A picture's opening size: the biggest that fits the screen at its own
  /// shape, as if its window's corner were double-clicked. Pixel art grows
  /// by the biggest whole multiple that fits.
  static func natural(_ size: CGSize, in visible: CGSize, pixelated: Bool) -> CGSize {
    guard size.width > 0, size.height > 0 else { return CGSize(width: 640, height: 480) }
    let room = min(visible.width / size.width, visible.height / size.height)
    let scale = pixelated && room >= 1 ? room.rounded(.down) : room
    return CGSize(width: (size.width * scale).rounded(.down), height: (size.height * scale).rounded(.down))
  }

  /// Sizes the window's content for `request` on screen. A new file fills
  /// the screen; a movie's window keeps its shape; a zoom bigger than the
  /// screen leaves a picture's window as big as the screen to pan in.
  private func resize(_ window: NSWindow, _ request: MediaState.Resize, locksShape: Bool) {
    let visible = Self.room(on: window.screen ?? NSScreen.main)
    let shape: CGSize
    var content: CGSize
    let height = visible.height
    switch request {
    case .natural(let size):
      shape = size
      let pixelated = models[ObjectIdentifier(window)]?.media?.pixelated ?? false
      content = Self.natural(size, in: visible.size, pixelated: pixelated)
    case .sameWidth(let size):
      shape = size
      let width = window.contentLayoutRect.width
      content = CGSize(width: width, height: width * size.height / max(size.width, 1))
    case .exact(let size):
      shape = size
      content = size
    }
    let room = min(1, visible.width / max(content.width, 1), height / max(content.height, 1))
    if case .exact = request, !locksShape {
      content = CGSize(width: min(content.width, visible.width), height: min(content.height, height))
    } else {
      content = CGSize(width: content.width * room, height: content.height * room)
    }
    if locksShape {
      window.contentAspectRatio = shape
    } else {
      window.contentResizeIncrements = NSSize(width: 1, height: 1)
    }
    setContent(window, content, in: visible)
  }

  private func setContent(_ window: NSWindow, _ content: CGSize, in visible: NSRect) {
    window.setFrame(Self.frame(content, from: window.frame, in: visible), display: true, animate: false)
  }

  /// A frame around `content` with `frame`'s top edge and center, kept on screen.
  static func frame(_ content: CGSize, from frame: NSRect, in visible: NSRect) -> NSRect {
    let size = NSWindow.frameRect(forContentRect: NSRect(origin: .zero, size: content), styleMask: styleMask).size
    var moved = NSRect(origin: .zero, size: size)
    moved.origin = NSPoint(x: frame.midX - size.width / 2, y: frame.maxY - size.height)
    moved.origin.x = min(max(moved.minX, visible.minX), visible.maxX - size.width)
    moved.origin.y = min(max(moved.minY, visible.minY), visible.maxY - size.height)
    return moved
  }

  /// Centered on the screen under the pointer, each new window a step down
  /// and right of the last so they don't stack exactly, and kept on it.
  private func place(_ window: NSWindow) {
    guard let screen = Self.pointerScreen else { return window.center() }
    let visible = Self.room(on: screen)
    let offset = CGFloat(windows.count % 6) * 24
    let size = window.frame.size
    let x = visible.midX - size.width / 2 + offset, y = visible.midY - size.height / 2 - offset
    window.setFrameOrigin(NSPoint(x: min(max(x, visible.minX), visible.maxX - size.width),
                                  y: min(max(y, visible.minY), visible.maxY - size.height)))
  }
}

/// Both apps mirror their local Dock store. Each action saves only the
/// touched option so another window's newer choices survive.
final class ViewerPreferences: ObservableObject {
  enum ScrollZoom: String, CaseIterable, Identifiable {
    case off, fine, normal, fast

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    /// Points of trackpad scroll a mouse wheel's notch counts as.
    static let notch: CGFloat = 12

    /// Zoom per point scrolled on a log scale: ~4% per wheel notch at
    /// `normal`, ~2% at `fine`, ~10% at `fast`, and 0 when scrubbing.
    var rate: CGFloat {
      switch self {
      case .off: return 0
      case .fine: return 0.0015
      case .normal: return 0.0032
      case .fast: return 0.0085
      }
    }

    /// Computes log-scale zoom delta for a scroll event while compressing fast
    /// trackpad flicks so normal and fine scroll gestures feel predictable.
    func zoomAmount(delta: CGFloat, precise: Bool, shift: Bool) -> CGFloat {
      guard rate > 0, delta != 0 else { return 0 }
      let effectiveRate = shift ? rate * 0.35 : rate
      guard precise else {
        return (delta > 0 ? 1 : -1) * effectiveRate * Self.notch
      }
      let magnitude = abs(delta)
      let damped = magnitude <= 8 ? magnitude : min(28, 8 + (magnitude - 8) * 0.45)
      return copysign(damped, delta) * effectiveRate
    }
  }

  enum ZoomOutMode: String, CaseIterable, Identifiable {
    case canvas, fit, shrink

    var id: String { rawValue }
    var title: String {
      switch self {
      case .canvas: return "Zoom Inside Window"
      case .fit: return "Stop at Window Fit"
      case .shrink: return "Shrink Window"
      }
    }
    var shortTitle: String {
      switch self {
      case .canvas: return "Inside Window"
      case .fit: return "Window Fit"
      case .shrink: return "Shrink Window"
      }
    }
  }

  enum ZoomStep: String, CaseIterable, Identifiable {
    case subtle, medium, large

    var id: String { rawValue }
    var title: String {
      switch self {
      case .subtle: return "Subtle (10%)"
      case .medium: return "Medium (20%)"
      case .large: return "Large (35%)"
      }
    }
    var shortTitle: String {
      switch self {
      case .subtle: return "10%"
      case .medium: return "20%"
      case .large: return "35%"
      }
    }
    var fraction: CGFloat {
      switch self {
      case .subtle: return 0.10
      case .medium: return 0.20
      case .large: return 0.35
      }
    }
  }

  static let shared = ViewerPreferences()

  @Published private(set) var scrollZoom = ScrollZoom.normal
  @Published private(set) var loopsMovies = true
  @Published private(set) var zoomOutMode = ZoomOutMode.shrink
  @Published private(set) var resizeWindowOnZoom = true
  @Published private(set) var zoomStep = ZoomStep.subtle
  @Published private(set) var configError: String?
  private weak var store: DockStore?
  private var observation: AnyCancellable?

  func bind(to store: DockStore) {
    self.store = store
    observation = store.$settings.combineLatest(store.$configError).sink { [weak self] settings, error in
      guard let self else { return }
      self.apply(settings)
      if self.configError != error { self.configError = error }
    }
  }

  func apply(_ settings: DockSettings) {
    let zoom = ScrollZoom(rawValue: settings.viewerScrollZoom) ?? .normal
    if zoom != scrollZoom { scrollZoom = zoom }
    if settings.viewerLoopsMovies != loopsMovies { loopsMovies = settings.viewerLoopsMovies }
    let outMode = ZoomOutMode(rawValue: settings.viewerZoomOutMode) ?? .shrink
    if outMode != zoomOutMode { zoomOutMode = outMode }
    if settings.viewerResizeWindowOnZoom != resizeWindowOnZoom {
      resizeWindowOnZoom = settings.viewerResizeWindowOnZoom
    }
    let step = ZoomStep(rawValue: settings.viewerZoomStep) ?? .subtle
    if step != zoomStep { zoomStep = step }
  }

  func set(scrollZoom: ScrollZoom) {
    guard let store else { self.scrollZoom = scrollZoom; return }
    store.updateSettings { $0.viewerScrollZoom = scrollZoom.rawValue }
  }

  func set(loopsMovies: Bool) {
    guard let store else { self.loopsMovies = loopsMovies; return }
    store.updateSettings { $0.viewerLoopsMovies = loopsMovies }
  }

  func set(zoomOutMode: ZoomOutMode) {
    guard let store else { self.zoomOutMode = zoomOutMode; return }
    store.updateSettings { $0.viewerZoomOutMode = zoomOutMode.rawValue }
  }

  func set(resizeWindowOnZoom: Bool) {
    guard let store else { self.resizeWindowOnZoom = resizeWindowOnZoom; return }
    store.updateSettings { $0.viewerResizeWindowOnZoom = resizeWindowOnZoom }
  }

  func set(zoomStep: ZoomStep) {
    guard let store else { self.zoomStep = zoomStep; return }
    store.updateSettings { $0.viewerZoomStep = zoomStep.rawValue }
  }
}

/// What a viewer window shows: a Markdown file, reloaded when it changes on
/// disk, or pictures and movies as tiles, one unless more were added. A
/// gallery window shows its gallery as thumbnails, tiles, or one at a time.
final class ViewerModel: ObservableObject {
  /// The Markdown file, or the picture or movie in the active tile.
  @Published private(set) var url: URL
  let isMedia: Bool
  @Published private(set) var blocks: [MarkdownBlock] = []
  @Published private(set) var error: String?
  @Published private(set) var tiles: [MediaState] = []
  /// The tile the bar and keys act on.
  @Published private(set) var media: MediaState?
  /// The window buttons and bar, shown while the pointer is over the window.
  @Published private(set) var showsChrome = false
  @Published var layout = TileLayout.grid {
    didSet { gallery?.remember(tileLayout: layout) }
  }
  /// The pictures and movies a gallery window keeps, however it shows them.
  let gallery: GalleryModel?
  @Published private(set) var mode = ViewMode.one
  /// Tiles show their pictures cut to fill them rather than whole.
  @Published var fills = false
  var onTitle: ((String) -> Void)?
  /// A lone tile's window size; tiles sharing a window leave it alone.
  var onResize: ((MediaState.Resize, _ locksShape: Bool) -> Void)?
  var onTilesChanged: (() -> Void)?
  var onEmpty: (() -> Void)?
  /// The window's, where Move to Trash leaves its Undo.
  weak var undoManager: UndoManager?
  private var watcher: FileWatcher?
  private var hideChrome: DispatchWorkItem?
  /// A tile's shape arriving or turning lays the tiles out again.
  private var shapes: [ObjectIdentifier: AnyCancellable] = [:]

  convenience init(url: URL) { self.init(urls: [url]) }

  init(urls: [URL]) {
    precondition(!urls.isEmpty)
    url = urls[0]
    isMedia = ViewerKind.of(urls[0])?.isMedia == true
    gallery = nil
    if isMedia { add(urls) } else { load() }
  }

  private var visibleTiles: Set<ObjectIdentifier> = []

  func tileAppeared(_ tile: MediaState) {
    visibleTiles.insert(ObjectIdentifier(tile))
    tile.resume()
  }

  func tileDisappeared(_ tile: MediaState) {
    visibleTiles.remove(ObjectIdentifier(tile))
    // The grid can disappear because removing a tile switched to the
    // small layout, whose remaining cells are all visible.
    if tiles.count > 12 { tile.suspend(keepingPoster: false) }
  }

  func resumeVisibleTiles() {
    for tile in tiles where tiles.count <= 12 || visibleTiles.contains(ObjectIdentifier(tile)) {
      tile.resume()
    }
  }

  /// A gallery window, opening the way `mode` shows it.
  init(gallery: GalleryModel, mode: ViewMode = .gallery) {
    url = gallery.focus ?? gallery.items.first ?? gallery.folder ?? URL(fileURLWithPath: NSHomeDirectory())
    isMedia = true
    self.gallery = gallery
    self.mode = .gallery
    layout = gallery.tileLayout
    if mode != .gallery { show(mode) }
  }

  var title: String {
    if let gallery, mode == .gallery || mode == .free { return gallery.title }
    return tiles.count > 1 ? "\(url.lastPathComponent) and \(tiles.count - 1) more" : url.lastPathComponent
  }

  func shows(_ url: URL) -> Bool {
    isMedia ? tiles.contains { $0.url == url } : self.url == url
  }

  func reload() {
    if let gallery, mode == .gallery || mode == .free { return gallery.reload() }
    if isMedia { media?.reload() } else { load() }
  }

  func retitle() {
    onTitle?(title)
  }

  /// A Markdown link to another Markdown file opens in place.
  func show(_ next: URL) {
    url = next
    load()
  }

  func stop() {
    hideChrome?.cancel()
    hideChrome = nil
    watcher = nil
    shapes = [:]
    tiles.forEach { $0.stop() }
  }

  private func load() {
    onTitle?(title)
    watcher = FileWatcher(url: url) { [weak self] in self?.load() }
    do {
      blocks = Markdown.parse(try String(contentsOf: url, encoding: .utf8))
      error = nil
    } catch {
      self.error = "Can't read \(url.lastPathComponent): \(error.localizedDescription)"
    }
  }

  // MARK: Tiles

  // MARK: Gallery

  /// Shows the gallery as thumbnails; as tiles, `chosen` or the selection
  /// or else the nine around the focus; or one at a time, from `chosen`'s
  /// first or the focus.
  func show(_ mode: ViewMode, _ chosen: [URL]? = nil) {
    guard let gallery else { return }
    switch mode {
    case .gallery, .free:
      if self.mode != .gallery && self.mode != .free, let shown = media?.url { gallery.reveal(shown) }
      clearTiles()
    case .one:
      guard let first = chosen?.first ?? media?.url ?? gallery.focus ?? gallery.items.first else { return }
      clearTiles()
      place([first])
    case .tiles:
      var urls = chosen ?? gallery.selected
      if urls.count < 2 {
        let around = gallery.focus.flatMap(gallery.items.firstIndex) ?? 0
        let start = max(0, min(around, gallery.items.count - 9))
        urls = Array(gallery.items[start..<min(start + 9, gallery.items.count)])
      }
      guard !urls.isEmpty else { return }
      clearTiles()
      place(urls)
      if let focus = gallery.focus { self.focus(focus) }
    }
    self.mode = mode
    gallery.remember(mode)
    onTitle?(title)
    onTilesChanged?()
  }

  /// Thumbnails opened from the gallery: one fills the window, more share it.
  func open(_ urls: [URL]) {
    guard !urls.isEmpty else { return }
    show(urls.count == 1 ? .one : .tiles, urls)
  }

  /// Moves a gallery's files to the Trash. A lone tile steps to the next
  /// in the gallery first; ⌘Z puts them back, and on screen outside the
  /// gallery.
  func trash(_ urls: [URL]) {
    guard let gallery, !urls.isEmpty else { return }
    let gone = Set(urls)
    if mode != .gallery {
      if tiles.count == 1, let tile = tiles.first, gone.contains(tile.url) {
        if let next = Self.next(after: tile.url, in: gallery.items, skipping: gone) {
          tile.show(next)
        } else {
          show(.gallery)
        }
      } else {
        for tile in tiles where gone.contains(tile.url) { remove(tile) }
      }
    }
    gallery.trash(urls) { [weak self] restored in
      guard let self, self.mode != .gallery, let first = restored.first else { return }
      if self.tiles.count == 1, restored.count == 1, let tile = self.tiles.first {
        tile.show(first)
      } else {
        self.place(restored)
      }
    }
  }

  /// The first of `order` after `url` and not `gone`, or else the last before it.
  static func next(after url: URL, in order: [URL], skipping gone: Set<URL>) -> URL? {
    guard let index = order.firstIndex(of: url) else { return order.first { !gone.contains($0) } }
    return order[(index + 1)...].first { !gone.contains($0) } ?? order[..<index].last { !gone.contains($0) }
  }

  private func clearTiles() {
    tiles.forEach { $0.stop() }
    shapes = [:]
    tiles = []
    visibleTiles = []
    media = nil
  }

  /// Adds the pictures and movies not shown yet. The last addition becomes
  /// active, except when starting a scrollable grid at its first row.
  /// A gallery window adds them to its gallery, and shows them outside it.
  func add(_ urls: [URL]) {
    guard let gallery else { return place(urls) }
    gallery.add(urls)
    guard mode != .gallery else { return }
    let known = Set(gallery.items)
    let shown = urls.map(\.standardizedFileURL).filter(known.contains)
    guard !shown.isEmpty else { return }
    place(shown)
    if tiles.count > 1, mode != .tiles {
      mode = .tiles
      gallery.remember(.tiles)
      onTitle?(title)
    }
  }

  private func place(_ urls: [URL]) {
    var known = Set(tiles.map(\.url))
    let fresh = urls.map(\.standardizedFileURL).filter {
      ViewerKind.of($0)?.isMedia == true && known.insert($0).inserted
    }
    guard !fresh.isEmpty else { return urls.first.map(focus) ?? () }
    let count = tiles.count + fresh.count
    let startAtTop = tiles.isEmpty && count > 12
    if tiles.count <= 12 && count > 12 {
      // Replacing the fixed layout with a lazy grid gives it a new set
      // of visible cells. The old layout's offscreen movies can stop now.
      visibleTiles.removeAll()
      tiles.forEach { $0.suspend(keepingPoster: false) }
    }
    let additions = fresh.map { tile($0, sharing: count) }
    tiles += additions
    updateTileOrder()
    if count <= 12 { additions.forEach { $0.resume() } }
    focus(tiles[startAtTop ? 0 : count - 1])
    onTilesChanged?()
  }

  /// Give each tile its index in one pass. Building the full list and
  /// searching it separately for every tile made large batches quadratic.
  private func updateTileOrder() {
    let step: (Int) -> Void = { [weak self] offset in self?.cycle(offset) }
    for (index, tile) in tiles.enumerated() {
      tile.setTilePosition(index: index + 1, count: tiles.count, step: step)
    }
  }

  func remove(_ tile: MediaState) {
    guard let index = tiles.firstIndex(where: { $0 === tile }) else { return }
    tile.stop()
    visibleTiles.remove(ObjectIdentifier(tile))
    shapes[ObjectIdentifier(tile)] = nil
    tiles.remove(at: index)
    guard !tiles.isEmpty else {
      media = nil
      if gallery != nil { return show(.gallery) }
      return onEmpty?() ?? ()
    }
    updateTileOrder()
    if media === tile { focus(tiles[min(index, tiles.count - 1)]) } else { onTitle?(title) }
    onTilesChanged?()
  }

  func focus(_ tile: MediaState) {
    media = tile
    url = tile.url
    onTitle?(title)
  }

  func focus(_ url: URL) {
    if let tile = tiles.first(where: { $0.url == url }) { focus(tile) }
  }

  /// Moves `tile`'s file to the Trash. A lone tile steps to the next picture
  /// or movie in its folder first, so it never shows the file going; after
  /// the folder's last one the window closes, and its undo with it (the file
  /// stays in the Trash). Otherwise ⌘Z puts the file back and shows it.
  func trash(_ tile: MediaState) {
    if gallery != nil { return trash([tile.url]) }
    let url = tile.url
    // Undo shows the file where it was: in the lone tile, or as a tile again.
    let lone = tiles.count == 1
    if !lone {
      remove(tile)
    } else if let next = Self.neighbor(of: url, in: ViewerKind.siblings(of: url)) {
      tile.show(next)
    }
    FileOperations.trash([url], undo: undoManager, target: self) { [weak self] trashed, restored, problem in
      guard let self else { return }
      if let problem { self.media?.show(status: problem) }
      for tile in self.tiles where trashed.contains(tile.url) {
        if self.tiles.count == 1, let next = Self.neighbor(of: tile.url, in: ViewerKind.siblings(of: tile.url)) {
          tile.show(next)
        } else {
          self.remove(tile)
        }
      }
      guard let back = restored.first else { return }
      if lone, let media = self.media { media.show(back) } else { self.add(restored) }
    }
  }

  /// The file after `url` in its folder's order, or before it at the end;
  /// `url` itself may already be gone from `siblings`.
  static func neighbor(of url: URL, in siblings: [URL]) -> URL? {
    let others = siblings.filter { $0 != url }
    return others.first {
      $0.lastPathComponent.localizedStandardCompare(url.lastPathComponent) == .orderedDescending
    } ?? others.last
  }

  func cycle(_ offset: Int) {
    guard tiles.count > 1, let index = tiles.firstIndex(where: { $0 === media }) else { return }
    focus(tiles[(index + offset + tiles.count) % tiles.count])
  }

  /// Moves `tile` earlier or later among the tiles, clamped to the ends.
  func move(_ tile: MediaState, by offset: Int) {
    guard let index = tiles.firstIndex(where: { $0 === tile }) else { return }
    let target = min(max(index + offset, 0), tiles.count - 1)
    guard target != index else { return }
    tiles.insert(tiles.remove(at: index), at: target)
    updateTileOrder()
  }

  func cycleLayout() {
    let all = TileLayout.allCases
    layout = all[((all.firstIndex(of: layout) ?? 0) + 1) % all.count]
    media?.show(status: layout.title)
  }

  /// Where each tile goes in a window `size` big; drawing and clicks agree.
  func frames(in size: CGSize) -> [CGRect] {
    TileGrid.frames(count: tiles.count, in: size, layout: layout,
                    active: tiles.firstIndex { $0 === media } ?? 0,
                    aspects: tiles.map { tile in tile.size.map { $0.width / max($0.height, 1) } ?? 16 / 9 })
  }

  private func tile(_ url: URL, sharing count: Int) -> MediaState {
    // A solo tile steps through its gallery or folder. Larger groups get
    // their positions before any tile can load and enumerate that folder.
    let tile = MediaState(url: url, kind: ViewerKind.of(url) ?? .image, tiles: count,
                          deferred: true, order: { [weak gallery] in gallery?.items })
    tile.onShow = { [weak self, weak tile] url in
      guard let self, let tile, self.media === tile else { return }
      self.url = url
      self.gallery?.reveal(url)
      self.onTitle?(self.title)
    }
    tile.resize = { [weak self, weak tile] request in
      guard let self, let tile, self.tiles.count == 1, self.gallery == nil else { return }
      self.onResize?(request, tile.isVideo)
    }
    shapes[ObjectIdentifier(tile)] = tile.$size.dropFirst().removeDuplicates()
      .sink { [weak self] _ in self?.objectWillChange.send() }
    return tile
  }

  // MARK: Chrome

  /// The pointer at `point` (top-left origin) over the window, or gone.
  /// The bar shows on any move and hides two seconds after one away from it.
  func pointer(_ point: CGPoint?) {
    hideChrome?.cancel()
    guard let point else { return setChrome(false) }
    setChrome(true)
    guard point.y > 44 else { return }
    let work = DispatchWorkItem { [weak self] in self?.setChrome(false) }
    hideChrome = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
  }

  private func setChrome(_ shown: Bool) {
    guard showsChrome != shown else { return }
    showsChrome = shown
    if shown { media?.loadOpeners() }
  }
}

/// Calls `onChange` when a file is written. Editors often save by replacing
/// the file, so a rename or delete re-attaches to whatever lands at the path.
final class FileWatcher {
  private let url: URL
  private let onChange: () -> Void
  private var source: DispatchSourceFileSystemObject?

  init(url: URL, onChange: @escaping () -> Void) {
    self.url = url
    self.onChange = onChange
    attach()
  }

  deinit { source?.cancel() }

  private func attach() {
    source?.cancel()
    let descriptor = open(url.path, O_EVTONLY)
    guard descriptor >= 0 else { return }
    let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor,
                                                           eventMask: [.write, .extend, .delete, .rename],
                                                           queue: .main)
    source.setEventHandler { [weak self, weak source] in
      guard let self, let source else { return }
      if source.data.contains(.delete) || source.data.contains(.rename) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
          self?.attach()
          self?.onChange()
        }
      } else {
        self.onChange()
      }
    }
    source.setCancelHandler { close(descriptor) }
    source.resume()
    self.source = source
  }
}

// MARK: Views

struct ViewerView: View {
  @ObservedObject var model: ViewerModel
  @ObservedObject private var sidebarPrefs = SidebarPreferences.shared

  var body: some View {
    if let gallery = model.gallery, model.mode == .gallery {
      GalleryView(model: model, gallery: gallery)
    } else if let gallery = model.gallery, model.mode == .free {
      FreeBoardView(model: model, gallery: gallery)
    } else if model.isMedia {
      MediaView(model: model)
    } else {
      let theme = sidebarPrefs.resolvedTheme
      VStack(spacing: 0) {
        header
        Divider()
        if let error = model.error {
          Text(error).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
          MarkdownDocumentView(blocks: model.blocks, base: model.url.deletingLastPathComponent(),
                               open: { route in
                                 if case .view(let url) = route, ViewerKind.of(url) == .markdown {
                                   model.show(url)
                                 } else {
                                   route.perform()
                                 }
                               })
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .scrollContentBackground(.hidden)
      .background(theme.surface)
      .tint(theme.accent)
      .preferredColorScheme(theme.colorScheme)
      .ignoresSafeArea(edges: .top)
    }
  }

  /// Sits in the transparent title bar, clear of the window buttons.
  private var header: some View {
    HStack(spacing: 10) {
      Text(model.url.lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle)
      Spacer()
      HStack(spacing: 2) {
        Button { sidebarPrefs.stepMarkdownFontSize(-1) } label: {
          Text("A-").font(.system(size: 11, weight: .medium))
            .padding(.horizontal, 3)
            .contentShape(Rectangle())
        }
        .disabled(sidebarPrefs.markdownFontSize <= SidebarPreferences.markdownFontSizeRange.lowerBound)
        .help("Decrease Text Size (⌘-)")

        Button { sidebarPrefs.resetMarkdownFontSize() } label: {
          Text("\(Int(sidebarPrefs.markdownFontSize))pt")
            .font(.system(size: 11, weight: .semibold).monospacedDigit())
            .padding(.horizontal, 3)
            .contentShape(Rectangle())
        }
        .help("Reset Text Size to 14pt (⌘0)")

        Button { sidebarPrefs.stepMarkdownFontSize(1) } label: {
          Text("A+").font(.system(size: 11, weight: .medium))
            .padding(.horizontal, 3)
            .contentShape(Rectangle())
        }
        .disabled(sidebarPrefs.markdownFontSize >= SidebarPreferences.markdownFontSizeRange.upperBound)
        .help("Increase Text Size (⌘+)")
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 3)
      .background(Capsule().fill(Color.primary.opacity(0.06)))
      .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))

      Button { NSWorkspace.shared.open(model.url) } label: { Image(systemName: "square.and.pencil") }
        .help("Open in Editor (⌘E)")
      Button { NSWorkspace.shared.activateFileViewerSelecting([model.url]) } label: { Image(systemName: "folder") }
        .help("Show in Finder")
      Button { copyText(model.url.path) } label: { Image(systemName: "doc.on.doc") }
        .help("Copy Path")
    }
    .buttonStyle(.borderless)
    .padding(.leading, 78)
    .padding(.trailing, 12)
    .frame(height: 28)
    .background { WindowDragArea() }
  }
}

/// Block layout for Markdown; inline styles and links come from
/// `AttributedString(markdown:)`.
struct MarkdownDocumentView: View {
  let blocks: [MarkdownBlock]
  let base: URL
  let open: (LinkRoute) -> Void
  var fontSize: CGFloat? = nil
  @ObservedObject private var sidebarPrefs = SidebarPreferences.shared

  private var baseFontSize: CGFloat {
    fontSize ?? CGFloat(sidebarPrefs.markdownFontSize)
  }

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: max(10, (baseFontSize * 0.85).rounded())) {
        ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
          MarkdownBlockView(block: block, base: base, fontSize: fontSize)
        }
      }
      .textSelection(.enabled)
      .frame(maxWidth: max(720, (720 * (baseFontSize / 14.0)).rounded()), alignment: .leading)
      .padding(.horizontal, 28)
      .padding(.vertical, 20)
      .frame(maxWidth: .infinity)
    }
    .environment(\.openURL, OpenURLAction { url in
      open(LinkRoute.of(url, base: base))
      return .handled
    })
  }
}

struct MarkdownBlockView: View {
  let block: MarkdownBlock
  let base: URL
  var fontSize: CGFloat? = nil
  @ObservedObject private var sidebarPrefs = SidebarPreferences.shared

  private var baseFontSize: CGFloat {
    fontSize ?? CGFloat(sidebarPrefs.markdownFontSize)
  }

  var body: some View {
    switch block {
    case .heading(let level, let text):
      VStack(alignment: .leading, spacing: 4) {
        inline(text)
          .font(Self.headingFont(level, base: baseFontSize))
          .fontWeight(level <= 2 ? .bold : .semibold)
          .padding(.top, level <= 2 ? 8 : 4)
        if level <= 2 { Divider() }
      }
    case .paragraph(let text):
      inline(text)
        .font(.system(size: baseFontSize))
        .fixedSize(horizontal: false, vertical: true)
    case .list(let items):
      VStack(alignment: .leading, spacing: 4) {
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
          HStack(alignment: .firstTextBaseline, spacing: 6) {
            Group {
              if let checked = item.checked {
                Image(systemName: checked ? "checkmark.square.fill" : "square")
              } else if let number = item.number {
                Text("\(number).").monospacedDigit()
              } else {
                Text(item.depth == 0 ? "•" : "◦")
              }
            }
            .font(.system(size: baseFontSize))
            .foregroundStyle(.secondary)
            inline(item.text)
              .font(.system(size: baseFontSize))
              .fixedSize(horizontal: false, vertical: true)
          }
          .padding(.leading, CGFloat(item.depth) * 18)
        }
      }
    case .code(let language, let text):
      VStack(alignment: .leading, spacing: 4) {
        if !language.isEmpty {
          Text(language)
            .font(.system(size: max(9, (baseFontSize * 0.78).rounded())))
            .foregroundStyle(.secondary)
        }
        ScrollView(.horizontal, showsIndicators: false) {
          Text(text)
            .font(.system(size: max(10, baseFontSize - 1.5), design: .monospaced))
            .fixedSize()
        }
      }
      .padding(10)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
    case .quote(let blocks):
      HStack(alignment: .top, spacing: 10) {
        Rectangle().fill(Color.secondary.opacity(0.4)).frame(width: 3)
        VStack(alignment: .leading, spacing: 8) {
          ForEach(Array(blocks.enumerated()), id: \.offset) { _, inner in
            MarkdownBlockView(block: inner, base: base, fontSize: fontSize)
          }
        }
        .foregroundStyle(.secondary)
      }
    case .table(let header, let alignments, let rows):
      Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
        GridRow {
          ForEach(header.indices, id: \.self) { column in
            cell(header[column], alignment: alignments[column]).fontWeight(.semibold)
          }
        }
        .background(Color.primary.opacity(0.06))
        ForEach(rows.indices, id: \.self) { row in
          GridRow {
            ForEach(header.indices, id: \.self) { column in
              cell(rows[row][column], alignment: alignments[column])
            }
          }
          .background(row % 2 == 1 ? Color.primary.opacity(0.03) : .clear)
        }
      }
      .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.primary.opacity(0.12)))
    case .image(let alt, let source):
      MarkdownImage(alt: alt, source: source, base: base)
    case .rule:
      Divider().padding(.vertical, 4)
    }
  }

  private func cell(_ text: String, alignment: MarkdownAlignment) -> some View {
    inline(text)
      .font(.system(size: baseFontSize))
      .fixedSize(horizontal: false, vertical: true)
      .padding(.horizontal, 8)
      .padding(.vertical, 5)
      .frame(maxWidth: .infinity, alignment: alignment == .center ? .center
             : alignment == .trailing ? .trailing : .leading)
  }

  private func inline(_ text: String) -> Text {
    let options = AttributedString.MarkdownParsingOptions(
      interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
    let attributed = (try? AttributedString(markdown: text, options: options, baseURL: base))
      ?? AttributedString(text)
    return Text(attributed)
  }

  private static func headingFont(_ level: Int, base: CGFloat) -> Font {
    switch level {
    case 1: return .system(size: (base * 1.72).rounded())
    case 2: return .system(size: (base * 1.42).rounded())
    case 3: return .system(size: (base * 1.22).rounded())
    default: return .system(size: (base * 1.08).rounded())
    }
  }
}

private struct MarkdownImage: View {
  let alt: String
  let source: String
  let base: URL

  var body: some View {
    if let remote = URL(string: source), ["http", "https"].contains(remote.scheme?.lowercased() ?? "") {
      AsyncImage(url: remote) { image in
        image.resizable().scaledToFit()
      } placeholder: {
        Text(alt).foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    } else {
      let url = URL(fileURLWithPath: source.removingPercentEncoding ?? source, relativeTo: base).standardizedFileURL
      if let image = Self.image(url) {
        Image(nsImage: image).resizable().scaledToFit()
          .frame(maxWidth: image.size.width, alignment: .leading)
          .onTapGesture { ViewerController.shared.open(url) }
          .help(alt)
      } else {
        Label(alt.isEmpty ? url.lastPathComponent : alt, systemImage: "photo").foregroundStyle(.secondary)
      }
    }
  }

  private static let cache: NSCache<NSString, NSImage> = {
    let cache = NSCache<NSString, NSImage>()
    cache.countLimit = 32
    return cache
  }()

  /// A lazy stack draws a block again each time it scrolls back in; the file
  /// is read once per version, keyed by its modification date.
  private static func image(_ url: URL) -> NSImage? {
    let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    let key = "\(url.path)\u{0}\(modified?.timeIntervalSinceReferenceDate ?? 0)" as NSString
    if let cached = cache.object(forKey: key) { return cached }
    guard let image = NSImage(contentsOf: url) else { return nil }
    cache.setObject(image, forKey: key)
    return image
  }
}
