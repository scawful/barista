import AVKit
import BaristaCore
import PDFKit
import SwiftUI

enum FileViewerKind: Equatable {
  case markdown
  case org
  case code(language: String)
  case diff
  case json
  case jsonl
  case csv(delimiter: Character)
  case image
  case video
  case audio
  case pdf
  case text
  case quickLook

  static func detect(path: String) -> FileViewerKind {
    let url = URL(fileURLWithPath: path)
    let fileName = url.lastPathComponent.lowercased()
    let ext = url.pathExtension.lowercased()

    switch fileName {
    case "makefile", "gnumakefile", "dockerfile", "brewfile", "justfile", "cmakelists.txt",
         ".zshrc", ".zshenv", ".zprofile", ".bashrc", ".bash_profile", ".profile",
         "yabairc", ".yabairc", "skhdrc", ".skhdrc", ".gitignore", ".gitattributes",
         ".env", ".envrc", "podfile", "gemfile":
      return .code(language: fileName)
    default:
      break
    }

    switch ext {
    case "md", "markdown", "mdx":
      return .markdown
    case "org":
      return .org
    case "diff", "patch":
      return .diff
    case "json":
      return .json
    case "jsonl", "ndjson":
      return .jsonl
    case "csv":
      return .csv(delimiter: ",")
    case "tsv":
      return .csv(delimiter: "\t")
    case "png", "jpg", "jpeg", "gif", "webp", "heic", "bmp", "tiff", "tif":
      return .image
    case "mp4", "mov", "m4v":
      return .video
    case "mp3", "m4a", "wav", "aac", "flac":
      return .audio
    case "pdf":
      return .pdf
    case "txt", "log", "ini", "cfg", "rtf":
      return .text
    default:
      if BaristaSyntax.of(extension: ext) != nil {
        return .code(language: ext)
      }
      return .quickLook
    }
  }

  var label: String {
    switch self {
    case .markdown: return "Markdown"
    case .org: return "Org"
    case .code(let lang): return lang.isEmpty ? "Code" : lang.uppercased()
    case .diff: return "Diff"
    case .json: return "JSON"
    case .jsonl: return "JSONL"
    case .csv(let d): return d == "\t" ? "TSV" : "CSV"
    case .image: return "Image"
    case .video: return "Video"
    case .audio: return "Audio"
    case .pdf: return "PDF"
    case .text: return "Text"
    case .quickLook: return "File"
    }
  }

  var accentColor: Color {
    switch self {
    case .markdown: return .blue
    case .org: return .teal
    case .code: return .indigo
    case .diff: return .orange
    case .json, .jsonl: return .purple
    case .csv: return .green
    case .image: return .pink
    case .video: return .red
    case .audio: return .mint
    case .pdf: return .red
    case .text, .quickLook: return .secondary
    }
  }

  var symbolName: String {
    switch self {
    case .markdown, .text: return "doc.text"
    case .org: return "list.bullet.rectangle"
    case .code: return "curlybraces"
    case .diff: return "doc.text.magnifyingglass"
    case .json, .jsonl: return "curlybraces.square"
    case .csv: return "tablecells"
    case .image: return "photo"
    case .video: return "film"
    case .audio: return "waveform"
    case .pdf: return "doc.richtext"
    case .quickLook: return "doc"
    }
  }

  var isTextBased: Bool {
    switch self {
    case .markdown, .org, .code, .diff, .json, .jsonl, .csv, .text:
      return true
    case .image, .video, .audio, .pdf, .quickLook:
      return false
    }
  }
}

private enum ViewerFontConfig {
  static let markdownKey = "barista.viewer.markdownFontSize"
  static let markdownDefault: Double = 15.0
  static let markdownRange: ClosedRange<Double> = 11.0...26.0

  static let codeKey = "barista.viewer.codeFontSize"
  static let codeDefault: Double = 12.5
  static let codeRange: ClosedRange<Double> = 9.0...24.0

  static func clamp(_ value: Double, to range: ClosedRange<Double>) -> Double {
    min(range.upperBound, max(range.lowerBound, value))
  }

  static func formatPoints(_ value: Double) -> String {
    let rounded = (value * 2).rounded() / 2
    if rounded.truncatingRemainder(dividingBy: 1) == 0 {
      return "\(Int(rounded))pt"
    }
    return String(format: "%.1fpt", rounded)
  }
}

private struct ViewerFontStepperPill: View {
  @Binding var fontSize: Double
  let range: ClosedRange<Double>

  var body: some View {
    HStack(spacing: 4) {
      Button {
        fontSize = ViewerFontConfig.clamp(fontSize - 1.0, to: range)
      } label: {
        Text("A-")
          .font(.caption2.weight(.semibold))
          .padding(.horizontal, 6)
          .padding(.vertical, 3)
      }
      .disabled(fontSize <= range.lowerBound)

      Text(ViewerFontConfig.formatPoints(fontSize))
        .font(.caption2.monospacedDigit().weight(.medium))
        .foregroundStyle(.secondary)
        .frame(minWidth: 32)

      Button {
        fontSize = ViewerFontConfig.clamp(fontSize + 1.0, to: range)
      } label: {
        Text("A+")
          .font(.caption2.weight(.semibold))
          .padding(.horizontal, 6)
          .padding(.vertical, 3)
      }
      .disabled(fontSize >= range.upperBound)
    }
    .buttonStyle(.plain)
    .padding(.horizontal, 4)
    .padding(.vertical, 2)
    .background(Color(.tertiarySystemFill))
    .clipShape(Capsule())
  }
}

struct RemoteFileViewerSheet: View {
  @EnvironmentObject private var store: BaristaAppState
  @Environment(\.dismiss) private var dismiss
  let request: BaristaAppState.FileViewerRequest

  @AppStorage(ViewerFontConfig.markdownKey) private var markdownFontSize: Double = ViewerFontConfig.markdownDefault
  @AppStorage(ViewerFontConfig.codeKey) private var codeFontSize: Double = ViewerFontConfig.codeDefault

  @State private var currentPath: String
  @State private var localURL: URL?
  @State private var loading = true
  @State private var loadError: String?
  @State private var loadedText: String?
  @State private var truncated = false
  @State private var fileSize: Int64 = 0
  @State private var quickLookTarget: URL?
  @State private var tempDirs: [URL] = []

  init(request: BaristaAppState.FileViewerRequest) {
    self.request = request
    _currentPath = State(initialValue: request.path)
  }

  private var viewerKind: FileViewerKind {
    FileViewerKind.detect(path: currentPath)
  }

  private var usesMarkdownFontSize: Bool {
    viewerKind == .markdown || viewerKind == .org
  }

  private var activeFontRange: ClosedRange<Double> {
    usesMarkdownFontSize ? ViewerFontConfig.markdownRange : ViewerFontConfig.codeRange
  }

  private var activeFontDefault: Double {
    usesMarkdownFontSize ? ViewerFontConfig.markdownDefault : ViewerFontConfig.codeDefault
  }

  private var activeFontSize: Double {
    get {
      ViewerFontConfig.clamp(
        usesMarkdownFontSize ? markdownFontSize : codeFontSize,
        to: activeFontRange
      )
    }
    nonmutating set {
      let clamped = ViewerFontConfig.clamp(newValue, to: activeFontRange)
      if usesMarkdownFontSize {
        markdownFontSize = clamped
      } else {
        codeFontSize = clamped
      }
    }
  }

  private var fileName: String {
    URL(fileURLWithPath: currentPath).lastPathComponent
  }

  private var parentDirectoryPath: String {
    let parent = URL(fileURLWithPath: currentPath).deletingLastPathComponent().path
    return parent.isEmpty || parent == "/" ? currentPath : parent
  }

