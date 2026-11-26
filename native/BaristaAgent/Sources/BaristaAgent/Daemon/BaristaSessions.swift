import BaristaCore
import Foundation

public struct BaristaSessionsConfig: Sendable {
  public var home: String
  public var badgesFile: String
  public var runsDir: String
  public var noLocalProbe: Bool
  public var activeSeconds: TimeInterval
  public var workingSeconds: TimeInterval
  public var needsSeconds: TimeInterval
  public var codexScanDays: Int
  public var maxRows: Int
  public var sketchybarBinary: String
  public var yabaiBinary: String
  public var focusExecutable: String

  public init(
    home: String,
    badgesFile: String,
    runsDir: String,
    noLocalProbe: Bool = false,
    activeSeconds: TimeInterval = 600,
    workingSeconds: TimeInterval = 90,
    needsSeconds: TimeInterval = 86400,
    codexScanDays: Int = 14,
    maxRows: Int = 4,
    sketchybarBinary: String = "sketchybar",
    yabaiBinary: String = "yabai",
    focusExecutable: String = CommandLine.arguments.first ?? "barista-agent"
  ) {
    self.home = home
    self.badgesFile = badgesFile
    self.runsDir = runsDir
    self.noLocalProbe = noLocalProbe
    self.activeSeconds = activeSeconds
    self.workingSeconds = workingSeconds
    self.needsSeconds = needsSeconds
    self.codexScanDays = max(1, codexScanDays)
    self.maxRows = max(1, maxRows)
    self.sketchybarBinary = sketchybarBinary
    self.yabaiBinary = yabaiBinary
    self.focusExecutable = focusExecutable
  }

