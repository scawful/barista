import BaristaCore
import Combine
import Foundation

// The Hub's data: one JSON object from `scripts/agent_hub.py` (AFS activity,
// handoffs, docs to review, agent sessions, token use), and `ShownItems`,
// the files agents put in front of you with `barista-agent show`. Every field
// of the script's output is optional and read leniently; `HubView` draws it.

// MARK: - Times and numbers

/// Times as the hub script and `shown.json` write them: ISO 8601 with or
/// without fractional seconds or a zone (a time without a zone is local), a
/// bare date, or Unix seconds (milliseconds when too big to be seconds).
enum HubTime {
  static func parse(_ value: Any?) -> Date? {
    if let number = HubJSON.number(value) {
      guard number > 0 else { return nil }
      return Date(timeIntervalSince1970: number > 100_000_000_000 ? number / 1000 : number)
    }
    guard let raw = (value as? String)?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
    // `2026-11-23 10:00:00` is Python's str(datetime); it writes microseconds,
    // which ISO8601DateFormatter won't read.
    let text = raw
      .replacingOccurrences(of: #"^(\d{4}-\d{2}-\d{2}) (\d)"#, with: "$1T$2", options: .regularExpression)
      .replacingOccurrences(of: #"(T\d{2}:\d{2}:\d{2})\.\d+"#, with: "$1", options: .regularExpression)
    if let date = zoned.date(from: text) { return date }
    for formatter in local {
      if let date = formatter.date(from: text) { return date }
    }
    return nil
  }

  /// The ISO 8601 time `ShownItems` writes.
  static func string(_ date: Date) -> String { writer.string(from: date) }

  private static let zoned: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter
  }()

  private static let writer: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
  }()

  private static let local: [DateFormatter] = ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd"].map {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = $0
    return formatter
  }
}

enum HubFormat {
  /// Token counts as the page shows them: 340, 12K, 340K, 1.2M, 3.4B. One
  /// decimal below 10 of a unit, none above; a value that rounds up to 1000
  /// moves to the next unit.
  static func count(_ value: Double) -> String {
    guard value.isFinite else { return "–" }
    let sign = value < 0 ? "-" : ""
    let units = ["", "K", "M", "B", "T"]
    var scaled = abs(value)
    var unit = 0
    while scaled >= 1000 && unit < units.count - 1 {
      scaled /= 1000
      unit += 1
    }
    func rounded(_ value: Double) -> Double {
      unit == 0 || value >= 10 ? value.rounded() : (value * 10).rounded() / 10
    }
    var shown = rounded(scaled)
    if shown >= 1000 && unit < units.count - 1 {
      scaled /= 1000
      unit += 1
      shown = rounded(scaled)
    }
    var text = shown < 10 && unit > 0 ? String(format: "%.1f", shown) : String(format: "%.0f", shown)
    if text.hasSuffix(".0") { text.removeLast(2) }
    return sign + text + units[unit]
  }

  /// Dollars: cents below $100, whole dollars above.
  static func cost(_ usd: Double) -> String {
    guard usd.isFinite else { return "–" }
    if usd > 0 && usd < 0.01 { return "<$0.01" }
    if usd < 100 { return String(format: "$%.2f", usd) }
    return "$" + usd.formatted(.number.precision(.fractionLength(0)))
  }

  /// A short age for dense rows: now, 4m, 3h, 2d, then the date.
  static func age(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
    let seconds = now.timeIntervalSince(date)
    if seconds < 45 { return "now" }
    if seconds < 3600 { return "\(max(1, Int(seconds / 60)))m" }
    if seconds < 86_400 { return "\(Int(seconds / 3600))h" }
    if seconds < 7 * 86_400 { return "\(Int(seconds / 86_400))d" }
    let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
    return date.formatted(sameYear ? .dateTime.month(.abbreviated).day() : .dateTime.month(.abbreviated).day().year())
  }

  static func tilde(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }
}

/// Lenient readers for `JSONSerialization` values.
enum HubJSON {
  /// Numbers, and strings that hold one; never booleans.
  static func number(_ value: Any?) -> Double? {
    if let number = value as? NSNumber {
      return CFGetTypeID(number) == CFBooleanGetTypeID() ? nil : number.doubleValue
    }
    if let text = value as? String { return Double(text.trimmingCharacters(in: .whitespaces)) }
    return nil
  }

  static func string(_ value: Any?) -> String {
    if let text = value as? String { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
    if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() { return number.stringValue }
    return ""
  }

  /// A path with `~` expanded; empty when missing.
  static func path(_ value: Any?) -> String {
    let text = string(value)
    return text.isEmpty ? "" : (text as NSString).expandingTildeInPath
  }

  static func bool(_ value: Any?) -> Bool {
    if let flag = value as? Bool { return flag }
    if let text = value as? String {
      return ["1", "true", "yes"].contains(text.trimmingCharacters(in: .whitespaces).lowercased())
    }
    if let number = value as? NSNumber { return number.boolValue }
    return false
  }

  static func objects(_ value: Any?) -> [[String: Any]] {
    (value as? [Any])?.compactMap { $0 as? [String: Any] } ?? []
  }
}

// MARK: - The script's records

/// A record the page can reveal, copy, or open.
protocol HubPathItem {
  var path: String { get }
}

extension HubPathItem {
  var url: URL? { path.isEmpty ? nil : URL(fileURLWithPath: path) }
}

struct HubAFSEvent: Equatable, Identifiable, HubPathItem {
  var id: Int
  var time: Date?
  var project = ""
  var kind = ""
  var title = ""
  var path = ""
  var agent = ""

