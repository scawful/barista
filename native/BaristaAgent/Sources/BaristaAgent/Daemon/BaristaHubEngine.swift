import BaristaCore
import Darwin
import Foundation

public struct BaristaHubConfig: Sendable {
  public var home: String
  public var baristaRoot: String
  public var cacheFile: String
  public var tokensCacheFile: String
  public var approvalsDBOverride: String?
  public var reportTTL: TimeInterval

  public init(
    home: String,
    baristaRoot: String,
    cacheFile: String,
    tokensCacheFile: String,
    approvalsDBOverride: String? = nil,
    reportTTL: TimeInterval = 5.0
  ) {
    self.home = home
    self.baristaRoot = baristaRoot
    self.cacheFile = cacheFile
    self.tokensCacheFile = tokensCacheFile
    self.approvalsDBOverride = approvalsDBOverride
    self.reportTTL = reportTTL
  }

  public static func fromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment) -> BaristaHubConfig {
    let fm = FileManager.default
    let home = (env["BARISTA_AGENTS_HOME"].flatMap { $0.isEmpty ? nil : $0 })
      ?? fm.homeDirectoryForCurrentUser.path
    let baristaRoot = (env["BARISTA_ROOT"].flatMap { $0.isEmpty ? nil : $0 })
      ?? "\(home)/src/lab/barista"
    let cacheFile = (env["BARISTA_HUB_CACHE"].flatMap { $0.isEmpty ? nil : $0 })
      ?? "\(home)/.cache/barista/hub_report.json"
    let tokensCacheFile = (env["BARISTA_TOKENS_CACHE"].flatMap { $0.isEmpty ? nil : $0 })
      ?? "\(home)/.cache/barista/tokens_cache.json"
    return BaristaHubConfig(
      home: home,
      baristaRoot: baristaRoot,
      cacheFile: cacheFile,
      tokensCacheFile: tokensCacheFile,
      approvalsDBOverride: env["BARISTA_APPROVALS_DB"],
      reportTTL: 5.0
    )
  }
}

private struct TokenParsedBucket: Codable {
  var dayKey: String
  var app: String
  var model: String
  var usage: TokenUsage
}

private struct TokenFileCursor: Codable {
  var mtime: Double
  var size: UInt64
  var buckets: [TokenParsedBucket]
}

private extension TokenUsage {
  func toEntry() -> TokenTotalsEntry {
    // A subscription transcript does not have a dollar amount. Keep cost
    // unknown instead of assigning a rate from a substring of a model name.
    TokenTotalsEntry(input: Double(input), output: Double(output),
                     cacheRead: Double(read), cacheWrite: Double(write))
  }
}

public final class BaristaHubEngine {
  public let config: BaristaHubConfig
  public let sessions: BaristaSessions
  public let dispatcher: BaristaDispatcher
  private let fm = FileManager.default
  private let buildLock = NSLock()

  public init(
    config: BaristaHubConfig = .fromEnvironment(),
    sessions: BaristaSessions = BaristaSessions(),
    dispatcher: BaristaDispatcher = BaristaDispatcher()
  ) {
    self.config = config
    self.sessions = sessions
    self.dispatcher = dispatcher
  }

  public func buildReport(limit: Int = 25, forceRefresh: Bool = false) -> HubReport {
    buildLock.lock()
    defer { buildLock.unlock() }

    let cacheURL = URL(fileURLWithPath: config.cacheFile)
    if !forceRefresh,
       let attrs = try? fm.attributesOfItem(atPath: cacheURL.path),
       let mod = attrs[.modificationDate] as? Date,
       Date().timeIntervalSince(mod) < config.reportTTL,
       let data = try? Data(contentsOf: cacheURL),
       let cached = try? JSONDecoder().decode(HubReport.self, from: data) {
      return cached
    }

    var errors: [String] = []
    let roots = discoverContextRoots()
    let afsEvents = scanAFS(roots: roots, limit: limit, errors: &errors)
    let handoffs = scanHandoffs(roots: roots, limit: limit, errors: &errors)
    let reviews = scanApprovalsAndReviews(roots: roots, limit: limit, errors: &errors)
    let sessionSnap = sessions.snapshot()
    let runs = dispatcher.listRuns(limit: limit)
    let providers = dispatcher.probeProviders()
    let tokens = scanTokens(runs: runs, quota: sessionSnap.codexQuota)

    let report = HubReport(
      generatedAt: isoString(from: Date()),
      afs: afsEvents,
      handoffs: handoffs,
      review: reviews,
      agents: sessionSnap.sessions,
      runs: runs,
      providers: providers,
      tokens: tokens,
      errors: errors
    )

    writeReportCache(report, to: cacheURL)
    return report
  }

