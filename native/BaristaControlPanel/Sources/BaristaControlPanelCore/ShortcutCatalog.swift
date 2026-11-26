import Foundation

public struct Shortcut: Identifiable, Hashable {
  public var id: String { action + "|" + symbol }
  public var mods: [String]
  public var key: String
  public var action: String
  public var desc: String
  public var symbol: String
  public var requires: String?
  public var section: String
  /// The shell command skhd runs; empty when only the static parse found it.
  public var command: String
  /// False when the bar's Lua leaves it out of skhd on this Mac (its `requires` is not met).
  public var available: Bool

  public init(mods: [String], key: String, action: String, desc: String, symbol: String, requires: String? = nil,
              section: String = "Shortcuts", command: String = "", available: Bool = true) {
    self.mods = mods
    self.key = key
    self.action = action
    self.desc = desc
    self.symbol = symbol
    self.requires = requires
    self.section = section
    self.command = command
    self.available = available
  }

  public func matches(_ query: String) -> Bool {
    let needle = query.trimmingCharacters(in: .whitespaces)
    guard !needle.isEmpty else { return true }
    return [desc, symbol, key, action, command, section].contains { $0.localizedCaseInsensitiveContains(needle) }
  }
}

public enum ShortcutSource: String {
  case lua = "modules/shortcuts.lua (evaluated)"
  case staticParse = "modules/shortcuts.lua (parsed)"
  case json = "workflow_shortcuts.json"
  case none = "none"
}

