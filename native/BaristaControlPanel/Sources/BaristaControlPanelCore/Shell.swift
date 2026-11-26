import Foundation

public struct ShellResult: Equatable {
  public var status: Int32
  public var output: String

  public init(status: Int32, output: String) {
    self.status = status
    self.output = output
  }

  public var ok: Bool { status == 0 }

  /// Output on one line, shortened for a toast.
  public func summary(limit: Int = 200) -> String {
    let joined = output
      .split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
      .joined(separator: " · ")
    return joined.count > limit ? String(joined.prefix(limit)) + "…" : joined
  }
}

/// Runs Barista's scripts and helpers. Apps opened from the Dock or the bar
/// get a bare PATH, so Homebrew and `~/.local/bin` are added in front.
public enum Shell {
  public static var environment: [String: String] = {
    var env = ProcessInfo.processInfo.environment
    let home = NSHomeDirectory()
    let extra = ["/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin", home + "/.local/bin"]
    let current = (env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":").map(String.init)
    env["PATH"] = (extra.filter { !current.contains($0) } + current).joined(separator: ":")
    return env
  }()

  public static func isExecutable(_ url: URL) -> Bool {
    FileManager.default.isExecutableFile(atPath: url.path)
  }

  /// The first executable named `command` on the augmented PATH.
  public static func which(_ command: String) -> String? {
    if command.contains("/") { return FileManager.default.isExecutableFile(atPath: command) ? command : nil }
    for dir in (environment["PATH"] ?? "").split(separator: ":") {
      let candidate = "\(dir)/\(command)"
      if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
    }
    return nil
  }

  /// Runs to completion off the main thread, collecting stdout and stderr together.
  public static func run(_ executable: String, _ arguments: [String] = [], environment extra: [String: String] = [:],
                         currentDirectory: URL? = nil) async -> ShellResult {
    await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment.merging(extra) { $1 }
        if let currentDirectory { process.currentDirectoryURL = currentDirectory }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        do {
          try process.run()
        } catch {
          continuation.resume(returning: ShellResult(status: -1, output: "\(executable): \(error.localizedDescription)"))
          return
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        continuation.resume(returning: ShellResult(status: process.terminationStatus,
                                                   output: String(decoding: data, as: UTF8.self)))
      }
    }
  }

  /// Runs a script with bash, as the Objective-C command bus did.
  public static func bash(_ script: URL, _ arguments: [String] = [], environment extra: [String: String] = [:]) async -> ShellResult {
    guard FileManager.default.fileExists(atPath: script.path) else {
      return ShellResult(status: 127, output: "Not found: \(BaristaPaths.abbreviate(script.path))")
    }
    return await run("/bin/bash", [script.path] + arguments, environment: extra)
  }

  /// Starts a process without waiting for it; its output goes to `log`.
  @discardableResult
  public static func launch(_ executable: String, _ arguments: [String] = [], environment extra: [String: String] = [:],
                            log: URL? = nil) -> String? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.environment = environment.merging(extra) { $1 }
    process.standardInput = FileHandle.nullDevice
    if let log, FileManager.default.fileExists(atPath: log.path) || FileManager.default.createFile(atPath: log.path, contents: nil),
       let handle = try? FileHandle(forWritingTo: log) {
      handle.seekToEndOfFile()
      process.standardOutput = handle
      process.standardError = handle
    } else {
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
    }
    do {
      try process.run()
      return nil
    } catch {
      return "\(BaristaPaths.abbreviate(executable)): \(error.localizedDescription)"
    }
  }
}

/// The running bar.
public enum SketchyBar {
  /// `BARISTA_SKETCHYBAR_BIN` or `SKETCHYBAR_BIN`, then PATH, then Homebrew's prefixes.
  public static func binary(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
    let fm = FileManager.default
    for key in ["BARISTA_SKETCHYBAR_BIN", "SKETCHYBAR_BIN"] {
      if let candidate = environment[key], !candidate.isEmpty, fm.isExecutableFile(atPath: candidate) { return candidate }
    }
    if let found = Shell.which("sketchybar") { return found }
    for candidate in ["/opt/homebrew/opt/sketchybar/bin/sketchybar", "/opt/homebrew/bin/sketchybar",
                      "/usr/local/opt/sketchybar/bin/sketchybar", "/usr/local/bin/sketchybar"]
    where fm.isExecutableFile(atPath: candidate) {
      return candidate
    }
    return "/opt/homebrew/bin/sketchybar"
  }

  /// `sketchybar --reload`, the apply step the Objective-C command bus ran after saves.
  public static func reload() async -> ShellResult {
    await Shell.run(binary(), ["--reload"])
  }
}