  public func invalidateCache() {
    _ = try? fm.removeItem(atPath: config.cacheFile)
  }

  // MARK: - Context Roots

  private func discoverContextRoots() -> [String] {
    var candidates: [String] = []
    var seen: Set<String> = []

    func add(_ path: String) {
      let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
      guard !seen.contains(resolved) else { return }
      var isDir: ObjCBool = false
      guard fm.fileExists(atPath: resolved, isDirectory: &isDir), isDir.boolValue else { return }
      seen.insert(resolved)
      candidates.append(resolved)
    }

    add("\(config.home)/.context")
    add("\(config.home)/src/afs")
    add("\(config.baristaRoot)/.context")
    for proj in dispatcher.listProjects() {
      add("\(proj.path)/.context")
    }
    return candidates
  }

  // MARK: - AFS & Handoffs

  private func scanAFS(roots: [String], limit: Int, errors: inout [String]) -> [AFSEventEntry] {
    var out: [AFSEventEntry] = []

    for root in roots {
      let dbPath = URL(fileURLWithPath: root).appendingPathComponent("work_assistant.sqlite3").path
      guard fm.fileExists(atPath: dbPath) else { continue }
      do {
        let rows = try BaristaSQLite.queryReadOnly(
          path: dbPath,
          sql: "SELECT name FROM sqlite_master WHERE type='table'"
        )
        let tableSet = Set(rows.compactMap { $0["name"]?.stringValue })
        if tableSet.contains("events") {
          let evRows = try BaristaSQLite.queryReadOnly(
            path: dbPath,
            sql: "SELECT event_type, summary, source, created_at FROM events ORDER BY created_at DESC LIMIT ?",
            bindings: [.int(Int64(limit))]
          )
          let project = URL(fileURLWithPath: root).deletingLastPathComponent().lastPathComponent
          for r in evRows {
            let kind = r["event_type"]?.stringValue ?? "event"
            let summary = r["summary"]?.stringValue ?? kind
            let source = r["source"]?.stringValue ?? project
            let ts = r["created_at"]?.stringValue ?? ""
            out.append(AFSEventEntry(
              time: ts,
              project: project,
              kind: kind,
              title: summary,
              path: dbPath,
              agent: source,
              summary: summary
            ))
          }
        }
      } catch {
        errors.append("afs db \(root): \(error.localizedDescription)")
      }
    }

    for root in roots {
      let project = URL(fileURLWithPath: root).deletingLastPathComponent().lastPathComponent
      for subdir in ["notes", "scratchpad", "memory", "history"] {
        let dirURL = URL(fileURLWithPath: root).appendingPathComponent(subdir)
        guard let children = try? fm.contentsOfDirectory(
          at: dirURL,
          includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
          options: [.skipsHiddenFiles]
        ) else { continue }
        for file in children.prefix(8) {
          let vals = try? file.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
          guard vals?.isRegularFile == true else { continue }
          let mod = vals?.contentModificationDate ?? Date()
          out.append(AFSEventEntry(
            time: isoString(from: mod),
            project: project,
            kind: subdir,
            title: file.lastPathComponent,
            path: file.path,
            agent: "",
            summary: ""
          ))
        }
      }
    }

    out.sort { $0.time > $1.time }
    return Array(out.prefix(limit))
  }