  /// An SF Symbol for the kind of entry.
  var symbol: String {
    let kind = kind.lowercased()
    if kind.contains("handoff") { return "arrow.right.circle" }
    if kind.contains("message") || kind.contains("hivemind") { return "bubble.left" }
    if kind.contains("task") || kind.contains("item") { return "checklist" }
    if kind.contains("board") { return "rectangle.3.group" }
    if kind.contains("inbox") { return "tray" }
    if kind.contains("state") { return "square.stack.3d.up" }
    if kind.contains("memory") || kind.contains("knowledge") { return "brain" }
    if kind.contains("review") { return "doc.text.magnifyingglass" }
    if kind.contains("note") || kind.contains("scratch") { return "note.text" }
    return "doc"
  }
}

struct HubHandoff: Equatable, Identifiable, HubPathItem {
  var id: Int
  var time: Date?
  var rawTime = ""
  var project = ""
  var title = ""
  var path = ""
  var from = ""
  var status = ""

  /// Statuses that mean someone picked the handoff up.
  static let acknowledged: Set<String> = [
    "ack", "acked", "acknowledged", "read", "seen", "done", "closed", "resolved", "complete", "completed",
    "archived", "cancelled", "canceled", "superseded", "accepted", "merged",
  ]

  /// Waits on you: it has a status, and the status isn't one that means it
  /// was picked up. A handoff without a status isn't counted.
  var isOpen: Bool {
    let status = status.lowercased()
    return !status.isEmpty && !Self.acknowledged.contains(status)
  }

  var key: String { "handoff|\(path)|\(title)|\(rawTime)" }
}

struct HubReview: Equatable, Identifiable, HubPathItem {
  var id: Int
  var time: Date?
  var rawTime = ""
  var project = ""
  var title = ""
  var path = ""
  var reason = ""
  var requestID = ""

  var key: String { "review|\(path)|\(title)|\(rawTime)" }
}

enum HubAgentApp: String, CaseIterable {
  case claude, codex, cursor, local, agy, other

  init(_ raw: String) {
    self = HubAgentApp(rawValue: raw.lowercased().trimmingCharacters(in: .whitespaces)) ?? .other
  }

  var title: String {
    switch self {
    case .claude: return "Claude"
    case .codex: return "Codex"
    case .cursor: return "Cursor"
    case .local: return "Local AI"
    case .agy: return "agy"
    case .other: return "Other"
    }
  }

  /// The name for a by-app token row, which may name an app this enum doesn't.
  static func title(_ raw: String) -> String {
    let app = HubAgentApp(raw)
    return app == .other && !raw.isEmpty ? raw : app.title
  }
}

enum HubAgentStatus: String, CaseIterable {
  case waiting, working, idle, done

  init(_ raw: String) {
    self = HubAgentStatus(rawValue: raw.lowercased().trimmingCharacters(in: .whitespaces)) ?? .idle
  }

  /// Order within an app's group.
  var rank: Int {
    switch self {
    case .waiting: return 0
    case .working: return 1
    case .idle: return 2
    case .done: return 3
    }
  }
}

struct HubAgent: Equatable, Identifiable, HubPathItem {
  var id: Int
  var name = ""
  var app = HubAgentApp.other
  var status = HubAgentStatus.idle
  var title = ""
  var needs = ""
  var cwd = ""
  var updated: Date?
  /// A transcript or session file; the working folder stands in when empty.
  var path = ""
  var focus = ""
  var runID = ""
  var tmux = ""

  var shownTitle: String { title.isEmpty ? (name.isEmpty ? "Session" : name) : title }
  var isManaged: Bool { !runID.isEmpty }

  /// What Reveal, Copy Path, and Open act on.
  var target: String { path.isEmpty ? cwd : path }

  /// Running sessions by app, in `HubAgentApp` order; inside an app, waiting
  /// first, then working, idle, and done, newest first.
  static func grouped(_ agents: [HubAgent]) -> [HubAgentGroup] {
    HubAgentApp.allCases.compactMap { app in
      let members = agents.filter { $0.app == app }.sorted {
        ($0.status.rank, -($0.updated?.timeIntervalSince1970 ?? 0)) < ($1.status.rank, -($1.updated?.timeIntervalSince1970 ?? 0))
      }
      return members.isEmpty ? nil : HubAgentGroup(app: app, agents: members)
    }
  }
}

struct HubAgentGroup: Equatable, Identifiable {
  let app: HubAgentApp
  let agents: [HubAgent]
  var id: HubAgentApp { app }
}

struct HubTokenTotals: Equatable {
  var input = 0.0
  var output = 0.0
  var cacheRead = 0.0
  var cacheWrite = 0.0
  var total = 0.0
  /// Shown only when the script knows it.
  var cost: Double?

  /// The input, output, and cache split, for the stacked bar.
  var split: [(name: String, value: Double)] {
    [("Input", input), ("Output", output), ("Cache read", cacheRead), ("Cache write", cacheWrite)]
  }

  var hasSplit: Bool { input + output + cacheRead + cacheWrite > 0 }

  /// An object with the five counts and `cost_usd`, or a bare number (the
  /// total). A missing `total` is the sum of the parts.
  init(_ value: Any? = nil) {
    if let object = value as? [String: Any] {
      input = HubJSON.number(object["input"]) ?? 0
      output = HubJSON.number(object["output"]) ?? 0
      cacheRead = HubJSON.number(object["cache_read"]) ?? 0
      cacheWrite = HubJSON.number(object["cache_write"]) ?? 0
      total = HubJSON.number(object["total"]) ?? input + output + cacheRead + cacheWrite
      cost = HubJSON.number(object["cost_usd"])
    } else if let number = HubJSON.number(value) {
      total = number
    }
  }
}

struct HubTokens: Equatable {
  struct App: Equatable, Identifiable {
    var id: Int
    var app: String
    var today: HubTokenTotals
    var week: HubTokenTotals
  }

