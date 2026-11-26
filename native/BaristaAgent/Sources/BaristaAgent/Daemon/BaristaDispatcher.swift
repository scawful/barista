import BaristaCore
import Darwin
import Foundation

public struct BaristaDispatcherConfig: Sendable {
  public var home: String
  public var runsDir: String
  public var baristaRoot: String
  public var noLocalProbe: Bool
  public var approvalsDBOverride: String?
  public var finishExecutable: String

  public init(
    home: String,
    runsDir: String,
    baristaRoot: String,
    noLocalProbe: Bool = false,
    approvalsDBOverride: String? = nil,
    finishExecutable: String = CommandLine.arguments.first ?? "barista-agent"
  ) {
    self.home = home
    self.runsDir = runsDir
    self.baristaRoot = baristaRoot
    self.noLocalProbe = noLocalProbe
    self.approvalsDBOverride = approvalsDBOverride
    self.finishExecutable = finishExecutable
  }

  public static func fromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment) -> BaristaDispatcherConfig {
    let fm = FileManager.default
    let home = (env["BARISTA_AGENTS_HOME"].flatMap { $0.isEmpty ? nil : $0 })
      ?? fm.homeDirectoryForCurrentUser.path
    let runsDir = (env["BARISTA_HUB_RUNS_DIR"].flatMap { $0.isEmpty ? nil : $0 })
      ?? URL(fileURLWithPath: home).appendingPathComponent(".local/state/barista/runs").path

    let detectedRoot: String
    if let explicit = env["BARISTA_ROOT"], !explicit.isEmpty {
      detectedRoot = explicit
    } else {
      let defaultRoot = URL(fileURLWithPath: home).appendingPathComponent("src/lab/barista").path
      if fm.fileExists(atPath: URL(fileURLWithPath: defaultRoot).appendingPathComponent("scripts/agy_sdk_runner.py").path) {
        detectedRoot = defaultRoot
      } else {
        detectedRoot = fm.currentDirectoryPath
      }
    }

    return BaristaDispatcherConfig(
      home: home,
      runsDir: runsDir,
      baristaRoot: detectedRoot,
      noLocalProbe: env["BARISTA_DISPATCH_NO_LOCAL_PROBE"] == "1" || env["BARISTA_AGENTS_NO_LOCAL_PROBE"] == "1",
      approvalsDBOverride: env["BARISTA_APPROVALS_DB"],
      finishExecutable: resolveFinishExecutable(env: env, root: detectedRoot)
    )
  }

  private static func resolveFinishExecutable(env: [String: String], root: String) -> String {
    let fm = FileManager.default
    if let argv0 = CommandLine.arguments.first, fm.isExecutableFile(atPath: argv0) {
      return URL(fileURLWithPath: argv0).resolvingSymlinksInPath().path
    }
    let home = env["HOME"] ?? fm.homeDirectoryForCurrentUser.path
    let candidates = [
      "\(home)/.cache/barista-agent/release/barista-agent",
      "\(home)/.local/bin/barista-agent",
      "\(root)/native/BaristaAgent/.build/release/barista-agent",
      "\(root)/native/BaristaAgent/.build/debug/barista-agent",
    ]
    return candidates.first { fm.isExecutableFile(atPath: $0) } ?? "barista-agent"
  }
}

public struct BaristaDispatchRequest: Codable, Sendable {
  public var provider: String?
  public var prompt: String
  public var cwd: String?
  public var title: String?
  public var model: String?
  public var mode: String?
  public var files: [String]?
  public var dryRun: Bool?

  enum CodingKeys: String, CodingKey {
    case provider
    case prompt
    case cwd
    case title
    case model
    case mode
    case files
    case dryRun = "dry_run"
  }

  public init(
    provider: String? = nil,
    prompt: String,
    cwd: String? = nil,
    title: String? = nil,
    model: String? = nil,
    mode: String? = nil,
    files: [String]? = nil,
    dryRun: Bool? = nil
  ) {
    self.provider = provider
    self.prompt = prompt
    self.cwd = cwd
    self.title = title
    self.model = model
    self.mode = mode
    self.files = files
    self.dryRun = dryRun
  }
}

public enum BaristaDispatchError: Error, LocalizedError {
  case invalidRequest(String)
  case providerUnavailable(String)
  case runNotFound(String)
  case executionFailed(String)

  public var errorDescription: String? {
    switch self {
    case .invalidRequest(let msg): return msg
    case .providerUnavailable(let msg): return msg
    case .runNotFound(let msg): return msg
    case .executionFailed(let msg): return msg
    }
  }
}

public enum BaristaTailscale {
  public static func tailscaleBinary() -> String? {
    let fm = FileManager.default
    let candidates = [
      "/opt/homebrew/bin/tailscale",
      "/usr/local/bin/tailscale",
      "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
    ]
    return candidates.first { fm.isExecutableFile(atPath: $0) }
  }

  public static func tailscaleIP() -> String? {
    if let ifaceIP = tailscaleIPFromInterfaces() {
      return ifaceIP
    }
    guard let bin = tailscaleBinary() else { return nil }
    let out = runQuick(bin, args: ["ip", "-4"], timeout: 1.5)
    guard out.exitCode == 0 else { return nil }
    for line in out.stdout.split(separator: "\n") {
      let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
      if isTailscaleIPv4(trimmed) {
        return trimmed
      }
    }
    return nil
  }

