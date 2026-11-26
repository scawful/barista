import BaristaCore
import SwiftUI

enum AgentIdentity {
  static func canonicalKey(for raw: String) -> String {
    let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if lower.isEmpty || lower == "all" || lower == "*" { return "all" }
    if lower == "scawful" || lower == "user" || lower == "you" { return "scawful" }
    if lower == "agy" || lower == "agy-sdk" || lower == "antigravity" || lower == "gemini" { return "agy" }
    if lower.hasPrefix("claude") { return "claude" }
    if lower.hasPrefix("codex") { return "codex" }
    if lower.hasPrefix("cursor") { return "cursor" }
    if lower.hasPrefix("local") { return "local" }
    return lower
  }

  static func displayName(for raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    switch canonicalKey(for: trimmed) {
    case "all": return "All"
    case "agy": return "agy"
    case "claude": return trimmed.lowercased() == "claude" ? "Claude" : trimmed
    case "codex": return trimmed.lowercased() == "codex" ? "Codex" : trimmed
    case "cursor": return trimmed.lowercased() == "cursor" ? "Cursor" : trimmed
    case "local": return trimmed.lowercased() == "local" ? "Local" : trimmed
    case "scawful": return "You"
    default: return trimmed.isEmpty ? "Agent" : trimmed
    }
  }

  static func chatProviderName(for raw: String) -> String {
    let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if lower == "gemini" { return "Gemini" }
    if lower == "local" { return "Local AI" }
    return displayName(for: raw)
  }

  static func modelLaneName(for raw: String) -> String {
    let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    switch lower {
    case "agy", "agy-sdk", "antigravity", "gemini": return "Gemini"
    case "claude": return "Claude"
    case "codex": return "Codex"
    case "cursor": return "Cursor"
    case "local": return "Local"
    default: return lower.isEmpty ? "Other" : lower.capitalized
    }
  }

  static func shortHandle(for raw: String) -> String {
    switch canonicalKey(for: raw) {
    case "all": return "all"
    case "agy": return "agy"
    default: return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }
  }

  static func symbol(for raw: String) -> String {
    switch canonicalKey(for: raw) {
    case "all": return "bubble.left.and.bubble.right.fill"
    case "agy": return "sparkles"
    case "claude": return "sun.max.fill"
    case "codex": return "terminal.fill"
    case "cursor": return "cursorarrow.rays"
    case "local": return "cpu.fill"
    case "scawful": return "person.fill"
    default: return "bolt.horizontal.circle.fill"
    }
  }

  static func chatProviderSymbol(for raw: String) -> String {
    let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    switch lower {
    case "gemini": return "wand.and.stars"
    case "agy", "agy-sdk", "antigravity": return "sparkles"
    case "claude": return "sun.max.fill"
    case "codex": return "terminal.fill"
    case "cursor": return "cursorarrow.rays"
    case "local": return "cpu.fill"
    default: return symbol(for: raw)
    }
  }

  static func color(for raw: String) -> Color {
    switch canonicalKey(for: raw) {
    case "all": return .purple
    case "agy": return .teal
    case "claude": return .orange
    case "codex": return .green
    case "cursor": return .indigo
    case "local": return .pink
    case "scawful": return .blue
    default:
      let palette: [Color] = [.cyan, .mint, .purple, .orange, .indigo]
      let sum = raw.utf8.reduce(0) { $0 &+ Int($1) }
      return palette[abs(sum) % palette.count]
    }
  }

  static func chatProviderColor(for raw: String) -> Color {
    let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    switch lower {
    case "gemini": return .blue
    case "agy", "agy-sdk", "antigravity": return .teal
    case "claude": return .orange
    case "codex": return .green
    case "cursor": return .indigo
    case "local": return .pink
    default: return color(for: raw)
    }
  }

  static func gradient(for raw: String) -> LinearGradient {
    let base = color(for: raw)
    return LinearGradient(
      colors: [base.opacity(0.95), base.opacity(0.68)],
      startPoint: .topLeading,
      endPoint: .bottomTrailing
    )
  }
}

struct AgentAvatar: View {
  let agent: String
  var status: String? = nil
  var size: CGFloat = 34

  private var isGeminiVariant: Bool {
    agent.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "gemini"
  }

  private var tint: Color {
    isGeminiVariant ? AgentIdentity.chatProviderColor(for: "gemini") : AgentIdentity.color(for: agent)
  }

  private var symbolName: String {
    isGeminiVariant ? AgentIdentity.chatProviderSymbol(for: "gemini") : AgentIdentity.symbol(for: agent)
  }

