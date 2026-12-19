import AppKit
import SwiftUI

/// Where the icon view puts each icon: rows of cells that share the width
/// inside a fixed margin, so a cell's frame follows from its index whether
/// or not the lazy grid has drawn it. The space around and between icons,
/// and the names' type, grow with the icons.
struct IconLayout: Equatable {
  /// Between the view's edge and the cells, and above the first row.
  static let margin: CGFloat = 8
  let icon: CGFloat
  /// Between cells.
  let spacing: CGFloat
  /// Around the icon, inside its cell.
  let inset: CGFloat
  /// Between the icon and its name.
  let gap: CGFloat
  /// Finder's 10 points for small icons, a point or three more for large ones,
  /// scaled by the whole-app `uiScale`.
  let fontSize: CGFloat
  let uiScale: CGFloat
  let cell: CGSize
  let columns: Int
  /// The block's left edge.
  let left: CGFloat

  /// Room for two lines of name under the icon, and no narrower than a
  /// short name needs at the smallest size; what's left of the width
  /// widens the cells rather than the margins.
  init(width: CGFloat, iconSize: Double, uiScale: CGFloat = 1.0) {
    let scale = max(0.5, uiScale)
    self.uiScale = scale
    let icon = CGFloat(iconSize)
    self.icon = icon
    spacing = min(16, max(4, (icon * 0.06).rounded()))
    inset = min(12, max(3, (icon * 0.05).rounded()))
    gap = min(8, max(2, (icon * 0.03).rounded()))
    let baseFont: CGFloat = icon < 80 ? 10 : icon < 160 ? 11 : icon < 320 ? 12 : 13
    fontSize = baseFont * scale
    let line = (fontSize * 1.25).rounded(.up)
    let least = max((72 * scale).rounded(), icon + 2 * inset + 8)
    let columns = max(1, Int((width - 2 * Self.margin + spacing) / (least + spacing)))
    let share = ((width - 2 * Self.margin - CGFloat(columns - 1) * spacing) / CGFloat(columns)).rounded(.down)
    cell = CGSize(width: max(least, share), height: icon + 2 * inset + gap + 2 * line + 2)
    self.columns = columns
    left = max(0, (width - (CGFloat(columns) * cell.width + CGFloat(columns - 1) * spacing)) / 2)
  }

  var blockWidth: CGFloat { CGFloat(columns) * cell.width + CGFloat(columns - 1) * spacing }

  /// The icon's highlight box, centered at the top of its cell.
  var iconBox: CGFloat { icon + 2 * inset }

  /// The width at which `iconsFollowWidth` shows icons at the size picked.
  static let referenceWidth: CGFloat = 900

  /// The icon size for a window `width` wide when icons follow the width.
  static func size(following base: Double, width: CGFloat) -> Double {
    min(256, max(32, (base * Double(width / referenceWidth)).rounded()))
  }

  /// Where a cell answers the pointer, in the cell's own top-left
  /// coordinates: the icon's box and its name, so the rest of the cell is
  /// empty space where a marquee can start, as in Finder.
  func hitRects(name: String) -> [CGRect] {
    let iconRect = CGRect(x: (cell.width - iconBox) / 2, y: 0, width: iconBox, height: iconBox)
    let font = NSFont.systemFont(ofSize: fontSize)
    let line = (fontSize * 1.25).rounded(.up)
    let room = cell.width - 8
    let natural = (name as NSString).size(withAttributes: [.font: font]).width + 8
    let width = min(room, natural)
    let lines: CGFloat = natural > room ? 2 : 1
    let nameRect = CGRect(x: (cell.width - width) / 2, y: iconBox + gap, width: width, height: lines * line + 2)
    return [iconRect.insetBy(dx: -2, dy: -2), nameRect.insetBy(dx: -2, dy: -2)]
  }

