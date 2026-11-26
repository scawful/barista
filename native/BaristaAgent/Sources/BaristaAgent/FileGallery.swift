import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// How pictures and movies sit in the icon view and the gallery's strip:
/// Finder's whole thumbnail, or cropped to fill a shape so a folder of
/// photos reads as an even grid. Folders and documents keep their icons.
enum IconShape: String, CaseIterable, Identifiable {
  case natural, rounded, square, circle

  static let defaultsKey = "BaristaFilesIconShape"

  var id: Self { self }

  var title: String {
    switch self {
    case .natural: return "Whole Picture"
    case .rounded: return "Rounded Squares"
    case .square: return "Squares"
    case .circle: return "Circles"
    }
  }

  var symbol: String {
    switch self {
    case .natural: return "photo"
    case .rounded: return "app"
    case .square: return "square"
    case .circle: return "circle"
    }
  }

  /// Whether `url`'s thumbnail is cropped into this shape.
  func crops(_ url: URL) -> Bool { self != .natural && FileIcons.hasThumbnail(url) }

  func clip(side: CGFloat) -> AnyShape {
    switch self {
    case .natural, .square: return AnyShape(Rectangle())
    case .rounded: return AnyShape(RoundedRectangle(cornerRadius: max(4, side * 0.14), style: .continuous))
    case .circle: return AnyShape(Circle())
    }
  }
}

/// A file's icon, or its thumbnail cropped into `shape`.
struct ShapedIcon: View {
  let entry: FileEntry
  let points: CGFloat
  let shape: IconShape

  var body: some View {
    if shape.crops(entry.url) {
      FileIcon(url: entry.url, points: points, modified: entry.modified, fill: true)
        .clipShape(shape.clip(side: points))
    } else {
      FileIcon(url: entry.url, points: points, modified: entry.modified)
    }
  }
}

/// Finder's gallery view: the chosen file large, with the folder as a strip
/// of thumbnails under it. ← and → step along the strip; Space is Quick
/// Look; a double-click opens.
struct GalleryBrowser: View {
  @ObservedObject var state: BrowserState
  @AppStorage("BaristaFilesGalleryStrip", store: BaristaDefaults.shared) private var stripSize = 64.0
  @State private var dropTargeted = false

  private var current: FileEntry? {
    let picked = state.selectedURLs.last
    return state.shown.first { $0.url == picked } ?? state.shown.first
  }

  var body: some View {
    VStack(spacing: 0) {
      stage
      Divider()
      strip
    }
    .onDrop(of: DropContent.types, isTargeted: $dropTargeted) { state.drop($0) }
    .overlay { if dropTargeted { DropHighlight() } }
    .onAppear {
      if state.selection.isEmpty, let first = state.shown.first { state.selection = [first.url] }
    }
  }