  public static func lanIPv4() -> String? {
    var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&ifaddrPtr) == 0, let firstAddr = ifaddrPtr else { return nil }
    defer { freeifaddrs(firstAddr) }

    var matches: [(index: Int, ip: String)] = []
    var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr
    while let ifa = cursor {
      defer { cursor = ifa.pointee.ifa_next }
      let flags = Int32(ifa.pointee.ifa_flags)
      guard (flags & IFF_UP) != 0,
            (flags & IFF_RUNNING) != 0,
            (flags & IFF_LOOPBACK) == 0,
            let namePtr = ifa.pointee.ifa_name,
            let sa = ifa.pointee.ifa_addr,
            sa.pointee.sa_family == UInt8(AF_INET)
      else { continue }
      let name = String(cString: namePtr)
      guard name.hasPrefix("en") else { continue }
      guard let ip = ipv4Address(from: sa), BaristaPairing.isPrivateLANIPv4(ip) else { continue }
      let ifaceIndex = Int(name.dropFirst(2)) ?? Int.max
      matches.append((index: ifaceIndex, ip: ip))
    }
    matches.sort { $0.index < $1.index }
    return matches.first?.ip
  }

  private static func tailscaleIPFromInterfaces() -> String? {
    var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&ifaddrPtr) == 0, let firstAddr = ifaddrPtr else { return nil }
    defer { freeifaddrs(firstAddr) }
    var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr
    while let ifa = cursor {
      defer { cursor = ifa.pointee.ifa_next }
      guard let sa = ifa.pointee.ifa_addr,
            sa.pointee.sa_family == UInt8(AF_INET),
            let ip = ipv4Address(from: sa),
            isTailscaleIPv4(ip)
      else { continue }
      return ip
    }
    return nil
  }

  private static func ipv4Address(from sa: UnsafePointer<sockaddr>) -> String? {
    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
    let res = getnameinfo(
      sa,
      socklen_t(sa.pointee.sa_len),
      &hostname,
      socklen_t(hostname.count),
      nil,
      0,
      NI_NUMERICHOST
    )
    guard res == 0 else { return nil }
    let ip = String(cString: hostname).trimmingCharacters(in: .whitespacesAndNewlines)
    return ip.isEmpty ? nil : ip
  }

  public static func magicDNS() -> String? {
    guard let bin = tailscaleBinary() else { return nil }
    let out = runQuick(bin, args: ["status", "--json"], timeout: 2.0)
    guard out.exitCode == 0,
          let data = out.stdout.data(using: .utf8),
          let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let selfInfo = obj["Self"] as? [String: Any],
          let dnsName = selfInfo["DNSName"] as? String
    else { return nil }
    let clean = dnsName.trimmingCharacters(in: CharacterSet(charactersIn: ".\n\r "))
    return clean.isEmpty ? nil : clean
  }

  public static func hostName() -> String {
    let sc = runQuick("/usr/sbin/scutil", args: ["--get", "ComputerName"], timeout: 1.0)
    let clean = sc.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    if sc.exitCode == 0 && !clean.isEmpty {
      return clean
    }
    return ProcessInfo.processInfo.hostName
  }

  public static func localHostname() -> String? {
    normalizeLocalHostname(hostName())
  }

  public static func normalizeLocalHostname(_ raw: String) -> String? {
    var clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if clean.lowercased().hasSuffix(".local") {
      clean = String(clean.dropLast(".local".count))
    }
    clean = clean.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    guard !clean.isEmpty else { return nil }

    var normalized = ""
    var lastWasHyphen = false
    for scalar in clean.unicodeScalars {
      if CharacterSet.alphanumerics.contains(scalar) {
        normalized.unicodeScalars.append(scalar)
        lastWasHyphen = false
      } else if scalar == "'" || scalar == "\u{2019}" {
        continue
      } else if !lastWasHyphen && !normalized.isEmpty {
        normalized.append("-")
        lastWasHyphen = true
      }
    }
    let hostLabel = normalized.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    guard !hostLabel.isEmpty else { return nil }
    return "\(hostLabel).local"
  }

  public static func isTailscaleIPv4(_ candidate: String) -> Bool {
    BaristaPairing.isTailscaleIPv4(candidate)
  }

  fileprivate static func runQuick(_ exe: String, args: [String], timeout: TimeInterval) -> (exitCode: Int32, stdout: String) {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: exe)
    proc.arguments = args
    let pipe = Pipe()
    proc.standardOutput = pipe
    proc.standardError = FileHandle.nullDevice
    do { try proc.run() } catch { return (-1, "") }
    let deadline = Date().addingTimeInterval(timeout)
    while proc.isRunning && Date() < deadline {
      Thread.sleep(forTimeInterval: 0.01)
    }
    if proc.isRunning { proc.terminate() }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    proc.waitUntilExit()
    return (proc.terminationStatus, String(decoding: data, as: UTF8.self))
  }
}

private struct ProbedProvider {
  var entry: ProviderEntry
  var binary: String?
}

public final class BaristaDispatcher {
  public let config: BaristaDispatcherConfig
  public var onMutation: (@Sendable (String, String?) -> Void)?
  private let fm = FileManager.default
  private let ioLock = NSLock()