  func frame(at index: Int) -> CGRect {
    CGRect(x: left + CGFloat(index % columns) * (cell.width + spacing),
           y: Self.margin + CGFloat(index / columns) * (cell.height + spacing),
           width: cell.width, height: cell.height)
  }

  /// The icons a dragged rectangle touches, of `count`: their icon boxes,
  /// down through their names, not the empty sides of their cells.
  func indices(in rect: CGRect, count: Int) -> [Int] {
    let stride = cell.height + spacing
    let first = max(0, Int((rect.minY - Self.margin) / stride))
    let last = min((count - 1) / columns, Int((rect.maxY - Self.margin) / stride))
    guard count > 0, first <= last else { return [] }
    let side = (cell.width - iconBox) / 2
    return (first * columns..<min(count, (last + 1) * columns)).filter {
      frame(at: $0).insetBy(dx: side, dy: 0).intersects(rect)
    }
  }

  /// The next row out of sight above or below the visible `top..<top+height`,
  /// for a drag held past that edge; nil at the first or last row.
  func rowToReveal(top: CGFloat, height: CGFloat, down: Bool, count: Int) -> Int? {
    guard count > 0 else { return nil }
    let stride = cell.height + spacing
    if down {
      let bottom = top + height
      var row = max(0, Int((bottom - Self.margin) / stride))
      if Self.margin + CGFloat(row) * stride + cell.height <= bottom + 1 { row += 1 }
      return row <= (count - 1) / columns ? row : nil
    }
    var row = max(0, Int((top - Self.margin) / stride))
    if Self.margin + CGFloat(row) * stride >= top - 1 { row -= 1 }
    return row >= 0 ? row : nil
  }
}

/// How far the icon view is scrolled, and where a marquee drag is, read by
/// the auto-scroll timer between drag events without redrawing the grid.
private final class MarqueeTrack {
  var top: CGFloat = 0
  var start: CGPoint = .zero
  /// In the visible area's coordinates, so it stays put while the grid scrolls.
  var pointer: CGPoint = .zero
}

private struct ScrollTopKey: PreferenceKey {
  static var defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// The icon view: the shown rows as a grid, with Finder's clicks and arrows,
/// and a rectangle dragged across empty space to select.
struct IconGrid: View {
  @ObservedObject var state: BrowserState
  @ObservedObject private var sidebarPrefs = SidebarPreferences.shared
  @State private var pinchStart: Double?
  @State private var marquee: CGRect?
  /// What stays selected under a drag: the selection before it, with ⇧ or ⌘.
  @State private var marqueeKeeps: Set<URL> = []
  @State private var track = MarqueeTrack()
  /// Scrolls a row at a time while a marquee is held past the top or bottom.
  @State private var autoscroll: Timer?
  @State private var dropTargeted = false

  var body: some View {
    GeometryReader { geometry in
      let size = state.iconsFollowWidth ? IconLayout.size(following: state.iconSize, width: geometry.size.width)
        : state.iconSize
      let layout = IconLayout(width: geometry.size.width, iconSize: size, uiScale: CGFloat(sidebarPrefs.uiScale))
      let columns = layout.columns
      ScrollViewReader { proxy in
        ScrollView {
          LazyVGrid(columns: Array(repeating: GridItem(.fixed(layout.cell.width), spacing: layout.spacing),
                                   count: columns),
                    spacing: layout.spacing) {
            ForEach(state.shown) { entry in
              IconCell(state: state, entry: entry, layout: layout).id(entry.url)
            }
          }
          .frame(width: layout.blockWidth)
          .padding(.vertical, IconLayout.margin)
          .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .top)
          // Behind the icons: a click between them clears the selection,
          // a drag selects what it covers.
          .background {
            Color.clear.contentShape(Rectangle())
              .onTapGesture { state.selection = [] }
              .gesture(select(in: layout, height: geometry.size.height, proxy: proxy))
              .contextMenu { EntryMenu(state: state, urls: []) }
          }
          .background(GeometryReader { content in
            Color.clear.preference(key: ScrollTopKey.self, value: -content.frame(in: .named(Self.space)).minY)
          })
          .overlay(alignment: .topLeading) {
            if let marquee {
              Rectangle().fill(Color.accentColor.opacity(0.15))
                .overlay(Rectangle().strokeBorder(Color.accentColor.opacity(0.7)))
                .frame(width: marquee.width, height: marquee.height)
                .offset(x: marquee.minX, y: marquee.minY)
                .allowsHitTesting(false)
            }
          }
        }
        .coordinateSpace(name: Self.space)
        .onPreferenceChange(ScrollTopKey.self) { [track] top in track.top = top }
        // Anywhere that isn't a folder: files land in the folder shown.
        .onDrop(of: DropContent.types, isTargeted: $dropTargeted) { providers in state.drop(providers) }
        .overlay { if dropTargeted && state.acceptsDrops { DropHighlight() } }
        .simultaneousGesture(pinch)
        .onChange(of: state.scrollTarget) { scroll(proxy) }
        .onAppear {
          state.gridColumns = columns
          scroll(proxy)
        }
        .onChange(of: columns) { state.gridColumns = columns }
      }
    }
  }