  struct Model: Equatable, Identifiable {
    var id: Int
    var model: String
    var week: HubTokenTotals
  }

  struct Day: Equatable, Identifiable {
    var date: Date
    var total: Double
    var id: Date { date }
  }

  var today = HubTokenTotals()
  var week = HubTokenTotals()
  var byApp: [App] = []
  var byModel: [Model] = []
  var daily: [Day] = []

  var isEmpty: Bool {
    today.total == 0 && week.total == 0 && byApp.isEmpty && byModel.isEmpty && daily.allSatisfy { $0.total == 0 }
  }

  init(_ value: Any? = nil) {
    guard let object = value as? [String: Any] else { return }
    today = HubTokenTotals(object["today"])
    week = HubTokenTotals(object["week"])
    byApp = HubJSON.objects(object["by_app"]).enumerated().map { index, record in
      App(id: index, app: HubJSON.string(record["app"]), today: HubTokenTotals(record["today"]),
          week: HubTokenTotals(record["week"]))
    }
    byModel = HubJSON.objects(object["by_model"]).enumerated().map { index, record in
      Model(id: index, model: HubJSON.string(record["model"]), week: HubTokenTotals(record["week"] ?? record["total"]))
    }
    let calendar = Calendar.current
    daily = HubJSON.objects(object["daily"]).compactMap { record in
      guard let date = HubTime.parse(record["date"]) else { return nil }
      return Day(date: calendar.startOfDay(for: date), total: HubTokenTotals(record["total"]).total)
    }
  }

  /// `count` days ending on the newest day in `days`, one bar per day: days
  /// the script left out are zero, and repeated days add up.
  static func lastDays(_ days: [Day], count: Int = 14, calendar: Calendar = .current) -> [Day] {
    guard count > 0, let end = days.map(\.date).max().map({ calendar.startOfDay(for: $0) }) else { return [] }
    var sums: [Date: Double] = [:]
    for day in days { sums[calendar.startOfDay(for: day.date), default: 0] += day.total }
    return (0..<count).reversed().compactMap { back in
      calendar.date(byAdding: .day, value: -back, to: end).map { Day(date: $0, total: sums[$0] ?? 0) }
    }
  }
}

/// One thing in Needs You: a session waiting on you, a doc to review, or a
/// handoff nobody picked up.
enum HubNeed: Equatable, Identifiable {
  case agent(HubAgent)
  case review(HubReview)
  case handoff(HubHandoff)

  var id: String {
    switch self {
    case .agent(let agent): return "agent|\(agent.app.rawValue)|\(agent.name)|\(agent.cwd)|\(agent.id)"
    case .review(let review): return review.key
    case .handoff(let handoff): return handoff.key
    }
  }

  var time: Date? {
    switch self {
    case .agent(let agent): return agent.updated
    case .review(let review): return review.time
    case .handoff(let handoff): return handoff.time
    }
  }
}

struct HubProvider: Equatable, Identifiable {
  var id: String
  var label = ""
  var available = false
  var detail = ""
  var kind = ""

  var title: String { label.isEmpty ? id : label }
}

struct HubProject: Equatable, Identifiable {
  var id: String { path }
  var name: String
  var path: String
  var source = ""
}

struct HubSnapshot: Equatable {
  var generatedAt: Date?
  var afs: [HubAFSEvent] = []
  var handoffs: [HubHandoff] = []
  var review: [HubReview] = []
  var agents: [HubAgent] = []
  var providers: [HubProvider] = []
  var tokens = HubTokens()
  /// Sources the script couldn't read.
  var errors: [String] = []

  enum DecodeError: Error, Equatable {
    /// The output isn't JSON; carries its start.
    case notJSON(String)
    case notAnObject
  }

