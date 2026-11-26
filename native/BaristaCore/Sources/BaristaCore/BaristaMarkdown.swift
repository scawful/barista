import Foundation

public enum BaristaMarkdownAlignment: Equatable, Sendable {
  case leading, center, trailing
}

public struct BaristaMarkdownListItem: Equatable, Sendable {
  public var number: Int?
  public var depth: Int
  public var checked: Bool?
  public var text: String

  public init(number: Int? = nil, depth: Int = 0, checked: Bool? = nil, text: String) {
    self.number = number
    self.depth = depth
    self.checked = checked
    self.text = text
  }
}

public enum BaristaMarkdownBlock: Equatable, Sendable {
  case frontmatter(pairs: [(key: String, value: String)], raw: String)
  case heading(level: Int, text: String)
  case paragraph(String)
  case list([BaristaMarkdownListItem])
  case code(language: String, text: String)
  case quote([BaristaMarkdownBlock])
  case table(header: [String], alignments: [BaristaMarkdownAlignment], rows: [[String]])
  case image(alt: String, source: String)
  case rule

  public static func == (lhs: BaristaMarkdownBlock, rhs: BaristaMarkdownBlock) -> Bool {
    switch (lhs, rhs) {
    case (.frontmatter(let lp, let lr), .frontmatter(let rp, let rr)):
      return lr == rr && lp.count == rp.count && zip(lp, rp).allSatisfy { $0.key == $1.key && $0.value == $1.value }
    case (.heading(let ll, let lt), .heading(let rl, let rt)):
      return ll == rl && lt == rt
    case (.paragraph(let l), .paragraph(let r)):
      return l == r
    case (.list(let l), .list(let r)):
      return l == r
    case (.code(let ll, let lt), .code(let rl, let rt)):
      return ll == rl && lt == rt
    case (.quote(let l), .quote(let r)):
      return l == r
    case (.table(let lh, let la, let lr), .table(let rh, let ra, let rr)):
      return lh == rh && la == ra && lr == rr
    case (.image(let la, let ls), .image(let ra, let rs)):
      return la == ra && ls == rs
    case (.rule, .rule):
      return true
    default:
      return false
    }
  }
}

public enum BaristaMarkdown {
  public static let maxQuoteDepth = 8

  public static func parse(_ source: String) -> [BaristaMarkdownBlock] {
    var lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
    var blocks: [BaristaMarkdownBlock] = []
    if lines.first == "---", let end = lines.dropFirst().firstIndex(where: { $0 == "---" || $0 == "..." }) {
      let raw = lines[1..<end].joined(separator: "\n")
      let pairs = parseFrontmatterPairs(Array(lines[1..<end]))
      blocks.append(.frontmatter(pairs: pairs, raw: raw))
      lines.removeSubrange(0...end)
    }
    return blocks + parseBlocks(lines)
  }

  public static func headings(in blocks: [BaristaMarkdownBlock]) -> [(index: Int, level: Int, text: String)] {
    var result: [(index: Int, level: Int, text: String)] = []
    for (idx, block) in blocks.enumerated() {
      if case .heading(let level, let text) = block {
        result.append((index: idx, level: level, text: text))
      }
    }
    return result
  }