  private static let space = "IconGrid"

  private func select(in layout: IconLayout, height: CGFloat, proxy: ScrollViewProxy) -> some Gesture {
    DragGesture(minimumDistance: 12)
      .onChanged { value in
        if marquee == nil {
          let adds = !NSEvent.modifierFlags.intersection([.shift, .command]).isEmpty
          marqueeKeeps = adds ? state.selection : []
        }
        track.start = value.startLocation
        track.pointer = CGPoint(x: value.location.x, y: value.location.y - track.top)
        drawMarquee(layout)
        let edge = min(24, height / 4)
        if track.pointer.y < edge || track.pointer.y > height - edge {
          guard autoscroll == nil else { return }
          autoscroll = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { _ in
            drawMarquee(layout)
            let down = track.pointer.y > height / 2
            guard let row = layout.rowToReveal(top: track.top, height: height, down: down, count: state.shown.count)
            else { return }
            proxy.scrollTo(state.shown[row * layout.columns].url, anchor: down ? .bottom : .top)
          }
        } else {
          stopAutoscroll()
        }
      }
      .onEnded { _ in
        stopAutoscroll()
        marquee = nil
      }
  }

  private func stopAutoscroll() {
    autoscroll?.invalidate()
    autoscroll = nil
  }

  /// The rectangle from where the drag began to the pointer, in the grid's
  /// coordinates, and the icons it touches selected.
  private func drawMarquee(_ layout: IconLayout) {
    let start = track.start
    let end = CGPoint(x: track.pointer.x, y: max(0, track.pointer.y + track.top))
    let rect = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                      width: abs(end.x - start.x), height: abs(end.y - start.y))
    if rect != marquee { marquee = rect }
    let shown = state.shown
    let covered = layout.indices(in: rect, count: shown.count).map { shown[$0].url }
    let selection = marqueeKeeps.union(covered)
    if selection != state.selection { state.selection = selection }
  }

  /// Pinching scales the icons from their size when the pinch began.
  private var pinch: some Gesture {
    MagnifyGesture()
      .onChanged { value in
        let start = pinchStart ?? state.iconSize
        pinchStart = start
        let size = FolderView.iconSize(start * value.magnification)
        if size != state.iconSize { state.iconSize = size }
      }
      .onEnded { _ in pinchStart = nil }
  }

  private func scroll(_ proxy: ScrollViewProxy) {
    guard let target = state.scrollTarget else { return }
    DispatchQueue.main.async { proxy.scrollTo(target) }
  }
}

private struct IconCell: View {
  @ObservedObject var state: BrowserState
  let entry: FileEntry
  let layout: IconLayout
  @State private var dropTargeted = false