  private var siblingIndex: Int? {
    guard request.siblingPaths.count > 1 else { return nil }
    return request.siblingPaths.firstIndex(of: currentPath)
  }

  var body: some View {
    NavigationStack {
      Group {
        if loading {
          VStack(spacing: 14) {
            ProgressView()
              .controlSize(.large)
            Text("Fetching \(fileName)…")
              .font(.subheadline)
              .foregroundStyle(.secondary)
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(Color(.systemGroupedBackground))
        } else if let loadError {
          ContentUnavailableView {
            Label("Could Not Load File", systemImage: "exclamationmark.triangle")
          } description: {
            Text(loadError)
          } actions: {
            Button("Retry") { Task { await loadCurrentFile() } }
              .buttonStyle(.borderedProminent)
          }
        } else if let localURL {
          VStack(spacing: 0) {
            fileHeaderBar
            Divider()
            viewerContent(localURL: localURL)
          }
        }
      }
      .navigationTitle(fileName)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Done") { dismiss() }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
          if let idx = siblingIndex {
            Button {
              if idx > 0 { currentPath = request.siblingPaths[idx - 1] }
            } label: {
              Image(systemName: "chevron.left")
            }
            .disabled(idx == 0)

            Button {
              if idx + 1 < request.siblingPaths.count { currentPath = request.siblingPaths[idx + 1] }
            } label: {
              Image(systemName: "chevron.right")
            }
            .disabled(idx + 1 >= request.siblingPaths.count)
          }

          if let localURL, siblingIndex == nil {
            ShareLink(item: localURL) {
              Image(systemName: "square.and.arrow.up")
            }
            .accessibilityLabel("Share")
          }

          Button {
            chatAboutFile()
          } label: {
            Image(systemName: "bubble.left.and.bubble.right")
          }
          .accessibilityLabel("Chat about File")

          if viewerKind.isTextBased {
            textSizeMenu
          }

          Menu {
            if let localURL {
              Button {
                quickLookTarget = localURL
              } label: {
                Label("Open in Quick Look", systemImage: "eye")
              }

              ShareLink(item: localURL) {
                Label("Share", systemImage: "square.and.arrow.up")
              }

              Divider()
            }

            Button {
              chatAboutFile()
            } label: {
              Label("Chat about File", systemImage: "bubble.left.and.bubble.right")
            }

            Button {
              sendToAgent()
            } label: {
              Label("Send to Agent", systemImage: "paperplane")
            }

            Button {
              showOnMac()
            } label: {
              Label("Show on Mac", systemImage: "macwindow")
            }

            Divider()

            Button {
              Task { await loadCurrentFile() }
            } label: {
              Label("Reload File", systemImage: "arrow.clockwise")
            }
          } label: {
            Image(systemName: "ellipsis.circle")
          }
          .accessibilityLabel("File Actions")
        }
      }
      .task(id: currentPath) {
        await loadCurrentFile()
      }
      .onDisappear {
        for dir in tempDirs {
          try? FileManager.default.removeItem(at: dir)
        }
        tempDirs.removeAll()
      }
      .sheet(item: Binding(
        get: { quickLookTarget.map(IdentifiableURL.init(url:)) },
        set: { if $0 == nil { quickLookTarget = nil } }
      )) { wrapped in
        QuickLookSheet(url: wrapped.url)
      }
    }
  }

  private var fileHeaderBar: some View {
    HStack(alignment: .center, spacing: BaristaTheme.Spacing.md) {
      VStack(alignment: .leading, spacing: 2) {
        Text(fileName)
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(.primary)
          .lineLimit(1)
        Text(BaristaTheme.prettyPath(parentDirectoryPath))
          .font(.caption2.monospaced())
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
      }

      Spacer(minLength: BaristaTheme.Spacing.sm)

      HStack(spacing: BaristaTheme.Spacing.xs) {
        BaristaPill(
          text: viewerKind.label,
          icon: viewerKind.symbolName,
          tint: viewerKind.accentColor
        )
        if fileSize > 0 {
          BaristaPill(
            text: BaristaFormat.byteCount(fileSize),
            tint: .secondary
          )
        }
        if let idx = siblingIndex {
          BaristaPill(
            text: "\(idx + 1)/\(request.siblingPaths.count)",
            tint: .secondary
          )
        }
      }
      .layoutPriority(1)
    }
    .padding(.horizontal, BaristaTheme.Spacing.lg)
    .padding(.vertical, BaristaTheme.Spacing.sm)
    .background(Color(.secondarySystemGroupedBackground))
  }

  private var textSizeMenu: some View {
    let current = activeFontSize
    let range = activeFontRange
    let defaultVal = activeFontDefault
    let scopeTitle = usesMarkdownFontSize ? "Markdown Text Size" : "Code Text Size"

    return Menu {
      Section("\(scopeTitle) · \(ViewerFontConfig.formatPoints(current))") {
        ControlGroup {
          Button {
            activeFontSize -= 1.0
          } label: {
            Label("A-", systemImage: "textformat.size.smaller")
          }
          .disabled(current <= range.lowerBound)
          .menuActionDismissBehavior(.disabled)

          Button {
            activeFontSize += 1.0
          } label: {
            Label("A+", systemImage: "textformat.size.larger")
          }
          .disabled(current >= range.upperBound)
          .menuActionDismissBehavior(.disabled)
        }

        Button {
          activeFontSize = defaultVal
        } label: {
          Label("Reset to Default (\(ViewerFontConfig.formatPoints(defaultVal)))", systemImage: "arrow.counterclockwise")
        }
        .disabled(abs(current - defaultVal) < 0.01)
      }
    } label: {
      Image(systemName: "textformat.size")
    }
    .accessibilityLabel("Text Size")
  }

  private func chatAboutFile() {
    let targetPath = currentPath
    let projDir = URL(fileURLWithPath: targetPath).deletingLastPathComponent().path
    dismiss()
    store.openChat(project: projDir, attachedFile: targetPath)
  }

  private func sendToAgent() {
    let targetPath = currentPath
    let dir = URL(fileURLWithPath: targetPath).deletingLastPathComponent().path
    dismiss()
    store.openDispatch(cwd: dir, files: [targetPath])
  }

  private func showOnMac() {
    Task {
      do {
        try await store.client.showOnMac(path: currentPath, note: "Opened in Barista iOS", from: "Barista iOS")
        store.statusMessage = ("Added to Shown to You on Mac", false)
      } catch {
        store.statusMessage = (error.localizedDescription, true)
      }
    }
  }

  @ViewBuilder
  private func viewerContent(localURL: URL) -> some View {
    switch viewerKind {
    case .markdown:
      NativeMarkdownViewer(
        text: loadedText ?? "",
        truncated: truncated,
        onOpenQuickLook: { quickLookTarget = localURL }
      )
    case .org:
      NativeOrgViewer(
        text: loadedText ?? "",
        truncated: truncated,
        onOpenQuickLook: { quickLookTarget = localURL }
      )
    case .code(let lang):
      NativeCodeViewer(
        text: loadedText ?? "",
        syntax: BaristaSyntax.of(fileName: currentPath) ?? BaristaSyntax.of(extension: lang),
        languageLabel: lang,
        isDiff: false,
        truncated: truncated,
        onOpenQuickLook: { quickLookTarget = localURL }
      )
    case .diff:
      NativeCodeViewer(
        text: loadedText ?? "",
        syntax: nil,
        languageLabel: "DIFF",
        isDiff: true,
        truncated: truncated,
        onOpenQuickLook: { quickLookTarget = localURL }
      )
    case .text:
      NativeCodeViewer(
        text: loadedText ?? "",
        syntax: nil,
        languageLabel: "TEXT",
        isDiff: false,
        truncated: truncated,
        onOpenQuickLook: { quickLookTarget = localURL }
      )
    case .json:
      NativeJSONViewer(
        text: loadedText ?? "",
        isJSONL: false,
        truncated: truncated,
        onOpenQuickLook: { quickLookTarget = localURL }
      )
    case .jsonl:
      NativeJSONViewer(
        text: loadedText ?? "",
        isJSONL: true,
        truncated: truncated,
        onOpenQuickLook: { quickLookTarget = localURL }
      )
    case .csv(let delimiter):
      NativeCSVViewer(
        text: loadedText ?? "",
        delimiter: delimiter,
        truncated: truncated,
        onOpenQuickLook: { quickLookTarget = localURL }
      )
    case .image:
      NativeImageViewer(
        url: localURL,
        fileSize: fileSize,
        siblings: request.siblingPaths,
        currentPath: $currentPath
      )
    case .video:
      NativeMediaViewer(url: localURL, isVideo: true, fileName: localURL.lastPathComponent)
    case .audio:
      NativeMediaViewer(url: localURL, isVideo: false, fileName: localURL.lastPathComponent)
    case .pdf:
      NativePDFViewer(url: localURL)
    case .quickLook:
      QuickLookRepresentable(url: localURL)
        .ignoresSafeArea(edges: .bottom)
    }
  }

  private func loadCurrentFile() async {
    loading = true
    loadError = nil
    loadedText = nil
    truncated = false

    let targetPath = currentPath
    let kind = FileViewerKind.detect(path: targetPath)
    do {
      let downloaded = try await store.client.downloadToTemp(remotePath: targetPath)
      tempDirs.append(downloaded.deletingLastPathComponent())
      localURL = downloaded

      let attrs = try? FileManager.default.attributesOfItem(atPath: downloaded.path)
      fileSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0

      if kind.isTextBased {
        let result = await Task.detached(priority: .userInitiated) {
          Self.readBoundedText(from: downloaded, maxBytes: 524_288)
        }.value
        loadedText = result.text
        truncated = result.truncated
      }
      loading = false
    } catch {
      loadError = error.localizedDescription
      loading = false
    }
  }

  private static func readBoundedText(from url: URL, maxBytes: Int) -> (text: String, truncated: Bool) {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return ("", false) }
    defer { try? handle.close() }
    let data = handle.readData(ofLength: maxBytes + 1)
    let isTruncated = data.count > maxBytes
    let clipped = isTruncated ? data.prefix(maxBytes) : data[...]
    let text = String(data: Data(clipped), encoding: .utf8)
      ?? String(decoding: clipped, as: UTF8.self)
    return (text, isTruncated)
  }
}