  @ViewBuilder
  private var stage: some View {
    if let entry = current {
      VStack(spacing: 8) {
        GeometryReader { geometry in
          GalleryStageImage(entry: entry, size: geometry.size)
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { state.open(entry) }
        .contextMenu { EntryMenu(state: state, urls: [entry.url]) }
        caption(entry)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  private func caption(_ entry: FileEntry) -> some View {
    VStack(spacing: 2) {
      Text(entry.name).font(.headline).lineLimit(1).truncationMode(.middle)
      Text(details(entry)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
    }
    .padding(.horizontal, 16)
    .padding(.bottom, 10)
  }

  private func details(_ entry: FileEntry) -> String {
    var parts = [entry.kind]
    if let size = entry.size { parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) }
    if entry.modified != .distantPast {
      parts.append(entry.modified.formatted(date: .abbreviated, time: .shortened))
    }
    return parts.joined(separator: " · ")
  }

  private var strip: some View {
    ScrollViewReader { proxy in
      ScrollView(.horizontal, showsIndicators: true) {
        LazyHStack(spacing: 6) {
          ForEach(state.shown) { entry in
            GalleryThumb(state: state, entry: entry, side: stripSize,
                         selected: state.selection.contains(entry.url))
              .id(entry.url)
          }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
      }
      .frame(height: stripSize + 16)
      .background(Color.primary.opacity(0.03))
      .onChange(of: state.scrollTarget) {
        guard let target = state.scrollTarget else { return }
        withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(target, anchor: .center) }
      }
      .onAppear {
        if let url = current?.url { DispatchQueue.main.async { proxy.scrollTo(url, anchor: .center) } }
      }
    }
  }
}

private struct GalleryThumb: View {
  @ObservedObject var state: BrowserState
  let entry: FileEntry
  let side: CGFloat
  let selected: Bool
  @State private var dropTargeted = false

  var body: some View {
    let shape = state.iconShape == .natural ? IconShape.rounded : state.iconShape
    ShapedIcon(entry: entry, points: side, shape: shape)
      .padding(2)
      .overlay {
        shape.clip(side: side + 4)
          .stroke(selected ? Color.accentColor : (dropTargeted ? Color.accentColor.opacity(0.6) : .clear),
                  lineWidth: selected ? 2.5 : 1.5)
      }
      .contentShape(Rectangle())
      .onTapGesture(count: 2) { state.open(entry) }
      .onTapGesture { state.click(entry.url, modifiers: NSEvent.modifierFlags) }
      .onDrag { NSItemProvider(object: entry.url as NSURL) }
      .modifier(FolderDrop(entry: entry, state: state, targeted: $dropTargeted))
      .contextMenu { EntryMenu(state: state, urls: selected ? state.selection : [entry.url]) }
      .help(entry.name)
  }
}

/// The gallery's big picture: a picture read at the size it's shown, a
/// movie's or document's Quick Look thumbnail, or a folder's icon.
private struct GalleryStageImage: View {
  let entry: FileEntry
  let size: CGSize
  @State private var image: NSImage?
  @State private var loadedKey = ""

  private var key: String {
    // Re-read only when the size crosses a 256-point step, not on every resize.
    "\(entry.url.path)|\(entry.modified.timeIntervalSince1970)|\(Int(max(size.width, size.height) / 256))"
  }

  var body: some View {
    let side = max(32, min(size.width, size.height))
    Group {
      if let image, loadedKey.hasPrefix(entry.url.path + "|") {
        Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
          .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
      } else {
        FileIcon(url: entry.url, points: min(side, 512), modified: entry.modified)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .task(id: key) {
      guard ViewerKind.of(entry.url)?.isMedia == true, !entry.isFolder else {
        image = nil
        return
      }
      let pixels = Int(min(4096, max(size.width, size.height) * 2))
      let url = entry.url
      let loaded = await Task.detached(priority: .userInitiated) { GalleryStageImage.read(url, maxPixels: pixels) }.value
      guard !Task.isCancelled else { return }
      image = loaded
      loadedKey = key
    }
  }

  /// A still picture downsampled as it's decoded; nil for movies and
  /// anything ImageIO can't read, which keep their thumbnail.
  nonisolated static func read(_ url: URL, maxPixels: Int) -> NSImage? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: maxPixels,
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
    return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
  }
}

/// The accent outline around a listing while a drop over it would land in the folder.
struct DropHighlight: View {
  var body: some View {
    RoundedRectangle(cornerRadius: 6)
      .strokeBorder(Color.accentColor.opacity(0.85), lineWidth: 2)
      .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
      .padding(2)
      .allowsHitTesting(false)
  }
}

/// A drop target only on folders. Other rows take no drop of their own, so
/// files let go over a picture land in the folder shown, as on empty space.
struct FolderDrop: ViewModifier {
  let entry: FileEntry
  let state: BrowserState
  @Binding var targeted: Bool

  func body(content: Content) -> some View {
    if entry.isFolder {
      content.onDrop(of: [.fileURL], isTargeted: $targeted) { state.drop($0, into: entry.url) }
    } else {
      content
    }
  }
}