  private static func parseFrontmatterPairs(_ lines: [String]) -> [(key: String, value: String)] {
    var out: [(key: String, value: String)] = []
    for line in lines {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      guard !trimmed.isEmpty, !trimmed.hasPrefix("#"),
            let colon = trimmed.firstIndex(of: ":") else { continue }
      let key = String(trimmed[..<colon]).trimmingCharacters(in: .whitespaces)
      let val = String(trimmed[trimmed.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
      if !key.isEmpty {
        out.append((key: key, value: val))
      }
    }
    return out
  }

  private static func parseBlocks(_ lines: [String], quoteDepth: Int = 0) -> [BaristaMarkdownBlock] {
    var blocks: [BaristaMarkdownBlock] = []
    var index = 0
    while index < lines.count {
      let line = lines[index]
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if trimmed.isEmpty {
        index += 1
      } else if trimmed.hasPrefix("<!--") {
        while index < lines.count && !lines[index].contains("-->") { index += 1 }
        index += 1
      } else if let fence = fence(trimmed) {
        let indent = line.prefix { $0 == " " }.count
        var body: [String] = []
        index += 1
        while index < lines.count && !lines[index].trimmingCharacters(in: .whitespaces).hasPrefix(fence.marker) {
          body.append(String(lines[index].dropFirst(min(indent, lines[index].prefix { $0 == " " }.count))))
          index += 1
        }
        index += 1
        blocks.append(.code(language: fence.language, text: body.joined(separator: "\n")))
      } else if let heading = heading(trimmed) {
        blocks.append(heading)
        index += 1
      } else if isRule(trimmed) {
        blocks.append(.rule)
        index += 1
      } else if index + 1 < lines.count, trimmed.contains("|"),
                let alignments = delimiterRow(lines[index + 1]), alignments.count == cells(trimmed).count {
        let header = cells(trimmed)
        var rows: [[String]] = []
        index += 2
        while index < lines.count, lines[index].contains("|"),
              !lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
          let row = cells(lines[index].trimmingCharacters(in: .whitespaces))
          rows.append((0..<header.count).map { $0 < row.count ? row[$0] : "" })
          index += 1
        }
        blocks.append(.table(header: header, alignments: alignments, rows: rows))
      } else if trimmed.hasPrefix(">"), quoteDepth < maxQuoteDepth {
        var inner: [String] = []
        while index < lines.count {
          let quoted = lines[index].trimmingCharacters(in: .whitespaces)
          guard quoted.hasPrefix(">") else { break }
          var text = quoted.dropFirst()
          if text.first == " " { text = text.dropFirst() }
          inner.append(String(text))
          index += 1
        }
        blocks.append(.quote(parseBlocks(inner, quoteDepth: quoteDepth + 1)))
      } else if listItem(line) != nil {
        var items: [BaristaMarkdownListItem] = []
        while index < lines.count {
          if let item = listItem(lines[index]) {
            items.append(item)
            index += 1
          } else if lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
            guard let next = lines[index...].firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
                  listItem(lines[next]) != nil else { break }
            index = next
          } else if !startsBlock(lines[index]), !items.isEmpty {
            items[items.count - 1].text += joiner(items[items.count - 1].text)
              + lines[index].trimmingCharacters(in: .whitespaces)
            index += 1
          } else {
            break
          }
        }
        blocks.append(.list(items))
      } else if let image = standaloneImage(trimmed) {
        blocks.append(image)
        index += 1
      } else {
        var text = ""
        while index < lines.count {
          let current = lines[index]
          var part = current.trimmingCharacters(in: .whitespaces)
          if part.isEmpty || (!text.isEmpty && startsBlock(current)) { break }
          var hardBreak = current.hasSuffix("  ")
          if part.hasSuffix("\\") {
            part.removeLast()
            hardBreak = true
          }
          text += (text.isEmpty ? "" : joiner(text)) + part + (hardBreak ? "\n" : "")
          index += 1
        }
        blocks.append(.paragraph(text.trimmingCharacters(in: .newlines)))
      }
    }
    return blocks
  }

  private static func joiner(_ text: String) -> String {
    text.hasSuffix("\n") ? "" : " "
  }

  private static func startsBlock(_ line: String) -> Bool {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    return fence(trimmed) != nil || heading(trimmed) != nil || isRule(trimmed)
      || trimmed.hasPrefix(">") || listItem(line) != nil
  }

  private static func fence(_ trimmed: String) -> (marker: String, language: String)? {
    for mark in ["```", "~~~"] where trimmed.hasPrefix(mark) {
      let run = trimmed.prefix { $0 == mark.first }
      return (String(run), trimmed.dropFirst(run.count).trimmingCharacters(in: .whitespaces))
    }
    return nil
  }