// MARK: - Markdown Viewer

private struct NativeMarkdownViewer: View {
  let text: String
  let truncated: Bool
  let onOpenQuickLook: () -> Void

  @AppStorage(ViewerFontConfig.markdownKey) private var markdownFontSize: Double = ViewerFontConfig.markdownDefault
  @State private var showRaw = false
  @State private var showFind = false
  @State private var findQuery = ""
  @State private var showOutline = false
  @State private var frontmatterExpanded = false
  @State private var pendingScrollIndex: Int?

  private var fontSize: CGFloat {
    CGFloat(ViewerFontConfig.clamp(markdownFontSize, to: ViewerFontConfig.markdownRange))
  }

  private var blocks: [BaristaMarkdownBlock] {
    BaristaMarkdown.parse(text)
  }

  private var headings: [(index: Int, level: Int, text: String)] {
    BaristaMarkdown.headings(in: blocks)
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        Picker("Mode", selection: $showRaw) {
          Text("Rendered").tag(false)
          Text("Raw").tag(true)
        }
        .pickerStyle(.segmented)
        .frame(maxWidth: 180)

        Spacer()

        if !headings.isEmpty && !showRaw {
          Button {
            showOutline = true
          } label: {
            Label("Outline", systemImage: "list.bullet.indent")
              .font(.caption.weight(.semibold))
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
        }

        Button {
          withAnimation(.easeInOut(duration: 0.15)) {
            showFind.toggle()
            if !showFind { findQuery = "" }
          }
        } label: {
          Image(systemName: showFind ? "magnifyingglass.circle.fill" : "magnifyingglass")
        }

        ViewerFontStepperPill(fontSize: $markdownFontSize, range: ViewerFontConfig.markdownRange)
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 8)
      .background(Color(.secondarySystemGroupedBackground))

      if showFind && !showRaw {
        FindFilterBar(query: $findQuery, matchCount: matchingBlockIndices.count)
      }

      if truncated {
        TruncationBanner(onOpenQuickLook: onOpenQuickLook)
      }

      Divider()

      if showRaw {
        NativeCodeViewer(
          text: text,
          syntax: BaristaSyntax.of(extension: "md"),
          languageLabel: "MARKDOWN",
          isDiff: false,
          truncated: false,
          onOpenQuickLook: onOpenQuickLook
        )
      } else {
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
              ForEach(Array(blocks.enumerated()), id: \.offset) { idx, block in
                let matchesSearch = !findQuery.isEmpty && matchingBlockIndices.contains(idx)
                markdownBlockView(block)
                  .id("md-\(idx)")
                  .padding(matchesSearch ? 8 : 0)
                  .background(matchesSearch ? Color.yellow.opacity(0.18) : Color.clear)
                  .clipShape(RoundedRectangle(cornerRadius: 8))
              }
            }
            .padding(BaristaTheme.Spacing.lg)
          }
          .scrollDismissesKeyboard(.interactively)
          .onChange(of: pendingScrollIndex) { _, target in
            guard let target else { return }
            withAnimation(.easeInOut(duration: 0.25)) {
              proxy.scrollTo("md-\(target)", anchor: .top)
            }
            pendingScrollIndex = nil
          }
        }
      }
    }
    .sheet(isPresented: $showOutline) {
      NavigationStack {
        List(headings, id: \.index) { item in
          Button {
            showOutline = false
            pendingScrollIndex = item.index
          } label: {
            HStack(spacing: 8) {
              Text("H\(item.level)")
                .font(.caption2.monospaced().bold())
                .foregroundStyle(.secondary)
                .frame(width: 24)
              Text(item.text)
                .font(item.level <= 2 ? .body.weight(.semibold) : .subheadline)
                .padding(.leading, CGFloat(max(0, item.level - 1) * 10))
            }
          }
        }
        .navigationTitle("Outline (\(headings.count))")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .confirmationAction) {
            Button("Close") { showOutline = false }
          }
        }
      }
      .presentationDetents([.medium, .large])
    }
  }

  private var matchingBlockIndices: Set<Int> {
    let q = findQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !q.isEmpty else { return [] }
    var hits = Set<Int>()
    for (idx, block) in blocks.enumerated() {
      if blockSearchText(block).lowercased().contains(q) {
        hits.insert(idx)
      }
    }
    return hits
  }

  private func blockSearchText(_ block: BaristaMarkdownBlock) -> String {
    switch block {
    case .frontmatter(_, let raw): return raw
    case .heading(_, let t): return t
    case .paragraph(let t): return t
    case .list(let items): return items.map(\.text).joined(separator: " ")
    case .code(let l, let t): return "\(l) \(t)"
    case .quote(let inner): return inner.map(blockSearchText).joined(separator: " ")
    case .table(let h, _, let rows): return (h + rows.flatMap { $0 }).joined(separator: " ")
    case .image(let alt, let src): return "\(alt) \(src)"
    case .rule: return ""
    }
  }

  @ViewBuilder
  private func markdownBlockView(_ block: BaristaMarkdownBlock) -> some View {
    switch block {
    case .frontmatter(let pairs, let raw):
      DisclosureGroup(isExpanded: $frontmatterExpanded) {
        if pairs.isEmpty {
          Text(raw)
            .font(.caption.monospaced())
            .textSelection(.enabled)
        } else {
          VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(pairs.enumerated()), id: \.offset) { _, pair in
              HStack(alignment: .top, spacing: 8) {
                Text(pair.key)
                  .font(.caption.monospaced().bold())
                  .foregroundStyle(.secondary)
                Text(pair.value)
                  .font(.caption.monospaced())
                  .textSelection(.enabled)
              }
            }
          }
          .padding(.top, 4)
        }
      } label: {
        Label("Frontmatter (\(pairs.count) fields)", systemImage: "doc.badge.gearshape")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
      }
      .padding(10)
      .background(Color(.secondarySystemGroupedBackground))
      .clipShape(RoundedRectangle(cornerRadius: 10))

    case .heading(let level, let title):
      VStack(alignment: .leading, spacing: 4) {
        let size: CGFloat = switch level {
        case 1: (fontSize * 1.60).rounded()
        case 2: (fontSize * 1.33).rounded()
        case 3: (fontSize * 1.15).rounded()
        default: fontSize
        }
        Text(inlineMarkdown(title))
          .font(.system(size: size, weight: level <= 2 ? .bold : .semibold))
          .textSelection(.enabled)
        if level <= 2 {
          Divider()
        }
      }
      .padding(.top, level <= 2 ? 6 : 2)

    case .paragraph(let bodyText):
      Text(inlineMarkdown(bodyText))
        .font(.system(size: fontSize))
        .lineSpacing(3)
        .textSelection(.enabled)

    case .list(let items):
      VStack(alignment: .leading, spacing: 6) {
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
          HStack(alignment: .firstTextBaseline, spacing: 8) {
            if item.depth > 0 {
              Spacer().frame(width: CGFloat(min(item.depth, 5) * 14))
            }
            if let checked = item.checked {
              Image(systemName: checked ? "checkmark.square.fill" : "square")
                .foregroundStyle(checked ? .green : .secondary)
            } else if let num = item.number {
              Text("\(num).")
                .font(.system(size: fontSize, weight: .semibold).monospacedDigit())
                .foregroundStyle(.secondary)
            } else {
              Text("•")
                .font(.system(size: fontSize, weight: .bold))
                .foregroundStyle(.secondary)
            }
            Text(inlineMarkdown(item.text))
              .font(.system(size: fontSize))
              .textSelection(.enabled)
          }
        }
      }

    case .code(let lang, let code):
      CodeBlockCard(language: lang, code: code, fontSize: max(10, fontSize - 2))

    case .quote(let inner):
      HStack(alignment: .top, spacing: 10) {
        RoundedRectangle(cornerRadius: 2)
          .fill(Color.accentColor.opacity(0.6))
          .frame(width: 3.5)
        VStack(alignment: .leading, spacing: 8) {
          ForEach(Array(inner.enumerated()), id: \.offset) { _, nested in
            AnyView(markdownBlockView(nested))
          }
        }
      }
      .padding(10)
      .background(Color(.secondarySystemGroupedBackground))
      .clipShape(RoundedRectangle(cornerRadius: 10))

    case .table(let header, let alignments, let rows):
      ScrollView(.horizontal, showsIndicators: true) {
        VStack(alignment: .leading, spacing: 0) {
          HStack(spacing: 14) {
            ForEach(Array(header.enumerated()), id: \.offset) { col, cell in
              Text(inlineMarkdown(cell))
                .font(.system(size: max(10, fontSize - 2), weight: .bold))
                .frame(minWidth: 90, alignment: frameAlignment(col < alignments.count ? alignments[col] : .leading))
            }
          }
          .padding(10)
          .background(Color(.tertiarySystemFill))

          ForEach(Array(rows.enumerated()), id: \.offset) { rIdx, row in
            Divider()
            HStack(spacing: 14) {
              ForEach(Array(row.enumerated()), id: \.offset) { col, cell in
                Text(inlineMarkdown(cell))
                  .font(.system(size: max(10, fontSize - 2)))
                  .frame(minWidth: 90, alignment: frameAlignment(col < alignments.count ? alignments[col] : .leading))
              }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(rIdx % 2 == 1 ? Color(.secondarySystemGroupedBackground).opacity(0.5) : Color.clear)
          }
        }
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10))
      }

    case .image(let alt, let source):
      HStack(spacing: 8) {
        Image(systemName: "photo")
          .foregroundStyle(.secondary)
        VStack(alignment: .leading, spacing: 2) {
          if !alt.isEmpty { Text(alt).font(.subheadline.weight(.medium)) }
          Text(source).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(2)
        }
      }
      .padding(10)
      .background(Color(.secondarySystemGroupedBackground))
      .clipShape(RoundedRectangle(cornerRadius: 8))

    case .rule:
      Divider()
        .padding(.vertical, 4)
    }
  }

  private func inlineMarkdown(_ text: String) -> AttributedString {
    let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
  }

  private func frameAlignment(_ align: BaristaMarkdownAlignment) -> Alignment {
    switch align {
    case .leading: return .leading
    case .center: return .center
    case .trailing: return .trailing
    }
  }
}

