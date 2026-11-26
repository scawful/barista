import AppKit
import BaristaCore
import Charts
import SwiftUI

/// What the browser's preview pane shows for a file.
enum PreviewContent: Equatable {
  /// Markdown, and org translated to Markdown.
  case document([MarkdownBlock])
  /// Code and other text; minified JSON is indented. `note` says what was
  /// changed or cut; `spans` color code the preview knows.
  case text(String, note: String?, spans: [SyntaxSpan] = [])
  case rom(SNESHeader)
  /// Read here, off the main thread; drawing it in the view would read the
  /// file again on every update.
  case image(NSImage)
  /// Training run summary parsed from a `metrics.jsonl` or `*_done.txt` file's folder.
  case trainingRun(TrainingRunEntry)
  case details
}

enum Preview {
  static let textLimit = 256 * 1024
  static let documentLimit = 200_000
  static let jsonLimit = 4 * 1024 * 1024
  static let romLimit = 16 * 1024 * 1024

  /// Blocking; call it off the main thread.
  static func load(_ url: URL) -> PreviewContent {
    let ext = url.pathExtension.lowercased()
    switch ViewerKind.of(url) {
    case .markdown?: return .document(Markdown.parse(read(url, limit: documentLimit)))
    case .image?: return NSImage(contentsOf: url).map { .image($0) } ?? .details
    case .video?: return .details
    case nil: break
    }
    if ext == "org" { return .document(Markdown.parse(Org.markdown(read(url, limit: documentLimit)))) }
    let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
    if ["sfc", "smc"].contains(ext), size <= romLimit,
       let data = try? Data(contentsOf: url), let header = SNESHeader.parse(data) {
      return .rom(header)
    }
    let fileName = url.lastPathComponent.lowercased()
    if fileName == "metrics.jsonl" || fileName.hasSuffix("_done.txt"),
       let run = BaristaInfraService.parseTrainingRun(at: url.deletingLastPathComponent()) {
      return .trainingRun(run)
    }
    guard let head = head(url, limit: textLimit), let text = decodeText(head), !text.isEmpty else { return .details }
    let syntax = Syntax.of(url)
    func code(_ text: String, note: String?) -> PreviewContent {
      .text(text, note: note, spans: syntax?.spans(text) ?? [])
    }
    if ext == "json", size <= jsonLimit, let whole = try? Data(contentsOf: url) {
      do {
        let object = try JSONSerialization.jsonObject(with: whole, options: .fragmentsAllowed)
        // Files written by hand or by tools that indent stay as they are.
        if !text.prefix(4096).contains("\n"),
           let pretty = try? JSONSerialization.data(withJSONObject: object,
                                                    options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes,
                                                              .fragmentsAllowed]),
           let indented = String(data: pretty, encoding: .utf8) {
          return code(String(indented.prefix(textLimit)), note: "Minified JSON, shown indented with keys sorted")
        }
      } catch {
        let reason = (error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String ?? error.localizedDescription
        return code(text, note: "Not valid JSON: \(reason)")
      }
    }
    let cut = size > head.count
      ? "Showing the first \(byteCount(head.count)) of \(byteCount(size))" : nil
    return code(text, note: cut)
  }

  static func loadRawText(_ url: URL) -> (text: String, note: String?, spans: [SyntaxSpan])? {
    let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
    guard let head = head(url, limit: textLimit), let text = decodeText(head), !text.isEmpty else { return nil }
    let spans = Syntax.of(url)?.spans(text) ?? []
    let cut = size > head.count
      ? "Showing the first \(byteCount(head.count)) of \(byteCount(size))" : nil
    return (text, cut, spans)
  }

  /// Text, or nil for binary: a NUL early on, or bytes that aren't UTF-8.
  static func decodeText(_ data: Data) -> String? {
    guard !data.prefix(8192).contains(0) else { return nil }
    // A cut can land inside a multi-byte character.
    for trim in 0...min(3, data.count) {
      if let text = String(data: data.dropLast(trim), encoding: .utf8) { return text }
    }
    return nil
  }

  private static func head(_ url: URL, limit: Int) -> Data? {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? handle.close() }
    return try? handle.read(upToCount: limit) ?? Data()
  }

  private static func read(_ url: URL, limit: Int) -> String {
    head(url, limit: limit).flatMap(decodeText) ?? ""
  }

  static func byteCount(_ count: Int) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file)
  }

  /// Line `line` (1-based, as rg counts) of `text`, without its line break;
  /// nil past the end, which a cut preview can be.
  static func range(ofLine line: Int, in text: String) -> NSRange? {
    let text = text as NSString
    var current = 1
    var found: NSRange?
    text.enumerateSubstrings(in: NSRange(location: 0, length: text.length),
                             options: [.byLines, .substringNotRequired]) { _, range, _, stop in
      if current == line {
        found = range
        stop.pointee = true
      }
      current += 1
    }
    return found
  }
}

