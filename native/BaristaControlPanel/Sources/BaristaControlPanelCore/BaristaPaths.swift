import Foundation

/// Where Barista's files live, resolved the way the Objective-C
/// `ConfigurationManager` and the bar's Lua resolve them.
public struct BaristaPaths {
  public var environment: [String: String]
  /// `BARISTA_CONFIG_DIR`, else `~/.config/sketchybar`.
  public var configDir: URL
  public var stateURL: URL
  /// `BARISTA_DOCK_CONFIG`, else `$XDG_CONFIG_HOME/barista/dock.json`.
  public var dockURL: URL
  /// `$XDG_STATE_HOME/barista/control-panel-backups`, outside the repo.
  public var backupDir: URL

  public init(environment: [String: String] = ProcessInfo.processInfo.environment) {
    self.environment = environment
    let home = NSHomeDirectory()
    func value(_ key: String) -> String? {
      guard let raw = environment[key], !raw.isEmpty else { return nil }
      return Self.expand(raw)
    }
    configDir = URL(fileURLWithPath: value("BARISTA_CONFIG_DIR") ?? home + "/.config/sketchybar")
    stateURL = configDir.appendingPathComponent("state.json")
    let configHome = value("XDG_CONFIG_HOME") ?? home + "/.config"
    dockURL = URL(fileURLWithPath: value("BARISTA_DOCK_CONFIG") ?? configHome + "/barista/dock.json")
    let stateHome = value("XDG_STATE_HOME") ?? home + "/.local/state"
    backupDir = URL(fileURLWithPath: value("BARISTA_PANEL_BACKUP_DIR") ?? stateHome + "/barista/control-panel-backups")
  }

  public static func expand(_ path: String) -> String {
    (path as NSString).expandingTildeInPath
  }

  public static func abbreviate(_ path: String) -> String {
    (path as NSString).abbreviatingWithTildeInPath
  }

  public func config(_ relative: String) -> URL {
    configDir.appendingPathComponent(relative)
  }

  /// A path from state.json: `~/` and absolute paths as-is, others under the config dir.
  public func resolve(_ raw: String) -> URL? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    if trimmed.hasPrefix("~/") || trimmed.hasPrefix("/") { return URL(fileURLWithPath: Self.expand(trimmed)) }
    return configDir.appendingPathComponent(trimmed)
  }

  /// `BARISTA_SCRIPTS_DIR`, then `paths.scripts_dir` (or `paths.scripts`),
  /// then `<config>/scripts`, then the legacy `~/.config/scripts`.
  public func scriptsDir(state: JSONValue) -> URL {
    let fm = FileManager.default
    if let env = environment["BARISTA_SCRIPTS_DIR"], !env.isEmpty { return URL(fileURLWithPath: Self.expand(env)) }
    for key in ["scripts_dir", "scripts"] {
      if let override = state[["paths", key]]?.stringValue, !override.isEmpty {
        return URL(fileURLWithPath: Self.expand(override))
      }
    }
    let configScripts = configDir.appendingPathComponent("scripts")
    var isDir: ObjCBool = false
    if fm.fileExists(atPath: configScripts.path, isDirectory: &isDir), isDir.boolValue { return configScripts }
    let legacy = URL(fileURLWithPath: NSHomeDirectory() + "/.config/scripts")
    if fm.fileExists(atPath: legacy.path, isDirectory: &isDir), isDir.boolValue { return legacy }
    return configScripts
  }

  /// `BARISTA_CODE_DIR`, then `paths.code_dir` (or `paths.code`), then `~/src`.
  public func codeDir(state: JSONValue) -> URL {
    if let env = environment["BARISTA_CODE_DIR"], !env.isEmpty { return URL(fileURLWithPath: Self.expand(env)) }
    for key in ["code_dir", "code"] {
      if let override = state[["paths", key]]?.stringValue, !override.isEmpty {
        return URL(fileURLWithPath: Self.expand(override))
      }
    }
    return URL(fileURLWithPath: NSHomeDirectory() + "/src")
  }
}