// MARK: - Org Mode Viewer

private enum OrgNode: Identifiable {
  case meta(id: Int, key: String, value: String)
  case heading(id: Int, level: Int, todo: String?, title: String, tags: [String])
  case srcBlock(id: Int, language: String, code: String)
  case checklist(id: Int, checked: Bool, text: String)
  case line(id: Int, text: String)

  var id: Int {
    switch self {
    case .meta(let id, _, _), .heading(let id, _, _, _, _),
         .srcBlock(let id, _, _), .checklist(let id, _, _), .line(let id, _):
      return id
    }
  }
}

private struct NativeOrgViewer: View {
  let text: String
  let truncated: Bool
  let onOpenQuickLook: () -> Void

  @AppStorage(ViewerFontConfig.markdownKey) private var markdownFontSize: Double = ViewerFontConfig.markdownDefault
  @State private var showRaw = false
  @State private var showFind = false
  @State private var findQuery = ""

  private var fontSize: CGFloat {
    CGFloat(ViewerFontConfig.clamp(markdownFontSize, to: ViewerFontConfig.markdownRange))
  }

  private var nodes: [OrgNode] {
    Self.parseOrg(text)
  }

  private var visibleNodes: [OrgNode] {
    let q = findQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !q.isEmpty else { return nodes }
    return nodes.filter { nodeText($0).lowercased().contains(q) }
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        Picker("Mode", selection: $showRaw) {
          Text("Rendered").tag(false)
          Text("Raw").tag(true)
        }
        .pickerStyle(.segmented)
        .frame(maxWidth: 180)
        Spacer()
        Button {
          withAnimation { showFind.toggle(); if !showFind { findQuery = "" } }
        } label: {
          Image(systemName: showFind ? "magnifyingglass.circle.fill" : "magnifyingglass")
        }
        ViewerFontStepperPill(fontSize: $markdownFontSize, range: ViewerFontConfig.markdownRange)
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 8)
      .background(Color(.secondarySystemGroupedBackground))

      if showFind && !showRaw {
        FindFilterBar(query: $findQuery, matchCount: visibleNodes.count)
      }
      if truncated {
        TruncationBanner(onOpenQuickLook: onOpenQuickLook)
      }
      Divider()