  private static func heading(_ trimmed: String) -> BaristaMarkdownBlock? {
    let hashes = trimmed.prefix { $0 == "#" }.count
    guard (1...6).contains(hashes) else { return nil }
    let rest = trimmed.dropFirst(hashes)
    guard rest.isEmpty || rest.first == " " else { return nil }
    var text = rest.trimmingCharacters(in: .whitespaces)
    if let closing = text.range(of: #"\s+#+$"#, options: .regularExpression) { text.removeSubrange(closing) }
    return .heading(level: hashes, text: text)
  }

  private static func isRule(_ trimmed: String) -> Bool {
    let marks = trimmed.filter { $0 != " " }
    guard marks.count >= 3, let mark = marks.first, "-*_".contains(mark) else { return false }
    return marks.allSatisfy { $0 == mark }
  }

  private static let itemPattern = try! NSRegularExpression(pattern: #"^(\s*)([-*+]|(\d{1,9})[.)])\s+(.*)$"#)

  private static func listItem(_ line: String) -> BaristaMarkdownListItem? {
    let range = NSRange(line.startIndex..., in: line)
    guard let match = itemPattern.firstMatch(in: line, range: range) else { return nil }
    func group(_ index: Int) -> String? {
      Range(match.range(at: index), in: line).map { String(line[$0]) }
    }
    let indent = (group(1) ?? "").reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
    var text = group(4) ?? ""
    var checked: Bool?
    for (box, value) in [("[ ] ", false), ("[x] ", true), ("[X] ", true)] where text.hasPrefix(box) {
      checked = value
      text.removeFirst(box.count)
    }
    return BaristaMarkdownListItem(number: group(3).flatMap(Int.init), depth: indent / 2, checked: checked, text: text)
  }

  private static func delimiterRow(_ line: String) -> [BaristaMarkdownAlignment]? {
    let row = cells(line.trimmingCharacters(in: .whitespaces))
    guard !row.isEmpty else { return nil }
    var alignments: [BaristaMarkdownAlignment] = []
    for cell in row {
      let dashes = cell.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
      guard !dashes.isEmpty, dashes.allSatisfy({ $0 == "-" }) else { return nil }
      switch (cell.hasPrefix(":"), cell.hasSuffix(":")) {
      case (true, true): alignments.append(.center)
      case (false, true): alignments.append(.trailing)
      default: alignments.append(.leading)
      }
    }
    return alignments
  }

  private static func cells(_ row: String) -> [String] {
    var body = Substring(row)
    if body.hasPrefix("|") { body = body.dropFirst() }
    if body.hasSuffix("|") && !body.hasSuffix("\\|") { body = body.dropLast() }
    var cells: [String] = []
    var current = ""
    var inCode = false
    var escaped = false
    for character in body {
      if escaped {
        current.append(character == "|" ? "|" : "\\\(character)")
        escaped = false
      } else if character == "\\" {
        escaped = true
      } else if character == "`" {
        inCode.toggle()
        current.append(character)
      } else if character == "|" && !inCode {
        cells.append(current.trimmingCharacters(in: .whitespaces))
        current = ""
      } else {
        current.append(character)
      }
    }
    cells.append(current.trimmingCharacters(in: .whitespaces))
    return cells
  }

  private static let imagePattern = try! NSRegularExpression(pattern: #"^!\[([^\]]*)\]\(<?([^)\s>]+)>?(?:\s+"[^"]*")?\)$"#)

  private static func standaloneImage(_ trimmed: String) -> BaristaMarkdownBlock? {
    let range = NSRange(trimmed.startIndex..., in: trimmed)
    guard let match = imagePattern.firstMatch(in: trimmed, range: range),
          let alt = Range(match.range(at: 1), in: trimmed),
          let source = Range(match.range(at: 2), in: trimmed)
    else { return nil }
    return .image(alt: String(trimmed[alt]), source: String(trimmed[source]))
  }
}