  /// Unknown keys are ignored, a missing or mistyped field is empty, and a
  /// record that isn't an object is skipped. Only output that isn't a JSON
  /// object throws.
  static func decode(_ data: Data) throws -> HubSnapshot {
    let value: Any
    do {
      value = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    } catch {
      let text = String(decoding: data.prefix(400), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
      let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
      throw DecodeError.notJSON(String(line.prefix(160)))
    }
    guard let object = value as? [String: Any] else { throw DecodeError.notAnObject }
    return HubSnapshot(object: object)
  }

  init() {}

  init(object: [String: Any]) {
    generatedAt = HubTime.parse(object["generated_at"])
    afs = HubJSON.objects(object["afs"]).enumerated().map { index, record in
      HubAFSEvent(id: index, time: HubTime.parse(record["time"]), project: HubJSON.string(record["project"]),
                  kind: HubJSON.string(record["kind"]), title: HubJSON.string(record["title"]),
                  path: HubJSON.path(record["path"]), agent: HubJSON.string(record["agent"]))
    }
    handoffs = HubJSON.objects(object["handoffs"]).enumerated().map { index, record in
      HubHandoff(id: index, time: HubTime.parse(record["time"]), rawTime: HubJSON.string(record["time"]),
                 project: HubJSON.string(record["project"]), title: HubJSON.string(record["title"]),
                 path: HubJSON.path(record["path"]), from: HubJSON.string(record["from"]),
                 status: HubJSON.string(record["status"]))
    }
    review = HubJSON.objects(object["review"]).enumerated().map { index, record in
      HubReview(id: index, time: HubTime.parse(record["time"]), rawTime: HubJSON.string(record["time"]),
                project: HubJSON.string(record["project"]), title: HubJSON.string(record["title"]),
                path: HubJSON.path(record["path"]), reason: HubJSON.string(record["reason"]),
                requestID: HubJSON.string(record["request_id"]))
    }
    agents = HubJSON.objects(object["agents"]).enumerated().map { index, record in
      HubAgent(id: index, name: HubJSON.string(record["name"]), app: HubAgentApp(HubJSON.string(record["app"])),
               status: HubAgentStatus(HubJSON.string(record["status"])), title: HubJSON.string(record["title"]),
               needs: HubJSON.string(record["needs"]), cwd: HubJSON.path(record["cwd"]),
               updated: HubTime.parse(record["updated"]), path: HubJSON.path(record["path"]),
               focus: HubJSON.string(record["focus"]), runID: HubJSON.string(record["run_id"]),
               tmux: HubJSON.string(record["tmux"]))
    }
    providers = HubJSON.objects(object["providers"]).compactMap { record in
      let id = HubJSON.string(record["id"])
      guard !id.isEmpty else { return nil }
      return HubProvider(id: id, label: HubJSON.string(record["label"]),
                         available: HubJSON.bool(record["available"]), detail: HubJSON.string(record["detail"]),
                         kind: HubJSON.string(record["kind"]))
    }
    tokens = HubTokens(object["tokens"])
    if let list = object["errors"] as? [Any] {
      errors = list.map { HubJSON.string($0) }.filter { !$0.isEmpty }
    } else {
      let text = HubJSON.string(object["errors"])
      if !text.isEmpty { errors = [text] }
    }
  }

  /// Needs You, top first: waiting sessions (newest first), then docs to
  /// review and open handoffs, newest first. `dismissed` holds the keys of
  /// reviews and handoffs you set aside; a waiting session can't be.
  func needs(dismissed: Set<String> = []) -> [HubNeed] {
    let waiting = agents.filter { $0.status == .waiting }
      .sorted { ($0.updated ?? .distantPast) > ($1.updated ?? .distantPast) }
      .map(HubNeed.agent)
    let filteredReview = review.filter { item in
      !dismissed.contains(item.key)
        && !dismissed.contains("handoff|\(item.path)|\(item.title)|\(item.rawTime)")
    }
    let reviewPaths = Set(filteredReview.map(\.path).filter { !$0.isEmpty })
    let filteredHandoffs = handoffs.filter {
      $0.isOpen && !dismissed.contains($0.key) && ($0.path.isEmpty || !reviewPaths.contains($0.path))
    }
    let rest = (filteredReview.map(HubNeed.review) + filteredHandoffs.map(HubNeed.handoff))
      .enumerated()
      .sorted { ($0.element.time ?? .distantPast, -$0.offset) > ($1.element.time ?? .distantPast, -$1.offset) }
      .map(\.element)
    return waiting + rest
  }
}

// MARK: - Running the script

/// `scripts/agent_hub.py`, run with `/usr/bin/python3` off the main thread.
enum HubFeed {
  static let python = "/usr/bin/python3"
  /// A cold cache (the first run after a reboot) scans two weeks of
  /// transcripts, about 16 s; later runs take under a second.
  static let timeout: TimeInterval = 30

  /// `BARISTA_AGENT_HUB`, else `scripts/agent_hub.py` in the Barista config
  /// folder (`~/.config/sketchybar`, a link to the repo).
  static let scriptURL: URL = {
    if let path = ProcessInfo.processInfo.environment["BARISTA_AGENT_HUB"], !path.isEmpty {
      return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }
    return BaristaAppearance.stateURL.deletingLastPathComponent().appendingPathComponent("scripts/agent_hub.py")
  }()

  enum Failure: Error, Equatable {
    case missing(String)
    case couldNotRun(String)
    case timedOut(TimeInterval)
    case failed(Int32, String)
    case bad(HubSnapshot.DecodeError)

    var message: String {
      switch self {
      case .missing(let path):
        return "\(HubFormat.tilde(path)) wasn't found. Set BARISTA_AGENT_HUB to the script's path."
      case .couldNotRun(let reason):
        return "Couldn't run \(HubFeed.python): \(reason)"
      case .timedOut(let seconds):
        return "agent_hub.py took longer than \(Int(seconds)) s and was stopped."
      case .failed(let status, let line):
        return line.isEmpty ? "agent_hub.py exited with status \(status)." : "agent_hub.py failed: \(line)"
      case .bad(.notAnObject):
        return "agent_hub.py printed JSON that isn't an object."
      case .bad(.notJSON(let start)):
        return start.isEmpty ? "agent_hub.py printed nothing." : "agent_hub.py printed something that isn't JSON: \(start)"
      }
    }
  }

  /// Blocking. Output that decodes is kept even when the script exits with
  /// an error; the error's last line joins the snapshot's `errors`.
  static func load(script: URL = scriptURL, timeout: TimeInterval = timeout,
                   noCache: Bool = false) -> Result<HubSnapshot, Failure> {
    let envHub = ProcessInfo.processInfo.environment["BARISTA_AGENT_HUB"]
    if (envHub == nil || envHub!.isEmpty) && script == scriptURL {
      let report = BaristaHubEngine().buildReport(limit: 40, forceRefresh: noCache)
      do {
        let data = try JSONEncoder().encode(report)
        return .success(try HubSnapshot.decode(data))
      } catch let error as HubSnapshot.DecodeError {
        return .failure(.bad(error))
      } catch {
        return .failure(.bad(.notAnObject))
      }
    }
    let args = noCache ? [script.path, "--no-cache"] : [script.path]
    let run: (status: Int32, output: Data, errors: String)
    guard FileManager.default.isReadableFile(atPath: script.path) else { return .failure(.missing(script.path)) }
    switch runProcess(executable: URL(fileURLWithPath: python), arguments: args, timeout: timeout) {
    case .failure(let failure): return .failure(failure)
    case .success(let result): run = result
    }
    let problem = lastLine(run.errors)
    do {
      var snapshot = try HubSnapshot.decode(run.output)
      if run.status != 0 {
        snapshot.errors.append(problem.isEmpty ? "agent_hub.py exited with status \(run.status)." : problem)
      }
      return .success(snapshot)
    } catch let error as HubSnapshot.DecodeError {
      return .failure(run.status != 0 ? .failed(run.status, problem) : .bad(error))
    } catch {
      return .failure(.bad(.notAnObject))
    }
  }