      if showRaw {
        NativeCodeViewer(
          text: text,
          syntax: nil,
          languageLabel: "ORG",
          isDiff: false,
          truncated: false,
          onOpenQuickLook: onOpenQuickLook
        )
      } else {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(visibleNodes) { node in
              orgNodeView(node)
            }
          }
          .padding(BaristaTheme.Spacing.lg)
        }
        .scrollDismissesKeyboard(.interactively)
      }
    }
  }

  @ViewBuilder
  private func orgNodeView(_ node: OrgNode) -> some View {
    switch node {
    case .meta(_, let key, let value):
      HStack(spacing: 8) {
        Text(key)
          .font(.caption2.monospaced().bold())
          .foregroundStyle(.teal)
        Text(value)
          .font(.subheadline.weight(.medium))
          .textSelection(.enabled)
        Spacer()
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 6)
      .background(Color(.secondarySystemGroupedBackground))
      .clipShape(RoundedRectangle(cornerRadius: 8))

    case .heading(_, let level, let todo, let title, let tags):
      let palette: [Color] = [.teal, .blue, .indigo, .orange, .purple]
      let tint = palette[(level - 1) % palette.count]
      VStack(alignment: .leading, spacing: 4) {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          Text(String(repeating: "*", count: min(level, 6)))
            .font(.system(size: fontSize, weight: .bold, design: .monospaced))
            .foregroundStyle(tint)
          if let todo {
            Text(todo)
              .font(.caption2.bold())
              .padding(.horizontal, 6)
              .padding(.vertical, 2)
              .background(todoColor(todo).opacity(0.18))
              .foregroundStyle(todoColor(todo))
              .clipShape(Capsule())
          }
          let headingSize: CGFloat = switch level {
          case 1: (fontSize * 1.35).rounded()
          case 2: (fontSize * 1.15).rounded()
          default: fontSize
          }
          Text(title)
            .font(.system(size: headingSize, weight: .bold))
            .textSelection(.enabled)
          Spacer()
        }
        if !tags.isEmpty {
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
              ForEach(tags, id: \.self) { tag in
                Text(":\(tag):")
                  .font(.caption2.monospaced())
                  .padding(.horizontal, 6)
                  .padding(.vertical, 2)
                  .background(Color(.tertiarySystemFill))
                  .clipShape(Capsule())
              }
            }
          }
        }
      }
      .padding(.top, level <= 2 ? 6 : 2)

    case .srcBlock(_, let lang, let code):
      CodeBlockCard(language: lang, code: code, fontSize: max(10, fontSize - 2))

    case .checklist(_, let checked, let body):
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Image(systemName: checked ? "checkmark.square.fill" : "square")
          .foregroundStyle(checked ? .green : .secondary)
        Text(body)
          .font(.system(size: fontSize))
          .textSelection(.enabled)
      }

    case .line(_, let body):
      Text(body)
        .font(.system(size: fontSize))
        .lineSpacing(2)
        .textSelection(.enabled)
    }
  }

  private func todoColor(_ word: String) -> Color {
    switch word.uppercased() {
    case "DONE", "COMPLETED": return .green
    case "CANCELLED", "CANCELED": return .secondary
    case "WAITING", "BLOCKED": return .orange
    case "IN-PROGRESS", "NEXT": return .blue
    default: return .red
    }
  }

  private func nodeText(_ node: OrgNode) -> String {
    switch node {
    case .meta(_, let k, let v): return "\(k) \(v)"
    case .heading(_, _, let todo, let title, let tags): return "\(todo ?? "") \(title) \(tags.joined(separator: " "))"
    case .srcBlock(_, let l, let c): return "\(l) \(c)"
    case .checklist(_, _, let t): return t
    case .line(_, let t): return t
    }
  }

  private static func parseOrg(_ source: String) -> [OrgNode] {
    let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
    var result: [OrgNode] = []
    var idx = 0
    var nodeID = 0

    while idx < lines.count {
      let line = lines[idx]
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      let lower = trimmed.lowercased()

      if lower.hasPrefix("#+begin_src") {
        let lang = trimmed.dropFirst("#+begin_src".count).trimmingCharacters(in: .whitespaces)
        var codeLines: [String] = []
        idx += 1
        while idx < lines.count && !lines[idx].trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("#+end_src") {
          codeLines.append(lines[idx])
          idx += 1
        }
        result.append(.srcBlock(id: nodeID, language: lang, code: codeLines.joined(separator: "\n")))
        nodeID += 1
        idx += 1
        continue
      }

      if trimmed.hasPrefix("#+"), let colon = trimmed.firstIndex(of: ":") {
        let key = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 2)..<colon]).uppercased()
        let val = String(trimmed[trimmed.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        result.append(.meta(id: nodeID, key: key, value: val))
        nodeID += 1
        idx += 1
        continue
      }

      let stars = line.prefix { $0 == "*" }.count
      if stars > 0, line.dropFirst(stars).first == " " {
        var rest = String(line.dropFirst(stars + 1)).trimmingCharacters(in: .whitespaces)
        var tags: [String] = []
        if rest.hasSuffix(":"), let range = rest.range(of: #"\s+:([A-Za-z0-9_@:]+):$"#, options: .regularExpression) {
          let tagStr = String(rest[range]).trimmingCharacters(in: .whitespaces)
          tags = tagStr.split(separator: ":").map(String.init).filter { !$0.isEmpty }
          rest.removeSubrange(range)
        }
        let keywords = ["TODO", "IN-PROGRESS", "NEXT", "WAITING", "BLOCKED", "DONE", "CANCELLED"]
        var foundTodo: String?
        for kw in keywords where rest == kw || rest.hasPrefix(kw + " ") {
          foundTodo = kw
          rest = String(rest.dropFirst(kw.count)).trimmingCharacters(in: .whitespaces)
          break
        }
        result.append(.heading(id: nodeID, level: stars, todo: foundTodo, title: rest, tags: tags))
        nodeID += 1
        idx += 1
        continue
      }

      if trimmed.hasPrefix("- [ ] ") || trimmed.hasPrefix("- [X] ") || trimmed.hasPrefix("- [x] ") {
        let checked = trimmed.hasPrefix("- [X] ") || trimmed.hasPrefix("- [x] ")
        let body = String(trimmed.dropFirst(6))
        result.append(.checklist(id: nodeID, checked: checked, text: body))
        nodeID += 1
        idx += 1
        continue
      }

      if !trimmed.isEmpty {
        result.append(.line(id: nodeID, text: line))
        nodeID += 1
      }
      idx += 1
    }
    return result
  }
}

// MARK: - Code, Diff, & Text Viewer

private struct NativeCodeViewer: View {
  let text: String
  let syntax: BaristaSyntax?
  let languageLabel: String
  let isDiff: Bool
  let truncated: Bool
  let onOpenQuickLook: () -> Void

  @AppStorage(ViewerFontConfig.codeKey) private var codeFontSize: Double = ViewerFontConfig.codeDefault
  @State private var wrapLines = true
  @State private var showFind = false
  @State private var findQuery = ""
  @State private var copiedAll = false

  private var fontSize: CGFloat {
    CGFloat(ViewerFontConfig.clamp(codeFontSize, to: ViewerFontConfig.codeRange))
  }

  private var allLines: [String] {
    text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
  }