  public static func fromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment) -> BaristaSessionsConfig {
    let fm = FileManager.default
    let home = (env["BARISTA_AGENTS_HOME"].flatMap { $0.isEmpty ? nil : $0 })
      ?? fm.homeDirectoryForCurrentUser.path
    let cfgDir = (env["BARISTA_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : $0 })
      ?? "\(home)/.config/sketchybar"
    let defaultBadges = "\(cfgDir)/cache/agent_sessions.json"
    let badgesFile = (env["BARISTA_AGENT_BADGES_FILE"].flatMap { $0.isEmpty ? nil : $0 }) ?? defaultBadges
    let defaultRuns = URL(fileURLWithPath: home)
      .appendingPathComponent(".local/state/barista/runs").path
    let runsDir = (env["BARISTA_HUB_RUNS_DIR"].flatMap { $0.isEmpty ? nil : $0 }) ?? defaultRuns
    let noLocalProbe = env["BARISTA_AGENTS_NO_LOCAL_PROBE"] == "1"
    let activeSeconds = Double(env["BARISTA_AGENTS_ACTIVE_SECONDS"] ?? "") ?? 600
    let workingSeconds = Double(env["BARISTA_AGENTS_WORKING_SECONDS"] ?? "") ?? 90
    let needsSeconds = Double(env["BARISTA_AGENTS_NEEDS_SECONDS"] ?? "") ?? 86400
    let codexScanDays = Int(env["BARISTA_AGENTS_CODEX_SCAN_DAYS"] ?? "") ?? 14
    let maxRows = Int(env["BARISTA_AGENTS_ROWS"] ?? "") ?? 4
    let sb = (env["BARISTA_SKETCHYBAR_BIN"].flatMap { $0.isEmpty ? nil : $0 }) ?? "sketchybar"
    let yb = (env["BARISTA_YABAI_BIN"].flatMap { $0.isEmpty ? nil : $0 }) ?? "yabai"
    let exe = resolveExecutable(home: home, env: env)

    return BaristaSessionsConfig(
      home: home,
      badgesFile: badgesFile,
      runsDir: runsDir,
      noLocalProbe: noLocalProbe,
      activeSeconds: activeSeconds,
      workingSeconds: workingSeconds,
      needsSeconds: needsSeconds,
      codexScanDays: codexScanDays,
      maxRows: maxRows,
      sketchybarBinary: sb,
      yabaiBinary: yb,
      focusExecutable: exe
    )
  }

  private static func resolveExecutable(home: String, env: [String: String]) -> String {
    let fm = FileManager.default
    if let argv0 = CommandLine.arguments.first, fm.isExecutableFile(atPath: argv0) {
      return URL(fileURLWithPath: argv0).resolvingSymlinksInPath().path
    }
    let root = (env["BARISTA_ROOT"].flatMap { $0.isEmpty ? nil : $0 }) ?? "\(home)/src/lab/barista"
    let candidates = [
      "\(home)/.cache/barista-agent/release/barista-agent",
      "\(home)/.local/bin/barista-agent",
      "\(root)/native/BaristaAgent/.build/release/barista-agent",
      "\(root)/native/BaristaAgent/.build/debug/barista-agent",
    ]
    return candidates.first { fm.isExecutableFile(atPath: $0) } ?? "barista-agent"
  }
}

public struct BaristaLocalModelSummary: Codable, Sendable, Equatable {
  public var provider: String
  public var running: Bool
  public var models: [String]
  public var endpoint: String

  public init(provider: String, running: Bool, models: [String], endpoint: String) {
    self.provider = provider
    self.running = running
    self.models = models
    self.endpoint = endpoint
  }
}

public struct BaristaCodexQuota: Codable, Sendable, Equatable {
  public var primaryUsedPercent: Double?
  public var primaryRemainingPercent: Double?
  public var secondaryUsedPercent: Double?
  public var secondaryRemainingPercent: Double?
  public var planType: String?
  public var updatedAt: String?

  enum CodingKeys: String, CodingKey {
    case primaryUsedPercent = "primary_used_percent"
    case primaryRemainingPercent = "primary_remaining_percent"
    case secondaryUsedPercent = "secondary_used_percent"
    case secondaryRemainingPercent = "secondary_remaining_percent"
    case planType = "plan_type"
    case updatedAt = "updated_at"
  }
}

public struct BaristaSessionCounts: Codable, Sendable, Equatable {
  public var total: Int
  public var working: Int
  public var needsInput: Int
  public var idle: Int
  public var done: Int

  enum CodingKeys: String, CodingKey {
    case total
    case working
    case needsInput = "needs_input"
    case idle
    case done
  }

  public init(total: Int, working: Int, needsInput: Int, idle: Int, done: Int) {
    self.total = total
    self.working = working
    self.needsInput = needsInput
    self.idle = idle
    self.done = done
  }
}

public struct BaristaBadgeSummary: Codable, Sendable, Equatable {
  public var label: String
  public var status: String
  public var color: String
  public var working: Int
  public var needsInput: Int
  public var total: Int

  enum CodingKeys: String, CodingKey {
    case label
    case status
    case color
    case working
    case needsInput = "needs_input"
    case total
  }
}

public struct BaristaSessionsSnapshot: Codable, Sendable, Equatable {
  public var ok: Bool
  public var generatedAt: String
  public var sessions: [AgentSessionEntry]
  public var counts: BaristaSessionCounts
  public var badge: BaristaBadgeSummary
  public var localModels: [BaristaLocalModelSummary]
  public var codexQuota: BaristaCodexQuota?

  enum CodingKeys: String, CodingKey {
    case ok
    case generatedAt = "generated_at"
    case sessions
    case counts
    case badge
    case localModels = "local_models"
    case codexQuota = "codex_quota"
  }
}

private struct ToolSpec {
  var key: String
  var label: String
  var color: String
  var bundleID: String
  var order: Int
}

private struct ProcessRecord {
  var pid: Int
  var ppid: Int
  var comm: String
  var args: String
  var cwd: String?
}

private struct TrackedSession {
  var entry: AgentSessionEntry
  var ageSeconds: Double
  var pid: Int?
  var toolKey: String
  var working: Bool
  var detail: String
  var focusTarget: String
}

public final class BaristaSessions {
  public let config: BaristaSessionsConfig
  private let fm = FileManager.default

  private static let toolsOrder: [ToolSpec] = [
    ToolSpec(key: "codex", label: "Codex", color: "0xffa6e3a1", bundleID: "com.openai.codex", order: 0),
    ToolSpec(key: "claude", label: "Claude", color: "0xfffab387", bundleID: "com.anthropic.claudefordesktop", order: 1),
    ToolSpec(key: "cursor", label: "Cursor", color: "0xff89b4fa", bundleID: "com.todesktop.230313mzl4w4u92", order: 2),
    ToolSpec(key: "agy", label: "agy", color: "0xff89dceb", bundleID: "com.google.antigravity", order: 3),
    ToolSpec(key: "local", label: "Local AI", color: "0xffcba6f7", bundleID: "ai.elementlabs.lmstudio", order: 4),
  ]

  private static let toolLookup: [String: ToolSpec] = Dictionary(uniqueKeysWithValues: toolsOrder.map { ($0.key, $0) })

  private static let mutedColor = "0xff6c7086"
  private static let textColor = "0xffcdd6f4"
  private static let needsColor = "0xfff38ba8"

  public init(config: BaristaSessionsConfig = .fromEnvironment()) {
    self.config = config
  }

  public func snapshot(now: Date = Date()) -> BaristaSessionsSnapshot {
    let evaluation = evaluate(now: now)
    return evaluation.snapshot
  }

  public func codexQuotaEntry(now: Date = Date()) -> CodexQuotaEntry? {
    guard let q = scanCodexQuota(now: now) else { return nil }
    return CodexQuotaEntry(
      primaryUsedPercent: q.primaryUsedPercent,
      primaryRemainingPercent: q.primaryRemainingPercent,
      secondaryUsedPercent: q.secondaryUsedPercent,
      secondaryRemainingPercent: q.secondaryRemainingPercent,
      planType: q.planType,
      updatedAt: q.updatedAt
    )
  }

  @discardableResult
  public func writeBadges(now: Date = Date()) throws -> BaristaSessionsSnapshot {
    let evaluation = evaluate(now: now)
    let tracked = evaluation.tracked

    var needsByBundle: [String: Int] = [:]
    for item in tracked where !item.entry.needs.isEmpty {
      if let spec = Self.toolLookup[item.toolKey] {
        needsByBundle[spec.bundleID, default: 0] += 1
      }
    }

    let badgeSessions: [[String: Any]] = tracked.map { item in
      let spec = Self.toolLookup[item.toolKey]
      return [
        "id": item.entry.id,
        "app": spec?.bundleID ?? "",
        "title": item.entry.title.isEmpty ? item.entry.displayTitle : item.entry.title,
        "detail": item.detail,
        "working": item.working,
        "needs": item.entry.needs,
        "color": spec?.color ?? Self.textColor,
        "focus": focusCommand(for: item.focusTarget),
      ]
    }

    var usageMap: [String: String] = [:]
    if let codexUsage = formatCodexUsage(evaluation.snapshot.codexQuota) {
      usageMap["com.openai.codex"] = codexUsage
    }

    let payload: [String: Any] = [
      "updated": Int(now.timeIntervalSince1970),
      "needs": needsByBundle,
      "sessions": badgeSessions,
      "usage": usageMap,
    ]

    let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    var lineData = data
    lineData.append(0x0A)

    let targetURL = URL(fileURLWithPath: config.badgesFile)
    try fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let tmpURL = targetURL.deletingLastPathComponent()
      .appendingPathComponent(".\(targetURL.lastPathComponent).tmp.\(ProcessInfo.processInfo.processIdentifier).\(UUID().uuidString.prefix(6))")
    try lineData.write(to: tmpURL, options: .atomic)
    _ = try? fm.removeItem(at: targetURL)
    try fm.moveItem(at: tmpURL, to: targetURL)
    return evaluation.snapshot
  }

  @discardableResult
  public func applyToSketchyBar(now: Date = Date()) -> BaristaSessionsSnapshot {
    let evaluation = evaluate(now: now)
    _ = try? writeBadges(now: now)

    guard let sketchybarExe = resolveBinary(config.sketchybarBinary, extraPaths: ["/opt/homebrew/bin/sketchybar", "/usr/local/bin/sketchybar"]) else {
      return evaluation.snapshot
    }

    let tracked = evaluation.tracked
    let total = tracked.count
    let waiting = tracked.filter { !$0.entry.needs.isEmpty }.count
    let closePopup = "\(shellQuote(sketchybarExe)) --set agents popup.drawing=off"

    var args: [String] = [
      "--set", "agents",
      "label=\(waiting > 0 ? "\(waiting)" : "")",
      "label.color=\(Self.needsColor)",
      "label.padding_right=\(waiting > 0 ? 8 : 0)",
      "icon.color=\(waiting > 0 ? Self.needsColor : (total > 0 ? Self.textColor : Self.mutedColor))",
    ]

    let codexUsage = formatCodexUsage(evaluation.snapshot.codexQuota)
    for spec in Self.toolsOrder {
      let matching = tracked.filter { $0.toolKey == spec.key }
      let count = matching.count
      let toolNeeds = matching.filter { !$0.entry.needs.isEmpty }.count
      var label = count > 0 ? "\(spec.label) \(count)" : spec.label
      if toolNeeds > 0 {
        label += " · \(toolNeeds) need you"
      }
      if spec.key == "codex", let codexUsage {
        label += " · \(codexUsage)"
      }
      args.append(contentsOf: [
        "--set", "agents.tool.\(spec.key)",
        "label=\(label)",
        "icon.color=\(count > 0 ? spec.color : Self.mutedColor)",
      ])
    }

    let rows = Array(tracked.prefix(config.maxRows))
    args.append(contentsOf: ["agents.sessions.sep"].flatMap { ["--set", $0, "drawing=\(rows.isEmpty ? "off" : "on")"] })

    for slot in 1...config.maxRows {
      let itemName = "agents.session.\(slot)"
      if slot > rows.count {
        args.append(contentsOf: ["--set", itemName, "drawing=off"])
        continue
      }
      let item = rows[slot - 1]
      let spec = Self.toolLookup[item.toolKey]
      let titleText = clip(item.entry.title.isEmpty ? item.entry.displayTitle : item.entry.title, limit: 22)
      let detailText = item.entry.needs.isEmpty ? item.detail : clip(item.entry.needs, limit: 32)
      let clickScript = "\(focusCommand(for: item.focusTarget)); \(closePopup)"
      args.append(contentsOf: [
        "--set", itemName,
        "drawing=on",
        "label=\(titleText) · \(detailText)",
        "label.color=\(!item.entry.needs.isEmpty ? Self.needsColor : Self.textColor)",
        "icon.color=\(spec?.color ?? Self.textColor)",
        "click_script=\(clickScript)",
      ])
    }

    _ = runCommand(sketchybarExe, args: args, timeout: 5.0)
    return evaluation.snapshot
  }

  @discardableResult
  public func focus(target: String) -> Bool {
    let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }

    if let colon = trimmed.firstIndex(of: ":") {
      let kind = String(trimmed[..<colon])
      let value = String(trimmed[trimmed.index(after: colon)...])
      switch kind {
      case "app" where !value.isEmpty:
        return runCommand("/usr/bin/open", args: ["-b", value], timeout: 2.0).exitCode == 0
      case "cursor" where !value.isEmpty:
        return runCommand("/usr/bin/open", args: ["-b", "com.todesktop.230313mzl4w4u92", value], timeout: 2.0).exitCode == 0
      case "agy":
        if runCommand("/usr/bin/open", args: ["-b", "com.google.antigravity"], timeout: 2.0).exitCode == 0 {
          return true
        }
        return runCommand("/usr/bin/open", args: ["-b", "com.google.antigravity-ide"], timeout: 2.0).exitCode == 0
      case "tmux" where !value.isEmpty && isSafeTmuxName(value):
        let attachCmd = "tmux attach -t \(shellQuote(value))"
        if fm.fileExists(atPath: "/Applications/Ghostty.app") {
          return runCommand("/usr/bin/open", args: ["-na", "Ghostty", "--args", "-e", "zsh", "-lc", attachCmd], timeout: 2.0).exitCode == 0
        }
        let escaped = attachCmd.replacingOccurrences(of: "\"", with: "\\\"")
        let script = "tell application \"Terminal\" to do script \"\(escaped)\"\ntell application \"Terminal\" to activate"
        return runCommand("/usr/bin/osascript", args: ["-e", script], timeout: 2.0).exitCode == 0
      case "pid":
        if let pid = Int(value), let wid = windowForPID(pid, processes: listProcesses()) {
          if let yabaiExe = resolveBinary(config.yabaiBinary, extraPaths: ["/opt/homebrew/bin/yabai", "/usr/local/bin/yabai"]) {
            return runCommand(yabaiExe, args: ["-m", "window", "--focus", "\(wid)"], timeout: 2.0).exitCode == 0
          }
        }
      case "cwd" where !value.isEmpty:
        return runCommand("/usr/bin/open", args: ["-a", "Ghostty", value], timeout: 2.0).exitCode == 0
          || runCommand("/usr/bin/open", args: [value], timeout: 2.0).exitCode == 0
      default:
        break
      }
    }

    let snap = snapshot()
    if let match = snap.sessions.first(where: { $0.id == trimmed || $0.runID == trimmed || $0.title == trimmed }) {
      if !match.tmux.isEmpty {
        return focus(target: "tmux:\(match.tmux)")
      }
      if !match.focus.isEmpty, match.focus != trimmed {
        return focus(target: match.focus)
      }
      if let spec = Self.toolLookup[normalizeToolKey(match.app)] {
        return runCommand("/usr/bin/open", args: ["-b", spec.bundleID], timeout: 2.0).exitCode == 0
      }
    }

    return runCommand("/usr/bin/open", args: ["-a", trimmed], timeout: 2.0).exitCode == 0
  }

  // MARK: - Unified Evaluation

  private func evaluate(now: Date) -> (snapshot: BaristaSessionsSnapshot, tracked: [TrackedSession]) {
    let processes = listProcesses()
    var collected: [TrackedSession] = []

    collected.append(contentsOf: scanManagedRuns(now: now))
    collected.append(contentsOf: scanCodex(now: now, processes: processes))
    let codexQuota = scanCodexQuota(now: now)
    collected.append(contentsOf: scanClaude(now: now, processes: processes))
    collected.append(contentsOf: scanCursor(now: now, processes: processes))
    collected.append(contentsOf: scanAntigravity(now: now, processes: processes))

    let localModels = config.noLocalProbe ? [] : probeLocalModels(processes: processes)
    for modelGroup in localModels {
      for modelName in modelGroup.models.prefix(3) {
        let entry = AgentSessionEntry(
          name: modelGroup.provider,
          app: "local",
          status: "idle",
          title: modelName,
          needs: "",
          cwd: "",
          updated: isoString(from: now),
          path: modelGroup.endpoint,
          focus: "app:ai.elementlabs.lmstudio",
          runID: "",
          tmux: ""
        )
        collected.append(TrackedSession(
          entry: entry,
          ageSeconds: 0,
          pid: nil,
          toolKey: "local",
          working: false,
          detail: "\(modelGroup.provider) loaded",
          focusTarget: "app:ai.elementlabs.lmstudio"
        ))
      }
    }

    let tracked = deduplicate(collected).sorted { lhs, rhs in
      let lNeeds = !lhs.entry.needs.isEmpty
      let rNeeds = !rhs.entry.needs.isEmpty
      if lNeeds != rNeeds { return lNeeds && !rNeeds }
      let lOrder = Self.toolLookup[lhs.toolKey]?.order ?? 99
      let rOrder = Self.toolLookup[rhs.toolKey]?.order ?? 99
      if lOrder != rOrder { return lOrder < rOrder }
      if lhs.ageSeconds != rhs.ageSeconds { return lhs.ageSeconds < rhs.ageSeconds }
      return lhs.entry.id < rhs.entry.id
    }

    let entries = tracked.map(\.entry)
    var working = 0
    var needsInput = 0
    var idle = 0
    var done = 0
    for item in tracked {
      let st = item.entry.status.lowercased()
      if st == "working" || st == "running" || st == "active" {
        working += 1
      } else if st == "waiting" || st == "needs_input" || st == "needs_approval" || st == "approval" || st == "blocked" || !item.entry.needs.isEmpty {
        needsInput += 1
      } else if st == "done" || st == "completed" || st == "stopped" {
        done += 1
      } else {
        idle += 1
      }
    }

    let counts = BaristaSessionCounts(
      total: entries.count,
      working: working,
      needsInput: needsInput,
      idle: idle,
      done: done
    )

    let badgeLabel: String
    let badgeStatus: String
    let badgeColor: String
    if needsInput > 0 {
      badgeStatus = "waiting"
      badgeColor = Self.needsColor
      badgeLabel = "\(needsInput)"
    } else if working > 0 {
      badgeStatus = "working"
      badgeColor = "0xffa6da95"
      badgeLabel = "\(working)"
    } else if !entries.isEmpty {
      badgeStatus = "idle"
      badgeColor = Self.textColor
      badgeLabel = "\(entries.count)"
    } else {
      badgeStatus = "idle"
      badgeColor = Self.mutedColor
      badgeLabel = ""
    }

    let badge = BaristaBadgeSummary(
      label: badgeLabel,
      status: badgeStatus,
      color: badgeColor,
      working: working,
      needsInput: needsInput,
      total: entries.count
    )

    let snapshot = BaristaSessionsSnapshot(
      ok: true,
      generatedAt: isoString(from: now),
      sessions: entries,
      counts: counts,
      badge: badge,
      localModels: localModels,
      codexQuota: codexQuota
    )

    return (snapshot, tracked)
  }

  // MARK: - Scanners

  private func scanManagedRuns(now: Date) -> [TrackedSession] {
    let dirURL = URL(fileURLWithPath: config.runsDir)
    guard let files = try? fm.contentsOfDirectory(
      at: dirURL,
      includingPropertiesForKeys: [.contentModificationDateKey],
      options: [.skipsHiddenFiles]
    ) else {
      return []
    }
    var out: [TrackedSession] = []
    for url in files where url.pathExtension == "json" {
      guard let data = try? Data(contentsOf: url),
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
      else { continue }
      let runID = (obj["run_id"] as? String) ?? url.deletingPathExtension().lastPathComponent
      let provider = (obj["provider"] as? String) ?? "agy-sdk"
      let toolKey = normalizeToolKey(provider)
      let title = (obj["title"] as? String) ?? runID
      let cwd = (obj["cwd"] as? String) ?? ""
      let rawStatus = (obj["status"] as? String) ?? "running"
      let needs = (obj["needs"] as? String) ?? ""
      let tmux = (obj["tmux"] as? String) ?? ""
      let pid = (obj["pid"] as? NSNumber)?.intValue
      let updatedStr = (obj["updated_at"] as? String) ?? (obj["started_at"] as? String) ?? ""
      let updatedDate = parseDate(updatedStr) ?? fileModDate(url) ?? now
      let age = max(0, now.timeIntervalSince(updatedDate))

      var alive = false
      if let pid, pid > 0 {
        alive = kill(Int32(pid), 0) == 0
      } else if !tmux.isEmpty {
        alive = hasTmuxSession(tmux)
      }

      var status = rawStatus
      if (status == "running" || status == "working") && !alive && age > config.activeSeconds {
        status = "done"
      }
      if status == "done" && age > config.activeSeconds {
        continue
      }

      let normalizedStatus: String
      if status == "running" || status == "working" {
        normalizedStatus = !needs.isEmpty ? "waiting" : "working"
      } else if !needs.isEmpty {
        normalizedStatus = "waiting"
      } else {
        normalizedStatus = status
      }

      let isWorking = normalizedStatus == "working"
      let spec = Self.toolLookup[toolKey]
      let focusTarget = tmux.isEmpty ? "app:\(spec?.bundleID ?? "com.google.antigravity")" : "tmux:\(tmux)"
      let name = cwd.isEmpty ? (spec?.label ?? provider) : URL(fileURLWithPath: cwd).lastPathComponent
      let detail = isWorking ? "running · \(formatAge(age))" : formatAge(age)

      let entry = AgentSessionEntry(
        name: name,
        app: toolKey,
        status: normalizedStatus,
        title: title,
        needs: needs,
        cwd: cwd,
        updated: updatedStr.isEmpty ? isoString(from: updatedDate) : updatedStr,
        path: url.path,
        focus: focusTarget,
        runID: runID,
        tmux: tmux
      )
      out.append(TrackedSession(
        entry: entry,
        ageSeconds: age,
        pid: pid,
        toolKey: toolKey,
        working: isWorking,
        detail: detail,
        focusTarget: focusTarget
      ))
    }
    return out
  }

  private func scanCodex(now: Date, processes: [ProcessRecord]) -> [TrackedSession] {
    let codexDir = URL(fileURLWithPath: config.home).appendingPathComponent(".codex")
    let aliveCodex = processes.filter {
      let cmd = URL(fileURLWithPath: $0.comm).lastPathComponent.lowercased()
      return cmd == "codex" || $0.args.contains("/codex")
    }
    var sessions: [TrackedSession] = []

    if let entries = try? fm.contentsOfDirectory(at: codexDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
      for dbURL in entries where dbURL.lastPathComponent.hasPrefix("state") && dbURL.pathExtension == "sqlite" {
        if let rows = try? BaristaSQLite.queryReadOnly(
          path: dbURL.path,
          sql: "SELECT id, title, cwd, updated_at FROM threads ORDER BY updated_at DESC LIMIT 20"
        ) {
          for row in rows {
            let id = row["id"]?.stringValue ?? UUID().uuidString
            let title = row["title"]?.stringValue ?? "Codex Thread"
            let cwd = row["cwd"]?.stringValue ?? ""
            let updatedDate: Date
            if let ts = row["updated_at"]?.int64Value {
              updatedDate = ts > 1_000_000_000_000 ? Date(timeIntervalSince1970: Double(ts) / 1000.0) : Date(timeIntervalSince1970: Double(ts))
            } else if let str = row["updated_at"]?.stringValue, let parsed = parseDate(str) {
              updatedDate = parsed
            } else {
              updatedDate = now
            }
            let age = max(0, now.timeIntervalSince(updatedDate))
            if age > config.activeSeconds && !cwdMatchesProcess(cwd, processes: aliveCodex) {
              continue
            }
            let matchingProc = aliveCodex.first { !$0.cwd.isNilOrEmpty && $0.cwd == cwd }
            let isWorking = age <= config.workingSeconds && (matchingProc != nil || !aliveCodex.isEmpty)
            let status = isWorking ? "working" : "idle"
            let project = cwd.isEmpty ? "Codex" : URL(fileURLWithPath: cwd).lastPathComponent
            let focusTarget = matchingProc.map { "pid:\($0.pid)" } ?? "app:com.openai.codex"
            let entry = AgentSessionEntry(
              name: project,
              app: "codex",
              status: status,
              title: title,
              needs: "",
              cwd: cwd,
              updated: isoString(from: updatedDate),
              path: dbURL.path,
              focus: focusTarget,
              runID: "",
              tmux: "",
              sessionID: id
            )
            sessions.append(TrackedSession(
              entry: entry,
              ageSeconds: age,
              pid: matchingProc?.pid,
              toolKey: "codex",
              working: isWorking,
              detail: isWorking ? "working · \(formatAge(age))" : formatAge(age),
              focusTarget: focusTarget
            ))
          }
        }
      }
    }

    let recentFiles = recentCodexSessionFiles(codexDir: codexDir, now: now, limit: 15)
    for fileURL in recentFiles {
      guard let mod = fileModDate(fileURL) else { continue }
      let age = max(0, now.timeIntervalSince(mod))
      if age > config.activeSeconds && aliveCodex.isEmpty { continue }
      guard let meta = parseCodexJSONLTail(fileURL: fileURL) else { continue }
      if age > config.activeSeconds && !cwdMatchesProcess(meta.cwd, processes: aliveCodex) { continue }
      let matchingProc = aliveCodex.first { !$0.cwd.isNilOrEmpty && $0.cwd == meta.cwd }
      let status: String
      if meta.inTurn && age <= config.workingSeconds {
        status = "working"
      } else if meta.needsInput && age <= config.needsSeconds {
        status = "waiting"
      } else if age <= config.workingSeconds && matchingProc != nil {
        status = "working"
      } else {
        status = "idle"
      }
      let isWorking = status == "working"
      let needs = status == "waiting" ? "Input requested" : ""
      let project = meta.cwd.isEmpty ? "Codex" : URL(fileURLWithPath: meta.cwd).lastPathComponent
      let id = meta.sessionID.isEmpty ? fileURL.deletingPathExtension().lastPathComponent : meta.sessionID
      let focusTarget = matchingProc.map { "pid:\($0.pid)" } ?? "app:com.openai.codex"
      let entry = AgentSessionEntry(
        name: project,
        app: "codex",
        status: status,
        title: meta.title.isEmpty ? project : meta.title,
        needs: needs,
        cwd: meta.cwd,
        updated: meta.timestamp.isEmpty ? isoString(from: mod) : meta.timestamp,
        path: fileURL.path,
        focus: focusTarget,
        runID: "",
        tmux: "",
        sessionID: id
      )
      sessions.append(TrackedSession(
        entry: entry,
        ageSeconds: age,
        pid: matchingProc?.pid,
        toolKey: "codex",
        working: isWorking,
        detail: isWorking ? "working · \(formatAge(age))" : formatAge(age),
        focusTarget: focusTarget
      ))
    }

    for proc in aliveCodex {
      let cwd = proc.cwd ?? ""
      if !sessions.contains(where: { $0.pid == proc.pid || (!cwd.isEmpty && $0.entry.cwd == cwd) }) {
        let project = cwd.isEmpty ? "Codex" : URL(fileURLWithPath: cwd).lastPathComponent
        let focusTarget = "pid:\(proc.pid)"
        let entry = AgentSessionEntry(
          name: project,
          app: "codex",
          status: "working",
          title: project,
          needs: "",
          cwd: cwd,
          updated: isoString(from: now),
          path: "",
          focus: focusTarget,
          runID: "",
          tmux: ""
        )
        sessions.append(TrackedSession(
          entry: entry,
          ageSeconds: 0,
          pid: proc.pid,
          toolKey: "codex",
          working: true,
          detail: "working · now",
          focusTarget: focusTarget
        ))
      }
    }

    return sessions
  }

  private func scanCodexQuota(now: Date) -> BaristaCodexQuota? {
    let codexDir = URL(fileURLWithPath: config.home).appendingPathComponent(".codex")
    let files = recentCodexSessionFiles(codexDir: codexDir, now: now, limit: 8)
    for fileURL in files {
      let lines = readTailLines(fileURL: fileURL, maxBytes: 65536)
      for line in lines.reversed() {
        guard line.contains("rate_limits"),
              let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let payload = obj["payload"] as? [String: Any],
              let rateLimits = payload["rate_limits"] as? [String: Any]
        else { continue }
        let primary = rateLimits["primary"] as? [String: Any]
        let secondary = rateLimits["secondary"] as? [String: Any]
        let pUsed = (primary?["used_percent"] as? NSNumber)?.doubleValue
        let sUsed = (secondary?["used_percent"] as? NSNumber)?.doubleValue
        return BaristaCodexQuota(
          primaryUsedPercent: pUsed,
          primaryRemainingPercent: pUsed.map { max(0, 100 - $0) },
          secondaryUsedPercent: sUsed,
          secondaryRemainingPercent: sUsed.map { max(0, 100 - $0) },
          planType: rateLimits["plan_type"] as? String,
          updatedAt: obj["timestamp"] as? String
        )
      }
    }
    return nil
  }

  private func scanClaude(now: Date, processes: [ProcessRecord]) -> [TrackedSession] {
    let aliveClaude = processes.filter {
      let cmd = URL(fileURLWithPath: $0.comm).lastPathComponent.lowercased()
      return cmd == "claude" || ($0.args.contains("/claude") && !$0.args.contains("Claude.app"))
    }
    let hasClaudeDesktop = processes.contains { $0.args.contains("Claude.app") }
    var out: [TrackedSession] = []

    let projectsURL = URL(fileURLWithPath: config.home).appendingPathComponent(".claude/projects")
    let recentJSONLs = findRecentFiles(in: projectsURL, pathExtension: "jsonl", maxDepth: 2, limit: 18)
    for url in recentJSONLs {
      guard let mod = fileModDate(url) else { continue }
      let age = max(0, now.timeIntervalSince(mod))
      if age > config.activeSeconds && aliveClaude.isEmpty { continue }
      guard let parsed = parseClaudeJSONLTail(fileURL: url) else { continue }
      let matchingProc = aliveClaude.first { !$0.cwd.isNilOrEmpty && $0.cwd == parsed.cwd }
      if age > config.activeSeconds && matchingProc == nil { continue }

      let status: String
      if parsed.awaitingToolOrResponse && age <= config.workingSeconds {
        status = "working"
      } else if age <= config.workingSeconds && matchingProc != nil {
        status = "working"
      } else if parsed.lastRole == "assistant" && parsed.needsUserReply && age <= config.needsSeconds && matchingProc != nil {
        status = "waiting"
      } else {
        status = "idle"
      }
      let isWorking = status == "working"
      let needs = status == "waiting" ? "Reply requested" : ""
      let project = parsed.cwd.isEmpty ? url.deletingLastPathComponent().lastPathComponent : URL(fileURLWithPath: parsed.cwd).lastPathComponent
      let sid = parsed.sessionID.isEmpty ? url.deletingPathExtension().lastPathComponent : parsed.sessionID
      let focusTarget = matchingProc.map { "pid:\($0.pid)" } ?? "app:com.anthropic.claudefordesktop"
      let entry = AgentSessionEntry(
        name: project,
        app: "claude",
        status: status,
        title: parsed.title.isEmpty ? project : parsed.title,
        needs: needs,
        cwd: parsed.cwd,
        updated: parsed.timestamp.isEmpty ? isoString(from: mod) : parsed.timestamp,
        path: url.path,
        focus: focusTarget,
        runID: "",
        tmux: "",
        sessionID: sid
      )
      out.append(TrackedSession(
        entry: entry,
        ageSeconds: age,
        pid: matchingProc?.pid,
        toolKey: "claude",
        working: isWorking,
        detail: isWorking ? "working · \(formatAge(age))" : formatAge(age),
        focusTarget: focusTarget
      ))
    }

    for proc in aliveClaude {
      let cwd = proc.cwd ?? ""
      if !out.contains(where: { $0.pid == proc.pid || (!cwd.isEmpty && $0.entry.cwd == cwd) }) {
        let project = cwd.isEmpty ? "Claude Code" : URL(fileURLWithPath: cwd).lastPathComponent
        let focusTarget = "pid:\(proc.pid)"
        let entry = AgentSessionEntry(
          name: project,
          app: "claude",
          status: "working",
          title: project,
          needs: "",
          cwd: cwd,
          updated: isoString(from: now),
          path: "",
          focus: focusTarget,
          runID: "",
          tmux: ""
        )
        out.append(TrackedSession(
          entry: entry,
          ageSeconds: 0,
          pid: proc.pid,
          toolKey: "claude",
          working: true,
          detail: "working · now",
          focusTarget: focusTarget
        ))
      }
    }

    if out.isEmpty && hasClaudeDesktop {
      let entry = AgentSessionEntry(
        name: "Claude",
        app: "claude",
        status: "idle",
        title: "Claude Desktop",
        needs: "",
        cwd: "",
        updated: isoString(from: now),
        path: "",
        focus: "app:com.anthropic.claudefordesktop",
        runID: "",
        tmux: ""
      )
      out.append(TrackedSession(
        entry: entry,
        ageSeconds: 0,
        pid: nil,
        toolKey: "claude",
        working: false,
        detail: "running",
        focusTarget: "app:com.anthropic.claudefordesktop"
      ))
    }

    return out
  }

  private func scanCursor(now: Date, processes: [ProcessRecord]) -> [TrackedSession] {
    let cursorAlive = processes.contains { $0.args.contains("Cursor.app") || URL(fileURLWithPath: $0.comm).lastPathComponent == "cursor-agent" }
    var out: [TrackedSession] = []

    let globalDB = URL(fileURLWithPath: config.home)
      .appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb")
    if fm.fileExists(atPath: globalDB.path),
       let rows = try? BaristaSQLite.queryReadOnly(
         path: globalDB.path,
         sql: "SELECT value FROM ItemTable WHERE key = 'composer.composerData' LIMIT 1"
       ),
       let raw = rows.first?["value"]?.stringValue,
       let data = raw.data(using: .utf8),
       let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
       let composers = obj["allComposers"] as? [[String: Any]]
    {
      for item in composers.prefix(15) {
        let id = (item["composerId"] as? String) ?? UUID().uuidString
        let name = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let updatedMs = (item["lastUpdatedAt"] as? NSNumber)?.doubleValue
          ?? (item["createdAt"] as? NSNumber)?.doubleValue
          ?? 0
        guard updatedMs > 0 else { continue }
        let updatedDate = Date(timeIntervalSince1970: updatedMs > 1_000_000_000_000 ? updatedMs / 1000.0 : updatedMs)
        let age = max(0, now.timeIntervalSince(updatedDate))
        if age > config.activeSeconds && !cursorAlive { continue }
        if age > config.activeSeconds * 4 { continue }
        let rawStatus = (item["status"] as? String) ?? ""
        let isWorking = (rawStatus == "generating" || rawStatus == "running") && age <= config.workingSeconds
        let status = isWorking ? "working" : "idle"
        let entry = AgentSessionEntry(
          name: "Cursor",
          app: "cursor",
          status: status,
          title: name.isEmpty ? "Cursor Composer" : name,
          needs: "",
          cwd: "",
          updated: isoString(from: updatedDate),
          path: globalDB.path,
          focus: "app:com.todesktop.230313mzl4w4u92",
          runID: "",
          tmux: "",
          sessionID: id
        )
        out.append(TrackedSession(
          entry: entry,
          ageSeconds: age,
          pid: nil,
          toolKey: "cursor",
          working: isWorking,
          detail: isWorking ? "working · \(formatAge(age))" : formatAge(age),
          focusTarget: "app:com.todesktop.230313mzl4w4u92"
        ))
      }
    }

    if out.isEmpty && cursorAlive {
      let entry = AgentSessionEntry(
        name: "Cursor",
        app: "cursor",
        status: "idle",
        title: "Cursor",
        needs: "",
        cwd: "",
        updated: isoString(from: now),
        path: "",
        focus: "app:com.todesktop.230313mzl4w4u92",
        runID: "",
        tmux: ""
      )
      out.append(TrackedSession(
        entry: entry,
        ageSeconds: 0,
        pid: nil,
        toolKey: "cursor",
        working: false,
        detail: "running",
        focusTarget: "app:com.todesktop.230313mzl4w4u92"
      ))
    }

    return out
  }

  private func scanAntigravity(now: Date, processes: [ProcessRecord]) -> [TrackedSession] {
    let agyAlive = processes.contains { $0.args.contains("Antigravity.app") || $0.comm.lowercased().contains("antigravity") }
    var out: [TrackedSession] = []

    let agyRoot = URL(fileURLWithPath: config.home).appendingPathComponent(".gemini/antigravity")
    let brainDir = agyRoot.appendingPathComponent("brain")
    let summaryDB = agyRoot.appendingPathComponent("conversation_summaries.db")
    let windowSeconds = max(config.activeSeconds, 7200)
    var trackedIDs: Set<String> = []

    if fm.fileExists(atPath: summaryDB.path) {
      let queryTop = """
        SELECT conversation_id, COALESCE(title, '') AS title, COALESCE(preview, '') AS preview,
               COALESCE(status, '') AS status, COALESCE(not_fully_idle, 0) AS nfi,
               COALESCE(last_modified_time, '') AS modified, COALESCE(workspace_uris, '') AS uris
        FROM conversation_summaries
        WHERE COALESCE(parent_conversation_id, '') = ''
          AND COALESCE(nesting_depth, 0) = 0
          AND COALESCE(killed, 0) = 0
        ORDER BY last_modified_time DESC
        LIMIT 40
        """
      let querySub = """
        SELECT parent_conversation_id,
               SUM(CASE WHEN status = 'CASCADE_RUN_STATUS_RUNNING' THEN 1 ELSE 0 END) AS running_sub
        FROM conversation_summaries
        WHERE COALESCE(parent_conversation_id, '') != '' AND COALESCE(killed, 0) = 0
        GROUP BY parent_conversation_id
        """

      let rows = (try? BaristaSQLite.queryReadOnly(path: summaryDB.path, sql: queryTop)) ?? []
      let subRows = (try? BaristaSQLite.queryReadOnly(path: summaryDB.path, sql: querySub)) ?? []
      var subRunningByParent: [String: Int] = [:]
      for sr in subRows {
        if let parent = sr["parent_conversation_id"]?.stringValue, !parent.isEmpty {
          subRunningByParent[parent] = sr["running_sub"]?.intValue ?? 0
        }
      }

      for row in rows {
        guard let cid = row["conversation_id"]?.stringValue, !cid.isEmpty else { continue }
        let transcriptURL = brainDir.appendingPathComponent(cid).appendingPathComponent(".system_generated/logs/transcript.jsonl")
        let transcriptMod = fm.fileExists(atPath: transcriptURL.path) ? fileModDate(transcriptURL) : nil
        let dbMod = parseDate(row["modified"]?.stringValue ?? "")
        let updatedDate = max(dbMod ?? .distantPast, transcriptMod ?? .distantPast)
        guard updatedDate > .distantPast else { continue }
        let age = max(0, now.timeIntervalSince(updatedDate))

        let dbStatus = row["status"]?.stringValue ?? ""
        let notFullyIdle = (row["nfi"]?.intValue ?? 0) != 0
        let runningSubs = subRunningByParent[cid] ?? 0
        let tailState = parseAgyTranscriptState(fileURL: transcriptURL)

        let isWorking = dbStatus == "CASCADE_RUN_STATUS_RUNNING"
          || runningSubs > 0
          || notFullyIdle
          || (tailState.inTurn && age <= config.workingSeconds)
        let hasNeeds = !tailState.needs.isEmpty && age <= config.needsSeconds

        if !isWorking && !hasNeeds && age > windowSeconds {
          continue
        }

        let cwd = parseAgyWorkspaceURI(row["uris"]?.stringValue ?? "")
        let rawTitle = (row["title"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let rawPreview = (row["preview"]?.stringValue ?? "")
          .split(separator: "\n")
          .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
          .first { !$0.isEmpty } ?? ""

        let title = !rawTitle.isEmpty ? rawTitle
          : (!tailState.title.isEmpty ? tailState.title
            : (!rawPreview.isEmpty ? clip(rawPreview, limit: 48)
              : (!cwd.isEmpty ? URL(fileURLWithPath: cwd).lastPathComponent : "agy (\(cid.prefix(8)))")))

        let status = hasNeeds ? "waiting" : (isWorking ? "working" : "idle")
        let detail: String
        if runningSubs > 0 {
          detail = "\(runningSubs) \(runningSubs == 1 ? "subagent" : "subagents")"
        } else if isWorking {
          detail = "working · \(formatAge(age))"
        } else {
          detail = formatAge(age)
        }
        let project = cwd.isEmpty ? "agy" : URL(fileURLWithPath: cwd).lastPathComponent
        let focusTarget = "agy:\(cid)"
        let entry = AgentSessionEntry(
          name: project,
          app: "agy",
          status: status,
          title: clip(title, limit: 64),
          needs: hasNeeds ? tailState.needs : "",
          cwd: cwd,
          updated: isoString(from: updatedDate),
          path: fm.fileExists(atPath: transcriptURL.path) ? transcriptURL.path : cwd,
          focus: focusTarget,
          runID: "",
          tmux: "",
          sessionID: cid
        )
        trackedIDs.insert(cid)
        out.append(TrackedSession(
          entry: entry,
          ageSeconds: age,
          pid: nil,
          toolKey: "agy",
          working: isWorking,
          detail: detail,
          focusTarget: focusTarget
        ))
        if out.count >= 15 { break }
      }
    }

    if out.count < 15,
       let subdirs = try? fm.contentsOfDirectory(
         at: brainDir,
         includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey],
         options: [.skipsHiddenFiles]
       ) {
      let candidates = subdirs
        .filter { url in
          let cid = url.lastPathComponent
          guard !trackedIDs.contains(cid) else { return false }
          let transcript = url.appendingPathComponent(".system_generated/logs/transcript.jsonl")
          return fm.fileExists(atPath: transcript.path)
        }
        .compactMap { url -> (url: URL, transcript: URL, mod: Date)? in
          let transcript = url.appendingPathComponent(".system_generated/logs/transcript.jsonl")
          guard let mod = fileModDate(transcript) else { return nil }
          return (url, transcript, mod)
        }
        .sorted { $0.mod > $1.mod }
        .prefix(12)

      for item in candidates {
        let age = max(0, now.timeIntervalSince(item.mod))
        if age > windowSeconds && !agyAlive { continue }
        let convID = item.url.lastPathComponent
        let tailState = parseAgyTranscriptState(fileURL: item.transcript)
        let isWorking = tailState.inTurn && age <= config.workingSeconds
        let status = !tailState.needs.isEmpty ? "waiting" : (isWorking ? "working" : "idle")
        let focusTarget = "agy:\(convID)"

        let entry = AgentSessionEntry(
          name: "agy",
          app: "agy",
          status: status,
          title: tailState.title.isEmpty ? "agy (\(convID.prefix(8)))" : tailState.title,
          needs: tailState.needs,
          cwd: "",
          updated: tailState.updatedAt.isEmpty ? isoString(from: item.mod) : tailState.updatedAt,
          path: item.transcript.path,
          focus: focusTarget,
          runID: "",
          tmux: "",
          sessionID: convID
        )
        out.append(TrackedSession(
          entry: entry,
          ageSeconds: age,
          pid: nil,
          toolKey: "agy",
          working: isWorking,
          detail: isWorking ? "working · \(formatAge(age))" : formatAge(age),
          focusTarget: focusTarget
        ))
      }
    }

    if out.isEmpty && agyAlive {
      let entry = AgentSessionEntry(
        name: "agy",
        app: "agy",
        status: "idle",
        title: "agy",
        needs: "",
        cwd: "",
        updated: isoString(from: now),
        path: "",
        focus: "app:com.google.antigravity",
        runID: "",
        tmux: "",
        sessionID: ""
      )
      out.append(TrackedSession(
        entry: entry,
        ageSeconds: 0,
        pid: nil,
        toolKey: "agy",
        working: false,
        detail: "running",
        focusTarget: "app:com.google.antigravity"
      ))
    }

    return out
  }

  private func parseAgyWorkspaceURI(_ raw: String) -> String {
    guard !raw.isEmpty,
          let data = raw.data(using: .utf8),
          let items = (try? JSONSerialization.jsonObject(with: data)) as? [String]
    else { return "" }
    for item in items {
      if item.hasPrefix("file://"), let url = URL(string: item) {
        return url.path
      }
      if item.hasPrefix("/") {
        return item
      }
    }
    return ""
  }

  private func parseAgyTranscriptState(fileURL: URL) -> (title: String, updatedAt: String, inTurn: Bool, needs: String) {
    guard fm.fileExists(atPath: fileURL.path) else { return ("", "", false, "") }
    let tail = readTailLines(fileURL: fileURL, maxBytes: 32768)
    var lastType = ""
    var lastStatus = ""
    var title = ""
    var updatedAt = ""

    for line in tail.reversed() {
      guard let data = line.data(using: .utf8),
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
      else { continue }
      if lastType.isEmpty {
        lastType = (obj["type"] as? String) ?? ""
        lastStatus = (obj["status"] as? String) ?? ""
        if let ts = obj["created_at"] as? String, !ts.isEmpty {
          updatedAt = ts
        }
      }
      if title.isEmpty, (obj["type"] as? String) == "USER_INPUT", let content = obj["content"] as? String {
        let cleaned = content
          .replacingOccurrences(of: "<USER_REQUEST>", with: "")
          .replacingOccurrences(of: "</USER_REQUEST>", with: "")
          .trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.isEmpty {
          title = clip(String(cleaned.split(separator: "\n").first ?? Substring(cleaned)), limit: 64)
        }
      }
      if !lastType.isEmpty && !title.isEmpty { break }
    }

    let inTurn = lastStatus == "RUNNING" || lastType == "USER_INPUT"
    return (title, updatedAt, inTurn, "")
  }

  private func probeLocalModels(processes: [ProcessRecord]) -> [BaristaLocalModelSummary] {
    var out: [BaristaLocalModelSummary] = []

    let lmRunning = processes.contains { $0.args.lowercased().contains("lm studio") || $0.comm == "lms" }
    if let lmsModels = fetchJSONModels(urlString: "http://127.0.0.1:1234/v1/models", keyPath: "data", field: "id") {
      out.append(BaristaLocalModelSummary(
        provider: "lmstudio",
        running: true,
        models: lmsModels,
        endpoint: "http://127.0.0.1:1234"
      ))
    } else if lmRunning {
      out.append(BaristaLocalModelSummary(
        provider: "lmstudio",
        running: true,
        models: [],
        endpoint: "http://127.0.0.1:1234"
      ))
    }

    if let ollamaPs = fetchJSONModels(urlString: "http://127.0.0.1:11434/api/ps", keyPath: "models", field: "name") {
      out.append(BaristaLocalModelSummary(
        provider: "ollama",
        running: true,
        models: ollamaPs,
        endpoint: "http://127.0.0.1:11434"
      ))
    }

    return out
  }

  // MARK: - Tail & Process Helpers

  private func listProcesses() -> [ProcessRecord] {
    let result = runCommand("/bin/ps", args: ["-eo", "pid=,ppid=,comm=,args="], timeout: 1.5)
    guard result.exitCode == 0 else { return [] }
    var records: [ProcessRecord] = []
    var interestingPIDs: [Int] = []

    for line in result.stdout.split(separator: "\n") {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      let parts = trimmed.split(maxSplits: 3, omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" })
      guard parts.count >= 3,
            let pid = Int(parts[0]),
            let ppid = Int(parts[1])
      else { continue }
      let comm = String(parts[2])
      let args = parts.count > 3 ? String(parts[3]) : comm
      let rec = ProcessRecord(pid: pid, ppid: ppid, comm: comm, args: args, cwd: nil)
      let lowerComm = URL(fileURLWithPath: comm).lastPathComponent.lowercased()
      if lowerComm == "claude" || lowerComm == "codex" || args.contains("/claude") || args.contains("/codex") {
        interestingPIDs.append(pid)
      }
      records.append(rec)
    }

    if !interestingPIDs.isEmpty {
      let pidArg = interestingPIDs.map(String.init).joined(separator: ",")
      let lsof = runCommand("/usr/sbin/lsof", args: ["-a", "-p", pidArg, "-d", "cwd", "-Fn"], timeout: 1.5)
      if lsof.exitCode == 0 {
        var cwdMap: [Int: String] = [:]
        var currentPID: Int?
        for line in lsof.stdout.split(separator: "\n") {
          if line.hasPrefix("p"), let p = Int(line.dropFirst()) {
            currentPID = p
          } else if line.hasPrefix("n"), let p = currentPID {
            cwdMap[p] = String(line.dropFirst())
          }
        }
        for idx in records.indices {
          if let found = cwdMap[records[idx].pid] {
            records[idx].cwd = found
          }
        }
      }
    }

    return records
  }

  private func windowForPID(_ startPID: Int, processes: [ProcessRecord]) -> Int? {
    guard let yabaiExe = resolveBinary(config.yabaiBinary, extraPaths: ["/opt/homebrew/bin/yabai", "/usr/local/bin/yabai"]) else {
      return nil
    }
    let res = runCommand(yabaiExe, args: ["-m", "query", "--windows"], timeout: 2.0)
    guard res.exitCode == 0,
          let data = res.stdout.data(using: .utf8),
          let windows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]]
    else { return nil }

    var byPID: [Int: Int] = [:]
    for w in windows {
      if let p = (w["pid"] as? NSNumber)?.intValue, let id = (w["id"] as? NSNumber)?.intValue, byPID[p] == nil {
        byPID[p] = id
      }
    }
    let parentByPID = Dictionary(uniqueKeysWithValues: processes.map { ($0.pid, $0.ppid) })
    var seen: Set<Int> = []
    var cursor = startPID
    while cursor > 0 && !seen.contains(cursor) {
      if let wid = byPID[cursor] { return wid }
      seen.insert(cursor)
      cursor = parentByPID[cursor] ?? 0
    }
    return nil
  }

  private func recentCodexSessionFiles(codexDir: URL, now: Date, limit: Int) -> [URL] {
    let sessionsRoot = codexDir.appendingPathComponent("sessions")
    guard fm.fileExists(atPath: sessionsRoot.path) else { return [] }
    let cal = Calendar.current
    var urls: [(url: URL, mod: Date)] = []

    for offset in 0..<config.codexScanDays {
      guard let day = cal.date(byAdding: .day, value: -offset, to: now) else { continue }
      let comps = cal.dateComponents([.year, .month, .day], from: day)
      guard let y = comps.year, let m = comps.month, let d = comps.day else { continue }
      let dayDir = sessionsRoot
        .appendingPathComponent(String(format: "%04d", y))
        .appendingPathComponent(String(format: "%02d", m))
        .appendingPathComponent(String(format: "%02d", d))
      guard let children = try? fm.contentsOfDirectory(
        at: dayDir,
        includingPropertiesForKeys: [.contentModificationDateKey],
        options: [.skipsHiddenFiles]
      ) else { continue }
      for child in children where child.pathExtension == "jsonl" {
        if let mod = fileModDate(child) {
          urls.append((child, mod))
        }
      }
    }

    return urls.sorted { $0.mod > $1.mod }.prefix(limit).map(\.url)
  }

  private struct CodexParsedTail {
    var sessionID: String = ""
    var cwd: String = ""
    var title: String = ""
    var model: String = ""
    var timestamp: String = ""
    var inTurn: Bool = false
    var needsInput: Bool = false
  }

  private func parseCodexJSONLTail(fileURL: URL) -> CodexParsedTail? {
    let headLines = readHeadLines(fileURL: fileURL, maxBytes: 8192)
    let tailLines = readTailLines(fileURL: fileURL, maxBytes: 49152)
    var out = CodexParsedTail()

    for line in headLines {
      guard let data = line.data(using: .utf8),
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
      else { continue }
      let type = obj["type"] as? String
      if type == "session_meta", let payload = obj["payload"] as? [String: Any] {
        out.sessionID = (payload["id"] as? String) ?? out.sessionID
        out.cwd = (payload["cwd"] as? String) ?? out.cwd
      } else if type == "turn_context", let payload = obj["payload"] as? [String: Any] {
        out.cwd = (payload["cwd"] as? String) ?? out.cwd
        out.model = (payload["model"] as? String) ?? out.model
      }
    }

    for line in tailLines {
      guard let data = line.data(using: .utf8),
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
      else { continue }
      if let ts = obj["timestamp"] as? String, !ts.isEmpty {
        out.timestamp = ts
      }
      let type = obj["type"] as? String
      if type == "turn_context", let payload = obj["payload"] as? [String: Any] {
        out.cwd = (payload["cwd"] as? String) ?? out.cwd
        out.model = (payload["model"] as? String) ?? out.model
      } else if type == "event_msg", let payload = obj["payload"] as? [String: Any] {
        let evType = (payload["type"] as? String) ?? ""
        switch evType {
        case "task_started", "agent_reasoning", "exec_command_begin", "mcp_tool_call_begin":
          out.inTurn = true
          out.needsInput = false
        case "task_complete", "turn_aborted":
          out.inTurn = false
        case "request_user_input", "request_user_input_async":
          out.inTurn = false
          out.needsInput = true
        case "user_message":
          if out.title.isEmpty, let msg = payload["message"] as? String {
            out.title = String(msg.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
          }
          out.inTurn = true
        default:
          break
        }
      }
    }

    if out.sessionID.isEmpty && out.cwd.isEmpty && out.title.isEmpty {
      return nil
    }
    return out
  }

  private struct ClaudeParsedTail {
    var sessionID: String = ""
    var cwd: String = ""
    var title: String = ""
    var model: String = ""
    var timestamp: String = ""
    var lastRole: String = ""
    var awaitingToolOrResponse: Bool = false
    var needsUserReply: Bool = false
  }

  private func parseClaudeJSONLTail(fileURL: URL) -> ClaudeParsedTail? {
    let lines = readTailLines(fileURL: fileURL, maxBytes: 49152)
    guard !lines.isEmpty else { return nil }
    var out = ClaudeParsedTail()
    for line in lines {
      guard let data = line.data(using: .utf8),
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
      else { continue }
      if let sid = obj["sessionId"] as? String, !sid.isEmpty { out.sessionID = sid }
      if let cwd = obj["cwd"] as? String, !cwd.isEmpty { out.cwd = cwd }
      if let ts = obj["timestamp"] as? String, !ts.isEmpty { out.timestamp = ts }
      if let msg = obj["message"] as? [String: Any] {
        let role = (msg["role"] as? String) ?? ""
        out.lastRole = role
        if let model = msg["model"] as? String, !model.isEmpty {
          out.model = model
        }
        let stopReason = (msg["stop_reason"] as? String) ?? ""
        if role == "user" {
          out.awaitingToolOrResponse = true
          out.needsUserReply = false
          if out.title.isEmpty, let content = msg["content"] as? String {
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
              out.title = String(trimmed.prefix(64))
            }
          }
        } else if role == "assistant" {
          if stopReason == "tool_use" {
            out.awaitingToolOrResponse = true
            out.needsUserReply = false
          } else {
            out.awaitingToolOrResponse = false
            out.needsUserReply = true
          }
        }
      }
    }
    return out
  }

  private func findRecentFiles(in root: URL, pathExtension: String, maxDepth: Int, limit: Int) -> [URL] {
    guard fm.fileExists(atPath: root.path) else { return [] }
    var collected: [(url: URL, mod: Date)] = []

    func walk(_ dir: URL, depth: Int) {
      guard depth <= maxDepth,
            let items = try? fm.contentsOfDirectory(
              at: dir,
              includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
              options: [.skipsHiddenFiles]
            )
      else { return }
      for item in items {
        let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
        if values?.isDirectory == true {
          walk(item, depth: depth + 1)
        } else if item.pathExtension == pathExtension, let mod = values?.contentModificationDate {
          collected.append((item, mod))
        }
      }
    }

    walk(root, depth: 0)
    return collected.sorted { $0.mod > $1.mod }.prefix(limit).map(\.url)
  }

  private func deduplicate(_ items: [TrackedSession]) -> [TrackedSession] {
    var seen: [String: TrackedSession] = [:]
    for item in items {
      let key = item.entry.id
      if let existing = seen[key] {
        if (!item.entry.needs.isEmpty && existing.entry.needs.isEmpty)
          || (item.working && !existing.working && existing.entry.needs.isEmpty) {
          seen[key] = item
        }
      } else {
        seen[key] = item
      }
    }
    return Array(seen.values)
  }

  private func normalizeToolKey(_ raw: String) -> String {
    switch raw.lowercased() {
    case "agy-sdk", "agy", "antigravity": return "agy"
    case "claude": return "claude"
    case "codex": return "codex"
    case "cursor": return "cursor"
    case "local": return "local"
    default: return "agy"
    }
  }

  private func formatCodexUsage(_ quota: BaristaCodexQuota?) -> String? {
    guard let quota else { return nil }
    if let wk = quota.secondaryRemainingPercent {
      return "\(Int(wk.rounded()))% wk"
    }
    if let p = quota.primaryRemainingPercent {
      return "\(Int(p.rounded()))% 5h"
    }
    return nil
  }

  private func formatAge(_ seconds: TimeInterval) -> String {
    let s = max(0, Int(seconds))
    if s < 60 { return "now" }
    if s < 3600 { return "\(s / 60)m" }
    return "\(s / 3600)h"
  }

  private func clip(_ text: String, limit: Int) -> String {
    if text.count <= limit { return text }
    return String(text.prefix(max(1, limit - 1))) + "…"
  }

  private func focusCommand(for target: String) -> String {
    "\(shellQuote(config.focusExecutable)) sessions focus \(shellQuote(target))"
  }

  private func shellQuote(_ value: String) -> String {
    "'\(value.replacingOccurrences(of: "'", with: "'\"'\"'"))'"
  }

  private func isSafeTmuxName(_ value: String) -> Bool {
    value.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == "." }
  }

  private func cwdMatchesProcess(_ cwd: String, processes: [ProcessRecord]) -> Bool {
    guard !cwd.isEmpty else { return false }
    return processes.contains { $0.cwd == cwd }
  }

  private func resolveBinary(_ primary: String, extraPaths: [String] = []) -> String? {
    if primary.contains("/") && fm.isExecutableFile(atPath: primary) {
      return primary
    }
    let dirs = (ProcessInfo.processInfo.environment["PATH"] ?? "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin")
      .split(separator: ":")
      .map(String.init)
    for dir in dirs {
      let candidate = URL(fileURLWithPath: dir).appendingPathComponent(primary).path
      if fm.isExecutableFile(atPath: candidate) { return candidate }
    }
    return extraPaths.first { fm.isExecutableFile(atPath: $0) }
  }

  private func readHeadLines(fileURL: URL, maxBytes: Int) -> [String] {
    guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return [] }
    defer { try? handle.close() }
    let data = handle.readData(ofLength: maxBytes)
    return String(decoding: data, as: UTF8.self).components(separatedBy: .newlines)
  }

  private func readTailLines(fileURL: URL, maxBytes: Int) -> [String] {
    guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return [] }
    defer { try? handle.close() }
    guard let attrs = try? fm.attributesOfItem(atPath: fileURL.path),
          let size = (attrs[.size] as? NSNumber)?.uint64Value
    else { return [] }
    let offset = size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0
    try? handle.seek(toOffset: offset)
    let data = handle.readDataToEndOfFile()
    var lines = String(decoding: data, as: UTF8.self).components(separatedBy: .newlines)
    if offset > 0 && !lines.isEmpty {
      lines.removeFirst()
    }
    return lines.filter { !$0.isEmpty }
  }

  private func fileModDate(_ url: URL) -> Date? {
    (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
  }

  private func hasTmuxSession(_ session: String) -> Bool {
    guard let exe = resolveBinary("tmux", extraPaths: ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux"]) else {
      return false
    }
    return runCommand(exe, args: ["has-session", "-t", session], timeout: 1.0).exitCode == 0
  }

  private func fetchJSONModels(urlString: String, keyPath: String, field: String) -> [String]? {
    guard let url = URL(string: urlString) else { return nil }
    let cfg = URLSessionConfiguration.ephemeral
    cfg.timeoutIntervalForRequest = 0.35
    cfg.timeoutIntervalForResource = 0.5
    let session = URLSession(configuration: cfg)
    let sem = DispatchSemaphore(value: 0)
    final class Box: @unchecked Sendable { var names: [String]? }
    let box = Box()
    let task = session.dataTask(with: url) { data, response, _ in
      defer { sem.signal() }
      guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
            let data,
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            let arr = obj[keyPath] as? [[String: Any]]
      else { return }
      box.names = arr.compactMap { $0[field] as? String }
    }
    task.resume()
    _ = sem.wait(timeout: .now() + 0.6)
    session.invalidateAndCancel()
    return box.names
  }

  private func runCommand(_ exe: String, args: [String], timeout: TimeInterval) -> (exitCode: Int32, stdout: String) {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: exe)
    proc.arguments = args
    let outPipe = Pipe()
    proc.standardOutput = outPipe
    proc.standardError = FileHandle.nullDevice
    do {
      try proc.run()
    } catch {
      return (-1, "")
    }
    let deadline = Date().addingTimeInterval(timeout)
    while proc.isRunning && Date() < deadline {
      Thread.sleep(forTimeInterval: 0.01)
    }
    if proc.isRunning {
      proc.terminate()
    }
    let data = outPipe.fileHandleForReading.readDataToEndOfFile()
    proc.waitUntilExit()
    return (proc.terminationStatus, String(decoding: data, as: UTF8.self))
  }

  private func isoString(from date: Date) -> String {
    Self.isoFormatter.string(from: date)
  }

  private func parseDate(_ raw: String) -> Date? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return nil }
    let normalized = trimmed
      .replacingOccurrences(of: #"^(\d{4}-\d{2}-\d{2}) (\d)"#, with: "$1T$2", options: .regularExpression)
      .replacingOccurrences(of: #"(T\d{2}:\d{2}:\d{2})\.\d+"#, with: "$1", options: .regularExpression)
    return Self.isoFormatterWithFrac.date(from: normalized) ?? Self.isoFormatter.date(from: normalized)
  }

  private static let isoFormatter: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    return f
  }()

  private static let isoFormatterWithFrac: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
  }()
}

private extension Optional where Wrapped == String {
  var isNilOrEmpty: Bool {
    switch self {
    case .none: return true
    case .some(let s): return s.isEmpty
    }
  }
}