  var body: some View {
    let selected = state.selection.contains(entry.url)
    let hits = layout.hitRects(name: entry.name)
    VStack(spacing: layout.gap) {
      ShapedIcon(entry: entry, points: layout.icon, shape: state.iconShape)
        .opacity(entry.isEvictedICloud ? 0.72 : 1)
        .overlay(alignment: .topTrailing) {
          if entry.isEvictedICloud {
            Image(systemName: "icloud.and.arrow.down")
              .font(.system(size: (10 * layout.uiScale).rounded(), weight: .semibold))
              .foregroundStyle(.white)
              .padding((3 * layout.uiScale).rounded())
              .background(Color.accentColor.opacity(0.9), in: Circle())
              .help("In iCloud — Open or click Download to fetch locally")
          }
        }
        .overlay(alignment: .bottomTrailing) {
          if let mark = state.git?.mark(for: entry.url, isFolder: entry.isFolder) {
            Text(mark.letter)
              .font(.system(size: (10 * layout.uiScale).rounded(), weight: .bold, design: .monospaced))
              .foregroundStyle(mark.color)
              .padding(.horizontal, (3 * layout.uiScale).rounded())
              .background(.background, in: RoundedRectangle(cornerRadius: 3))
              .help(mark.help)
          }
        }
        // Finder's highlight: around the icon, with the name's own below.
        .padding(layout.inset)
        .background(dropTargeted ? Color.accentColor.opacity(0.24)
                    : (selected ? Color.primary.opacity(0.1) : Color.clear),
                    in: RoundedRectangle(cornerRadius: layout.inset + 3))
        .overlay {
          if dropTargeted {
            RoundedRectangle(cornerRadius: layout.inset + 3)
              .strokeBorder(Color.accentColor, lineWidth: 1.5)
          }
        }
      let font = Font.system(size: layout.fontSize)
      if state.isRenaming(entry.url) {
        RenameField(state: state, entry: entry).multilineTextAlignment(.center).font(font)
      } else {
        // Finder's dots sit before the name's first line.
        HStack(alignment: .firstTextBaseline, spacing: 2) {
          TagDots(tags: entry.tags, size: (8 * layout.uiScale).rounded())
          Text(entry.name)
            .font(font).lineLimit(2).truncationMode(.middle).multilineTextAlignment(.center)
            .padding(.horizontal, 4).padding(.vertical, 1)
            .foregroundStyle(selected ? Color.white : Color.primary)
            .background(selected ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 4))
        }
      }
    }
    .frame(width: layout.cell.width, height: layout.cell.height, alignment: .top)
    // Only the icon and its name answer; the rest of the cell is empty space
    // where a marquee starts and a right-click gets the folder's menu.
    .contentShape(HitRegion(rects: hits))
    .overlay {
      if !state.isRenaming(entry.url) {
        MultiFileDragSurface(
          entry: entry,
          isSelected: selected,
          hitRects: hits,
          dragURLs: { DragTransfer.begin(for: entry.url, selection: state.selection, in: state.shown) },
          onClick: { modifiers in state.click(entry.url, modifiers: modifiers) },
          onDoubleClick: {
            state.selection = [entry.url]
            state.openSelection()
          }
        )
      }
    }
    .help(entry.match.map { match in entry.line.map { "\(entry.name), line \($0): \(match)" } ?? match } ?? entry.name)
    .modifier(FolderDrop(entry: entry, state: state, targeted: $dropTargeted))
    // A right-click on an unselected icon acts on that icon alone, as in Finder.
    .contextMenu { EntryMenu(state: state, urls: selected ? state.selection : [entry.url]) }
  }
}

/// Bridges native AppKit multi-file dragging (`beginDraggingSession`) onto
/// SwiftUI icon cells so dragging one item from a marquee or ⌘/⇧ selection
/// transfers or ⌥-copies every selected file together.
enum DragTransfer {
  private static var activeBatch: [URL] = []
  private static var timestamp: TimeInterval = 0