  private var filteredLines: [(number: Int, text: String)] {
    let q = findQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let indexed = allLines.enumerated().map { (number: $0.offset + 1, text: $0.element) }
    guard !q.isEmpty else { return indexed }
    return indexed.filter { $0.text.lowercased().contains(q) }
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        Text("\(languageLabel.isEmpty ? "CODE" : languageLabel.uppercased()) · \(allLines.count) lines")
          .font(.caption2.monospaced().bold())
          .foregroundStyle(.secondary)
          .lineLimit(1)

        Spacer()

        Button {
          wrapLines.toggle()
        } label: {
          Image(systemName: wrapLines ? "text.alignleft" : "arrow.left.and.right")
        }
        .accessibilityLabel("Toggle line wrap")

        Button {
          withAnimation { showFind.toggle(); if !showFind { findQuery = "" } }
        } label: {
          Image(systemName: showFind ? "magnifyingglass.circle.fill" : "magnifyingglass")
        }

        ViewerFontStepperPill(fontSize: $codeFontSize, range: ViewerFontConfig.codeRange)

        Button {
          UIPasteboard.general.string = text
          copiedAll = true
          Task {
            try? await Task.sleep(nanoseconds: 1_400_000_000)
            copiedAll = false
          }
        } label: {
          Image(systemName: copiedAll ? "checkmark" : "doc.on.doc")
            .foregroundStyle(copiedAll ? .green : .accentColor)
        }
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 8)
      .background(Color(.secondarySystemGroupedBackground))

      if showFind {
        FindFilterBar(query: $findQuery, matchCount: filteredLines.count)
      }
      if truncated {
        TruncationBanner(onOpenQuickLook: onOpenQuickLook)
      }
      Divider()

      Group {
        if wrapLines {
          codeScrollBody
        } else {
          ScrollView(.horizontal, showsIndicators: true) {
            codeScrollBody
              .frame(minWidth: 900, alignment: .leading)
          }
        }
      }
      .background(Color(red: 0.09, green: 0.10, blue: 0.14))
    }
  }

  private var codeScrollBody: some View {
    ScrollView(.vertical, showsIndicators: true) {
      LazyVStack(alignment: .leading, spacing: 0) {
        ForEach(filteredLines, id: \.number) { line in
          HStack(alignment: .top, spacing: 10) {
            Text("\(line.number)")
              .font(.system(size: max(8, fontSize - 2), design: .monospaced).monospacedDigit())
              .foregroundStyle(Color.white.opacity(0.35))
              .frame(width: 40, alignment: .trailing)

            lineTextView(line.text)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          .padding(.horizontal, 10)
          .padding(.vertical, 1.5)
          .background(lineBackground(line.text))
        }
      }
      .padding(.vertical, BaristaTheme.Spacing.sm)
    }
    .scrollDismissesKeyboard(.interactively)
  }

  @ViewBuilder
  private func lineTextView(_ line: String) -> some View {
    if isDiff {
      let color: Color = line.hasPrefix("+") && !line.hasPrefix("+++")
        ? Color(red: 0.55, green: 0.92, blue: 0.62)
        : (line.hasPrefix("-") && !line.hasPrefix("---")
            ? Color(red: 0.98, green: 0.54, blue: 0.56)
            : (line.hasPrefix("@@") ? Color.cyan : Color(red: 0.90, green: 0.92, blue: 0.96)))
      Text(line.isEmpty ? " " : line)
        .font(.system(size: fontSize, design: .monospaced))
        .foregroundStyle(color)
        .textSelection(.enabled)
    } else if line.count <= 2000 {
      Text(BaristaSyntaxHighlighter.attributedString(for: line.isEmpty ? " " : line, syntax: syntax, fontSize: fontSize, lightTheme: false))
        .textSelection(.enabled)
    } else {
      Text(line)
        .font(.system(size: fontSize, design: .monospaced))
        .foregroundStyle(Color(red: 0.90, green: 0.92, blue: 0.96))
        .textSelection(.enabled)
    }
  }

  private func lineBackground(_ line: String) -> Color {
    guard isDiff else { return .clear }
    if line.hasPrefix("+") && !line.hasPrefix("+++") { return Color.green.opacity(0.14) }
    if line.hasPrefix("-") && !line.hasPrefix("---") { return Color.red.opacity(0.14) }
    if line.hasPrefix("@@") { return Color.cyan.opacity(0.12) }
    return .clear
  }
}

// MARK: - JSON & JSONL Viewer

private indirect enum JSONTreeValue: Identifiable {
  case object(id: String, key: String, children: [JSONTreeValue])
  case array(id: String, key: String, children: [JSONTreeValue])
  case leaf(id: String, key: String, display: String, tint: Color)

  var id: String {
    switch self {
    case .object(let id, _, _), .array(let id, _, _), .leaf(let id, _, _, _): return id
    }
  }

  static func build(key: String, raw: Any, path: String) -> JSONTreeValue {
    if let dict = raw as? [String: Any] {
      let children = dict.keys.sorted().map { k in
        build(key: k, raw: dict[k] as Any, path: "\(path).\(k)")
      }
      return .object(id: path, key: key, children: children)
    }
    if let arr = raw as? [Any] {
      let children = arr.enumerated().map { idx, val in
        build(key: "[\(idx)]", raw: val, path: "\(path)[\(idx)]")
      }
      return .array(id: path, key: key, children: children)
    }
    if let str = raw as? String {
      return .leaf(id: path, key: key, display: "\"\(str)\"", tint: .green)
    }
    if let num = raw as? NSNumber {
      if CFGetTypeID(num) == CFBooleanGetTypeID() {
        return .leaf(id: path, key: key, display: num.boolValue ? "true" : "false", tint: .orange)
      }
      return .leaf(id: path, key: key, display: num.stringValue, tint: .cyan)
    }
    if raw is NSNull {
      return .leaf(id: path, key: key, display: "null", tint: .secondary)
    }
    return .leaf(id: path, key: key, display: "\(raw)", tint: .primary)
  }
}

private struct JSONLEntryItem: Identifiable {
  let id: Int
  let summaryTitle: String
  let subtitle: String
  let prettyJSON: String
}

private struct NativeJSONViewer: View {
  let text: String
  let isJSONL: Bool
  let truncated: Bool
  let onOpenQuickLook: () -> Void

  @AppStorage(ViewerFontConfig.codeKey) private var codeFontSize: Double = ViewerFontConfig.codeDefault
  @State private var showTree = true

  private var fontSize: CGFloat {
    CGFloat(ViewerFontConfig.clamp(codeFontSize, to: ViewerFontConfig.codeRange))
  }

  private var rootNode: JSONTreeValue? {
    guard !isJSONL, let data = text.data(using: .utf8),
          let obj = try? JSONSerialization.jsonObject(with: data) else { return nil }
    return JSONTreeValue.build(key: "root", raw: obj, path: "$")
  }

  private var prettyFormatted: String {
    guard let data = text.data(using: .utf8),
          let obj = try? JSONSerialization.jsonObject(with: data),
          let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
          let out = String(data: pretty, encoding: .utf8) else { return text }
    return out
  }