  /// Output goes to files rather than pipes, so a child the script leaves
  /// running can't hold the read open past the timeout.
  static func runProcess(executable: URL, arguments: [String],
                         timeout: TimeInterval = timeout) -> Result<(status: Int32, output: Data, errors: String), Failure> {
    let files = FileManager.default
    let base = files.temporaryDirectory.appendingPathComponent("barista-hub-\(UUID().uuidString)")
    let outURL = base.appendingPathExtension("out")
    let errURL = base.appendingPathExtension("err")
    files.createFile(atPath: outURL.path, contents: nil)
    files.createFile(atPath: errURL.path, contents: nil)
    defer {
      try? files.removeItem(at: outURL)
      try? files.removeItem(at: errURL)
    }
    guard let out = try? FileHandle(forWritingTo: outURL), let err = try? FileHandle(forWritingTo: errURL) else {
      return .failure(.couldNotRun("no temporary file"))
    }
    defer {
      try? out.close()
      try? err.close()
    }

    let process = Process()
    process.executableURL = executable
    process.arguments = arguments
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = out
    process.standardError = err
    process.currentDirectoryURL = files.homeDirectoryForCurrentUser
    process.environment = environment()
    let exited = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in exited.signal() }
    do { try process.run() } catch { return .failure(.couldNotRun(error.localizedDescription)) }
    if exited.wait(timeout: .now() + timeout) == .timedOut {
      process.terminate()
      if exited.wait(timeout: .now() + 1) == .timedOut {
        kill(process.processIdentifier, SIGKILL)
        _ = exited.wait(timeout: .now() + 1)
      }
      return .failure(.timedOut(timeout))
    }
    let output = (try? Data(contentsOf: outURL)) ?? Data()
    let errors = String(decoding: (try? Data(contentsOf: errURL)) ?? Data(), as: UTF8.self)
    return .success((process.terminationStatus, output, errors))
  }

  /// launchd's PATH lacks Homebrew and `~/.local/bin`, where the tools the
  /// script calls live; stdout is UTF-8 whatever launchd's locale is.
  static func environment(_ base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
    var environment = base
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let preferred = ["/opt/homebrew/bin", "/usr/local/bin", home + "/.local/bin", home + "/.cargo/bin"]
    let current = (base["PATH"] ?? "").split(separator: ":").map(String.init)
    var seen = Set<String>()
    environment["PATH"] = (preferred + current + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"])
      .filter { !$0.isEmpty && seen.insert($0).inserted }
      .joined(separator: ":")
    if environment["PYTHONIOENCODING"] == nil { environment["PYTHONIOENCODING"] = "utf-8" }
    return environment
  }

  static func lastLine(_ text: String) -> String {
    let line = text.split(whereSeparator: \.isNewline).last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    return line.map { String($0.trimmingCharacters(in: .whitespaces).prefix(240)) } ?? ""
  }
}

// MARK: - Provider-agnostic dispatch & Pocket Hub

enum HubDispatch {
  private static let queue = DispatchQueue(label: "dev.barista.agent.dispatch", qos: .userInitiated)

  struct CommandError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
  }

  static let scriptURL: URL = {
    if let path = ProcessInfo.processInfo.environment["BARISTA_AGENT_DISPATCH"], !path.isEmpty {
      return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }
    return HubFeed.scriptURL.deletingLastPathComponent().appendingPathComponent("agent_dispatch.py")
  }()

  static let baristaScriptURL: URL = {
    if let path = ProcessInfo.processInfo.environment["BARISTA_AGENT_SCRIPT"], !path.isEmpty {
      return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }
    return HubFeed.scriptURL.deletingLastPathComponent().appendingPathComponent("barista_agent.sh")
  }()

  static let pocketURLFile: URL = {
    let env = ProcessInfo.processInfo.environment
    if let path = env["BARISTA_POCKET_URL_FILE"], !path.isEmpty {
      return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }
    return ShownItems.defaultURL.deletingLastPathComponent().appendingPathComponent("pocket_hub.url")
  }()

  static func pocketURL() -> URL? {
    guard let raw = try? String(contentsOf: pocketURLFile, encoding: .utf8) else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    return URL(string: trimmed)
  }

  private static var hasScriptOverride: Bool {
    !(ProcessInfo.processInfo.environment["BARISTA_AGENT_DISPATCH"] ?? "").isEmpty
  }

  static func pairURI(completion: @escaping (Result<String, CommandError>) -> Void) {
    queue.async {
      let cfg = BaristaServerConfig.fromEnvironment()
      let host = cfg.magicDNS ?? cfg.tailscaleIP ?? "127.0.0.1"
      let uri = BaristaPairing.makePairURI(host: host, ip: cfg.tailscaleIP ?? "", port: Int(cfg.port), token: cfg.token)
      DispatchQueue.main.async {
        if uri.hasPrefix("barista://pair") {
          completion(.success(uri))
        } else {
          completion(.failure(CommandError(message: "Could not read pairing URI.")))
        }
      }
    }
  }