  @discardableResult
  static func begin(for primary: URL, selection: Set<URL>, in entries: [FileEntry]) -> [URL] {
    let urls = selection.contains(primary)
      ? entries.filter { selection.contains($0.url) }.map(\.url)
      : [primary]
    activeBatch = urls
    timestamp = Date.timeIntervalSinceReferenceDate
    return urls
  }

  static func resolve(loaded: [URL]) -> [URL] {
    guard Date.timeIntervalSinceReferenceDate - timestamp < 30, !activeBatch.isEmpty else {
      return loaded
    }
    if loaded.count <= 1, let first = loaded.first,
       activeBatch.contains(where: { $0.standardizedFileURL.path == first.standardizedFileURL.path }) {
      let resolved = activeBatch
      activeBatch = []
      return resolved
    }
    if loaded.count > 1 { activeBatch = [] }
    return loaded
  }
}

/// Rectangles, as a shape: where a cell answers clicks and drops.
private struct HitRegion: Shape {
  let rects: [CGRect]

  func path(in rect: CGRect) -> Path {
    var path = Path()
    for hit in rects { path.addRoundedRect(in: hit, cornerSize: CGSize(width: 4, height: 4)) }
    return path
  }
}

private struct MultiFileDragSurface: NSViewRepresentable {
  let entry: FileEntry
  let isSelected: Bool
  /// Where it takes the mouse, in its own top-left coordinates.
  let hitRects: [CGRect]
  let dragURLs: () -> [URL]
  let onClick: (NSEvent.ModifierFlags) -> Void
  let onDoubleClick: () -> Void

  func makeNSView(context: Context) -> DragNSView {
    let view = DragNSView()
    view.update(self)
    return view
  }

  func updateNSView(_ view: DragNSView, context: Context) {
    view.update(self)
  }

  final class DragNSView: NSView, NSDraggingSource {
    private var parent: MultiFileDragSurface?
    private var downEvent: NSEvent?
    private var wasSelectedAtDown = false
    private var startedDrag = false

    func update(_ parent: MultiFileDragSurface) {
      self.parent = parent
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
      if let event = NSApp.currentEvent,
         event.type == .rightMouseDown || event.type == .otherMouseDown || event.modifierFlags.contains(.control) {
        return nil
      }
      // Past the icon and its name, the click belongs to the grid behind.
      let local = convert(point, from: superview)
      guard parent?.hitRects.contains(where: { $0.contains(local) }) ?? true else { return nil }
      return super.hitTest(point)
    }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
      [.copy, .move, .generic]
    }

    override func rightMouseDown(with event: NSEvent) {
      super.rightMouseDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
      downEvent = event
      startedDrag = false
      guard let parent else { return }
      wasSelectedAtDown = parent.isSelected
      let mods = event.modifierFlags
      if mods.contains(.shift) || mods.contains(.command) || !wasSelectedAtDown {
        parent.onClick(mods)
      }
      if event.clickCount == 2 && mods.intersection([.shift, .command]).isEmpty {
        parent.onDoubleClick()
      }
    }

    override func mouseDragged(with event: NSEvent) {
      guard !startedDrag, let start = downEvent, start.clickCount <= 1, let parent else { return }
      let distance = hypot(event.locationInWindow.x - start.locationInWindow.x,
                           event.locationInWindow.y - start.locationInWindow.y)
      guard distance >= 14 else { return }
      startedDrag = true
      let urls = parent.dragURLs()
      guard !urls.isEmpty else { return }
      let local = convert(start.locationInWindow, from: nil)
      let items: [NSDraggingItem] = urls.enumerated().map { index, url in
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icon.size = NSSize(width: 44, height: 44)
        let shift = CGFloat(min(index, 4)) * 4
        let frame = NSRect(x: local.x - 22 + shift, y: local.y - 22 - shift, width: 44, height: 44)
        item.setDraggingFrame(frame, contents: icon)
        return item
      }
      let session = beginDraggingSession(with: items, event: start, source: self)
      session.draggingFormation = .pile
    }