  private var jsonlEntries: [JSONLEntryItem] {
    guard isJSONL else { return [] }
    let lines = text.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    return lines.prefix(300).enumerated().map { idx, line in
      if let data = line.data(using: .utf8),
         let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
        let kind = (obj["type"] as? String) ?? (obj["role"] as? String) ?? (obj["event"] as? String) ?? "entry"
        let ts = (obj["timestamp"] as? String) ?? (obj["created_at"] as? String) ?? (obj["time"] as? String) ?? ""
        let body = (obj["content"] as? String) ?? (obj["title"] as? String) ?? (obj["message"] as? String) ?? ""
        let prettyData = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])
        let prettyStr = prettyData.flatMap { String(data: $0, encoding: .utf8) } ?? line
        return JSONLEntryItem(
          id: idx + 1,
          summaryTitle: "#\(idx + 1) · \(kind)",
          subtitle: ts.isEmpty ? String(body.prefix(80)) : "\(BaristaFormat.shortTimestamp(ts))  \(String(body.prefix(64)))",
          prettyJSON: prettyStr
        )
      }
      return JSONLEntryItem(id: idx + 1, summaryTitle: "#\(idx + 1) · raw", subtitle: String(line.prefix(80)), prettyJSON: line)
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      if !isJSONL && rootNode != nil {
        Picker("View", selection: $showTree) {
          Text("Tree").tag(true)
          Text("Pretty JSON").tag(false)
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(.secondarySystemGroupedBackground))
        Divider()
      }

      if isJSONL {
        List(jsonlEntries) { item in
          DisclosureGroup {
            CodeBlockCard(language: "json", code: item.prettyJSON, fontSize: fontSize)
              .padding(.top, 4)
          } label: {
            VStack(alignment: .leading, spacing: 2) {
              Text(item.summaryTitle)
                .font(.system(size: fontSize, weight: .bold, design: .monospaced))
              if !item.subtitle.isEmpty {
                Text(item.subtitle)
                  .font(.system(size: max(9, fontSize - 1.5)))
                  .foregroundStyle(.secondary)
                  .lineLimit(2)
              }
            }
          }
        }
        .scrollDismissesKeyboard(.interactively)
      } else if showTree, let rootNode {
        List {
          JSONTreeNodeView(node: rootNode, depth: 0, fontSize: fontSize)
        }
        .scrollDismissesKeyboard(.interactively)
      } else {
        NativeCodeViewer(
          text: prettyFormatted,
          syntax: BaristaSyntax.of(extension: "json"),
          languageLabel: "JSON",
          isDiff: false,
          truncated: truncated,
          onOpenQuickLook: onOpenQuickLook
        )
      }
    }
  }
}

private struct JSONTreeNodeView: View {
  let node: JSONTreeValue
  let depth: Int
  let fontSize: CGFloat

  @State private var expanded: Bool

  init(node: JSONTreeValue, depth: Int, fontSize: CGFloat) {
    self.node = node
    self.depth = depth
    self.fontSize = fontSize
    _expanded = State(initialValue: depth == 0)
  }

  var body: some View {
    switch node {
    case .object(_, let key, let children):
      DisclosureGroup(isExpanded: $expanded) {
        ForEach(children) { child in
          AnyView(JSONTreeNodeView(node: child, depth: depth + 1, fontSize: fontSize))
        }
      } label: {
        HStack {
          Text(key).font(.system(size: fontSize, weight: .bold, design: .monospaced))
          Spacer()
          Text("{\(children.count)}").font(.system(size: max(9, fontSize - 1.5), design: .monospaced)).foregroundStyle(.secondary)
        }
      }

    case .array(_, let key, let children):
      DisclosureGroup(isExpanded: $expanded) {
        ForEach(children) { child in
          AnyView(JSONTreeNodeView(node: child, depth: depth + 1, fontSize: fontSize))
        }
      } label: {
        HStack {
          Text(key).font(.system(size: fontSize, weight: .bold, design: .monospaced))
          Spacer()
          Text("[\(children.count)]").font(.system(size: max(9, fontSize - 1.5), design: .monospaced)).foregroundStyle(.secondary)
        }
      }

    case .leaf(_, let key, let display, let tint):
      HStack(alignment: .top, spacing: 8) {
        Text(key)
          .font(.system(size: fontSize, weight: .bold, design: .monospaced))
          .foregroundStyle(.secondary)
        Spacer()
        Text(display)
          .font(.system(size: fontSize, design: .monospaced))
          .foregroundStyle(tint)
          .multilineTextAlignment(.trailing)
          .textSelection(.enabled)
      }
    }
  }
}

// MARK: - CSV / TSV Viewer

private struct NativeCSVViewer: View {
  let text: String
  let delimiter: Character
  let truncated: Bool
  let onOpenQuickLook: () -> Void

  @AppStorage(ViewerFontConfig.codeKey) private var codeFontSize: Double = ViewerFontConfig.codeDefault

  private var fontSize: CGFloat {
    CGFloat(ViewerFontConfig.clamp(codeFontSize, to: ViewerFontConfig.codeRange))
  }

  private var rows: [[String]] {
    Self.parseCSV(text, delimiter: delimiter, maxRows: 400)
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("\(rows.count) rows · \(rows.first?.count ?? 0) cols")
          .font(.caption.monospaced())
          .foregroundStyle(.secondary)
        Spacer()
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 8)
      .background(Color(.secondarySystemGroupedBackground))

      if truncated {
        TruncationBanner(onOpenQuickLook: onOpenQuickLook)
      }
      Divider()

      if let header = rows.first {
        ScrollView([.horizontal, .vertical]) {
          LazyVStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
              ForEach(Array(header.enumerated()), id: \.offset) { _, col in
                Text(col)
                  .font(.system(size: fontSize, weight: .bold))
                  .frame(width: 140, alignment: .leading)
              }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Color(.tertiarySystemFill))

            ForEach(Array(rows.dropFirst().enumerated()), id: \.offset) { rIdx, row in
              Divider()
              HStack(spacing: 12) {
                ForEach(0..<header.count, id: \.self) { cIdx in
                  Text(cIdx < row.count ? row[cIdx] : "")
                    .font(.system(size: fontSize, design: .monospaced))
                    .frame(width: 140, alignment: .leading)
                    .textSelection(.enabled)
                }
              }
              .padding(.horizontal, 12)
              .padding(.vertical, 7)
              .background(rIdx % 2 == 1 ? Color(.secondarySystemGroupedBackground).opacity(0.6) : Color.clear)
            }
          }
        }
      } else {
        ContentUnavailableView("Empty Table", systemImage: "tablecells")
      }
    }
  }

  private static func parseCSV(_ input: String, delimiter: Character, maxRows: Int) -> [[String]] {
    var result: [[String]] = []
    var currentRow: [String] = []
    var currentCell = ""
    var inQuotes = false
    let chars = Array(input)
    var i = 0
    while i < chars.count && result.count < maxRows {
      let ch = chars[i]
      if inQuotes {
        if ch == "\"" {
          if i + 1 < chars.count && chars[i + 1] == "\"" {
            currentCell.append("\"")
            i += 1
          } else {
            inQuotes = false
          }
        } else {
          currentCell.append(ch)
        }
      } else if ch == "\"" {
        inQuotes = true
      } else if ch == delimiter {
        currentRow.append(currentCell)
        currentCell = ""
      } else if ch == "\n" || ch == "\r" {
        if ch == "\r" && i + 1 < chars.count && chars[i + 1] == "\n" {
          i += 1
        }
        currentRow.append(currentCell)
        currentCell = ""
        if !(currentRow.count == 1 && currentRow[0].isEmpty) {
          result.append(currentRow)
        }
        currentRow = []
      } else {
        currentCell.append(ch)
      }
      i += 1
    }
    if !currentCell.isEmpty || !currentRow.isEmpty {
      currentRow.append(currentCell)
      result.append(currentRow)
    }
    return result
  }
}

// MARK: - Image Viewer

private enum ImageBackdropMode: String, CaseIterable, Identifiable {
  case dark = "Dark"
  case light = "Light"
  case checker = "Checker"
  var id: String { rawValue }
}

private struct NativeImageViewer: View {
  let url: URL
  let fileSize: Int64
  let siblings: [String]
  @Binding var currentPath: String

  @State private var scale: CGFloat = 1.0
  @State private var lastScale: CGFloat = 1.0
  @State private var offset: CGSize = .zero
  @State private var lastOffset: CGSize = .zero
  @State private var backdrop: ImageBackdropMode = .dark