  private static func runJSON(_ args: [String], timeout: TimeInterval = 20) -> Result<[String: Any], CommandError> {
    guard FileManager.default.isReadableFile(atPath: scriptURL.path) else {
      return .failure(CommandError(message: "\(HubFormat.tilde(scriptURL.path)) not found."))
    }
    switch HubFeed.runProcess(executable: URL(fileURLWithPath: HubFeed.python), arguments: [scriptURL.path] + args, timeout: timeout) {
    case .failure(let failure):
      return .failure(CommandError(message: failure.message))
    case .success(let run):
      if let obj = (try? JSONSerialization.jsonObject(with: run.output)) as? [String: Any] {
        if HubJSON.bool(obj["ok"]) || (run.status == 0 && obj["ok"] == nil) {
          return .success(obj)
        }
        let errMsg = HubJSON.string(obj["error"])
        return .failure(CommandError(message: errMsg.isEmpty ? "Dispatch command failed." : errMsg))
      }
      let errLine = HubFeed.lastLine(run.errors)
      return .failure(CommandError(message: errLine.isEmpty ? "agent_dispatch.py exited \(run.status)." : errLine))
    }
  }

  private static func asyncJSON(_ args: [String], timeout: TimeInterval = 20,
                                completion: @escaping (Result<[String: Any], CommandError>) -> Void) {
    queue.async {
      let res = runJSON(args, timeout: timeout)
      DispatchQueue.main.async { completion(res) }
    }
  }

  static func projects(completion: @escaping ([HubProject]) -> Void) {
    if !hasScriptOverride {
      queue.async {
        let list = BaristaDispatcher().listProjects().map {
          HubProject(name: $0.name, path: $0.path, source: $0.source)
        }
        DispatchQueue.main.async { completion(list) }
      }
      return
    }
    asyncJSON(["projects"], timeout: 10) { result in
      guard case .success(let obj) = result else { return completion([]) }
      let list = HubJSON.objects(obj["projects"]).compactMap { rec -> HubProject? in
        let path = HubJSON.path(rec["path"])
        guard !path.isEmpty else { return nil }
        let name = HubJSON.string(rec["name"])
        return HubProject(name: name.isEmpty ? URL(fileURLWithPath: path).lastPathComponent : name,
                          path: path, source: HubJSON.string(rec["source"]))
      }
      completion(list)
    }
  }

  static func dispatch(provider: String, prompt: String, cwd: String, model: String = "", mode: String = "interactive",
                       completion: @escaping (Result<String, CommandError>) -> Void) {
    if !hasScriptOverride {
      queue.async {
        do {
          let run = try BaristaDispatcher().dispatch(BaristaDispatchRequest(
            provider: provider,
            prompt: prompt,
            cwd: cwd.isEmpty ? nil : cwd,
            model: model.isEmpty ? nil : model,
            mode: mode
          ))
          DispatchQueue.main.async { completion(.success(run.runID)) }
        } catch {
          DispatchQueue.main.async { completion(.failure(CommandError(message: error.localizedDescription))) }
        }
      }
      return
    }
    var args = ["dispatch", "--provider", provider, "--prompt", prompt, "--mode", mode]
    if !cwd.isEmpty { args += ["--cwd", cwd] }
    if !model.isEmpty { args += ["--model", model] }
    asyncJSON(args, timeout: 25) { result in
      completion(result.map { obj in
        let run = obj["run"] as? [String: Any]
        return HubJSON.string(run?["run_id"])
      })
    }
  }

  static func reply(runID: String, message: String, completion: @escaping (Result<Void, CommandError>) -> Void) {
    if !hasScriptOverride {
      queue.async {
        do {
          _ = try BaristaDispatcher().replyRun(runID: runID, text: message)
          DispatchQueue.main.async { completion(.success(())) }
        } catch {
          DispatchQueue.main.async { completion(.failure(CommandError(message: error.localizedDescription))) }
        }
      }
      return
    }
    asyncJSON(["reply", runID, "--message", message], timeout: 15) { res in completion(res.map { _ in () }) }
  }

  static func handoff(runID: String, to provider: String, note: String = "",
                      completion: @escaping (Result<String, CommandError>) -> Void) {
    if !hasScriptOverride {
      queue.async {
        do {
          let run = try BaristaDispatcher().handoffRun(
            runID: runID,
            targetProvider: provider,
            title: note.isEmpty ? nil : note
          )
          DispatchQueue.main.async { completion(.success(run.runID)) }
        } catch {
          DispatchQueue.main.async { completion(.failure(CommandError(message: error.localizedDescription))) }
        }
      }
      return
    }
    var args = ["handoff", runID, "--to", provider]
    if !note.isEmpty { args += ["--note", note] }
    asyncJSON(args, timeout: 25) { res in
      completion(res.map { obj in
        let run = obj["run"] as? [String: Any]
        return HubJSON.string(run?["run_id"])
      })
    }
  }

  static func stop(runID: String, completion: @escaping (Result<Void, CommandError>) -> Void) {
    if !hasScriptOverride {
      queue.async {
        do {
          _ = try BaristaDispatcher().stopRun(runID: runID)
          DispatchQueue.main.async { completion(.success(())) }
        } catch {
          DispatchQueue.main.async { completion(.failure(CommandError(message: error.localizedDescription))) }
        }
      }
      return
    }
    asyncJSON(["stop", runID], timeout: 15) { res in completion(res.map { _ in () }) }
  }