  public init(config: BaristaDispatcherConfig = .fromEnvironment()) {
    self.config = config
  }

  public func probeProviders() -> [ProviderEntry] {
    probeDetailedProviders().map(\.entry)
  }

  public func resolveProvider(_ requested: String?, providers: [ProviderEntry]? = nil) -> ProviderEntry? {
    if let providers {
      let clean = requested?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
      if !clean.isEmpty && clean != "auto",
         let exact = providers.first(where: { $0.id.lowercased() == clean }) {
        return exact
      }
      for candidate in ["agy-sdk", "claude", "codex", "cursor", "local", "agy"] {
        if let hit = providers.first(where: { $0.id == candidate && $0.available }) {
          return hit
        }
      }
      return providers.first(where: \.available) ?? providers.first
    }
    return resolveDetailed(requested, probed: probeDetailedProviders())?.entry
  }

  private func probeDetailedProviders() -> [ProbedProvider] {
    let env = mergedEnvironment()
    var providers: [ProbedProvider] = []

    let sdkRunner = URL(fileURLWithPath: config.baristaRoot).appendingPathComponent("scripts/agy_sdk_runner.py").path
    let sdkPython = sdkPythonPath()
    let hasGeminiKey = !(env["GEMINI_API_KEY"] ?? "").isEmpty || !(env["GOOGLE_API_KEY"] ?? "").isEmpty
    let sdkReady = sdkPython != nil && fm.fileExists(atPath: sdkRunner) && hasGeminiKey
    let sdkDetail: String
    if sdkPython == nil {
      sdkDetail = "Missing agy-sdk-venv"
    } else if !fm.fileExists(atPath: sdkRunner) {
      sdkDetail = "Missing scripts/agy_sdk_runner.py"
    } else if !hasGeminiKey {
      sdkDetail = "GEMINI_API_KEY not set"
    } else {
      sdkDetail = "Ready"
    }
    providers.append(ProbedProvider(
      entry: ProviderEntry(
        id: "agy-sdk",
        label: "Gemini",
        available: sdkReady,
        detail: sdkDetail,
        kind: "sdk",
        backend: sdkPython,
        models: ["gemini-3-flash-preview", "gemini-2.5-pro", "gemini-2.5-flash"]
      ),
      binary: sdkPython
    ))

    let claudeBin = findBinary(["claude"], extraPaths: [
      "\(config.home)/.local/bin/claude",
      "\(config.home)/.npm-global/bin/claude",
      "/opt/homebrew/bin/claude",
      "/usr/local/bin/claude",
    ])
    providers.append(ProbedProvider(
      entry: ProviderEntry(
        id: "claude",
        label: "Claude Code",
        available: claudeBin != nil,
        detail: claudeBin != nil ? "Ready" : "claude CLI not found",
        kind: "cli",
        backend: claudeBin,
        models: ["claude-sonnet-4-5", "claude-opus-4-1", "claude-haiku-3-5"]
      ),
      binary: claudeBin
    ))

    let codexBin = findBinary(["codex"], extraPaths: [
      "\(config.home)/.local/bin/codex",
      "\(config.home)/.npm-global/bin/codex",
      "/opt/homebrew/bin/codex",
      "/usr/local/bin/codex",
    ])
    providers.append(ProbedProvider(
      entry: ProviderEntry(
        id: "codex",
        label: "Codex CLI",
        available: codexBin != nil,
        detail: codexBin != nil ? "Ready" : "codex CLI not found",
        kind: "cli",
        backend: codexBin,
        models: ["gpt-5.4", "gpt-5.3-codex", "gpt-5-mini"]
      ),
      binary: codexBin
    ))

    let cursorBin = findBinary(["cursor-agent"], extraPaths: [
      "\(config.home)/.local/bin/cursor-agent",
      "/opt/homebrew/bin/cursor-agent",
      "/usr/local/bin/cursor-agent",
    ])
    providers.append(ProbedProvider(
      entry: ProviderEntry(
        id: "cursor",
        label: "Cursor Agent",
        available: cursorBin != nil,
        detail: cursorBin != nil ? "Ready" : "cursor-agent CLI not found",
        kind: "cli",
        backend: cursorBin,
        models: ["auto", "claude-4.5-sonnet", "gpt-5"]
      ),
      binary: cursorBin
    ))

    let agyBin = findBinary(["agy"], extraPaths: [
      "\(config.home)/src/config/dotfiles/bin/agy",
      "/Users/scawful/src/config/dotfiles/bin/agy",
      "\(config.home)/.gemini/antigravity/bin/agy",
      "\(config.home)/.antigravity/antigravity/bin/agy",
      "/opt/homebrew/bin/agy",
      "/usr/local/bin/agy",
    ])
    providers.append(ProbedProvider(
      entry: ProviderEntry(
        id: "agy",
        label: "agy",
        available: agyBin != nil,
        detail: agyBin != nil ? "Ready" : "agy CLI not found",
        kind: "ide",
        backend: agyBin,
        models: []
      ),
      binary: agyBin
    ))

    var localModels: [String] = []
    var localDetail = config.noLocalProbe ? "Local probe disabled" : "No local model server responding"
    if !config.noLocalProbe {
      if let lms = fetchJSONModels("http://127.0.0.1:1234/v1/models", keyPath: "data", field: "id"), !lms.isEmpty {
        localModels.append(contentsOf: lms)
        localDetail = "LM Studio (\(lms.count) loaded)"
      } else if let ollama = fetchJSONModels("http://127.0.0.1:11434/api/tags", keyPath: "models", field: "name"), !ollama.isEmpty {
        localModels.append(contentsOf: ollama)
        localDetail = "Ollama (\(ollama.count) models)"
      }
    }
    let localReady = !localModels.isEmpty && sdkPython != nil && fm.fileExists(atPath: sdkRunner)
    providers.append(ProbedProvider(
      entry: ProviderEntry(
        id: "local",
        label: "Local Model",
        available: localReady,
        detail: localReady ? localDetail : (!localModels.isEmpty ? "Missing agy_sdk_runner.py" : localDetail),
        kind: "local",
        backend: sdkPython,
        models: localModels
      ),
      binary: sdkPython
    ))

    return providers
  }