/// Org as Markdown, close enough to read notes: headings, lists, source and
/// example blocks, quotes, tables, links, bold, and verbatim. Drawers, comments,
/// and `#+` settings other than the title are left out.
enum Org {
  static func markdown(_ source: String) -> String {
    var out: [String] = []
    var fenceEnd: String?
    var quoting = false
    var inDrawer = false
    var tableColumns = 0
    var tableHasDelimiter = false
    for raw in source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
      let trimmed = raw.trimmingCharacters(in: .whitespaces)
      let lower = trimmed.lowercased()
      if let end = fenceEnd {
        if lower.hasPrefix(end) {
          out.append("```")
          fenceEnd = nil
        } else {
          out.append(raw)
        }
        continue
      }
      if inDrawer {
        if lower == ":end:" { inDrawer = false }
        continue
      }
      if !trimmed.hasPrefix("|") {
        tableColumns = 0
        tableHasDelimiter = false
      }
      if lower.hasPrefix("#+begin_src") || lower.hasPrefix("#+begin_example") {
        let isSource = lower.hasPrefix("#+begin_src")
        let words = trimmed.split(separator: " ")
        out.append("```" + (isSource && words.count > 1 ? String(words[1]) : ""))
        fenceEnd = isSource ? "#+end_src" : "#+end_example"
        continue
      }
      if lower.hasPrefix("#+begin_quote") { quoting = true; continue }
      if lower.hasPrefix("#+end_quote") { quoting = false; out.append(""); continue }
      if lower.hasPrefix("#+title:") {
        out.append("# " + inline(String(trimmed.dropFirst("#+title:".count)).trimmingCharacters(in: .whitespaces)))
        continue
      }
      if trimmed.hasPrefix("#+") || trimmed == "#" || trimmed.hasPrefix("# ") { continue }
      if lower != ":end:", trimmed.range(of: #"^:[A-Za-z_-]+:$"#, options: .regularExpression) != nil {
        inDrawer = true
        continue
      }
      let line: String
      if let match = raw.range(of: #"^\*+ "#, options: .regularExpression) {
        let level = raw.distance(from: match.lowerBound, to: match.upperBound) - 1
        let title = String(raw[match.upperBound...])
          .replacingOccurrences(of: #"\s+:[\w@#%:]+:\s*$"#, with: "", options: .regularExpression)
        line = String(repeating: "#", count: min(level, 6)) + " " + inline(title)
      } else if trimmed.hasPrefix("|") {
        if trimmed.hasPrefix("|-") {
          // Only the rule under the first row is a header delimiter; borders drop.
          guard tableColumns > 0, !tableHasDelimiter else { continue }
          tableHasDelimiter = true
          line = "|" + String(repeating: "---|", count: tableColumns)
        } else {
          if tableColumns == 0 { tableColumns = max(trimmed.split(separator: "|").count, 1) }
          line = inline(trimmed)
        }
      } else {
        line = inline(raw)
      }
      out.append(quoting ? "> " + line : line)
    }
    if fenceEnd != nil { out.append("```") }
    return out.joined(separator: "\n")
  }