  private var uiImage: UIImage? {
    UIImage(contentsOfFile: url.path)
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        if let uiImage {
          Text("\(Int(uiImage.size.width * uiImage.scale))×\(Int(uiImage.size.height * uiImage.scale)) · \(BaristaFormat.byteCount(fileSize))")
            .font(.caption2.monospaced())
            .foregroundStyle(.secondary)
        } else {
          Text(BaristaFormat.byteCount(fileSize))
            .font(.caption2.monospaced())
            .foregroundStyle(.secondary)
        }
        Spacer()
        Picker("Canvas", selection: $backdrop) {
          ForEach(ImageBackdropMode.allCases) { mode in
            Text(mode.rawValue).tag(mode)
          }
        }
        .pickerStyle(.segmented)
        .frame(maxWidth: 190)

        if scale != 1.0 || offset != .zero {
          Button("1×") {
            withAnimation(.spring(duration: 0.2)) {
              scale = 1.0
              lastScale = 1.0
              offset = .zero
              lastOffset = .zero
            }
          }
          .font(.caption.bold())
          .buttonStyle(.bordered)
          .controlSize(.mini)
        }
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 8)
      .background(Color(.secondarySystemGroupedBackground))

      ZStack {
        imageBackground

        if let uiImage {
          Image(uiImage: uiImage)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .scaleEffect(scale)
            .offset(offset)
            .gesture(
              MagnificationGesture()
                .onChanged { value in
                  scale = max(0.5, min(8.0, lastScale * value))
                }
                .onEnded { _ in
                  if scale < 1.0 {
                    withAnimation(.spring(duration: 0.2)) {
                      scale = 1.0
                      offset = .zero
                    }
                  }
                  lastScale = scale
                }
            )
            .simultaneousGesture(
              DragGesture()
                .onChanged { value in
                  guard scale > 1.01 else { return }
                  offset = CGSize(
                    width: lastOffset.width + value.translation.width,
                    height: lastOffset.height + value.translation.height
                  )
                }
                .onEnded { value in
                  if scale <= 1.01, siblings.count > 1, abs(value.translation.width) > 65 {
                    stepSibling(delta: value.translation.width < 0 ? 1 : -1)
                  } else {
                    lastOffset = offset
                  }
                }
            )
            .onTapGesture(count: 2) {
              withAnimation(.spring(duration: 0.22)) {
                if scale > 1.2 {
                  scale = 1.0
                  lastScale = 1.0
                  offset = .zero
                  lastOffset = .zero
                } else {
                  scale = 2.5
                  lastScale = 2.5
                }
              }
            }
        } else {
          ContentUnavailableView("Unsupported Image", systemImage: "photo")
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .clipped()
    }
    .onChange(of: currentPath) { _, _ in
      scale = 1.0
      lastScale = 1.0
      offset = .zero
      lastOffset = .zero
    }
  }

  private func stepSibling(delta: Int) {
    guard let idx = siblings.firstIndex(of: currentPath) else { return }
    let next = idx + delta
    guard siblings.indices.contains(next) else { return }
    currentPath = siblings[next]
  }

  @ViewBuilder
  private var imageBackground: some View {
    switch backdrop {
    case .dark:
      Color(red: 0.08, green: 0.09, blue: 0.11)
    case .light:
      Color(red: 0.96, green: 0.96, blue: 0.97)
    case .checker:
      Canvas { context, size in
        let tile: CGFloat = 14
        let c1 = Color(white: 0.85)
        let c2 = Color(white: 0.72)
        var y: CGFloat = 0
        var row = 0
        while y < size.height {
          var x: CGFloat = 0
          var col = row % 2
          while x < size.width {
            let rect = CGRect(x: x, y: y, width: tile, height: tile)
            context.fill(Path(rect), with: .color(col == 0 ? c1 : c2))
            x += tile
            col = 1 - col
          }
          y += tile
          row += 1
        }
      }
    }
  }
}

// MARK: - Video & Audio Player

private struct NativeMediaViewer: View {
  let url: URL
  let isVideo: Bool
  let fileName: String

  @State private var player: AVPlayer?
  @State private var isPlaying = false

  var body: some View {
    Group {
      if isVideo {
        if let player {
          VideoPlayer(player: player)
            .ignoresSafeArea(edges: .bottom)
        } else {
          ProgressView()
        }
      } else {
        VStack(spacing: 22) {
          Spacer()
          Image(systemName: "waveform.circle.fill")
            .font(.system(size: 86))
            .foregroundStyle(Color.mint.gradient)
          Text(fileName)
            .font(.headline)
            .multilineTextAlignment(.center)
            .padding(.horizontal)

          Button {
            if isPlaying {
              player?.pause()
              isPlaying = false
            } else {
              player?.play()
              isPlaying = true
            }
          } label: {
            Label(isPlaying ? "Pause" : "Play", systemImage: isPlaying ? "pause.circle.fill" : "play.circle.fill")
              .font(.title2.weight(.semibold))
              .padding(.horizontal, 24)
              .padding(.vertical, 12)
          }
          .buttonStyle(.borderedProminent)
          .tint(.mint)
          Spacer()
        }
        .frame(maxWidth: .infinity)
        .background(Color(.systemGroupedBackground))
      }
    }
    .onAppear {
      if player == nil {
        let p = AVPlayer(url: url)
        player = p
        if isVideo { p.play() }
      }
    }
    .onDisappear {
      player?.pause()
      player = nil
      isPlaying = false
    }
  }
}

// MARK: - PDF Viewer

private struct NativePDFViewer: View {
  let url: URL
  @State private var pageCount = 0

  var body: some View {
    ZStack(alignment: .bottomTrailing) {
      PDFKitRepresentable(url: url, pageCount: $pageCount)
        .ignoresSafeArea(edges: .bottom)
      if pageCount > 0 {
        Text("\(pageCount) \(pageCount == 1 ? "page" : "pages")")
          .font(.caption2.monospaced().bold())
          .padding(.horizontal, 10)
          .padding(.vertical, 5)
          .background(.ultraThinMaterial)
          .clipShape(Capsule())
          .padding(14)
      }
    }
  }
}

private struct PDFKitRepresentable: UIViewRepresentable {
  let url: URL
  @Binding var pageCount: Int

  func makeUIView(context: Context) -> PDFView {
    let view = PDFView()
    view.autoScales = true
    view.displayMode = .singlePageContinuous
    view.displayDirection = .vertical
    if let doc = PDFDocument(url: url) {
      view.document = doc
      DispatchQueue.main.async { pageCount = doc.pageCount }
    }
    return view
  }

  func updateUIView(_ uiView: PDFView, context: Context) {}
}

// MARK: - Shared Helpers

private struct FindFilterBar: View {
  @Binding var query: String
  let matchCount: Int

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "magnifyingglass")
        .foregroundStyle(.secondary)
      TextField("Filter / find…", text: $query)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .font(.subheadline)
      if !query.isEmpty {
        Text("\(matchCount)")
          .font(.caption2.monospaced().bold())
          .padding(.horizontal, 6)
          .padding(.vertical, 2)
          .background(Color.accentColor.opacity(0.16))
          .clipShape(Capsule())
        Button { query = "" } label: {
          Image(systemName: "xmark.circle.fill")
            .foregroundStyle(.secondary)
        }
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 7)
    .background(Color(.tertiarySystemGroupedBackground))
  }
}

private struct TruncationBanner: View {
  let onOpenQuickLook: () -> Void

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "doc.text.fill")
        .foregroundStyle(.orange)
      Text("Showing first 512 KB for fast mobile viewing.")
        .font(.caption)
      Spacer()
      Button("Quick Look", action: onOpenQuickLook)
        .font(.caption.bold())
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 7)
    .background(Color.orange.opacity(0.12))
  }
}
