import AppKit
import SwiftUI

/// Block layout for Markdown; inline styles and links come from `AttributedString(markdown:)`.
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
          .onTapGesture { _ = SuiteHandoff.openInPrism([url]) }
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

  private static func image(_ url: URL) -> NSImage? {
    let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    let key = "\(url.path)\u{0}\(modified?.timeIntervalSinceReferenceDate ?? 0)" as NSString
    if let cached = cache.object(forKey: key) { return cached }
    guard let image = NSImage(contentsOf: url) else { return nil }
    cache.setObject(image, forKey: key)
    return image
  }
}