  /// Links to headings in the same file (`[[*Heading]]`, `[[#id]]`, or a bare
  /// `[[Heading]]`) become their text; the preview has nowhere to jump.
  private static let rules: [(NSRegularExpression, String)] = [
    (#"\[\[[*#][^\]]+\]\[([^\]]+)\]\]"#, "$1"),
    (#"\[\[(?:file:)?([^\]]+)\]\[([^\]]+)\]\]"#, "[$2](<$1>)"),
    (#"\[\[[*#]?([^\]/.:]+)\]\]"#, "$1"),
    (#"\[\[(?:file:)?([^\]]+)\]\]"#, "[$1](<$1>)"),
    (#"(^|[\s(])[=~]([^\s=~](?:[^=~]*[^\s=~])?)[=~](?=$|[\s.,;:!?)])"#, "$1`$2`"),
    (#"(^|[\s(])\*([^\s*](?:[^*]*[^\s*])?)\*(?=$|[\s.,;:!?)])"#, "$1**$2**"),
  ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

  static func inline(_ text: String) -> String {
    rules.reduce(text) { text, rule in
      rule.0.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: rule.1)
    }
  }
}

/// The internal header of a SNES ROM, found the way emulators find it.
struct SNESHeader: Equatable {
  var title: String
  var mapping: String
  var fastROM: Bool
  /// From the header's size byte; nil when it is out of range.
  var romKB: Int?
  var sramKB: Int
  var region: String
  var version: Int
  var checksum: UInt16
  var complement: UInt16
  /// Nil when the size has no standard mirroring to sum over.
  var computed: UInt16?
  var copierHeader: Bool
  var fileSize: Int

  var complementMatches: Bool { checksum ^ complement == 0xFFFF }

  private static let regions = ["Japan", "North America", "Europe", "Scandinavia", "Finland", "Denmark", "France",
                                "Netherlands", "Spain", "Germany", "Italy", "China", "Indonesia", "Korea"]

  /// Scores each place a header can be (LoROM, HiROM, ExHiROM): a checksum
  /// that matches its complement, a map mode that agrees, a printable title.
  /// Nil when no place scores 3, so other files with this extension don't pass.
  static func parse(_ file: Data) -> SNESHeader? {
    let copier = file.count % 1024 == 512 ? 512 : 0
    let rom = Data(file.dropFirst(copier))
    var best: (score: Int, header: SNESHeader)?
    for (mapping, offset, modes) in [("LoROM", 0x7FC0, [0, 2, 3]), ("HiROM", 0xFFC0, [1]), ("ExHiROM", 0x40FFC0, [5])]
    where offset + 32 <= rom.count {
      let bytes = [UInt8](rom[offset..<offset + 32])
      let mode = bytes[21]
      let complement = UInt16(bytes[28]) | UInt16(bytes[29]) << 8
      let checksum = UInt16(bytes[30]) | UInt16(bytes[31]) << 8
      let titleBytes = bytes[0..<21]
      var score = 0
      if checksum ^ complement == 0xFFFF { score += 4 }
      if modes.contains(Int(mode & 0x0F)) && mode & 0xE0 == 0x20 { score += 2 }
      if titleBytes.allSatisfy({ (0x20...0x7E).contains($0) }) { score += 1 }
      guard score >= 3, score > best?.score ?? -1 else { continue }
      let title = String(decoding: titleBytes.map { (0x20...0x7E).contains($0) ? $0 : 0x20 }, as: UTF8.self)
        .trimmingCharacters(in: .whitespaces)
      let header = SNESHeader(
        title: title, mapping: mapping, fastROM: mode & 0x10 != 0,
        romKB: (5...13).contains(bytes[23]) ? 1 << Int(bytes[23]) : nil,
        sramKB: bytes[24] == 0 || bytes[24] > 10 ? 0 : 1 << Int(bytes[24]),
        region: Int(bytes[25]) < regions.count ? regions[Int(bytes[25])] : "Code \(bytes[25])",
        version: Int(bytes[27]), checksum: checksum, complement: complement,
        computed: nil, copierHeader: copier > 0, fileSize: file.count)
      best = (score, header)
    }
    guard var header = best?.header else { return nil }
    header.computed = checksum(rom)
    return header
  }

  /// The byte sum the header's checksum should equal: a power-of-two ROM sums
  /// once; a larger one mirrors its remainder up to the next power of two.
  static func checksum(_ rom: Data) -> UInt16? {
    guard !rom.isEmpty else { return nil }
    var power = 1
    while power * 2 <= rom.count { power *= 2 }
    var total: UInt32 = rom.withUnsafeBytes { bytes in bytes.prefix(power).reduce(0) { $0 &+ UInt32($1) } }
    let rest = rom.count - power
    if rest > 0 {
      guard power % rest == 0 else { return nil }
      let tail: UInt32 = rom.withUnsafeBytes { bytes in bytes.dropFirst(power).reduce(0) { $0 &+ UInt32($1) } }
      total &+= tail &* UInt32(power / rest)
    }
    return UInt16(truncatingIfNeeded: total)
  }
}

/// The selected file, or the folder's AFS context when nothing is selected.
struct BrowserPreview: View {
  let entry: FileEntry?
  @ObservedObject var state: BrowserState
  @ObservedObject private var sidebarPrefs = SidebarPreferences.shared
  @ObservedObject private var metadata = FileMetadataStore.shared
  @State private var content: PreviewContent?
  @State private var loadedFor: FileEntry?

  var body: some View {
    let theme = sidebarPrefs.resolvedTheme
    PaneWidth {
      if let entry {
        VStack(spacing: 0) {
          PreviewInspectorHeader(
            entry: entry,
            content: loadedFor == entry ? content : nil,
            sidebarPrefs: sidebarPrefs,
            metadata: metadata
          )
          Divider()
          if entry.isFolder {
            // A new identity per folder, so one folder's items never show
            // under the next folder's name while it loads, or when it can't.
            FolderPreviewView(entry: entry, state: state)
              .id(entry.url)
          } else if loadedFor == entry, let content {
            view(for: content, entry: entry)
          } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
          }
        }
      } else if let context = state.contextRoot {
        ContextPanel(root: context, state: state)
      } else {
        Text("Select a file to preview it.").foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .tint(theme.accent)
    // Keyed by the whole entry, so a save (new modified date) reloads it.
    .task(id: entry) {
      guard let entry, !entry.isFolder else { return }
      let url = entry.url
      let loaded = await Task.detached(priority: .userInitiated) { Preview.load(url) }.value
      guard !Task.isCancelled else { return }
      content = loaded
      loadedFor = entry
    }
  }

  @ViewBuilder
  private func view(for content: PreviewContent, entry: FileEntry) -> some View {
    switch content {
    case .document(let blocks):
      MarkdownDocumentView(
        blocks: blocks,
        base: entry.url.deletingLastPathComponent(),
        open: { $0.perform() },
        fontSize: CGFloat(sidebarPrefs.markdownFontSize)
      )
    case .text(let text, let note, let spans):
      VStack(spacing: 0) {
        if let note {
          Text(note).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10).padding(.vertical, 4)
          Divider()
        }
        PlainTextView(
          text: text,
          spans: spans,
          line: entry.line,
          fontSize: CGFloat(sidebarPrefs.codeFontSize),
          wrapLines: sidebarPrefs.codeWrapLines,
          preferredScheme: sidebarPrefs.resolvedTheme.colorScheme
        )
      }
    case .rom(let header):
      ROMDetails(header: header, url: entry.url)
    case .image(let image):
      Image(nsImage: image).resizable().scaledToFit().padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    case .trainingRun(let run):
      TrainingRunPreviewView(
        run: run,
        fileURL: entry.url,
        codeFontSize: CGFloat(sidebarPrefs.codeFontSize),
        wrapLines: sidebarPrefs.codeWrapLines
      )
    case .details:
      details(entry)
    }
  }

  private func details(_ entry: FileEntry) -> some View {
    VStack(spacing: 8) {
      FileIcon(url: entry.url, points: FileIcons.hasThumbnail(entry.url) ? 240 : 96, modified: entry.modified)
      Text(entry.name).font(.headline).multilineTextAlignment(.center)
      Text(entry.kind).foregroundStyle(.secondary)
      if let size = entry.size {
        Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)).foregroundStyle(.secondary)
      }
      Text(entry.modified, format: .dateTime).foregroundStyle(.secondary)
    }
    .font(.callout)
    .padding()
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

private struct PreviewInspectorHeader: View {
  let entry: FileEntry
  let content: PreviewContent?
  @ObservedObject var sidebarPrefs: SidebarPreferences
  @ObservedObject var metadata: FileMetadataStore

  @State private var editingNote = false
  @State private var noteDraft = ""

  private var isStarred: Bool { metadata.isStarred(entry.url) }
  private var savedNote: String { metadata.note(for: entry.url) }
  private var hasNote: Bool { !savedNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  private var theme: ResolvedAppTheme { sidebarPrefs.resolvedTheme }

  private var preferredEditorURL: URL? {
    guard let cursor = PopoverController.editors.first(where: { $0.name == "Cursor" })?.app else {
      return nil
    }
    if entry.isFolder { return cursor }
    switch content {
    case .document?, .text?, .trainingRun?:
      return cursor
    case .rom?, .image?, .details?, nil:
      return nil
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 6) {
        Button {
          metadata.toggleStar(entry.url)
        } label: {
          Image(systemName: isStarred ? "star.fill" : "star")
            .foregroundStyle(isStarred ? Color.yellow : Color.secondary)
        }
        .buttonStyle(.borderless)
        .help("Star Item (⌘B)")

        Button {
          noteDraft = savedNote
          editingNote = true
        } label: {
          Image(systemName: hasNote ? "note.text" : "note.text.badge.plus")
            .foregroundStyle(hasNote ? theme.accent : Color.secondary)
        }
        .buttonStyle(.borderless)
        .help(hasNote ? "Edit Note" : "Add Note")
        .popover(isPresented: $editingNote, arrowEdge: .bottom) {
          noteEditorPopover
        }

        Spacer(minLength: 4)

        if case .document? = content {
          textSizeStepper(
            label: "\(Int(sidebarPrefs.markdownFontSize))pt",
            canDecrease: sidebarPrefs.markdownFontSize > SidebarPreferences.markdownFontSizeRange.lowerBound,
            canIncrease: sidebarPrefs.markdownFontSize < SidebarPreferences.markdownFontSizeRange.upperBound,
            onDecrease: { sidebarPrefs.stepMarkdownFontSize(-1) },
            onReset: { sidebarPrefs.resetMarkdownFontSize() },
            onIncrease: { sidebarPrefs.stepMarkdownFontSize(1) },
            resetHelp: "Reset Markdown Text Size to 14pt"
          )
        } else if case .text? = content {
          Button {
            sidebarPrefs.codeWrapLines.toggle()
          } label: {
            Image(systemName: "arrow.turn.down.left")
              .font(.system(size: 10.5, weight: .semibold))
              .foregroundStyle(sidebarPrefs.codeWrapLines ? theme.accent : Color.secondary)
              .padding(.horizontal, 5)
              .padding(.vertical, 3)
              .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                  .fill(sidebarPrefs.codeWrapLines ? theme.accent.opacity(0.16) : Color.primary.opacity(0.06))
              )
          }
          .buttonStyle(.plain)
          .help(sidebarPrefs.codeWrapLines ? "Disable Word Wrap" : "Wrap Long Lines")

          textSizeStepper(
            label: "\(Int(sidebarPrefs.codeFontSize))pt",
            canDecrease: sidebarPrefs.codeFontSize > SidebarPreferences.codeFontSizeRange.lowerBound,
            canIncrease: sidebarPrefs.codeFontSize < SidebarPreferences.codeFontSizeRange.upperBound,
            onDecrease: { sidebarPrefs.stepCodeFontSize(-1) },
            onReset: { sidebarPrefs.resetCodeFontSize() },
            onIncrease: { sidebarPrefs.stepCodeFontSize(1) },
            resetHelp: "Reset Code Text Size to 12pt"
          )
        }

        Button {
          if let editor = preferredEditorURL {
            NSWorkspace.shared.open([entry.url], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
          } else {
            NSWorkspace.shared.open(entry.url)
          }
        } label: {
          Image(systemName: preferredEditorURL != nil ? "square.and.pencil" : "arrow.up.forward.app")
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
        .help(preferredEditorURL != nil ? "Open in Cursor" : "Open in Default App")

        Button {
          copyText(entry.url.path)
        } label: {
          Image(systemName: "doc.on.doc")
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
        .help("Copy Path")
      }
      .font(.system(size: 12))
      .padding(.horizontal, 10)
      .padding(.vertical, 6)

      if hasNote {
        Divider().opacity(0.5)
        Button {
          noteDraft = savedNote
          editingNote = true
        } label: {
          HStack(alignment: .top, spacing: 6) {
            Image(systemName: "note.text")
              .font(.system(size: 10.5))
              .foregroundStyle(theme.accent)
              .padding(.top, 1)
            Text(savedNote)
              .font(.caption)
              .foregroundStyle(.primary)
              .lineLimit(3)
              .multilineTextAlignment(.leading)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          .padding(.horizontal, 10)
          .padding(.vertical, 6)
          .background(theme.accent.opacity(0.09))
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Click to edit note")
      }
    }
    .background(Color.primary.opacity(0.025))
    .onChange(of: entry.url) { _, _ in
      editingNote = false
    }
  }

  private func textSizeStepper(
    label: String,
    canDecrease: Bool,
    canIncrease: Bool,
    onDecrease: @escaping () -> Void,
    onReset: @escaping () -> Void,
    onIncrease: @escaping () -> Void,
    resetHelp: String
  ) -> some View {
    HStack(spacing: 3) {
      Button(action: onDecrease) {
        Text("A-").font(.system(size: 10.5, weight: .medium))
          .padding(.horizontal, 2)
          .contentShape(Rectangle())
      }
      .disabled(!canDecrease)
      .help("Decrease Text Size")

      Button(action: onReset) {
        Text(label)
          .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
          .padding(.horizontal, 2)
          .contentShape(Rectangle())
      }
      .help(resetHelp)

      Button(action: onIncrease) {
        Text("A+").font(.system(size: 10.5, weight: .medium))
          .padding(.horizontal, 2)
          .contentShape(Rectangle())
      }
      .disabled(!canIncrease)
      .help("Increase Text Size")
    }
    .buttonStyle(.borderless)
    .padding(.horizontal, 6)
    .padding(.vertical, 2)
    .background(Capsule().fill(Color.primary.opacity(0.06)))
    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
  }

  private var noteEditorPopover: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Label("Note for \(entry.name)", systemImage: "note.text")
          .font(.headline)
          .lineLimit(1)
          .truncationMode(.middle)
        Spacer()
      }

      TextEditor(text: $noteDraft)
        .font(.callout)
        .frame(width: 280, height: 110)
        .padding(4)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.12)))

      HStack {
        if hasNote {
          Button("Clear", role: .destructive) {
            metadata.setNote("", for: entry.url)
            noteDraft = ""
            editingNote = false
          }
          .buttonStyle(.bordered)
        }
        Spacer()
        Button("Cancel") {
          editingNote = false
        }
        .buttonStyle(.bordered)
        Button("Save") {
          metadata.setNote(noteDraft, for: entry.url)
          editingNote = false
        }
        .buttonStyle(.borderedProminent)
        .keyboardShortcut(.return, modifiers: .command)
      }
      .controlSize(.small)
    }
    .padding(12)
  }
}

private struct FolderPreviewView: View {
  let entry: FileEntry
  @ObservedObject var state: BrowserState
  @ObservedObject private var sidebarPrefs = SidebarPreferences.shared
  @State private var items: [FileEntry] = []
  @State private var itemCount: Int?
  @State private var trainingRun: TrainingRunEntry?

  var body: some View {
    ScrollView {
      VStack(spacing: 12) {
        FileIcon(url: entry.url, points: 128, modified: entry.modified)
          .padding(.top, 8)
        VStack(spacing: 4) {
          Text(entry.name)
            .font(.title3.weight(.semibold))
            .multilineTextAlignment(.center)
            .lineLimit(2)
          Text(entry.kind)
            .font(.caption)
            .foregroundStyle(.secondary)
          if let count = itemCount {
            Text("\(count) item\(count == 1 ? "" : "s")")
              .font(.caption.weight(.medium))
              .foregroundStyle(.secondary)
          }
          if let size = entry.size {
            Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }

        HStack(spacing: 8) {
          Button("Open") { state.go(to: entry.url) }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
          Button("New Tab") { state.newTab(at: entry.url) }
            .buttonStyle(.bordered)
            .controlSize(.small)
          Button {
            ActionRunner.openTerminal("cd " + ActionRunner.shellQuote(entry.url.path), arguments: [])
          } label: {
            Image(systemName: "terminal")
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
          .help("Open in Terminal")
          Button {
            copyText(entry.url.path)
          } label: {
            Image(systemName: "doc.on.doc")
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
          .help("Copy Path")
        }
        .padding(.vertical, 4)

        if let trainingRun {
          Divider()
          TrainingRunSummaryCard(
            run: trainingRun,
            accent: sidebarPrefs.resolvedTheme.accent
          )
          .padding(.horizontal, 12)
        }

        Divider()

        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
          GridRow {
            Text("Modified").foregroundStyle(.secondary)
            Text(entry.modified, format: .dateTime)
          }
          GridRow {
            Text("Created").foregroundStyle(.secondary)
            Text(entry.created, format: .dateTime)
          }
          GridRow {
            Text("Where").foregroundStyle(.secondary)
            Text((entry.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
              .lineLimit(1)
              .truncationMode(.middle)
          }
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)

        if !items.isEmpty {
          Divider()
          VStack(alignment: .leading, spacing: 6) {
            Text("Contents").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            VStack(spacing: 2) {
              ForEach(items.prefix(8)) { item in
                HStack(spacing: 6) {
                  FileIcon(url: item.url, points: 16, modified: item.modified)
                  Text(item.name)
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
                  Spacer(minLength: 4)
                  if item.isFolder {
                    Image(systemName: "folder")
                      .font(.caption2)
                      .foregroundStyle(.tertiary)
                  } else if let size = item.size {
                    Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                      .font(.caption2)
                      .foregroundStyle(.tertiary)
                  }
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                  state.go(to: item.isFolder ? item.url : entry.url, selecting: item.isFolder ? nil : item.url)
                }
              }
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 16)
        }
      }
      .padding(.vertical, 12)
    }
    .task(id: entry.url) {
      let url = entry.url
      let result = await Task.detached(priority: .userInitiated) { () -> ([FileEntry]?, TrainingRunEntry?) in
        let listed = FileListing.load(url, hidden: false)
        let run = BaristaInfraService.parseTrainingRun(at: url)
        return (listed, run)
      }.value
      guard !Task.isCancelled else { return }
      if let loaded = result.0 {
        items = loaded
        itemCount = loaded.count
      }
      trainingRun = result.1
    }
  }
}

private struct TrainingRunPreviewView: View {
  let run: TrainingRunEntry
  let fileURL: URL
  let codeFontSize: CGFloat
  let wrapLines: Bool

  @ObservedObject private var sidebarPrefs = SidebarPreferences.shared
  @State private var showRaw = false
  @State private var rawContent: (text: String, note: String?, spans: [SyntaxSpan])?
  @State private var loadingRaw = false

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Label(fileURL.lastPathComponent, systemImage: "waveform.path.ecg")
          .font(.caption.weight(.medium))
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
        Spacer()
        Picker("Mode", selection: $showRaw) {
          Text("Summary").tag(false)
          Text("Raw").tag(true)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(width: 132)
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 6)
      Divider()

      if showRaw {
        if let rawContent {
          VStack(spacing: 0) {
            if let note = rawContent.note {
              Text(note)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
              Divider()
            }
            PlainTextView(
              text: rawContent.text,
              spans: rawContent.spans,
              line: nil,
              fontSize: codeFontSize,
              wrapLines: wrapLines,
              preferredScheme: sidebarPrefs.resolvedTheme.colorScheme
            )
          }
        } else {
          ProgressView().controlSize(.small)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: fileURL) {
              guard !loadingRaw else { return }
              loadingRaw = true
              let url = fileURL
              let loaded = await Task.detached(priority: .userInitiated) { Preview.loadRawText(url) }.value
              loadingRaw = false
              rawContent = loaded ?? ("Unable to read file as UTF-8 text.", nil, [])
            }
        }
      } else {
        ScrollView {
          TrainingRunSummaryCard(
            run: run,
            accent: sidebarPrefs.resolvedTheme.accent
          )
          .padding(12)
        }
      }
    }
  }
}

private struct TrainingRunSummaryCard: View {
  let run: TrainingRunEntry
  let accent: Color

  @State private var logSheet: TrainingLogResponse?
  @State private var loadingLog = false

  private var isRunning: Bool { run.status.lowercased() == "running" }
  private var hasLogFile: Bool {
    run.logPath.map { !$0.isEmpty && FileManager.default.fileExists(atPath: $0) } ?? false
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 6) {
        Label("Training Run", systemImage: "waveform.path.ecg")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
          .textCase(.uppercase)
        Spacer()
        TrainingStatusBadge(status: run.status, fontSize: 10.5)
      }

      HStack(spacing: 6) {
        InfraTagPill(text: run.host, symbol: "desktopcomputer", fontSize: 10)
        if let elapsed = InfraFormatters.duration(run.elapsedSec) {
          InfraTagPill(text: elapsed, symbol: "clock", fontSize: 10)
        }
        if let updated = InfraFormatters.relativeDate(run.updatedAt) {
          Spacer()
          Text(updated)
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.tertiary)
        }
      }

      TrainingRunMetricsStrip(run: run, fontScale: 0.94, compact: true)

      if !run.lossHistory.isEmpty {
        TrainingLossChartView(
          points: run.lossHistory,
          accent: isRunning ? .green : accent,
          height: 120,
          compact: true
        )
      }

      if let evalSummary = run.evalSummary, !evalSummary.isEmpty {
        Text(evalSummary)
          .font(.caption2.monospacedDigit())
          .foregroundStyle(.secondary)
          .padding(.horizontal, 8)
          .padding(.vertical, 5)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(RoundedRectangle(cornerRadius: 6).fill(accent.opacity(0.10)))
          .textSelection(.enabled)
      }

      HStack(spacing: 8) {
        Button {
          loadLog()
        } label: {
          if loadingLog {
            ProgressView().controlSize(.mini)
          } else {
            Label("Open Log", systemImage: "doc.text.magnifyingglass")
          }
        }
        .buttonStyle(.bordered)
        .disabled(!hasLogFile || loadingLog)

        Button {
          BrowserController.shared.showInfra()
          InfraModel.shared.refresh(force: false)
        } label: {
          Label("Open in Infra", systemImage: "server.rack")
        }
        .buttonStyle(.borderedProminent)
      }
      .controlSize(.small)
    }
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.035)))
    .overlay(
      RoundedRectangle(cornerRadius: 8, style: .continuous)
        .strokeBorder(isRunning ? Color.green.opacity(0.4) : Color.primary.opacity(0.08))
    )
    .sheet(
      isPresented: Binding(
        get: { logSheet != nil },
        set: { if !$0 { logSheet = nil } }
      )
    ) {
      if let logSheet {
        TrainingLogSheetView(
          title: run.name,
          log: logSheet,
          loading: loadingLog,
          onRefresh: { loadLog() },
          onClose: { self.logSheet = nil }
        )
      }
    }
  }