/// Reads `modules/shortcuts.lua`. The panel asks Lua itself for the list
/// (so loops and computed commands are right) and falls back to parsing the
/// file, then to the generated `data/workflow_shortcuts*.json`.
public enum ShortcutCatalog {
  /// Prints every declared shortcut with its command as JSON. `list_all()`
  /// is the availability-filtered list skhd gets; `global` is everything.
  public static let luaProgram = #"""
  local CONFIG_DIR = os.getenv("BARISTA_CONFIG_DIR")
  package.path = package.path .. ";" .. CONFIG_DIR .. "/modules/?.lua;" .. CONFIG_DIR .. "/helpers/lib/?.lua"
  local shortcuts = require("shortcuts")
  local json = require("json")
  local available = {}
  for _, item in ipairs(shortcuts.list_all()) do available[item.action] = true end
  local out = {}
  for _, s in ipairs(shortcuts.global) do
    out[#out + 1] = {
      mods = s.mods, key = s.key, action = s.action, desc = s.desc, symbol = s.symbol,
      requires = s.requires, available = available[s.action] == true,
      command = shortcuts.get_command(s.action) or "",
    }
  end
  io.write(json.encode(out))
  """#

  public static func load(configDir: URL) async -> (shortcuts: [Shortcut], source: ShortcutSource) {
    let file = configDir.appendingPathComponent("modules/shortcuts.lua")
    let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    let parsed = parse(lua: text)
    let sections = Dictionary(parsed.map { ($0.action, $0.section) }, uniquingKeysWith: { first, _ in first })
    if let lua = Shell.which("lua"), !text.isEmpty {
      let result = await Shell.run(lua, ["-e", luaProgram], environment: ["BARISTA_CONFIG_DIR": configDir.path],
                                   currentDirectory: configDir)
      if result.ok, let evaluated = decodeEvaluated(result.output, sections: sections), !evaluated.isEmpty {
        return (evaluated, .lua)
      }
    }
    if !parsed.isEmpty { return (parsed, .staticParse) }
    for name in ["data/workflow_shortcuts.local.generated.json", "data/workflow_shortcuts.json"] {
      let list = parse(workflowJSON: configDir.appendingPathComponent(name))
      if !list.isEmpty { return (list, .json) }
    }
    return ([], .none)
  }

  static func decodeEvaluated(_ output: String, sections: [String: String]) -> [Shortcut]? {
    guard let start = output.firstIndex(of: "["),
          let parsed = try? JSONParser.parse(String(output[start...])),
          let items = parsed.value.arrayValue else { return nil }
    return items.compactMap { item -> Shortcut? in
      guard let action = item[["action"]]?.stringValue else { return nil }
      let mods = item[["mods"]]?.arrayValue?.compactMap(\.stringValue) ?? []
      return Shortcut(
        mods: mods,
        key: item[["key"]]?.textValue ?? "",
        action: action,
        desc: item[["desc"]]?.stringValue ?? action,
        symbol: item[["symbol"]]?.stringValue ?? "",
        requires: item[["requires"]]?.stringValue,
        section: sections[action] ?? section(forGenerated: action),
        command: item[["command"]]?.stringValue ?? "",
        available: item[["available"]]?.boolValue ?? true
      )
    }
  }

  static func section(forGenerated action: String) -> String {
    if action.hasPrefix("focus_space_") || action.hasPrefix("send_window_space_") { return "Spaces 1–10" }
    return "Other"
  }

  /// Every `{ mods = {...}, key = "...", ... }` entry, in any field order,
  /// filed under the `-- Section` comment above it.
  public static func parse(lua text: String) -> [Shortcut] {
    guard let tableStart = text.range(of: "shortcuts.global = {") else { return [] }
    let body = String(text[tableStart.upperBound...])
    let end = body.range(of: "\n}\n")?.lowerBound ?? body.endIndex
    let table = String(body[..<end])
    let block = try! NSRegularExpression(pattern: #"\{\s*mods\s*=\s*\{([^}]*)\}([^{}]*)\}"#)
    let field = try! NSRegularExpression(pattern: #"(\w+)\s*=\s*"([^"]*)""#)
    let quoted = try! NSRegularExpression(pattern: #""([^"]+)""#)
    let comment = try! NSRegularExpression(pattern: #"(?m)^\s*--\s*(.+?)\s*$"#)
    let ns = table as NSString
    let comments = comment.matches(in: table, range: NSRange(location: 0, length: ns.length))
      .map { ($0.range.location, ns.substring(with: $0.range(at: 1))) }
    return block.matches(in: table, range: NSRange(location: 0, length: ns.length)).compactMap { match in
      let modsText = ns.substring(with: match.range(at: 1))
      let mods = quoted.matches(in: modsText, range: NSRange(location: 0, length: (modsText as NSString).length))
        .map { (modsText as NSString).substring(with: $0.range(at: 1)) }
      let rest = ns.substring(with: match.range(at: 2))
      var fields: [String: String] = [:]
      for found in field.matches(in: rest, range: NSRange(location: 0, length: (rest as NSString).length)) {
        fields[(rest as NSString).substring(with: found.range(at: 1))] = (rest as NSString).substring(with: found.range(at: 2))
      }
      guard let key = fields["key"], let action = fields["action"] else { return nil }
      let section = comments.last { $0.0 < match.range.location }?.1 ?? "Shortcuts"
      return Shortcut(mods: mods, key: key, action: action, desc: fields["desc"] ?? action,
                      symbol: fields["symbol"] ?? "", requires: fields["requires"], section: section)
    }
  }

  /// `keymap[].section` / `items[].keys, description, action` from the generated reference.
  public static func parse(workflowJSON url: URL) -> [Shortcut] {
    guard let data = try? Data(contentsOf: url), let parsed = try? JSONParser.parse(data),
          let keymap = parsed.value[["keymap"]]?.arrayValue else { return [] }
    return keymap.flatMap { section -> [Shortcut] in
      let name = section[["section"]]?.stringValue ?? "Shortcuts"
      return (section[["items"]]?.arrayValue ?? []).map { item in
        let keys = item[["keys"]]?.stringValue ?? ""
        return Shortcut(mods: [], key: keys, action: item[["action"]]?.stringValue ?? "",
                        desc: item[["description"]]?.stringValue ?? "", symbol: keys,
                        requires: item[["requires"]]?.stringValue, section: name)
      }
    }
  }

  /// skhd syntax with a `# desc - symbol` comment per binding, as the
  /// Objective-C export wrote it. Bindings without a command are skipped.
  public static func skhdConfig(_ shortcuts: [Shortcut]) -> String {
    var lines = ["# Barista shortcuts exported by the Barista control panel", ""]
    for shortcut in shortcuts where !shortcut.command.isEmpty && shortcut.available {
      lines.append("# \(shortcut.desc) - \(shortcut.symbol)")
      lines.append("\(shortcut.mods.joined(separator: " + ")) - \(shortcut.key) : \(shortcut.command)")
      lines.append("")
    }
    return lines.joined(separator: "\n")
  }
}

extension Shortcut {
  /// Modifiers in a fixed order plus the key, so `{"alt","cmd"} p` and `{"cmd","alt"} P` match.
  public var combo: String {
    let order = ["hyper", "cmd", "ctrl", "alt", "shift", "fn"]
    let mods = Set(self.mods.map { $0.lowercased() })
    let sorted = order.filter(mods.contains) + mods.subtracting(order).sorted()
    return (sorted + [key.lowercased()]).joined(separator: "+")
  }
}

extension ShortcutCatalog {
  /// Combos bound more than once among the shortcuts skhd gets, with the shortcuts that share them.
  public static func conflicts(_ shortcuts: [Shortcut]) -> [String: [Shortcut]] {
    let active = shortcuts.filter { $0.available && !$0.mods.isEmpty }
    return Dictionary(grouping: active, by: \.combo).filter { $0.value.count > 1 }
  }
}

/// Workflow names `scripts/open_local_workflow.sh` accepts, read from its
/// `case` labels (`ghostty|terminal)` gives "ghostty").
public enum LauncherCatalog {
  public static func workflows(script text: String) -> [String] {
    let pattern = try! NSRegularExpression(pattern: #"(?m)^\s{2}([a-z0-9][a-z0-9-]*)(?:\|[a-z0-9|-]+)?\)\s*$"#)
    let ns = text as NSString
    var seen = Set<String>()
    return pattern.matches(in: text, range: NSRange(location: 0, length: ns.length))
      .map { ns.substring(with: $0.range(at: 1)) }
      .filter { seen.insert($0).inserted }
  }

  /// "lmstudio-status" -> "LM Studio Status" style titles.
  public static func title(_ workflow: String) -> String {
    let words: [String: String] = ["lmstudio": "LM Studio", "afs": "AFS", "ws": "WS", "z3ed": "z3ed",
                                   "scawfulbot": "scawfulbot", "halext": "Halext", "repo": "Repo"]
    return workflow.split(separator: "-").map { words[String($0)] ?? $0.capitalized }.joined(separator: " ")
  }
}