    override func mouseUp(with event: NSEvent) {
      defer {
        downEvent = nil
        startedDrag = false
      }
      guard !startedDrag, let parent else { return }
      let mods = event.modifierFlags
      if wasSelectedAtDown && mods.intersection([.shift, .command]).isEmpty && event.clickCount == 1 {
        parent.onClick(mods)
      }
    }
  }
}

/// The column view. The shown folder is the live column, so search, file
/// operations, git, and the context panel work as in the list; the folders
/// above it are columns to its left, and a selected folder's contents a
/// column to its right. Clicking in any of those makes it the live one.
struct ColumnBrowser: View {
  @ObservedObject var state: BrowserState
  @ObservedObject private var sidebarPrefs = SidebarPreferences.shared
  static let width: CGFloat = 220

  var body: some View {
    let ancestors = BrowserLayout.columnFolders(for: state.location,
                                                home: FileManager.default.homeDirectoryForCurrentUser)
    let preview = state.selectedFolder
    let uiScale = CGFloat(sidebarPrefs.uiScale)
    let columnWidth = sidebarPrefs.scaled(Self.width).rounded()
    ScrollViewReader { proxy in
      ScrollView(.horizontal) {
        HStack(spacing: 0) {
          ForEach(Array(ancestors.enumerated()), id: \.element) { index, folder in
            let chosen = index + 1 < ancestors.count ? ancestors[index + 1] : state.location
            FolderColumn(state: state, folder: folder, chosen: chosen, width: columnWidth, uiScale: uiScale) { entry in
              if entry.isFolder { state.go(to: entry.url) } else { state.go(to: folder, selecting: entry.url) }
            }
            Divider()
          }
          LiveColumn(state: state, uiScale: uiScale).frame(width: columnWidth).id("live")
          if let preview {
            Divider()
            FolderColumn(state: state, folder: preview, chosen: nil, width: columnWidth, uiScale: uiScale) { entry in
              state.go(to: preview, selecting: entry.url)
            }
            .id("preview")
          }
        }
      }
      .onChange(of: state.location) { reveal(proxy) }
      .onChange(of: preview) { reveal(proxy) }
      .onAppear { reveal(proxy) }
    }
  }

  /// Keeps the live column, and a preview beside it, in view.
  private func reveal(_ proxy: ScrollViewProxy) {
    let target = state.selectedFolder == nil ? "live" : "preview"
    DispatchQueue.main.async { proxy.scrollTo(target, anchor: .trailing) }
  }
}

/// The shown folder's rows as a native list: its selection, arrows, ⌘- and
/// ⇧-clicks, and double-click are the table's.
private struct LiveColumn: View {
  @ObservedObject var state: BrowserState
  let uiScale: CGFloat
  @FocusState private var focused: Bool

  var body: some View {
    ScrollViewReader { proxy in
      List(selection: $state.selection) {
        ForEach(state.shown) { entry in
          ColumnRow(entry: entry, mark: state.git?.mark(for: entry.url, isFolder: entry.isFolder),
                    uiScale: uiScale,
                    rename: state.isRenaming(entry.url) ? RenameField(state: state, entry: entry) : nil)
          .tag(entry.url)
          .itemProvider {
            let batch = DragTransfer.begin(for: entry.url, selection: state.selection, in: state.shown)
            return NSItemProvider(object: (batch.first ?? entry.url) as NSURL)
          }
          .modifier(FolderDrop(entry: entry, state: state, targeted: .constant(false)))
        }
      }
      .listStyle(.plain)
      .font(.system(size: 13 * uiScale))
      .environment(\.defaultMinListRowHeight, (22 * uiScale).rounded())
      .focused($focused)
      .contextMenu(forSelectionType: URL.self) { urls in
        EntryMenu(state: state, urls: urls)
      } primaryAction: { urls in
        state.selection = urls
        state.openSelection()
      }
      .onDrop(of: DropContent.types, isTargeted: nil) { providers in state.drop(providers) }
      .onAppear { focused = true }
      .onChange(of: state.focusList) { focused = true }
      // A click in a side column moves the live column; the keys follow it.
      .onChange(of: state.location) { focused = true }
      .onChange(of: state.scrollTarget) {
        guard let target = state.scrollTarget else { return }
        DispatchQueue.main.async { proxy.scrollTo(target, anchor: .center) }
      }
    }
  }
}