  static func tail(runID: String, lines: Int = 160,
                   completion: @escaping (Result<(status: String, source: String, output: String), CommandError>) -> Void) {
    if !hasScriptOverride {
      queue.async {
        if let res = BaristaDispatcher().tailRun(runID: runID, lines: lines) {
          DispatchQueue.main.async { completion(.success((res.run.status, "log", res.log))) }
        } else {
          DispatchQueue.main.async { completion(.failure(CommandError(message: "Run not found: \(runID)"))) }
        }
      }
      return
    }
    asyncJSON(["tail", runID, "--lines", String(lines)], timeout: 10) { res in
      completion(res.map { obj in
        (HubJSON.string(obj["status"]), HubJSON.string(obj["source"]), obj["output"] as? String ?? "")
      })
    }
  }

  static func decideApproval(requestID: String, decision: String, because: String,
                             completion: @escaping (Result<Void, CommandError>) -> Void) {
    if !hasScriptOverride {
      queue.async {
        do {
          _ = try BaristaDispatcher().decideApproval(requestID: requestID, decision: decision, note: because)
          DispatchQueue.main.async { completion(.success(())) }
        } catch {
          DispatchQueue.main.async { completion(.failure(CommandError(message: error.localizedDescription))) }
        }
      }
      return
    }
    asyncJSON([decision, requestID, "--because", because], timeout: 20) { res in completion(res.map { _ in () }) }
  }

  static func pocketCommand(_ subcommand: String, completion: @escaping (Result<String, CommandError>) -> Void) {
    let script = baristaScriptURL
    queue.async {
      guard FileManager.default.isReadableFile(atPath: script.path) else {
        DispatchQueue.main.async { completion(.failure(CommandError(message: "\(HubFormat.tilde(script.path)) not found."))) }
        return
      }
      let result = HubFeed.runProcess(executable: URL(fileURLWithPath: "/bin/bash"),
                                      arguments: [script.path, "pocket", subcommand], timeout: 15)
      DispatchQueue.main.async {
        switch result {
        case .failure(let failure):
          completion(.failure(CommandError(message: failure.message)))
        case .success(let out):
          let text = String(decoding: out.output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
          if out.status == 0 {
            completion(.success(text))
          } else {
            let errLine = HubFeed.lastLine(out.errors)
            completion(.failure(CommandError(message: errLine.isEmpty ? "pocket \(subcommand) exited \(out.status)." : errLine)))
          }
        }
      }
    }
  }
}

// MARK: - The page's model

/// The last good snapshot, kept while the script runs again or fails. The
/// page calls `appeared()` when it shows and `tick()` every few seconds while
/// it's visible; nothing runs while no page shows.
final class HubModel: ObservableObject {
  static let shared = HubModel()
  /// Seconds between runs while the page shows.
  static let interval: TimeInterval = 30
  /// Seconds between the page's ticks, which also check `shown.json`.
  static let tickInterval: TimeInterval = 3
  private static let dismissedKey = "BaristaHubDismissed"
  private static let dismissedLimit = 300

  @Published private(set) var snapshot: HubSnapshot?
  @Published private(set) var loading = false
  /// Why the last run failed; cleared by a good one.
  @Published private(set) var problem: String?
  /// When the shown snapshot was read.
  @Published private(set) var updated: Date?
  /// The clock relative times are drawn against, moved on each run.
  @Published private(set) var now = Date()
  /// Keys of reviews and handoffs set aside from Needs You.
  @Published private(set) var dismissed: Set<String>

  let shown: ShownItems
  let script: URL
  private let timeout: TimeInterval
  private let defaults: UserDefaults
  private var attempted: Date?
  private let queue = DispatchQueue(label: "dev.barista.agent.hub", qos: .utility)

  init(shown: ShownItems = .shared, script: URL = HubFeed.scriptURL, timeout: TimeInterval = HubFeed.timeout,
       defaults: UserDefaults = BaristaDefaults.shared) {
    self.shown = shown
    self.script = script
    self.timeout = timeout
    self.defaults = defaults
    dismissed = Set(defaults.stringArray(forKey: Self.dismissedKey) ?? [])
  }

  var needs: [HubNeed] { snapshot?.needs(dismissed: dismissed) ?? [] }

  /// Runs the script unless a run is already going.
  func refresh(force: Bool = false) {
    guard !loading else { return }
    loading = true
    attempted = Date()
    shown.reload()
    let script = self.script
    let timeout = self.timeout
    queue.async { [weak self] in
      let result = HubFeed.load(script: script, timeout: timeout, noCache: force)
      DispatchQueue.main.async {
        guard let self else { return }
        self.loading = false
        self.now = Date()
        switch result {
        case .success(let snapshot):
          if self.snapshot != snapshot { self.snapshot = snapshot }
          self.problem = nil
          self.updated = self.now
        case .failure(let failure):
          self.problem = failure.message
        }
      }
    }
  }

  /// The page came into view: run unless a run started in the last few seconds.
  func appeared() {
    shown.reload()
    if attempted.map({ Date().timeIntervalSince($0) >= 5 }) ?? true { refresh() }
  }

  /// Cheap: checks `shown.json`'s modification date, and runs the script
  /// once `interval` has passed since the last run started.
  func tick(now: Date = Date()) {
    shown.reload()
    if attempted.map({ now.timeIntervalSince($0) >= Self.interval }) ?? true { refresh() }
  }

  /// Sets a review or handoff aside from Needs You; it stays in its own section.
  func dismiss(_ key: String) {
    guard dismissed.insert(key).inserted else { return }
    var list = defaults.stringArray(forKey: Self.dismissedKey) ?? []
    list.append(key)
    defaults.set(Array(list.suffix(Self.dismissedLimit)), forKey: Self.dismissedKey)
  }
}

// MARK: - Shown to you

/// Files agents put in front of you (`barista-agent show PATH --note TEXT
/// --from NAME`), newest first, at most `limit`, in
/// `~/.local/state/barista/shown.json` (`BARISTA_SHOWN_FILE` overrides it).
/// Every change goes through a lock file and an atomic write, so a CLI run
/// and the page can't lose each other's changes.
final class ShownItems: ObservableObject {
  struct Item: Equatable, Identifiable {
    var id: String
    var time: Date?
    var path: String
    var note = ""
    var from = ""

