import AppKit
import UniformTypeIdentifiers

/// What a folder view takes when something is let go over it: files, and
/// pictures, links, or text from other apps, which become new files.
enum DropContent {
  static let types: [UTType] = [.fileURL, .image, .url, .plainText]
}

/// Pictures, links, and text from other apps or the clipboard, saved into a
/// folder as files: a picture keeps its own format, a link becomes a
/// `.webloc` Finder opens in the browser, and text a `.txt`. Names follow
/// Finder's numbering when taken.
enum PastedContent: Equatable {
  case image(Data, ext: String)
  case link(URL)
  case text(String)

  /// The file it becomes in `folder`, named from `name` (a dragged item's
  /// suggested name) or a stamp like Finder's screenshots.
  func save(in folder: URL, name: String?, now: Date = Date()) throws -> URL {
    let stem = Self.stem(name, fallback: fallbackName(now))
    let file: URL
    switch self {
    case .image(let data, let ext):
      file = folder.appendingPathComponent(FileOperations.available(stem, ext: ext, exists: Self.taken(in: folder)))
      try data.write(to: file, options: .withoutOverwriting)
    case .link(let url):
      file = folder.appendingPathComponent(FileOperations.available(stem, ext: "webloc", exists: Self.taken(in: folder)))
      let plist = try PropertyListSerialization.data(fromPropertyList: ["URL": url.absoluteString], format: .xml, options: 0)
      try plist.write(to: file, options: .withoutOverwriting)
    case .text(let text):
      file = folder.appendingPathComponent(FileOperations.available(stem, ext: "txt", exists: Self.taken(in: folder)))
      try Data(text.utf8).write(to: file, options: .withoutOverwriting)
    }
    return file
  }

  private func fallbackName(_ now: Date) -> String {
    let stamp = Self.stamp.string(from: now)
    switch self {
    case .image: return "Pasted Image \(stamp)"
    case .link(let url): return url.host.map { "\($0) link" } ?? "Link \(stamp)"
    case .text: return "Pasted Text \(stamp)"
    }
  }

  private static let stamp: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
    return formatter
  }()

  /// A suggested name without its extension or characters a file name can't hold.
  static func stem(_ name: String?, fallback: String) -> String {
    guard let name else { return fallback }
    let base = (name as NSString).deletingPathExtension
      .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return base.isEmpty || base.hasPrefix(".") ? fallback : String(base.prefix(120))
  }

  private static func taken(in folder: URL) -> (String) -> Bool {
    { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) }
  }

  /// What the general clipboard holds besides files: a picture first (a
  /// screenshot copied with ⌃⇧⌘4), then a web link, then text.
  static func fromClipboard(_ pasteboard: NSPasteboard = .general) -> PastedContent? {
    for type in [NSPasteboard.PasteboardType.png, .tiff] {
      if let data = pasteboard.data(forType: type) {
        return type == .png ? .image(data, ext: "png") : png(from: data).map { .image($0, ext: "png") }
      }
    }
    guard let string = pasteboard.string(forType: .string), !string.isEmpty else { return nil }
    return content(of: string)
  }

  /// A lone web address is a link; anything else is text.
  static func content(of string: String) -> PastedContent {
    let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmed.contains(where: \.isWhitespace), let url = URL(string: trimmed),
       let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host != nil {
      return .link(url)
    }
    return .text(string)
  }

  static func png(from data: Data) -> Data? {
    NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:])
  }

  /// Reads one dropped item that isn't a file, off the main thread;
  /// `done` gets nil when it holds nothing Barista can save.
  static func load(_ provider: NSItemProvider, done: @escaping (PastedContent?) -> Void) {
    let types = provider.registeredTypeIdentifiers.compactMap(UTType.init)
    if let image = types.first(where: { $0.conforms(to: .image) }) {
      provider.loadDataRepresentation(forTypeIdentifier: image.identifier) { data, _ in
        guard let data else { return done(nil) }
        // TIFF is what AppKit drags carry; PNG is what anyone wants on disk.
        if image.conforms(to: .tiff) { return done(png(from: data).map { .image($0, ext: "png") }) }
        done(.image(data, ext: image.preferredFilenameExtension ?? "png"))
      }
    } else if provider.canLoadObject(ofClass: URL.self) {
      _ = provider.loadObject(ofClass: URL.self) { url, _ in
        done(url.flatMap { $0.isFileURL ? nil : .link($0) })
      }
    } else if provider.canLoadObject(ofClass: NSString.self) {
      _ = provider.loadObject(ofClass: NSString.self) { text, _ in
        done((text as? String).map(content(of:)))
      }
    } else {
      done(nil)
    }
  }
}
