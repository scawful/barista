import Foundation

/// A theme in `themes/*.lua`: `NAME = 0xAARRGGBB` palette entries, lowercase
/// widget colors, and `bg` inside the `bar = { }` block.
public struct Theme: Identifiable, Hashable {
  public var id: String { name }
  public let name: String
  public let url: URL
  /// The first comment line, e.g. "Mocha Coffee Theme".
  public let title: String?
  public let barBackground: RGBA?
  public let palette: [(name: String, color: RGBA)]
  /// Lowercase top-level colors the bar uses for widget backgrounds (`clock`, `volume`, `battery`).
  public var widgets: [String: RGBA] = [:]

  public static func == (lhs: Theme, rhs: Theme) -> Bool { lhs.url == rhs.url }
  public func hash(into hasher: inout Hasher) { hasher.combine(url) }

  /// Swatches: the four contract colors first, then the rest by name.
  public var swatches: [(name: String, color: RGBA)] {
    let priority = ["BG_PRI_COLR", "BG_SEC_COLR", "WHITE", "DARK_WHITE"]
    let first = priority.compactMap { key in palette.first { $0.name == key } }
    let rest = palette.filter { !priority.contains($0.name) }.sorted { $0.name < $1.name }
    return first + rest
  }

  public func color(_ name: String) -> RGBA? {
    palette.first { $0.name == name }?.color
  }
}

public enum ThemeCatalog {
  public static func themes(in directory: URL) -> [Theme] {
    let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    return files
      .filter { $0.pathExtension == "lua" && $0.lastPathComponent != "theme.local.lua" }
      .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
      .compactMap { url in
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return parse(text, name: url.deletingPathExtension().lastPathComponent, url: url)
      }
  }

  public static func parse(_ text: String, name: String, url: URL) -> Theme {
    let entry = try! NSRegularExpression(pattern: #"^([A-Za-z0-9_]+)\s*=\s*"?(0x[0-9A-Fa-f]{8})"?"#)
    let barBG = try! NSRegularExpression(pattern: #"\bbg\s*=\s*"?(0x[0-9A-Fa-f]{8})"?"#)
    var title: String?
    var bar: RGBA?
    var palette: [(name: String, color: RGBA)] = []
    var widgets: [String: RGBA] = [:]
    var inBar = false
    for rawLine in text.components(separatedBy: .newlines) {
      var line = rawLine
      if let comment = line.range(of: "--") {
        if title == nil, line.trimmingCharacters(in: .whitespaces).hasPrefix("--") {
          let candidate = line[comment.upperBound...].trimmingCharacters(in: .whitespaces)
          if !candidate.isEmpty { title = candidate }
        }
        line = String(line[..<comment.lowerBound])
      }
      line = line.trimmingCharacters(in: .whitespaces)
      guard !line.isEmpty else { continue }
      let range = NSRange(line.startIndex..., in: line)
      if inBar {
        if let match = barBG.firstMatch(in: line, range: range), let hex = Range(match.range(at: 1), in: line) {
          bar = RGBA(hex: String(line[hex]))
        }
        if line.contains("}") { inBar = false }
        continue
      }
      if line.range(of: #"^bar\s*=\s*\{"#, options: .regularExpression) != nil {
        if let match = barBG.firstMatch(in: line, range: range), let hex = Range(match.range(at: 1), in: line) {
          bar = RGBA(hex: String(line[hex]))
        }
        inBar = !line.contains("}")
        continue
      }
      if let match = entry.firstMatch(in: line, range: range),
         let key = Range(match.range(at: 1), in: line), let hex = Range(match.range(at: 2), in: line),
         let color = RGBA(hex: String(line[hex])) {
        let name = String(line[key])
        if name == name.uppercased() { palette.append((name, color)) } else { widgets[name] = color }
      }
    }
    return Theme(name: name, url: url, title: title, barBackground: bar, palette: palette, widgets: widgets)
  }
}