  private func resolveDetailed(_ requested: String?, probed: [ProbedProvider]) -> ProbedProvider? {
    let clean = requested?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
    if !clean.isEmpty && clean != "auto" {
      if let exact = probed.first(where: { $0.entry.id.lowercased() == clean }) {
        return exact
      }
    }
    for candidate in ["agy-sdk", "claude", "codex", "cursor", "local", "agy"] {
      if let hit = probed.first(where: { $0.entry.id == candidate && $0.entry.available }) {
        return hit
      }
    }
    return probed.first(where: \.entry.available) ?? probed.first
  }

  public func buildCommand(
    provider: ProviderEntry,
    mode: String,
    promptFile: String,
    promptText: String,
    cwd: String,
    model: String?,
    files: [String],
    runID: String
  ) throws -> [String] {
    let cleanMode = mode.isEmpty ? "headless" : mode
    let effectiveModel = model?.trimmingCharacters(in: .whitespacesAndNewlines)

    switch provider.id {
    case "agy-sdk", "local":
      guard let py = provider.backend ?? sdkPythonPath() else {
        throw BaristaDispatchError.providerUnavailable("agy-sdk python runtime unavailable")
      }
      let runner = URL(fileURLWithPath: config.baristaRoot).appendingPathComponent("scripts/agy_sdk_runner.py").path
      var cmd = [py, runner, "--provider", provider.id, "--cwd", cwd, "--prompt-file", promptFile, "--run-id", runID]
      if let effectiveModel, !effectiveModel.isEmpty {
        cmd.append(contentsOf: ["--model", effectiveModel])
      }
      if !files.isEmpty {
        cmd.append("--files")
        cmd.append(contentsOf: files)
      }
      return cmd

    case "claude":
      guard let bin = provider.backend else {
        throw BaristaDispatchError.providerUnavailable("claude CLI not found")
      }
      var cmd = [bin]
      if cleanMode != "interactive" {
        cmd.append(contentsOf: ["-p", promptText, "--permission-mode", "bypassPermissions"])
      } else {
        cmd.append(promptText)
      }
      if let effectiveModel, !effectiveModel.isEmpty {
        cmd.append(contentsOf: ["--model", effectiveModel])
      }
      return cmd

    case "codex":
      guard let bin = provider.backend else {
        throw BaristaDispatchError.providerUnavailable("codex CLI not found")
      }
      var cmd = [bin]
      if cleanMode != "interactive" {
        cmd.append(contentsOf: ["exec", "--full-auto", "-C", cwd])
        if let effectiveModel, !effectiveModel.isEmpty {
          cmd.append(contentsOf: ["-m", effectiveModel])
        }
        cmd.append(promptText)
      } else {
        cmd.append(contentsOf: ["-C", cwd])
        if let effectiveModel, !effectiveModel.isEmpty {
          cmd.append(contentsOf: ["-m", effectiveModel])
        }
        cmd.append(promptText)
      }
      return cmd

    case "cursor":
      guard let bin = provider.backend else {
        throw BaristaDispatchError.providerUnavailable("cursor-agent CLI not found")
      }
      var cmd = [bin, "-p", promptText]
      if let effectiveModel, !effectiveModel.isEmpty {
        cmd.append(contentsOf: ["--model", effectiveModel])
      }
      return cmd

    case "agy":
      guard let bin = provider.backend else {
        throw BaristaDispatchError.providerUnavailable("agy CLI not found")
      }
      var cmd = [bin, "-p", promptText, "--add-dir", cwd, "--mode", "auto"]
      if let effectiveModel, !effectiveModel.isEmpty {
        cmd.append(contentsOf: ["--model", effectiveModel])
      }
      return cmd

    default:
      throw BaristaDispatchError.providerUnavailable("Unsupported provider: \(provider.id)")
    }
  }

  public func dispatch(_ request: BaristaDispatchRequest) throws -> ManagedRunEntry {
    try launchRun(request, commandOverride: nil)
  }