  private var statusDotColor: Color? {
    switch (status ?? "").lowercased() {
    case "working", "running": return .green
    case "waiting": return .orange
    case "failed", "error": return .red
    default: return nil
    }
  }

  var body: some View {
    ZStack(alignment: .bottomTrailing) {
      Circle()
        .fill(tint.opacity(0.14))
        .frame(width: size, height: size)
        .overlay(
          Image(systemName: symbolName)
            .font(.system(size: size * 0.43, weight: .semibold))
            .foregroundStyle(tint)
        )
        .overlay(
          Circle()
            .stroke(tint.opacity(0.24), lineWidth: BaristaTheme.hairlineWidth)
        )

      if let dot = statusDotColor {
        BaristaStatusDot(
          color: dot,
          size: max(8, size * 0.28),
          borderColor: Color(.systemBackground)
        )
        .offset(x: 1, y: 1)
      }
    }
  }
}

struct StatusBadgePill: View {
  let status: String
  var showBackground: Bool = true

  private var color: Color {
    switch status.lowercased() {
    case "working", "running": return .green
    case "waiting": return .orange
    case "failed", "error": return .red
    case "done": return .blue
    default: return .secondary
    }
  }

  private var label: String {
    switch status.lowercased() {
    case "working", "running": return "Working"
    case "waiting": return "Waiting"
    case "failed", "error": return "Failed"
    case "done": return "Done"
    case "dry_run": return "Dry Run"
    case "stopped": return "Stopped"
    default: return status.isEmpty ? "Idle" : status.capitalized
    }
  }

  var body: some View {
    HStack(spacing: 4) {
      BaristaStatusDot(color: color, size: 6)
      Text(label)
        .font(.caption2.weight(.medium))
    }
    .padding(.horizontal, showBackground ? 7 : 0)
    .padding(.vertical, showBackground ? 2.5 : 0)
    .background(
      Group {
        if showBackground {
          Capsule().fill(color == .secondary ? Color(.tertiarySystemFill) : color.opacity(0.10))
        }
      }
    )
    .foregroundStyle(color)
  }
}

enum BaristaSyntaxHighlighter {
  static func attributedString(
    for code: String,
    syntax: BaristaSyntax?,
    fontSize: CGFloat = 12,
    lightTheme: Bool = false
  ) -> AttributedString {
    let baseColor: Color = lightTheme ? .primary : Color(red: 0.90, green: 0.92, blue: 0.96)
    var attributed = AttributedString(code)
    attributed.font = .system(size: fontSize, design: .monospaced)
    attributed.foregroundColor = baseColor

    guard let syntax, !code.isEmpty else { return attributed }
    let spans = syntax.spans(code)
    for span in spans {
      guard let stringRange = Range(span.range, in: code),
            let lower = AttributedString.Index(stringRange.lowerBound, within: attributed),
            let upper = AttributedString.Index(stringRange.upperBound, within: attributed) else { continue }
      attributed[lower..<upper].foregroundColor = color(for: span.token, lightTheme: lightTheme)
    }
    return attributed
  }

  private static func color(for token: BaristaSyntaxToken, lightTheme: Bool) -> Color {
    switch (token, lightTheme) {
    case (.comment, true): return Color(red: 0.42, green: 0.46, blue: 0.52)
    case (.comment, false): return Color(red: 0.50, green: 0.55, blue: 0.65)
    case (.string, true): return Color(red: 0.72, green: 0.22, blue: 0.14)
    case (.string, false): return Color(red: 0.65, green: 0.89, blue: 0.63)
    case (.number, true): return Color(red: 0.08, green: 0.38, blue: 0.74)
    case (.number, false): return Color(red: 0.98, green: 0.70, blue: 0.53)
    case (.keyword, true): return Color(red: 0.62, green: 0.14, blue: 0.66)
    case (.keyword, false): return Color(red: 0.80, green: 0.65, blue: 0.97)
    case (.label, true): return Color(red: 0.05, green: 0.49, blue: 0.49)
    case (.label, false): return Color(red: 0.54, green: 0.86, blue: 0.92)
    }
  }
}

struct CodeBlockCard: View {
  let language: String
  let code: String
  var fontSize: CGFloat = 12