  private func loadLog() {
    loadingLog = true
    let runID = run.id
    let logPath = run.logPath
    DispatchQueue.global(qos: .userInitiated).async {
      let response: TrainingLogResponse
      if let tailed = try? BaristaInfraService.shared.tailLog(runID: runID, lines: 200) {
        response = tailed
      } else if let logPath, let raw = try? String(contentsOfFile: logPath, encoding: .utf8) {
        let lines = raw
          .replacingOccurrences(of: "\r\n", with: "\n")
          .components(separatedBy: "\n")
        let trimmed = lines.last == "" ? Array(lines.dropLast()) : lines
        response = TrainingLogResponse(ok: true, runID: runID, logPath: logPath, lines: Array(trimmed.suffix(200)))
      } else {
        response = TrainingLogResponse(ok: false, runID: runID, logPath: logPath ?? "", lines: [])
      }
      Task { @MainActor in
        loadingLog = false
        logSheet = response
      }
    }
  }
}

private struct ROMDetails: View {
  let header: SNESHeader
  let url: URL

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        Label(header.title.isEmpty ? "Untitled ROM" : header.title, systemImage: "gamecontroller")
          .font(.title3.weight(.semibold))
        HStack {
          ForEach(ROMApp.installed, id: \.title) { app in
            Button(app.title) { app.open(url) }
          }
        }
        .controlSize(.small)
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
          row("Mapping", header.mapping + (header.fastROM ? ", FastROM" : ", SlowROM"))
          row("ROM size", (header.romKB.map { "\($0) KB in header, " } ?? "") + Preview.byteCount(header.fileSize) + " file")
          row("SRAM", header.sramKB == 0 ? "None" : "\(header.sramKB) KB")
          row("Region", header.region)
          row("Version", "1.\(header.version)")
          row("Checksum", String(format: "$%04X", header.checksum)
              + (header.complementMatches ? "" : " (its complement doesn't match)"))
          row("Computed", computed)
          if header.copierHeader { row("Copier header", "512 bytes, skipped") }
        }
        .font(.callout)
      }
      .textSelection(.enabled)
      .padding(16)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private var computed: String {
    guard let sum = header.computed else { return "Not computed: the size has no standard mirroring" }
    return String(format: "$%04X", sum) + (sum == header.checksum ? " ✓ matches" : " ✗ differs from the header")
  }

  private func row(_ label: String, _ value: String) -> some View {
    GridRow {
      Text(label).foregroundStyle(.secondary)
      Text(value)
    }
  }
}