    var url: URL { URL(fileURLWithPath: path) }
    var name: String { url.lastPathComponent }

    var json: [String: Any] {
      ["id": id, "time": time.map(HubTime.string) ?? "", "path": path, "note": note, "from": from]
    }

    init(id: String = UUID().uuidString, time: Date?, path: String, note: String = "", from: String = "") {
      self.id = id
      self.time = time
      self.path = path
      self.note = note
      self.from = from
    }

    /// Nil without a path; a missing `id` is made from the path and time.
    init?(_ object: [String: Any]) {
      let path = HubJSON.path(object["path"])
      guard !path.isEmpty else { return nil }
      let id = HubJSON.string(object["id"])
      let time = HubJSON.string(object["time"])
      self.init(id: id.isEmpty ? "\(path)|\(time)" : id, time: HubTime.parse(object["time"]), path: path,
                note: HubJSON.string(object["note"]), from: HubJSON.string(object["from"]))
    }
  }

  static let shared = ShownItems()
  static let limit = 100

  static let defaultURL: URL = {
    let env = ProcessInfo.processInfo.environment
    if let path = env["BARISTA_SHOWN_FILE"], !path.isEmpty {
      return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }
    let base = env["XDG_STATE_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory() + "/.local/state"
    return URL(fileURLWithPath: base).appendingPathComponent("barista/shown.json")
  }()

  @Published private(set) var items: [Item] = []
  let url: URL
  private var stamp: (Date?, Int?) = (nil, nil)

  init(url: URL = ShownItems.defaultURL) {
    self.url = url
    reload(force: true)
  }

  /// Reads the file again when its modification date or size changed.
  func reload(force: Bool = false) {
    let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
    let current = (attributes?[.modificationDate] as? Date, (attributes?[.size] as? NSNumber)?.intValue)
    guard force || current.0 != stamp.0 || current.1 != stamp.1 else { return }
    stamp = current
    let loaded = Self.load(url)
    if loaded != items { items = loaded }
  }

  func remove(_ id: String) {
    try? Self.change(url) { $0.removeAll { $0.id == id } }
    reload(force: true)
  }

  func clear() {
    try? Self.change(url) { $0.removeAll() }
    reload(force: true)
  }

  /// Puts `path` at the top, with its note and who showed it. A file shown
  /// again moves to the top with the new note. A relative path is resolved
  /// against the current folder. Safe to call from any process or thread.
  @discardableResult
  static func record(path: String, note: String? = nil, from: String? = nil, file: URL = defaultURL,
                     now: Date = Date()) throws -> Item {
    let absolute = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.path
    let item = Item(time: now, path: absolute,
                    note: (note ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                    from: (from ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
    try change(file) { items in
      items.removeAll { $0.path == absolute }
      items.insert(item, at: 0)
    }
    return item
  }

  /// The file's items in its order; empty when it's missing or unreadable,
  /// and entries without a path are skipped.
  static func load(_ url: URL) -> [Item] {
    guard let data = try? Data(contentsOf: url),
          let list = (try? JSONSerialization.jsonObject(with: data)) as? [Any]
    else { return [] }
    return list.compactMap { ($0 as? [String: Any]).flatMap(Item.init) }
  }

  private static func change(_ url: URL, _ edit: (inout [Item]) -> Void) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let lock = open(url.path + ".lock", O_CREAT | O_RDWR, 0o644)
    if lock >= 0 { flock(lock, LOCK_EX) }
    defer {
      if lock >= 0 {
        flock(lock, LOCK_UN)
        close(lock)
      }
    }
    var items = load(url)
    edit(&items)
    let data = try JSONSerialization.data(withJSONObject: items.prefix(limit).map(\.json),
                                          options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    try data.write(to: url, options: .atomic)
  }
}

// MARK: - Layout

enum HubSection: String, CaseIterable {
  case shown, agents, trainings, handoffs, review, afs, tokens

  var title: String {
    switch self {
    case .shown: return "Shown to You"
    case .agents: return "Agents"
    case .trainings: return "Trainings & Models"
    case .handoffs: return "Handoffs"
    case .review: return "Docs to Review"
    case .afs: return "AFS Activity"
    case .tokens: return "Tokens"
    }
  }

  var symbol: String {
    switch self {
    case .shown: return "eye"
    case .agents: return "person.2"
    case .trainings: return "waveform.path.ecg"
    case .handoffs: return "arrow.right.circle"
    case .review: return "doc.text.magnifyingglass"
    case .afs: return "square.stack.3d.up"
    case .tokens: return "chart.bar"
    }
  }

  /// Rows shown before "Show All".
  var limit: Int {
    switch self {
    case .shown: return 12
    case .agents: return 40
    case .trainings: return 4
    case .handoffs, .review: return 8
    case .afs: return 15
    case .tokens: return 8
    }
  }
}

/// The cards under Needs You, in columns by the page's width.
enum HubLayout {
  static let twoColumns: CGFloat = 720
  static let threeColumns: CGFloat = 1100

  static func columns(width: CGFloat) -> [[HubSection]] {
    if width >= threeColumns { return [[.shown, .agents], [.handoffs, .review, .afs], [.trainings, .tokens]] }
    if width >= twoColumns { return [[.shown, .agents, .afs], [.trainings, .tokens, .handoffs, .review]] }
    return [[.shown, .agents, .trainings, .handoffs, .review, .afs, .tokens]]
  }
}