  @State private var copied = false

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        Text(language.isEmpty ? "code" : language.lowercased())
          .font(.caption2.monospaced().weight(.semibold))
          .foregroundStyle(Color(red: 0.65, green: 0.72, blue: 0.84))
        Spacer()
        Button {
          UIPasteboard.general.string = code
          copied = true
          Task {
            try? await Task.sleep(nanoseconds: 1_400_000_000)
            copied = false
          }
        } label: {
          Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(copied ? Color.green : Color(red: 0.74, green: 0.80, blue: 0.90))
        }
        .buttonStyle(.plain)
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 6)
      .background(Color(red: 0.14, green: 0.16, blue: 0.21))

      ScrollView(.horizontal, showsIndicators: false) {
        Text(BaristaSyntaxHighlighter.attributedString(
          for: code,
          syntax: BaristaSyntax.of(extension: language),
          fontSize: fontSize,
          lightTheme: false
        ))
        .textSelection(.enabled)
        .padding(10)
      }
    }
    .background(Color(red: 0.10, green: 0.11, blue: 0.15))
    .clipShape(RoundedRectangle(cornerRadius: 10))
    .overlay(
      RoundedRectangle(cornerRadius: 10)
        .stroke(Color.white.opacity(0.10), lineWidth: 0.75)
    )
  }
}

struct CompactMarkdownView: View {
  let text: String
  var isOnDarkAccent: Bool = false
  var baseFontSize: CGFloat = 15

  private var blocks: [BaristaMarkdownBlock] {
    BaristaMarkdown.parse(text)
  }

  var body: some View {
    CompactMarkdownBlocks(blocks: blocks, isOnDarkAccent: isOnDarkAccent, baseFontSize: baseFontSize)
  }
}

private struct CompactMarkdownBlocks: View {
  let blocks: [BaristaMarkdownBlock]
  let isOnDarkAccent: Bool
  let baseFontSize: CGFloat

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
        blockView(block)
      }
    }
  }

  @ViewBuilder
  private func blockView(_ block: BaristaMarkdownBlock) -> some View {
    switch block {
    case .frontmatter(let pairs, _):
      if !pairs.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 6) {
            ForEach(Array(pairs.prefix(6).enumerated()), id: \.offset) { _, pair in
              Text("\(pair.key): \(pair.value)")
                .font(.caption2.monospaced())
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color(.tertiarySystemFill))
                .clipShape(Capsule())
            }
          }
        }
      }

    case .heading(let level, let headingText):
      let scale: CGFloat = level == 1 ? 1.25 : (level == 2 ? 1.12 : 1.04)
      inlineText(headingText, size: baseFontSize * scale, weight: .bold)

    case .paragraph(let bodyText):
      inlineText(bodyText, size: baseFontSize, weight: .regular)

    case .list(let items):
      VStack(alignment: .leading, spacing: 4) {
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
          HStack(alignment: .firstTextBaseline, spacing: 6) {
            if item.depth > 0 {
              Spacer().frame(width: CGFloat(min(item.depth, 4)) * 12)
            }
            if let checked = item.checked {
              Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                .font(.caption)
                .foregroundStyle(checked ? Color.green : (isOnDarkAccent ? Color.white.opacity(0.8) : Color.secondary))
            } else if let num = item.number {
              Text("\(num).")
                .font(.system(size: baseFontSize, weight: .semibold).monospacedDigit())
                .foregroundStyle(isOnDarkAccent ? Color.white.opacity(0.85) : Color.secondary)
            } else {
              Text("•")
                .font(.system(size: baseFontSize, weight: .bold))
                .foregroundStyle(isOnDarkAccent ? Color.white.opacity(0.85) : Color.secondary)
            }
            inlineText(item.text, size: baseFontSize, weight: .regular)
          }
        }
      }

    case .code(let lang, let code):
      CodeBlockCard(language: lang, code: code, fontSize: max(11, baseFontSize - 2))

    case .quote(let inner):
      HStack(alignment: .top, spacing: 8) {
        RoundedRectangle(cornerRadius: 2)
          .fill(isOnDarkAccent ? Color.white.opacity(0.6) : Color.accentColor.opacity(0.6))
          .frame(width: 3)
        AnyView(CompactMarkdownBlocks(blocks: inner, isOnDarkAccent: isOnDarkAccent, baseFontSize: baseFontSize - 0.5))
      }
      .padding(.vertical, 3)

    case .table(let header, _, let rows):
      ScrollView(.horizontal, showsIndicators: false) {
        VStack(alignment: .leading, spacing: 0) {
          HStack(spacing: 12) {
            ForEach(Array(header.enumerated()), id: \.offset) { _, cell in
              Text(cell)
                .font(.caption.bold())
                .frame(minWidth: 64, alignment: .leading)
            }
          }
          .padding(.horizontal, 8)
          .padding(.vertical, 5)
          .background(isOnDarkAccent ? Color.white.opacity(0.14) : Color(.tertiarySystemFill))

          ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
            Divider()
            HStack(spacing: 12) {
              ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                Text(cell)
                  .font(.caption)
                  .frame(minWidth: 64, alignment: .leading)
              }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
          }
        }
        .background(isOnDarkAccent ? Color.white.opacity(0.08) : Color(.secondarySystemFill))
        .clipShape(RoundedRectangle(cornerRadius: 8))
      }

    case .image(let alt, let source):
      Label(alt.isEmpty ? source : alt, systemImage: "photo")
        .font(.caption)
        .foregroundStyle(isOnDarkAccent ? Color.white.opacity(0.85) : Color.secondary)

    case .rule:
      Divider()
        .overlay(isOnDarkAccent ? Color.white.opacity(0.25) : nil)
    }
  }

  private func inlineText(_ source: String, size: CGFloat, weight: Font.Weight) -> some View {
    let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    let textColor: Color = isOnDarkAccent ? .white : .primary
    return Group {
      if var attr = try? AttributedString(markdown: source, options: options) {
        Text(styledInline(&attr, textColor: textColor))
          .font(.system(size: size, weight: weight))
      } else {
        Text(source)
          .font(.system(size: size, weight: weight))
          .foregroundStyle(textColor)
      }
    }
    .textSelection(.enabled)
    .fixedSize(horizontal: false, vertical: true)
  }

  private func styledInline(_ attr: inout AttributedString, textColor: Color) -> AttributedString {
    attr.foregroundColor = textColor
    if isOnDarkAccent {
      for run in attr.runs where run.link != nil {
        attr[run.range].foregroundColor = .white
        attr[run.range].underlineStyle = .single
      }
    }
    return attr
  }
}