  private func scanHandoffs(roots: [String], limit: Int, errors: inout [String]) -> [HandoffEntry] {
    var out: [HandoffEntry] = []
    for root in roots {
      let project = URL(fileURLWithPath: root).deletingLastPathComponent().lastPathComponent
      let handoffsDir = URL(fileURLWithPath: root).appendingPathComponent("handoffs")
      guard let files = try? fm.contentsOfDirectory(
        at: handoffsDir,
        includingPropertiesForKeys: [.contentModificationDateKey],
        options: [.skipsHiddenFiles]
      ) else { continue }

      for file in files {
        let mod = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
        if file.pathExtension == "json",
           let data = try? Data(contentsOf: file),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
          let title = (obj["title"] as? String) ?? (obj["summary"] as? String) ?? file.lastPathComponent
          let from = (obj["from"] as? String) ?? (obj["agent"] as? String) ?? "agent"
          let status = (obj["status"] as? String) ?? "open"
          let ts = (obj["updated_at"] as? String) ?? (obj["created_at"] as? String) ?? isoString(from: mod)
          out.append(HandoffEntry(
            time: ts,
            project: (obj["project"] as? String) ?? project,
            title: title,
            path: file.path,
            from: from,
            status: status
          ))
        } else if file.pathExtension == "md" {
          out.append(HandoffEntry(
            time: isoString(from: mod),
            project: project,
            title: file.deletingPathExtension().lastPathComponent,
            path: file.path,
            from: project,
            status: "open"
          ))
        }
      }
    }
    out.sort { $0.time > $1.time }
    return Array(out.prefix(limit))
  }

  private func scanApprovalsAndReviews(roots: [String], limit: Int, errors: inout [String]) -> [ReviewEntry] {
    var dbPaths: [String] = []
    if let override = config.approvalsDBOverride, !override.isEmpty, fm.fileExists(atPath: override) {
      dbPaths.append(override)
    }
    for root in roots {
      for name in ["approvals.sqlite3", "work_assistant.sqlite3"] {
        let candidate = URL(fileURLWithPath: root).appendingPathComponent(name).path
        if fm.fileExists(atPath: candidate) && !dbPaths.contains(candidate) {
          dbPaths.append(candidate)
        }
      }
    }

    var out: [ReviewEntry] = []
    var seenIDs: Set<String> = []
    for dbPath in dbPaths {
      do {
        let tables = try BaristaSQLite.queryReadOnly(
          path: dbPath,
          sql: "SELECT name FROM sqlite_master WHERE type='table'"
        )
        let tableNames = Set(tables.compactMap { $0["name"]?.stringValue })
        for table in ["approvals", "approval_requests", "review_items"] where tableNames.contains(table) {
          let rows = try BaristaSQLite.queryReadOnly(
            path: dbPath,
            sql: "SELECT * FROM \(table) ORDER BY rowid DESC LIMIT ?",
            bindings: [.int(Int64(limit))]
          )
          for row in rows {
            let reqID = row["request_id"]?.stringValue ?? row["id"]?.stringValue ?? UUID().uuidString
            guard !seenIDs.contains(reqID) else { continue }
            seenIDs.insert(reqID)
            let status = (row["status"]?.stringValue ?? "pending").lowercased()
            if status == "approved" || status == "rejected" || status == "denied" {
              continue
            }
            let title = row["title"]?.stringValue ?? row["action"]?.stringValue ?? row["tool"]?.stringValue ?? "Approval Request"
            let rawReason = row["reason"]?.stringValue ?? row["summary"]?.stringValue ?? row["command"]?.stringValue ?? ""
            let reason = rawReason.isEmpty ? "approval pending" : "approval pending: \(rawReason)"
            let project = row["project"]?.stringValue ?? row["agent"]?.stringValue ?? row["source"]?.stringValue ?? "agent"
            let created = row["created_at"]?.stringValue ?? row["updated_at"]?.stringValue ?? ""
            out.append(ReviewEntry(
              time: created,
              project: project,
              title: title,
              path: dbPath,
              reason: reason,
              requestID: reqID
            ))
          }
        }
      } catch {
        errors.append("review db \(dbPath): \(error.localizedDescription)")
      }
    }
    return Array(out.prefix(limit))
  }

  // MARK: - Incremental Token Scanner

  private func scanTokens(runs: [ManagedRunEntry], quota: CodexQuotaEntry?) -> TokenReportEntry {
    var cursorMap = loadTokensCache()
    var activeKeys: Set<String> = []

    let cal = Calendar.current
    let now = Date()
    let todayStart = cal.startOfDay(for: now)
    let weekStart = cal.date(byAdding: .day, value: -6, to: todayStart) ?? todayStart
    let todayStr = Self.dayFormatter.string(from: todayStart)
    let weekStartStr = Self.dayFormatter.string(from: weekStart)

    var todayTotal = TokenUsage()
    var weekTotal = TokenUsage()
    var appToday: [String: TokenUsage] = [:]
    var appWeek: [String: TokenUsage] = [:]
    var modelWeek: [String: TokenUsage] = [:]
    var dailyTotals: [String: Int] = [:]

    for back in (0..<14).reversed() {
      if let d = cal.date(byAdding: .day, value: -back, to: todayStart) {
        dailyTotals[Self.dayFormatter.string(from: d)] = 0
      }
    }

    func record(_ b: TokenParsedBucket) {
      let sum = b.usage.total
      guard sum > 0 else { return }
      let inWeek = b.dayKey >= weekStartStr && b.dayKey <= todayStr
      if inWeek {
        weekTotal.add(b.usage)
        appWeek[b.app, default: TokenUsage()].add(b.usage)
        if !b.model.isEmpty {
          modelWeek[b.model, default: TokenUsage()].add(b.usage)
        }
      }
      if !b.dayKey.isEmpty, dailyTotals[b.dayKey] != nil {
        dailyTotals[b.dayKey, default: 0] += sum
      }
      if b.dayKey == todayStr {
        todayTotal.add(b.usage)
        appToday[b.app, default: TokenUsage()].add(b.usage)
      }
    }

    var dayCache: [String: String] = [:]

    func processFile(_ fileURL: URL, parser: (URL, TimeInterval, inout [String: String]) -> [TokenParsedBucket]) {
      let key = fileURL.path
      activeKeys.insert(key)
      let stats = fileStats(fileURL)
      if let cached = cursorMap[key], cached.mtime == stats.mtime && cached.size == stats.size {
        cached.buckets.forEach(record)
      } else {
        let buckets = parser(fileURL, stats.mtime, &dayCache)
        cursorMap[key] = TokenFileCursor(mtime: stats.mtime, size: stats.size, buckets: buckets)
        buckets.forEach(record)
      }
    }

    for run in runs {
      if let usage = run.usage {
        let day = localDayKey(from: run.startedAt, fallbackMtime: Date().timeIntervalSince1970, cache: &dayCache)
        let normalizedApp = run.provider == "agy-sdk" ? "agy" : run.provider
        let prompt = TokenUsage.count(usage.promptTokenCount)
        let cached = min(TokenUsage.count(usage.cachedContentTokenCount), prompt)
        let output = TokenUsage.count(usage.candidatesTokenCount) + TokenUsage.count(usage.thoughtsTokenCount)
        record(TokenParsedBucket(dayKey: day, app: normalizedApp, model: run.model,
                                 usage: TokenUsage(input: prompt - cached, output: output, read: cached)))
      }
    }

    let agyBrainDir = URL(fileURLWithPath: config.home).appendingPathComponent(".gemini/antigravity/brain")
    for fileURL in recentAgyTranscripts(under: agyBrainDir, limit: 80) {
      processFile(fileURL, parser: parseAgyTokens)
    }

    let claudeDir = URL(fileURLWithPath: config.home).appendingPathComponent(".claude/projects")
    for fileURL in recentClaudeFiles(under: claudeDir, days: 14, limit: 50) {
      processFile(fileURL, parser: parseClaudeTokens)
    }

    let codexDir = URL(fileURLWithPath: config.home).appendingPathComponent(".codex/sessions")
    for fileURL in recentCodexFiles(under: codexDir, days: 14, limit: 50) {
      processFile(fileURL, parser: parseCodexTokens)
    }

    if cursorMap.count > 260 {
      cursorMap = cursorMap.filter { activeKeys.contains($0.key) }
    }
    saveTokensCache(cursorMap)

    let appOrder = ["agy", "claude", "codex", "cursor", "local"]
    let byApp = appWeek.keys.sorted { lhs, rhs in
      let lIdx = appOrder.firstIndex(of: lhs) ?? 99
      let rIdx = appOrder.firstIndex(of: rhs) ?? 99
      return lIdx != rIdx ? lIdx < rIdx : lhs < rhs
    }.map { app in
      TokenAppRow(
        app: app,
        today: (appToday[app] ?? TokenUsage()).toEntry(),
        week: (appWeek[app] ?? TokenUsage()).toEntry()
      )
    }
    let byModel = modelWeek.keys.sorted {
      let left = modelWeek[$0]?.total ?? 0
      let right = modelWeek[$1]?.total ?? 0
      return left == right ? $0 < $1 : left > right
    }.map { model in
      TokenModelRow(model: model, week: (modelWeek[model] ?? TokenUsage()).toEntry())
    }
    let daily = dailyTotals.keys.sorted().map { day in
      TokenDailyRow(date: day, total: Double(dailyTotals[day] ?? 0))
    }

    return TokenReportEntry(
      today: todayTotal.toEntry(),
      week: weekTotal.toEntry(),
      byApp: byApp,
      byModel: byModel,
      daily: daily,
      codexQuota: quota
    )
  }

  private func parseAgyTokens(fileURL: URL, fallbackMtime: TimeInterval, dayCache: inout [String: String]) -> [TokenParsedBucket] {
    var seenSteps: Set<Int> = []
    var grouped: [String: TokenUsage] = [:]

    forEachLineBytes(in: fileURL) { ptr, len in
      guard containsBytes(ptr, len, "\"PLANNER_RESPONSE\""),
            containsBytes(ptr, len, "\"input_tokens\"")
      else { return }
      let lineData = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: ptr), count: len, deallocator: .none)
      guard let obj = (try? JSONSerialization.jsonObject(with: lineData)) as? [String: Any],
            (obj["type"] as? String) == "PLANNER_RESPONSE"
      else { return }
      if let stepIdx = (obj["step_index"] as? NSNumber)?.intValue {
        if seenSteps.contains(stepIdx) { return }
        seenSteps.insert(stepIdx)
      }
      let input = TokenUsage.count(obj["input_tokens"])
      let output = TokenUsage.count(obj["output_tokens"])
      let cached = TokenUsage.count(obj["cache_read_tokens"])
      let model = (obj["model"] as? String) ?? "gemini"
      let day = localDayKey(from: obj["created_at"] as? String, fallbackMtime: fallbackMtime, cache: &dayCache)
      let groupKey = "\(day)|\(model)"
      grouped[groupKey, default: TokenUsage()].add(TokenUsage(input: input, output: output, read: cached))
    }
    return buckets(grouped, app: "agy")
  }

  private func buckets(_ grouped: [String: TokenUsage], app: String) -> [TokenParsedBucket] {
    grouped.map { key, usage in
      let parts = key.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
      return TokenParsedBucket(dayKey: String(parts[0]), app: app,
                               model: parts.count > 1 ? String(parts[1]) : app, usage: usage)
    }
  }

  private func parseClaudeTokens(fileURL: URL, fallbackMtime: TimeInterval, dayCache: inout [String: String]) -> [TokenParsedBucket] {
    var grouped: [String: TokenUsage] = [:]

    var received: [String: TokenUsage] = [:]
    var keys: [String: String] = [:]

    forEachLineBytes(in: fileURL) { ptr, len in
      guard containsBytes(ptr, len, "\"usage\""), containsBytes(ptr, len, "\"input_tokens\"") else { return }
      let sample: TokenUsage
      let model: String
      let rawTS: String?
      let messageID: String?
      let requestID: String?
      if len <= 262_144 {
        let data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: ptr), count: len, deallocator: .none)
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let msg = obj["message"] as? [String: Any],
              msg["role"] as? String != "user",
              let usage = msg["usage"] as? [String: Any] else { return }
        sample = .claude(usage)
        model = msg["model"] as? String ?? "claude"
        rawTS = obj["timestamp"] as? String
        messageID = msg["id"] as? String
        requestID = obj["requestId"] as? String
      } else {
        guard let extracted = extractClaudeLargeLineUsage(ptr: ptr, len: len) else { return }
        sample = extracted.usage
        model = extracted.model ?? "claude"
        rawTS = extracted.timestamp
        messageID = extracted.message
        requestID = extracted.request
      }
      guard sample.total > 0 else { return }
      let day = localDayKey(from: rawTS, fallbackMtime: fallbackMtime, cache: &dayCache)
      var group = "\(day)|\(model)"
      var delta = sample
      if let id = messageID, !id.isEmpty {
        let key = "\(id)|\(requestID ?? "")"
        delta = received[key, default: TokenUsage()].delta(to: sample)
        group = keys[key] ?? group
        keys[key] = group
      }
      if delta.total > 0 { grouped[group, default: TokenUsage()].add(delta) }
    }
    return buckets(grouped, app: "claude")
  }

  private func parseCodexTokens(fileURL: URL, fallbackMtime: TimeInterval, dayCache: inout [String: String]) -> [TokenParsedBucket] {
    var model = "codex"
    var previous = TokenUsage()
    var grouped: [String: TokenUsage] = [:]
    forEachLineBytes(in: fileURL) { ptr, len in
      guard len <= 65_536 else { return }
      let isTurn = containsBytes(ptr, min(len, 600), "turn_context")
      guard isTurn || containsBytes(ptr, len, "token_count") else { return }
      let data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: ptr), count: len, deallocator: .none)
      guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            let payload = obj["payload"] as? [String: Any] else { return }
      if obj["type"] as? String == "turn_context", let m = payload["model"] as? String, !m.isEmpty { model = m }
      guard payload["type"] as? String == "token_count", let info = payload["info"] as? [String: Any] else { return }
      let usage = previous.codexDelta(info)
      if usage.total > 0 {
        let day = localDayKey(from: obj["timestamp"] as? String, fallbackMtime: fallbackMtime, cache: &dayCache)
        grouped["\(day)|\(model)", default: TokenUsage()].add(usage)
      }
    }
    return buckets(grouped, app: "codex")
  }

  private func localDayKey(from rawTimestamp: String?, fallbackMtime: TimeInterval, cache: inout [String: String]) -> String {
    if let raw = rawTimestamp?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
      let bytes = Array(raw.utf8)
      if raw.hasSuffix("Z"), bytes.count >= 19, bytes[4] == 45, bytes[7] == 45, bytes[10] == 84 {
        let hourKey = String(decoding: bytes.prefix(13), as: UTF8.self)
        if let hit = cache[hourKey] { return hit }
        if let yr = parseDigits(bytes, 0..<4),
           let mo = parseDigits(bytes, 5..<7),
           let dy = parseDigits(bytes, 8..<10),
           let hr = parseDigits(bytes, 11..<13) {
          var utcTm = tm()
          utcTm.tm_year = Int32(yr - 1900)
          utcTm.tm_mon = Int32(mo - 1)
          utcTm.tm_mday = Int32(dy)
          utcTm.tm_hour = Int32(hr)
          utcTm.tm_min = 0
          utcTm.tm_sec = 0
          utcTm.tm_isdst = 0
          var epoch = timegm(&utcTm)
          if epoch >= 0 {
            var localTm = tm()
            localtime_r(&epoch, &localTm)
            let formatted = String(format: "%04d-%02d-%02d", Int(localTm.tm_year) + 1900, Int(localTm.tm_mon) + 1, Int(localTm.tm_mday))
            cache[hourKey] = formatted
            return formatted
          }
        }
      }
      if let date = Self.isoFormatterWithFrac.date(from: raw) ?? Self.isoFormatter.date(from: raw) {
        return Self.dayFormatter.string(from: date)
      }
      if raw.count >= 10 {
        let prefix = String(raw.prefix(10))
        if prefix.split(separator: "-").count == 3 { return prefix }
      }
    }
    return Self.dayFormatter.string(from: Date(timeIntervalSince1970: fallbackMtime))
  }

  private func parseDigits(_ bytes: [UInt8], _ range: Range<Int>) -> Int? {
    var acc = 0
    for idx in range {
      let b = bytes[idx]
      guard b >= 48 && b <= 57 else { return nil }
      acc = acc * 10 + Int(b - 48)
    }
    return acc
  }

  private func forEachLineBytes(in url: URL, _ body: (UnsafePointer<UInt8>, Int) -> Void) {
    guard let fp = fopen(url.path, "rb") else { return }
    defer { fclose(fp) }
    var linePtr: UnsafeMutablePointer<CChar>?
    var cap = 0
    defer { free(linePtr) }
    while true {
      let n = getline(&linePtr, &cap, fp)
      if n < 0 { break }
      var len = Int(n)
      guard let ptr = linePtr else { continue }
      while len > 0 && (ptr[len - 1] == 10 || ptr[len - 1] == 13) {
        len -= 1
      }
      guard len > 0 else { continue }
      let u8 = UnsafeRawPointer(ptr).assumingMemoryBound(to: UInt8.self)
      body(u8, len)
    }
  }

  private func containsBytes(_ buf: UnsafePointer<UInt8>, _ len: Int, _ needle: StaticString) -> Bool {
    indexOfBytes(buf, len, from: 0, needle) != nil
  }

  private func indexOfBytes(_ buf: UnsafePointer<UInt8>, _ len: Int, from offset: Int = 0, _ needle: StaticString) -> Int? {
    let nLen = needle.utf8CodeUnitCount
    guard offset >= 0, len - offset >= nLen, nLen > 0 else { return nil }
    return needle.withUTF8Buffer { nBuf in
      guard let nBase = nBuf.baseAddress,
            let hit = memmem(buf.advanced(by: offset), len - offset, nBase, nLen)
      else { return nil }
      return UnsafeRawPointer(hit) - UnsafeRawPointer(buf)
    }
  }

  private func extractClaudeLargeLineUsage(
    ptr: UnsafePointer<UInt8>,
    len: Int
  ) -> (usage: TokenUsage, model: String?, timestamp: String?, message: String?, request: String?)? {
    var searchStart = 0
    var usageDict: [String: Any]?
    var usageBraceStart = 0

    while let keyIdx = indexOfBytes(ptr, len, from: searchStart, "\"usage\"") {
      var cursor = keyIdx + 7
      while cursor < len && (ptr[cursor] == 32 || ptr[cursor] == 9) { cursor += 1 }
      guard cursor < len, ptr[cursor] == 58 /* ':' */ else {
        searchStart = keyIdx + 7
        continue
      }
      cursor += 1
      while cursor < len && (ptr[cursor] == 32 || ptr[cursor] == 9) { cursor += 1 }
      guard cursor < len, ptr[cursor] == 123 /* '{' */ else {
        searchStart = keyIdx + 7
        continue
      }

      let braceStart = cursor
      let maxEnd = min(len, braceStart + 8192)
      var depth = 0
      var inString = false
      var escaped = false
      var braceEnd = -1
      while cursor < maxEnd {
        let ch = ptr[cursor]
        if inString {
          if escaped {
            escaped = false
          } else if ch == 92 /* '\' */ {
            escaped = true
          } else if ch == 34 /* '"' */ {
            inString = false
          }
        } else {
          if ch == 34 /* '"' */ {
            inString = true
          } else if ch == 123 /* '{' */ {
            depth += 1
          } else if ch == 125 /* '}' */ {
            depth -= 1
            if depth == 0 {
              braceEnd = cursor
              break
            }
          }
        }
        cursor += 1
      }

      if braceEnd > braceStart {
        let sliceData = Data(
          bytesNoCopy: UnsafeMutableRawPointer(mutating: ptr.advanced(by: braceStart)),
          count: braceEnd - braceStart + 1,
          deallocator: .none
        )
        if let parsed = (try? JSONSerialization.jsonObject(with: sliceData)) as? [String: Any],
           parsed["input_tokens"] != nil || parsed["output_tokens"] != nil {
          usageDict = parsed
          usageBraceStart = braceStart
          break
        }
      }
      searchStart = keyIdx + 7
    }

    guard let usage = usageDict else { return nil }
    let headLen = min(len, 4096)
    let tailStart = max(0, len - 4096)
    let tailLen = len - tailStart
    let preStart = max(0, usageBraceStart - 2500)
    let preLen = usageBraceStart - preStart

    let model = extractJSONStringField(ptr: ptr.advanced(by: preStart), len: preLen, key: "\"model\"")
      ?? extractJSONStringField(ptr: ptr, len: headLen, key: "\"model\"")
      ?? extractJSONStringField(ptr: ptr.advanced(by: tailStart), len: tailLen, key: "\"model\"")
    let ts = extractJSONStringField(ptr: ptr.advanced(by: tailStart), len: tailLen, key: "\"timestamp\"")
      ?? extractJSONStringField(ptr: ptr, len: headLen, key: "\"timestamp\"")
    let message = extractJSONStringField(ptr: ptr, len: headLen, key: "\"id\"")
    let request = extractJSONStringField(ptr: ptr.advanced(by: tailStart), len: tailLen, key: "\"requestId\"")
    return (.claude(usage), model, ts, message, request)
  }

  private func extractJSONStringField(ptr: UnsafePointer<UInt8>, len: Int, key: StaticString) -> String? {
    var searchStart = 0
    let keyLen = key.utf8CodeUnitCount
    while let keyIdx = indexOfBytes(ptr, len, from: searchStart, key) {
      var cursor = keyIdx + keyLen
      while cursor < len && (ptr[cursor] == 32 || ptr[cursor] == 9) { cursor += 1 }
      guard cursor < len, ptr[cursor] == 58 /* ':' */ else {
        searchStart = keyIdx + keyLen
        continue
      }
      cursor += 1
      while cursor < len && (ptr[cursor] == 32 || ptr[cursor] == 9) { cursor += 1 }
      guard cursor < len, ptr[cursor] == 34 /* '"' */ else {
        searchStart = keyIdx + keyLen
        continue
      }
      cursor += 1
      let valStart = cursor
      var escaped = false
      while cursor < len {
        let ch = ptr[cursor]
        if escaped {
          escaped = false
        } else if ch == 92 {
          escaped = true
        } else if ch == 34 {
          let count = cursor - valStart
          if count > 0 && count < 256 {
            return String(decoding: UnsafeBufferPointer(start: ptr.advanced(by: valStart), count: count), as: UTF8.self)
          }
          return nil
        }
        cursor += 1
      }
      return nil
    }
    return nil
  }

  private func recentAgyTranscripts(under brainRoot: URL, limit: Int) -> [URL] {
    guard fm.fileExists(atPath: brainRoot.path),
          let dirs = try? fm.contentsOfDirectory(
            at: brainRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
          )
    else { return [] }
    let cutoff = Date().addingTimeInterval(-14 * 86400)
    var found: [(url: URL, mod: Date)] = []
    for dir in dirs {
      let transcript = dir.appendingPathComponent(".system_generated/logs/transcript.jsonl")
      if fm.fileExists(atPath: transcript.path),
         let attrs = try? fm.attributesOfItem(atPath: transcript.path),
         let mod = attrs[.modificationDate] as? Date,
         mod >= cutoff {
        found.append((transcript, mod))
      }
    }
    return found.sorted { $0.mod > $1.mod }.prefix(limit).map(\.url)
  }

  private func recentCodexFiles(under root: URL, days: Int = 14, limit: Int) -> [URL] {
    guard fm.fileExists(atPath: root.path) else { return [] }
    let cal = Calendar.current
    let today = Date()
    let dayFmt = DateFormatter()
    dayFmt.locale = Locale(identifier: "en_US_POSIX")
    dayFmt.dateFormat = "yyyy/MM/dd"

    var found: [(url: URL, mod: Date)] = []
    for offset in 0..<days {
      guard let date = cal.date(byAdding: .day, value: -offset, to: today) else { continue }
      let folder = root.appendingPathComponent(dayFmt.string(from: date), isDirectory: true)
      guard let entries = try? fm.contentsOfDirectory(
        at: folder,
        includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
        options: [.skipsHiddenFiles]
      ) else { continue }
      for url in entries where url.pathExtension == "jsonl" {
        let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey])
        if vals?.isRegularFile == true {
          found.append((url, vals?.contentModificationDate ?? date))
        }
      }
    }
    return found.sorted { $0.mod > $1.mod }.prefix(limit).map(\.url)
  }

  private func recentClaudeFiles(under root: URL, days: Int = 14, limit: Int) -> [URL] {
    guard fm.fileExists(atPath: root.path),
          let top = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
          )
    else { return [] }
    let cutoff = Date().addingTimeInterval(-Double(days) * 86400)
    var found: [(url: URL, mod: Date)] = []

    for item in top {
      let vals = try? item.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .contentModificationDateKey])
      if vals?.isRegularFile == true, item.pathExtension == "jsonl" {
        if let mod = vals?.contentModificationDate, mod >= cutoff {
          found.append((item, mod))
        }
      } else if vals?.isDirectory == true {
        guard let children = try? fm.contentsOfDirectory(
          at: item,
          includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
          options: [.skipsHiddenFiles]
        ) else { continue }
        for child in children where child.pathExtension == "jsonl" {
          let cVals = try? child.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey])
          if cVals?.isRegularFile == true, let mod = cVals?.contentModificationDate, mod >= cutoff {
            found.append((child, mod))
          }
        }
      }
    }
    return found.sorted { $0.mod > $1.mod }.prefix(limit).map(\.url)
  }

  private func fileStats(_ url: URL) -> (mtime: Double, size: UInt64) {
    guard let attrs = try? fm.attributesOfItem(atPath: url.path) else { return (0, 0) }
    let mod = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
    let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
    return (mod, size)
  }

  private func loadTokensCache() -> [String: TokenFileCursor] {
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: config.tokensCacheFile)),
          let decoded = try? JSONDecoder().decode([String: TokenFileCursor].self, from: data)
    else { return [:] }
    return decoded
  }

  private func saveTokensCache(_ map: [String: TokenFileCursor]) {
    let url = URL(fileURLWithPath: config.tokensCacheFile)
    try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let data = try? JSONEncoder().encode(map) {
      try? data.write(to: url, options: .atomic)
    }
  }

  private func writeReportCache(_ report: HubReport, to url: URL) {
    try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let data = try? JSONEncoder().encode(report) {
      try? data.write(to: url, options: .atomic)
    }
  }

  private func isoString(from date: Date) -> String {
    Self.isoFormatter.string(from: date)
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

  private static let dayFormatter: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd"
    return f
  }()
}