  public func steerAntigravity(conversationID: String, message: String, cwd: String?) throws -> ManagedRunEntry {
    let cid = conversationID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cid.isEmpty else {
      throw BaristaDispatchError.invalidRequest("conversation_id cannot be empty")
    }
    let cleanMsg = message.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleanMsg.isEmpty else {
      throw BaristaDispatchError.invalidRequest("message cannot be empty")
    }
    let probed = probeDetailedProviders()
    guard let agyProvider = probed.first(where: { $0.entry.id == "agy" && $0.entry.available }),
          let agyBin = agyProvider.binary else {
      throw BaristaDispatchError.providerUnavailable("agy CLI not found")
    }
    let preview = String((cleanMsg.split(separator: "\n").first ?? Substring(cleanMsg)).prefix(48))
    let req = BaristaDispatchRequest(
      provider: "agy",
      prompt: cleanMsg,
      cwd: cwd,
      title: "Steer agy: \(preview)",
      mode: "headless",
      dryRun: false
    )
    return try launchRun(req, commandOverride: [agyBin, "-r", cid, "-p", cleanMsg, "--mode", "auto"])
  }

  private func launchRun(_ request: BaristaDispatchRequest, commandOverride: [String]?) throws -> ManagedRunEntry {
    let prompt = request.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !prompt.isEmpty else {
      throw BaristaDispatchError.invalidRequest("prompt cannot be empty")
    }

    let resolvedCwd = expandPath(request.cwd?.isEmpty == false ? request.cwd! : config.baristaRoot)
    var isDir: ObjCBool = false
    guard fm.fileExists(atPath: resolvedCwd, isDirectory: &isDir), isDir.boolValue else {
      throw BaristaDispatchError.invalidRequest("cwd does not exist: \(resolvedCwd)")
    }

    let probed = probeDetailedProviders()
    guard let chosen = resolveDetailed(request.provider, probed: probed) else {
      throw BaristaDispatchError.providerUnavailable("No provider available")
    }
    let provider = chosen.entry
    let dryRun = request.dryRun ?? false
    if !provider.available && !dryRun {
      throw BaristaDispatchError.providerUnavailable("\(provider.id): \(provider.detail)")
    }

    try fm.createDirectory(atPath: config.runsDir, withIntermediateDirectories: true)

    let runID = makeRunID()
    let mode = (request.mode?.isEmpty == false) ? request.mode! : "headless"
    let files = request.files ?? []
    let title = (request.title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
      ? request.title!.trimmingCharacters(in: .whitespacesAndNewlines)
      : String((prompt.split(separator: "\n").first ?? Substring(prompt)).prefix(64))

    let runsURL = URL(fileURLWithPath: config.runsDir)
    let promptURL = runsURL.appendingPathComponent("\(runID).prompt.txt")
    let scriptURL = runsURL.appendingPathComponent("\(runID).sh")
    let logURL = runsURL.appendingPathComponent("\(runID).log")
    let nowStr = isoNow()

    try prompt.write(to: promptURL, atomically: true, encoding: .utf8)

    let command: [String]
    if let commandOverride {
      command = commandOverride
    } else if provider.available {
      command = try buildCommand(
        provider: provider,
        mode: mode,
        promptFile: promptURL.path,
        promptText: prompt,
        cwd: resolvedCwd,
        model: request.model,
        files: files,
        runID: runID
      )
    } else {
      command = [provider.id, "--dry-run"]
    }

    let wrapper = buildWrapperScript(runID: runID, command: command, cwd: resolvedCwd, logPath: logURL.path)
    try wrapper.write(to: scriptURL, atomically: true, encoding: .utf8)
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

    let tmuxName = "barista-\(runID)"
    var run = ManagedRunEntry(
      runID: runID,
      provider: provider.id,
      app: provider.displayTitle,
      backend: "swift-daemon",
      model: request.model ?? "",
      mode: mode,
      title: title,
      cwd: resolvedCwd,
      tmux: "",
      logPath: logURL.path,
      promptFile: promptURL.path,
      files: files,
      status: dryRun ? "dry_run" : "running",
      needs: "",
      startedAt: nowStr,
      updatedAt: nowStr,
      finishedAt: dryRun ? nowStr : nil,
      exitCode: dryRun ? 0 : nil,
      error: nil,
      command: command,
      alive: !dryRun,
      replies: [],
      usage: nil
    )

    if !dryRun {
      if let tmuxBin = findBinary(["tmux"], extraPaths: ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux"]) {
        let launch = BaristaTailscale.runQuick(
          tmuxBin,
          args: ["new-session", "-d", "-s", tmuxName, scriptURL.path],
          timeout: 3.0
        )
        if launch.exitCode == 0 {
          run.tmux = tmuxName
          run.alive = true
        } else {
          try spawnDetachedProcess(scriptPath: scriptURL.path)
        }
      } else {
        try spawnDetachedProcess(scriptPath: scriptURL.path)
      }
    }

    try writeRunRecord(run)
    onMutation?("run_started", runID)
    return run
  }

  public func listRuns(limit: Int = 40, statusFilter: String? = nil) -> [ManagedRunEntry] {
    let dirURL = URL(fileURLWithPath: config.runsDir)
    guard let files = try? fm.contentsOfDirectory(
      at: dirURL,
      includingPropertiesForKeys: [.contentModificationDateKey],
      options: [.skipsHiddenFiles]
    ) else {
      return []
    }
    var entries: [ManagedRunEntry] = []
    let decoder = JSONDecoder()

    for url in files where url.pathExtension == "json" {
      guard let data = try? Data(contentsOf: url),
            var run = try? decoder.decode(ManagedRunEntry.self, from: data)
      else { continue }
      run.alive = isRunAlive(run)
      if let statusFilter, !statusFilter.isEmpty, run.status.lowercased() != statusFilter.lowercased() {
        continue
      }
      entries.append(run)
    }

    entries.sort { $0.startedAt > $1.startedAt }
    if entries.count > limit {
      return Array(entries.prefix(limit))
    }
    return entries
  }

  public func loadRun(runID: String) -> ManagedRunEntry? {
    let url = URL(fileURLWithPath: config.runsDir).appendingPathComponent("\(sanitizeRunID(runID)).json")
    guard let data = try? Data(contentsOf: url),
          var run = try? JSONDecoder().decode(ManagedRunEntry.self, from: data)
    else { return nil }
    run.alive = isRunAlive(run)
    return run
  }

  public func tailRun(runID: String, lines: Int = 120) -> (run: ManagedRunEntry, log: String)? {
    guard let run = loadRun(runID: runID) else { return nil }
    guard !run.logPath.isEmpty, let data = try? Data(contentsOf: URL(fileURLWithPath: run.logPath)) else {
      return (run, "")
    }
    let text = String(decoding: data, as: UTF8.self)
    let split = text.components(separatedBy: .newlines)
    let slice = split.suffix(max(1, lines)).joined(separator: "\n")
    return (run, slice)
  }

  public func replyRun(runID: String, text: String) throws -> ManagedRunEntry {
    let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !clean.isEmpty else {
      throw BaristaDispatchError.invalidRequest("reply text cannot be empty")
    }
    guard var run = loadRun(runID: runID) else {
      throw BaristaDispatchError.runNotFound("Run not found: \(runID)")
    }

    let now = isoNow()
    var replies = run.replies
    replies.append(ManagedRunReply(time: now, message: clean))
    run.replies = replies
    run.updatedAt = now

    if !run.tmux.isEmpty, hasTmuxSession(run.tmux),
       let tmuxBin = findBinary(["tmux"], extraPaths: ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux"]) {
      _ = BaristaTailscale.runQuick(tmuxBin, args: ["send-keys", "-t", run.tmux, "-l", clean], timeout: 1.5)
      _ = BaristaTailscale.runQuick(tmuxBin, args: ["send-keys", "-t", run.tmux, "Enter"], timeout: 1.5)
      run.status = "running"
      run.needs = ""
      run.alive = true
    }

    try writeRunRecord(run)
    onMutation?("run_replied", runID)
    return run
  }

  public func stopRun(runID: String) throws -> ManagedRunEntry {
    guard var run = loadRun(runID: runID) else {
      throw BaristaDispatchError.runNotFound("Run not found: \(runID)")
    }
    if !run.tmux.isEmpty,
       let tmuxBin = findBinary(["tmux"], extraPaths: ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux"]) {
      _ = BaristaTailscale.runQuick(tmuxBin, args: ["kill-session", "-t", run.tmux], timeout: 2.0)
    }
    let now = isoNow()
    run.status = "stopped"
    run.needs = ""
    run.alive = false
    run.updatedAt = now
    run.finishedAt = run.finishedAt ?? now
    try writeRunRecord(run)
    onMutation?("run_stopped", runID)
    return run
  }

  public func handoffRun(runID: String, targetProvider: String?, title: String? = nil) throws -> ManagedRunEntry {
    guard let prev = tailRun(runID: runID, lines: 80) else {
      throw BaristaDispatchError.runNotFound("Run not found: \(runID)")
    }
    let origPrompt: String
    if !prev.run.promptFile.isEmpty, let loaded = try? String(contentsOfFile: prev.run.promptFile, encoding: .utf8) {
      origPrompt = loaded
    } else {
      origPrompt = prev.run.title
    }
    let nextPrompt = """
    Continue from previous run \(prev.run.runID) (\(prev.run.provider)):
    Original task: \(origPrompt)

    Recent output tail:
    \(prev.log)
    """
    return try dispatch(BaristaDispatchRequest(
      provider: targetProvider ?? "auto",
      prompt: nextPrompt,
      cwd: prev.run.cwd,
      title: (title?.isEmpty == false) ? title : "Handoff: \(prev.run.title)",
      model: nil,
      mode: prev.run.mode,
      files: prev.run.files,
      dryRun: false
    ))
  }

  public func finishRun(runID: String, exitCode: Int) throws {
    guard var run = loadRun(runID: runID) else { return }
    let now = isoNow()
    if run.status != "stopped" {
      run.status = (exitCode == 0) ? "done" : "failed"
    }
    run.exitCode = exitCode
    run.alive = false
    run.needs = ""
    run.updatedAt = now
    run.finishedAt = now
    try writeRunRecord(run)
    onMutation?("run_finished", runID)
  }

  public func decideApproval(requestID: String, decision: String, note: String? = nil) throws -> [String: String] {
    let cleanDecision = decision.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard ["approve", "approved", "reject", "rejected", "deny", "denied"].contains(cleanDecision) else {
      throw BaristaDispatchError.invalidRequest("Unsupported decision: \(decision)")
    }
    let normalized = (cleanDecision == "approve" || cleanDecision == "approved") ? "approved" : "rejected"
    let dbPaths = candidateApprovalDBs()
    guard !dbPaths.isEmpty else {
      throw BaristaDispatchError.executionFailed("No approvals SQLite database found")
    }

    let now = isoNow()
    for path in dbPaths {
      guard let db = try? BaristaSQLite.openReadWrite(path: path) else { continue }
      let tables = (try? db.query("SELECT name FROM sqlite_master WHERE type='table'")) ?? []
      let tableNames = tables.compactMap { $0["name"]?.stringValue }
      for table in ["approvals", "approval_requests", "review_items"] where tableNames.contains(table) {
        let colsInfo = (try? db.query("PRAGMA table_info(\(table))")) ?? []
        let cols = Set(colsInfo.compactMap { $0["name"]?.stringValue })
        let idCol = cols.contains("request_id") ? "request_id" : (cols.contains("id") ? "id" : nil)
        guard let idCol else { continue }

        var sets: [String] = []
        var bindings: [SQLiteValue] = []
        if cols.contains("status") {
          sets.append("status = ?")
          bindings.append(.text(normalized))
        }
        if cols.contains("decision") {
          sets.append("decision = ?")
          bindings.append(.text(normalized))
        }
        if cols.contains("decided_at") {
          sets.append("decided_at = ?")
          bindings.append(.text(now))
        }
        if cols.contains("updated_at") {
          sets.append("updated_at = ?")
          bindings.append(.text(now))
        }
        if cols.contains("decision_note"), let note {
          sets.append("decision_note = ?")
          bindings.append(.text(note))
        } else if cols.contains("note"), let note {
          sets.append("note = ?")
          bindings.append(.text(note))
        }
        guard !sets.isEmpty else { continue }
        bindings.append(.text(requestID))
        let sql = "UPDATE \(table) SET \(sets.joined(separator: ", ")) WHERE \(idCol) = ?"
        if let changed = try? db.execute(sql, bindings: bindings), changed > 0 {
          onMutation?("approval_decided", requestID)
          return [
            "request_id": requestID,
            "decision": normalized,
            "table": table,
            "db": path,
            "updated_at": now,
          ]
        }
      }
    }

    throw BaristaDispatchError.runNotFound("Approval request not found: \(requestID)")
  }

  public func listProjects() -> [HubProjectEntry] {
    var projects: [HubProjectEntry] = []
    var seenPaths: Set<String> = []

    func addProject(_ path: String, label: String? = nil, source: String) {
      let expanded = expandPath(path)
      let resolved = URL(fileURLWithPath: expanded).resolvingSymlinksInPath().path
      guard !seenPaths.contains(resolved) else { return }
      var isDir: ObjCBool = false
      guard fm.fileExists(atPath: resolved, isDirectory: &isDir), isDir.boolValue else { return }
      seenPaths.insert(resolved)
      let url = URL(fileURLWithPath: resolved)
      projects.append(HubProjectEntry(
        name: label ?? url.lastPathComponent,
        path: resolved,
        source: source
      ))
    }

    addProject(config.baristaRoot, label: "barista", source: "barista")

    let dockConfigPath = URL(fileURLWithPath: config.home).appendingPathComponent(".config/barista/dock.json").path
    if let data = try? Data(contentsOf: URL(fileURLWithPath: dockConfigPath)),
       let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
       let items = obj["items"] as? [[String: Any]] {
      for item in items {
        if let path = item["path"] as? String {
          addProject(path, label: item["label"] as? String, source: "dock")
        }
      }
    }

    for base in ["\(config.home)/src/lab", "\(config.home)/src"] {
      let baseURL = URL(fileURLWithPath: base)
      guard let children = try? fm.contentsOfDirectory(
        at: baseURL,
        includingPropertiesForKeys: [.isDirectoryKey],
        options: [.skipsHiddenFiles]
      ) else { continue }
      for child in children {
        if fm.fileExists(atPath: child.appendingPathComponent(".git").path)
          || fm.fileExists(atPath: child.appendingPathComponent(".context").path) {
          addProject(child.path, source: "src")
        }
      }
    }

    return projects.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
  }

  // MARK: - Private Helpers

  private func sdkPythonPath() -> String? {
    let candidates = [
      "\(config.home)/.local/share/barista/agy-sdk-venv/bin/python",
      "\(config.home)/.local/share/barista/agy-sdk-venv/bin/python3",
    ]
    return candidates.first { fm.isExecutableFile(atPath: $0) }
  }

  private func mergedEnvironment() -> [String: String] {
    var env = ProcessInfo.processInfo.environment
    let zshenv = URL(fileURLWithPath: config.home).appendingPathComponent(".zshenv")
    if let contents = try? String(contentsOf: zshenv, encoding: .utf8) {
      for line in contents.split(separator: "\n") {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
        let cleaned = trimmed.hasPrefix("export ") ? String(trimmed.dropFirst(7)).trimmingCharacters(in: .whitespaces) : trimmed
        guard let eq = cleaned.firstIndex(of: "=") else { continue }
        let key = String(cleaned[..<eq]).trimmingCharacters(in: .whitespaces)
        var val = String(cleaned[cleaned.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
        if (val.hasPrefix("\"") && val.hasSuffix("\"")) || (val.hasPrefix("'") && val.hasSuffix("'")) {
          val = String(val.dropFirst().dropLast())
        }
        if !key.isEmpty && env[key] == nil && !val.contains("$(") {
          env[key] = val
        }
      }
    }
    return env
  }

  private func findBinary(_ names: [String], extraPaths: [String] = []) -> String? {
    for path in extraPaths where fm.isExecutableFile(atPath: path) {
      return path
    }
    let pathDirs = (ProcessInfo.processInfo.environment["PATH"] ?? "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin")
      .split(separator: ":")
      .map(String.init)
    for dir in pathDirs {
      for name in names {
        let full = URL(fileURLWithPath: dir).appendingPathComponent(name).path
        if fm.isExecutableFile(atPath: full) {
          return full
        }
      }
    }
    return nil
  }

  private func buildWrapperScript(runID: String, command: [String], cwd: String, logPath: String) -> String {
    let quotedCmd = command.map(shellQuote).joined(separator: " ")
    let finishCmd = shellQuote(config.finishExecutable)
    return """
    #!/bin/zsh
    set -u
    [ -f "$HOME/.zshenv" ] && source "$HOME/.zshenv" >/dev/null 2>&1 || true
    cd \(shellQuote(cwd)) || exit 1
    \(quotedCmd) > \(shellQuote(logPath)) 2>&1
    rc=$?
    \(finishCmd) dispatch _finish \(shellQuote(runID)) "$rc" >/dev/null 2>&1 || true
    exit "$rc"
    """
  }

  private func shellQuote(_ value: String) -> String {
    "'\(value.replacingOccurrences(of: "'", with: "'\"'\"'"))'"
  }

  private func spawnDetachedProcess(scriptPath: String) throws {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
    proc.arguments = [scriptPath]
    proc.standardInput = FileHandle.nullDevice
    proc.standardOutput = FileHandle.nullDevice
    proc.standardError = FileHandle.nullDevice
    try proc.run()
  }

  private func writeRunRecord(_ run: ManagedRunEntry) throws {
    ioLock.lock()
    defer { ioLock.unlock() }
    try fm.createDirectory(atPath: config.runsDir, withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try encoder.encode(run)
    let dest = URL(fileURLWithPath: config.runsDir).appendingPathComponent("\(sanitizeRunID(run.runID)).json")
    try data.write(to: dest, options: .atomic)
  }

  private func isRunAlive(_ run: ManagedRunEntry) -> Bool {
    if run.status != "running" { return false }
    if !run.tmux.isEmpty {
      return hasTmuxSession(run.tmux)
    }
    return run.alive
  }

  private func hasTmuxSession(_ session: String) -> Bool {
    guard let tmuxBin = findBinary(["tmux"], extraPaths: ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux"]) else {
      return false
    }
    return BaristaTailscale.runQuick(tmuxBin, args: ["has-session", "-t", session], timeout: 1.0).exitCode == 0
  }

  private func sanitizeRunID(_ raw: String) -> String {
    String(raw.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
  }

  private func makeRunID() -> String {
    let fmt = DateFormatter()
    fmt.locale = Locale(identifier: "en_US_POSIX")
    fmt.dateFormat = "yyyyMMdd-HHmmss"
    let suffix = String(format: "%04x", Int.random(in: 0..<65536))
    return "run-\(fmt.string(from: Date()))-\(suffix)"
  }

  private func candidateApprovalDBs() -> [String] {
    var candidates: [String] = []
    if let override = config.approvalsDBOverride, !override.isEmpty {
      candidates.append(expandPath(override))
    }
    candidates.append("\(config.home)/.context/approvals.sqlite3")
    candidates.append("\(config.home)/.context/work_assistant.sqlite3")
    candidates.append("\(config.baristaRoot)/.context/approvals.sqlite3")
    candidates.append("\(config.baristaRoot)/.context/work_assistant.sqlite3")
    return candidates.filter { fm.fileExists(atPath: $0) }
  }

  private func expandPath(_ raw: String) -> String {
    if raw.hasPrefix("~") {
      return (raw as NSString).expandingTildeInPath
    }
    return raw
  }

  private func fetchJSONModels(_ urlString: String, keyPath: String, field: String) -> [String]? {
    guard let url = URL(string: urlString) else { return nil }
    let cfg = URLSessionConfiguration.ephemeral
    cfg.timeoutIntervalForRequest = 0.35
    cfg.timeoutIntervalForResource = 0.5
    let session = URLSession(configuration: cfg)
    let sem = DispatchSemaphore(value: 0)
    final class Box: @unchecked Sendable { var names: [String]? }
    let box = Box()
    session.dataTask(with: url) { data, response, _ in
      defer { sem.signal() }
      guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
            let data,
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            let arr = obj[keyPath] as? [[String: Any]]
      else { return }
      box.names = arr.compactMap { $0[field] as? String }
    }.resume()
    _ = sem.wait(timeout: .now() + 0.6)
    session.invalidateAndCancel()
    return box.names
  }

  private func isoNow() -> String {
    Self.isoFormatter.string(from: Date())
  }

  private static let isoFormatter: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    return f
  }()
}