struct ChatMentionParser {
  static func activeMentionQuery(in text: String) -> String? {
    guard let atIdx = text.lastIndex(of: "@") else { return nil }
    if atIdx > text.startIndex {
      let prev = text[text.index(before: atIdx)]
      guard prev.isWhitespace || prev.isNewline else { return nil }
    }
    let afterAt = text[text.index(after: atIdx)...]
    guard !afterAt.contains(where: { $0.isWhitespace || $0.isNewline }) else { return nil }
    return String(afterAt).lowercased()
  }

  static func applyMention(_ handle: String, to text: String) -> String {
    let cleanHandle = AgentIdentity.shortHandle(for: handle)
    guard let atIdx = text.lastIndex(of: "@") else {
      let prefix = text.isEmpty || text.last?.isWhitespace == true ? "" : " "
      return text + prefix + "@\(cleanHandle) "
    }
    if atIdx > text.startIndex {
      let prev = text[text.index(before: atIdx)]
      guard prev.isWhitespace || prev.isNewline else { return text }
    }
    let afterAt = text[text.index(after: atIdx)...]
    guard !afterAt.contains(where: { $0.isWhitespace || $0.isNewline }) else { return text }
    return String(text[..<atIdx]) + "@\(cleanHandle) "
  }

  static func resolveRouting(
    text: String,
    defaultTarget: String,
    knownTargets: [String]
  ) -> (target: String, cleanedText: String) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.hasPrefix("@") else {
      return (defaultTarget, trimmed)
    }
    let afterAt = trimmed.dropFirst()
    let tokenEnd = afterAt.firstIndex(where: { $0.isWhitespace || $0.isNewline }) ?? afterAt.endIndex
    let rawMention = String(afterAt[..<tokenEnd]).trimmingCharacters(in: CharacterSet(charactersIn: ":,"))
    guard !rawMention.isEmpty else {
      return (defaultTarget, trimmed)
    }

    let lower = rawMention.lowercased()
    let mappedTarget: String?
    switch lower {
    case "all", "*": mappedTarget = "all"
    case "agy", "gemini", "antigravity", "agy-sdk": mappedTarget = "agy"
    case "claude", "codex", "cursor", "local": mappedTarget = lower
    default:
      mappedTarget = knownTargets.first(where: { $0.lowercased() == lower })
    }

    guard let resolved = mappedTarget else {
      return (defaultTarget, trimmed)
    }
    let rest = String(afterAt[tokenEnd...]).trimmingCharacters(in: .whitespacesAndNewlines)
    if rest.isEmpty {
      return (resolved, trimmed)
    }
    return (resolved, rest)
  }
}