/// A folder beside the live column, read on its own. The row on the path to
/// the live column is marked; clicking a row hands it to `pick`.
private struct FolderColumn: View {
  @ObservedObject var state: BrowserState
  let folder: URL
  let chosen: URL?
  let width: CGFloat
  let uiScale: CGFloat
  let pick: (FileEntry) -> Void
  @State private var entries: [FileEntry]?

  var body: some View {
    ScrollViewReader { proxy in
      List {
        ForEach(entries ?? []) { entry in
          ColumnRow(entry: entry, mark: state.git?.mark(for: entry.url, isFolder: entry.isFolder), uiScale: uiScale)
            .listRowBackground(entry.url.path == chosen?.path
                               ? RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.12)) : nil)
            .contentShape(Rectangle())
            .onTapGesture { pick(entry) }
            .id(entry.url.path)
        }
      }
      .listStyle(.plain)
      .font(.system(size: 13 * uiScale))
      .environment(\.defaultMinListRowHeight, (22 * uiScale).rounded())
      .overlay {
        if entries?.isEmpty == true {
          Text("Empty").font(.system(size: 13 * uiScale)).foregroundStyle(.tertiary)
        }
      }
      .task(id: "\(folder.path)\0\(state.hidden)\0\(state.sortKey)\0\(state.ascending)") {
        let (folder, hidden) = (folder, state.hidden)
        if let cached = ListingCache.shared.entries(for: folder, hidden: hidden) {
          entries = FileListing.sorted(cached, by: state.sortKey, ascending: state.ascending)
        }
        let listing = await Task.detached(priority: .userInitiated) { FileListing.load(folder, hidden: hidden) }.value
        if let listing { ListingCache.shared.store(listing, for: folder, hidden: hidden) }
        entries = FileListing.sorted(listing ?? [], by: state.sortKey, ascending: state.ascending)
        if let chosen { DispatchQueue.main.async { proxy.scrollTo(chosen.path, anchor: .center) } }
      }
    }
    .frame(width: width)
  }
}

/// A row in a column: icon, name, git mark, and a chevron on folders.
private struct ColumnRow: View {
  let entry: FileEntry
  let mark: GitMark?
  var uiScale: CGFloat = 1.0
  var rename: RenameField?

  var body: some View {
    HStack(spacing: (6 * uiScale).rounded()) {
      FileIcon(url: entry.url, points: (16 * uiScale).rounded(), modified: entry.modified)
      if let rename {
        rename.font(.system(size: 13 * uiScale))
      } else {
        Text(entry.name)
          .font(.system(size: 13 * uiScale))
          .lineLimit(1)
          .truncationMode(.middle)
        TagDots(tags: entry.tags, size: (8 * uiScale).rounded())
      }
      Spacer(minLength: 4)
      if let mark {
        Text(mark.letter)
          .font(.system(size: 11 * uiScale, weight: .bold, design: .monospaced))
          .foregroundStyle(mark.color)
          .help(mark.help)
      }
      if entry.isEvictedICloud {
        Image(systemName: "icloud.and.arrow.down")
          .font(.system(size: 10 * uiScale))
          .foregroundStyle(.secondary)
          .help("In iCloud — Not Downloaded")
      }
      if entry.isFolder {
        Image(systemName: "chevron.right")
          .font(.system(size: 10 * uiScale))
          .foregroundStyle(.tertiary)
      }
    }
  }
}