/// Takes whatever width it's offered but reports one ideal width for every
/// kind of content; otherwise the split view collapses the pane to its
/// minimum whenever the content changes.
private struct PaneWidth: Layout {
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    CGSize(width: proposal.width ?? 320, height: proposal.height ?? 400)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for subview in subviews {
      subview.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
  }
}

/// Selectable monospaced text; AppKit's text view stays fast on a few
/// hundred kilobytes where a SwiftUI `Text` would not. Supports live
/// font-size changes, line wrapping, and dark/light theme adaptation.
private struct PlainTextView: NSViewRepresentable {
  let text: String
  let spans: [SyntaxSpan]
  /// A contents search's match, 1-based: scrolled to and selected.
  var line: Int?
  var fontSize: CGFloat = 12
  var wrapLines: Bool = false
  var preferredScheme: ColorScheme? = nil

  /// What the view shows, so an update redraws only what changed; a font-size
  /// or wrap toggle updates in place without re-reading or losing selection.
  final class Shown {
    var text = ""
    var spans: [SyntaxSpan] = []
    var line: Int?
    var fontSize: CGFloat = 12
    var wrapLines = false
    var isDark = false
  }

  func makeCoordinator() -> Shown { Shown() }

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSTextView.scrollableTextView()
    scroll.drawsBackground = false
    let isDark = (preferredScheme ?? context.environment.colorScheme) == .dark
    scroll.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
    if let view = scroll.documentView as? NSTextView {
      view.isEditable = false
      view.isSelectable = true
      view.drawsBackground = false
      view.textContainerInset = NSSize(width: 8, height: 8)
      show(in: view, scroll: scroll, isDark: isDark, context.coordinator)
    }
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    let shown = context.coordinator
    let isDark = (preferredScheme ?? context.environment.colorScheme) == .dark
    guard let view = scroll.documentView as? NSTextView,
          shown.text != text || shown.spans != spans || shown.line != line
            || shown.fontSize != fontSize || shown.wrapLines != wrapLines || shown.isDark != isDark
    else { return }
    show(in: view, scroll: scroll, isDark: isDark, shown)
  }

  private func show(in view: NSTextView, scroll: NSScrollView, isDark: Bool, _ shown: Shown) {
    let textChanged = shown.text != text
    let lineChanged = shown.line != line
    let wrapChanged = shown.wrapLines != wrapLines || textChanged
    let styleChanged = textChanged || shown.spans != spans || shown.fontSize != fontSize || shown.isDark != isDark

    (shown.text, shown.spans, shown.line, shown.fontSize, shown.wrapLines, shown.isDark) =
      (text, spans, line, fontSize, wrapLines, isDark)

    let appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
    scroll.appearance = appearance
    view.appearance = appearance

    if wrapChanged {
      applyWrapping(to: view, in: scroll)
    }

    if textChanged {
      view.string = text
    }

    if styleChanged {
      applyStyling(to: view, isDark: isDark)
    }

    if textChanged || lineChanged {
      guard let line, let range = Preview.range(ofLine: line, in: text) else {
        if textChanged { view.scrollToBeginningOfDocument(nil) }
        return
      }
      view.setSelectedRange(range)
      // The view has no window or layout yet when it was just made.
      DispatchQueue.main.async {
        view.scrollRangeToVisible(range)
        view.showFindIndicator(for: range)
      }
    }
  }

  private func applyWrapping(to view: NSTextView, in scroll: NSScrollView) {
    view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
    if wrapLines {
      scroll.hasHorizontalScroller = false
      view.isHorizontallyResizable = false
      view.autoresizingMask = [.width]
      let targetWidth = scroll.contentSize.width > 0 ? scroll.contentSize.width : 320
      view.frame.size.width = targetWidth
      view.textContainer?.widthTracksTextView = true
      view.textContainer?.containerSize = NSSize(width: targetWidth, height: .greatestFiniteMagnitude)
    } else {
      scroll.hasHorizontalScroller = true
      view.isHorizontallyResizable = true
      view.autoresizingMask = []
      view.textContainer?.widthTracksTextView = false
      view.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                                 height: .greatestFiniteMagnitude)
    }
    if let container = view.textContainer {
      view.layoutManager?.ensureLayout(for: container)
    }
  }

  private func applyStyling(to view: NSTextView, isDark: Bool) {
    let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
    let baseColor = Self.baseColor(dark: isDark)
    view.font = font
    view.textColor = baseColor
    guard let storage = view.textStorage, storage.length > 0 else { return }
    let fullRange = NSRange(location: 0, length: storage.length)
    storage.beginEditing()
    storage.addAttribute(.font, value: font, range: fullRange)
    storage.addAttribute(.foregroundColor, value: baseColor, range: fullRange)
    for span in spans where NSMaxRange(span.range) <= storage.length {
      storage.addAttribute(.foregroundColor, value: Self.color(span.token, dark: isDark), range: span.range)
    }
    storage.endEditing()
  }

  private static func baseColor(dark: Bool) -> NSColor {
    dark
      ? NSColor(srgbRed: 0.90, green: 0.92, blue: 0.96, alpha: 1.0)
      : NSColor(srgbRed: 0.13, green: 0.15, blue: 0.19, alpha: 1.0)
  }

  private static func color(_ token: SyntaxToken, dark: Bool) -> NSColor {
    switch (token, dark) {
    case (.comment, true): return NSColor(srgbRed: 0.56, green: 0.60, blue: 0.68, alpha: 1.0)
    case (.comment, false): return NSColor(srgbRed: 0.42, green: 0.46, blue: 0.53, alpha: 1.0)
    case (.string, true): return NSColor(srgbRed: 0.62, green: 0.84, blue: 0.56, alpha: 1.0)
    case (.string, false): return NSColor(srgbRed: 0.13, green: 0.52, blue: 0.24, alpha: 1.0)
    case (.number, true): return NSColor(srgbRed: 0.96, green: 0.71, blue: 0.45, alpha: 1.0)
    case (.number, false): return NSColor(srgbRed: 0.76, green: 0.36, blue: 0.06, alpha: 1.0)
    case (.keyword, true): return NSColor(srgbRed: 0.94, green: 0.55, blue: 0.72, alpha: 1.0)
    case (.keyword, false): return NSColor(srgbRed: 0.69, green: 0.14, blue: 0.45, alpha: 1.0)
    case (.label, true): return NSColor(srgbRed: 0.52, green: 0.82, blue: 0.86, alpha: 1.0)
    case (.label, false): return NSColor(srgbRed: 0.08, green: 0.46, blue: 0.56, alpha: 1.0)
    }
  }
}