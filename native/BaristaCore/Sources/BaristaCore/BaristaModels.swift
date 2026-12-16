import Foundation

public struct PocketSnapshotEnvelope: Codable, Equatable, Sendable {
  public var ok: Bool
  public var hostname: String
  public var magicDNS: String?
  public var tailscaleIP: String?
  public var port: Int?
  public var report: HubReport
  public var shown: [ShownEntry]
  public var projects: [HubProjectEntry]
  public var messages: [AFSMessageEntry]

  enum CodingKeys: String, CodingKey {
    case ok, hostname, port, report, shown, projects, messages
    case magicDNS = "magic_dns"
    case tailscaleIP = "tailscale_ip"
  }

  public init(
    ok: Bool = true,
    hostname: String = "Mac",
    magicDNS: String? = nil,
    tailscaleIP: String? = nil,
    port: Int? = nil,
    report: HubReport = HubReport(),
    shown: [ShownEntry] = [],
    projects: [HubProjectEntry] = [],
    messages: [AFSMessageEntry] = []
  ) {
    self.ok = ok
    self.hostname = hostname
    self.magicDNS = magicDNS
    self.tailscaleIP = tailscaleIP
    self.port = port
    self.report = report
    self.shown = shown
    self.projects = projects
    self.messages = messages
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    ok = (try? c.decodeIfPresent(Bool.self, forKey: .ok)) ?? true
    hostname = (try? c.decodeIfPresent(String.self, forKey: .hostname)) ?? "Mac"
    magicDNS = try? c.decodeIfPresent(String.self, forKey: .magicDNS)
    tailscaleIP = try? c.decodeIfPresent(String.self, forKey: .tailscaleIP)
    port = try? c.decodeIfPresent(Int.self, forKey: .port)
    report = (try? c.decodeIfPresent(HubReport.self, forKey: .report)) ?? HubReport()
    shown = (try? c.decodeIfPresent([ShownEntry].self, forKey: .shown)) ?? []
    projects = (try? c.decodeIfPresent([HubProjectEntry].self, forKey: .projects)) ?? []
    messages = (try? c.decodeIfPresent([AFSMessageEntry].self, forKey: .messages)) ?? []
  }
}

public struct HubReport: Codable, Equatable, Sendable {
  public var generatedAt: String?
  public var afs: [AFSEventEntry]
  public var handoffs: [HandoffEntry]
  public var review: [ReviewEntry]
  public var agents: [AgentSessionEntry]
  public var runs: [ManagedRunEntry]
  public var providers: [ProviderEntry]
  public var tokens: TokenReportEntry
  public var errors: [String]

  enum CodingKeys: String, CodingKey {
    case generatedAt = "generated_at"
    case afs, handoffs, review, agents, runs, providers, tokens, errors
  }

  public init(
    generatedAt: String? = nil,
    afs: [AFSEventEntry] = [],
    handoffs: [HandoffEntry] = [],
    review: [ReviewEntry] = [],
    agents: [AgentSessionEntry] = [],
    runs: [ManagedRunEntry] = [],
    providers: [ProviderEntry] = [],
    tokens: TokenReportEntry = TokenReportEntry(),
    errors: [String] = []
  ) {
    self.generatedAt = generatedAt
    self.afs = afs
    self.handoffs = handoffs
    self.review = review
    self.agents = agents
    self.runs = runs
    self.providers = providers
    self.tokens = tokens
    self.errors = errors
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    generatedAt = try? c.decodeIfPresent(String.self, forKey: .generatedAt)
    afs = (try? c.decodeIfPresent([AFSEventEntry].self, forKey: .afs)) ?? []
    handoffs = (try? c.decodeIfPresent([HandoffEntry].self, forKey: .handoffs)) ?? []
    review = (try? c.decodeIfPresent([ReviewEntry].self, forKey: .review)) ?? []
    agents = (try? c.decodeIfPresent([AgentSessionEntry].self, forKey: .agents)) ?? []
    runs = (try? c.decodeIfPresent([ManagedRunEntry].self, forKey: .runs)) ?? []
    providers = (try? c.decodeIfPresent([ProviderEntry].self, forKey: .providers)) ?? []
    tokens = (try? c.decodeIfPresent(TokenReportEntry.self, forKey: .tokens)) ?? TokenReportEntry()
    errors = (try? c.decodeIfPresent([String].self, forKey: .errors)) ?? []
  }
}

public struct AFSEventEntry: Codable, Equatable, Identifiable, Sendable {
  public var id: String { "\(time)|\(kind)|\(path)|\(title)" }
  public var time: String
  public var project: String
  public var kind: String
  public var title: String
  public var path: String
  public var agent: String
  public var summary: String

  public init(
    time: String = "",
    project: String = "",
    kind: String = "",
    title: String = "",
    path: String = "",
    agent: String = "",
    summary: String = ""
  ) {
    self.time = time
    self.project = project
    self.kind = kind
    self.title = title
    self.path = path
    self.agent = agent
    self.summary = summary
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    time = (try? c.decodeIfPresent(String.self, forKey: .time)) ?? ""
    project = (try? c.decodeIfPresent(String.self, forKey: .project)) ?? ""
    kind = (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? ""
    title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
    path = (try? c.decodeIfPresent(String.self, forKey: .path)) ?? ""
    agent = (try? c.decodeIfPresent(String.self, forKey: .agent)) ?? ""
    summary = (try? c.decodeIfPresent(String.self, forKey: .summary)) ?? ""
  }
}

public struct HandoffEntry: Codable, Equatable, Identifiable, Sendable {
  public var id: String { "\(path)|\(title)|\(time)" }
  public var time: String
  public var project: String
  public var title: String
  public var path: String
  public var from: String
  public var status: String

  public var isOpen: Bool { status.lowercased() == "open" }

  public init(
    time: String = "",
    project: String = "",
    title: String = "",
    path: String = "",
    from: String = "",
    status: String = ""
  ) {
    self.time = time
    self.project = project
    self.title = title
    self.path = path
    self.from = from
    self.status = status
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    time = (try? c.decodeIfPresent(String.self, forKey: .time)) ?? ""
    project = (try? c.decodeIfPresent(String.self, forKey: .project)) ?? ""
    title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
    path = (try? c.decodeIfPresent(String.self, forKey: .path)) ?? ""
    from = (try? c.decodeIfPresent(String.self, forKey: .from)) ?? ""
    status = (try? c.decodeIfPresent(String.self, forKey: .status)) ?? ""
  }
}

public struct ReviewEntry: Codable, Equatable, Identifiable, Sendable {
  public var id: String { "\(requestID)|\(path)|\(title)|\(reason)" }
  public var time: String
  public var project: String
  public var title: String
  public var path: String
  public var reason: String
  public var requestID: String

  public var isApproval: Bool {
    reason.lowercased().hasPrefix("approval pending")
  }

  enum CodingKeys: String, CodingKey {
    case time, project, title, path, reason
    case requestID = "request_id"
  }

  public init(
    time: String = "",
    project: String = "",
    title: String = "",
    path: String = "",
    reason: String = "",
    requestID: String = ""
  ) {
    self.time = time
    self.project = project
    self.title = title
    self.path = path
    self.reason = reason
    self.requestID = requestID
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    time = (try? c.decodeIfPresent(String.self, forKey: .time)) ?? ""
    project = (try? c.decodeIfPresent(String.self, forKey: .project)) ?? ""
    title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
    path = (try? c.decodeIfPresent(String.self, forKey: .path)) ?? ""
    reason = (try? c.decodeIfPresent(String.self, forKey: .reason)) ?? ""
    requestID = (try? c.decodeIfPresent(String.self, forKey: .requestID)) ?? ""
  }
}

public struct AgentSessionEntry: Codable, Equatable, Hashable, Identifiable, Sendable {
  public var id: String {
    if !runID.isEmpty { return "run:\(runID)" }
    if !sessionID.isEmpty { return "\(app):\(sessionID)" }
    return "\(app)|\(name)|\(cwd)|\(title)"
  }
  public var name: String
  public var app: String
  public var status: String
  public var title: String
  public var needs: String
  public var cwd: String
  public var updated: String?
  public var path: String
  public var focus: String
  public var runID: String
  public var tmux: String
  public var sessionID: String

  public var isManaged: Bool { !runID.isEmpty }
  public var displayTitle: String { title.isEmpty ? (name.isEmpty ? (runID.isEmpty ? sessionID : runID) : name) : title }
  public var folderName: String {
    cwd.isEmpty ? "" : URL(fileURLWithPath: cwd).lastPathComponent
  }
  public var displayAppName: String {
    switch app.lowercased() {
    case "agy", "agy-sdk", "antigravity": return "agy"
    case "claude": return "Claude"
    case "codex": return "Codex"
    case "cursor": return "Cursor"
    case "local": return "Local AI"
    default: return app.isEmpty ? "Other" : app.capitalized
    }
  }

  enum CodingKeys: String, CodingKey {
    case name, app, status, title, needs, cwd, updated, path, focus, tmux
    case runID = "run_id"
    case sessionID = "session_id"
  }

  public init(
    name: String = "",
    app: String = "other",
    status: String = "idle",
    title: String = "",
    needs: String = "",
    cwd: String = "",
    updated: String? = nil,
    path: String = "",
    focus: String = "",
    runID: String = "",
    tmux: String = "",
    sessionID: String = ""
  ) {
    self.name = name
    self.app = app
    self.status = status
    self.title = title
    self.needs = needs
    self.cwd = cwd
    self.updated = updated
    self.path = path
    self.focus = focus
    self.runID = runID
    self.tmux = tmux
    self.sessionID = sessionID
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
    app = (try? c.decodeIfPresent(String.self, forKey: .app)) ?? "other"
    status = (try? c.decodeIfPresent(String.self, forKey: .status)) ?? "idle"
    title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
    needs = (try? c.decodeIfPresent(String.self, forKey: .needs)) ?? ""
    cwd = (try? c.decodeIfPresent(String.self, forKey: .cwd)) ?? ""
    updated = try? c.decodeIfPresent(String.self, forKey: .updated)
    path = (try? c.decodeIfPresent(String.self, forKey: .path)) ?? ""
    focus = (try? c.decodeIfPresent(String.self, forKey: .focus)) ?? ""
    runID = (try? c.decodeIfPresent(String.self, forKey: .runID)) ?? ""
    tmux = (try? c.decodeIfPresent(String.self, forKey: .tmux)) ?? ""
    sessionID = (try? c.decodeIfPresent(String.self, forKey: .sessionID)) ?? ""
  }
}

public struct ManagedRunReply: Codable, Equatable, Sendable {
  public var time: String
  public var message: String

  public init(time: String, message: String) {
    self.time = time
    self.message = message
  }
}

public struct ManagedRunUsage: Codable, Equatable, Sendable {
  public var promptTokenCount: Int
  public var candidatesTokenCount: Int
  public var thoughtsTokenCount: Int
  public var cachedContentTokenCount: Int

  enum CodingKeys: String, CodingKey {
    case promptTokenCount = "prompt_token_count"
    case candidatesTokenCount = "candidates_token_count"
    case thoughtsTokenCount = "thoughts_token_count"
    case cachedContentTokenCount = "cached_content_token_count"
  }

  public init(
    promptTokenCount: Int = 0,
    candidatesTokenCount: Int = 0,
    thoughtsTokenCount: Int = 0,
    cachedContentTokenCount: Int = 0
  ) {
    self.promptTokenCount = promptTokenCount
    self.candidatesTokenCount = candidatesTokenCount
    self.thoughtsTokenCount = thoughtsTokenCount
    self.cachedContentTokenCount = cachedContentTokenCount
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    promptTokenCount = (try? c.decodeIfPresent(Int.self, forKey: .promptTokenCount)) ?? 0
    candidatesTokenCount = (try? c.decodeIfPresent(Int.self, forKey: .candidatesTokenCount)) ?? 0
    thoughtsTokenCount = (try? c.decodeIfPresent(Int.self, forKey: .thoughtsTokenCount)) ?? 0
    cachedContentTokenCount = (try? c.decodeIfPresent(Int.self, forKey: .cachedContentTokenCount)) ?? 0
  }
}

public struct ManagedRunEntry: Codable, Equatable, Identifiable, Sendable {
  public var id: String { runID }
  public var runID: String
  public var provider: String
  public var app: String
  public var backend: String
  public var model: String
  public var mode: String
  public var title: String
  public var cwd: String
  public var tmux: String
  public var logPath: String
  public var promptFile: String
  public var files: [String]
  public var status: String
  public var needs: String
  public var startedAt: String
  public var updatedAt: String
  public var finishedAt: String?
  public var exitCode: Int?
  public var error: String?
  public var command: [String]
  public var alive: Bool
  public var replies: [ManagedRunReply]
  public var usage: ManagedRunUsage?

  enum CodingKeys: String, CodingKey {
    case provider, app, backend, model, mode, title, cwd, tmux, files, status, needs, error, command, alive, replies, usage
    case runID = "run_id"
    case logPath = "log_path"
    case promptFile = "prompt_file"
    case startedAt = "started_at"
    case updatedAt = "updated_at"
    case finishedAt = "finished_at"
    case exitCode = "exit_code"
  }

  public init(
    runID: String = "",
    provider: String = "",
    app: String = "",
    backend: String = "",
    model: String = "",
    mode: String = "interactive",
    title: String = "",
    cwd: String = "",
    tmux: String = "",
    logPath: String = "",
    promptFile: String = "",
    files: [String] = [],
    status: String = "",
    needs: String = "",
    startedAt: String = "",
    updatedAt: String = "",
    finishedAt: String? = nil,
    exitCode: Int? = nil,
    error: String? = nil,
    command: [String] = [],
    alive: Bool = false,
    replies: [ManagedRunReply] = [],
    usage: ManagedRunUsage? = nil
  ) {
    self.runID = runID
    self.provider = provider
    self.app = app
    self.backend = backend
    self.model = model
    self.mode = mode
    self.title = title
    self.cwd = cwd
    self.tmux = tmux
    self.logPath = logPath
    self.promptFile = promptFile
    self.files = files
    self.status = status
    self.needs = needs
    self.startedAt = startedAt
    self.updatedAt = updatedAt
    self.finishedAt = finishedAt
    self.exitCode = exitCode
    self.error = error
    self.command = command
    self.alive = alive
    self.replies = replies
    self.usage = usage
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    runID = (try? c.decodeIfPresent(String.self, forKey: .runID)) ?? ""
    provider = (try? c.decodeIfPresent(String.self, forKey: .provider)) ?? ""
    app = (try? c.decodeIfPresent(String.self, forKey: .app)) ?? ""
    backend = (try? c.decodeIfPresent(String.self, forKey: .backend)) ?? ""
    model = (try? c.decodeIfPresent(String.self, forKey: .model)) ?? ""
    mode = (try? c.decodeIfPresent(String.self, forKey: .mode)) ?? "interactive"
    title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
    cwd = (try? c.decodeIfPresent(String.self, forKey: .cwd)) ?? ""
    tmux = (try? c.decodeIfPresent(String.self, forKey: .tmux)) ?? ""
    logPath = (try? c.decodeIfPresent(String.self, forKey: .logPath)) ?? ""
    promptFile = (try? c.decodeIfPresent(String.self, forKey: .promptFile)) ?? ""
    files = (try? c.decodeIfPresent([String].self, forKey: .files)) ?? []
    status = (try? c.decodeIfPresent(String.self, forKey: .status)) ?? ""
    needs = (try? c.decodeIfPresent(String.self, forKey: .needs)) ?? ""
    startedAt = (try? c.decodeIfPresent(String.self, forKey: .startedAt)) ?? ""
    updatedAt = (try? c.decodeIfPresent(String.self, forKey: .updatedAt)) ?? ""
    finishedAt = try? c.decodeIfPresent(String.self, forKey: .finishedAt)
    exitCode = try? c.decodeIfPresent(Int.self, forKey: .exitCode)
    error = try? c.decodeIfPresent(String.self, forKey: .error)
    command = (try? c.decodeIfPresent([String].self, forKey: .command)) ?? []
    alive = (try? c.decodeIfPresent(Bool.self, forKey: .alive)) ?? false
    replies = (try? c.decodeIfPresent([ManagedRunReply].self, forKey: .replies)) ?? []
    usage = try? c.decodeIfPresent(ManagedRunUsage.self, forKey: .usage)
  }
}

public struct ProviderEntry: Codable, Equatable, Identifiable, Sendable {
  public var id: String
  public var label: String
  public var available: Bool
  public var detail: String
  public var kind: String
  public var backend: String?
  public var models: [String]

  public var displayTitle: String { label.isEmpty ? id : label }

  public init(
    id: String,
    label: String = "",
    available: Bool = false,
    detail: String = "",
    kind: String = "",
    backend: String? = nil,
    models: [String] = []
  ) {
    self.id = id
    self.label = label
    self.available = available
    self.detail = detail
    self.kind = kind
    self.backend = backend
    self.models = models
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = (try? c.decode(String.self, forKey: .id)) ?? "unknown"
    label = (try? c.decodeIfPresent(String.self, forKey: .label)) ?? ""
    available = (try? c.decodeIfPresent(Bool.self, forKey: .available)) ?? false
    detail = (try? c.decodeIfPresent(String.self, forKey: .detail)) ?? ""
    kind = (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? ""
    backend = try? c.decodeIfPresent(String.self, forKey: .backend)
    models = (try? c.decodeIfPresent([String].self, forKey: .models)) ?? []
  }
}

public struct TokenTotalsEntry: Codable, Equatable, Sendable {
  public var input: Double
  public var output: Double
  public var cacheRead: Double
  public var cacheWrite: Double
  public var total: Double
  public var costUSD: Double?

  enum CodingKeys: String, CodingKey {
    case input, output, total
    case cacheRead = "cache_read"
    case cacheWrite = "cache_write"
    case costUSD = "cost_usd"
  }

  public init(
    input: Double = 0,
    output: Double = 0,
    cacheRead: Double = 0,
    cacheWrite: Double = 0,
    total: Double? = nil,
    costUSD: Double? = nil
  ) {
    self.input = input
    self.output = output
    self.cacheRead = cacheRead
    self.cacheWrite = cacheWrite
    self.total = total ?? (input + output + cacheRead + cacheWrite)
    self.costUSD = costUSD
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    input = (try? c.decodeIfPresent(Double.self, forKey: .input)) ?? 0
    output = (try? c.decodeIfPresent(Double.self, forKey: .output)) ?? 0
    cacheRead = (try? c.decodeIfPresent(Double.self, forKey: .cacheRead)) ?? 0
    cacheWrite = (try? c.decodeIfPresent(Double.self, forKey: .cacheWrite)) ?? 0
    total = (try? c.decodeIfPresent(Double.self, forKey: .total)) ?? (input + output + cacheRead + cacheWrite)
    costUSD = try? c.decodeIfPresent(Double.self, forKey: .costUSD)
  }
}

public struct TokenAppRow: Codable, Equatable, Identifiable, Sendable {
  public var id: String { app }
  public var app: String
  public var today: TokenTotalsEntry
  public var week: TokenTotalsEntry

  public init(app: String, today: TokenTotalsEntry, week: TokenTotalsEntry) {
    self.app = app
    self.today = today
    self.week = week
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    app = (try? c.decodeIfPresent(String.self, forKey: .app)) ?? "other"
    today = (try? c.decodeIfPresent(TokenTotalsEntry.self, forKey: .today)) ?? TokenTotalsEntry()
    week = (try? c.decodeIfPresent(TokenTotalsEntry.self, forKey: .week)) ?? TokenTotalsEntry()
  }
}

public struct TokenModelRow: Codable, Equatable, Identifiable, Sendable {
  public var id: String { model }
  public var model: String
  public var week: TokenTotalsEntry

  public init(model: String, week: TokenTotalsEntry) {
    self.model = model
    self.week = week
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    model = (try? c.decodeIfPresent(String.self, forKey: .model)) ?? "unknown"
    week = (try? c.decodeIfPresent(TokenTotalsEntry.self, forKey: .week)) ?? TokenTotalsEntry()
  }
}

public struct TokenDailyRow: Codable, Equatable, Identifiable, Sendable {
  public var id: String { date }
  public var date: String
  public var total: Double

  public init(date: String, total: Double) {
    self.date = date
    self.total = total
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    date = (try? c.decodeIfPresent(String.self, forKey: .date)) ?? ""
    total = (try? c.decodeIfPresent(Double.self, forKey: .total)) ?? 0
  }
}

public struct CodexQuotaEntry: Codable, Equatable, Sendable {
  /// Slots are ordered by the provider. Their positions do not specify a duration.
  public var windows: [CodexPlanWindow]?
  public var primaryUsedPercent: Double?
  public var primaryRemainingPercent: Double?
  public var secondaryUsedPercent: Double?
  public var secondaryRemainingPercent: Double?
  public var planType: String?
  public var updatedAt: String?

  enum CodingKeys: String, CodingKey {
    case windows
    case primaryUsedPercent = "primary_used_percent"
    case primaryRemainingPercent = "primary_remaining_percent"
    case secondaryUsedPercent = "secondary_used_percent"
    case secondaryRemainingPercent = "secondary_remaining_percent"
    case planType = "plan_type"
    case updatedAt = "updated_at"
  }

  public init(
    primaryUsedPercent: Double? = nil,
    primaryRemainingPercent: Double? = nil,
    secondaryUsedPercent: Double? = nil,
    secondaryRemainingPercent: Double? = nil,
    planType: String? = nil,
    updatedAt: String? = nil
  ) {
    self.primaryUsedPercent = primaryUsedPercent
    self.primaryRemainingPercent = primaryRemainingPercent
    self.secondaryUsedPercent = secondaryUsedPercent
    self.secondaryRemainingPercent = secondaryRemainingPercent
    self.planType = planType
    self.updatedAt = updatedAt
  }
}

public struct TokenReportEntry: Codable, Equatable, Sendable {
  public var today: TokenTotalsEntry
  public var week: TokenTotalsEntry
  public var byApp: [TokenAppRow]
  public var byModel: [TokenModelRow]
  public var daily: [TokenDailyRow]
  public var codexQuota: CodexQuotaEntry?

  enum CodingKeys: String, CodingKey {
    case today, week, daily
    case byApp = "by_app"
    case byModel = "by_model"
    case codexQuota = "codex_quota"
  }

  public init(
    today: TokenTotalsEntry = TokenTotalsEntry(),
    week: TokenTotalsEntry = TokenTotalsEntry(),
    byApp: [TokenAppRow] = [],
    byModel: [TokenModelRow] = [],
    daily: [TokenDailyRow] = [],
    codexQuota: CodexQuotaEntry? = nil
  ) {
    self.today = today
    self.week = week
    self.byApp = byApp
    self.byModel = byModel
    self.daily = daily
    self.codexQuota = codexQuota
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    today = (try? c.decodeIfPresent(TokenTotalsEntry.self, forKey: .today)) ?? TokenTotalsEntry()
    week = (try? c.decodeIfPresent(TokenTotalsEntry.self, forKey: .week)) ?? TokenTotalsEntry()
    byApp = (try? c.decodeIfPresent([TokenAppRow].self, forKey: .byApp)) ?? []
    byModel = (try? c.decodeIfPresent([TokenModelRow].self, forKey: .byModel)) ?? []
    daily = (try? c.decodeIfPresent([TokenDailyRow].self, forKey: .daily)) ?? []
    codexQuota = try? c.decodeIfPresent(CodexQuotaEntry.self, forKey: .codexQuota)
  }
}

public struct ShownEntry: Codable, Equatable, Identifiable, Sendable {
  public var id: String
  public var path: String
  public var name: String
  public var note: String
  public var from: String
  public var time: String

  public init(
    id: String = UUID().uuidString,
    path: String,
    name: String? = nil,
    note: String = "",
    from: String = "",
    time: String = ""
  ) {
    self.id = id
    self.path = path
    self.name = name ?? URL(fileURLWithPath: path).lastPathComponent
    self.note = note
    self.from = from
    self.time = time
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    path = (try? c.decodeIfPresent(String.self, forKey: .path)) ?? ""
    name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? URL(fileURLWithPath: path).lastPathComponent
    note = (try? c.decodeIfPresent(String.self, forKey: .note)) ?? ""
    from = (try? c.decodeIfPresent(String.self, forKey: .from)) ?? ""
    time = (try? c.decodeIfPresent(String.self, forKey: .time)) ?? ""
    let rawID = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? ""
    id = rawID.isEmpty ? "\(path)|\(time)" : rawID
  }
}

public struct HubProjectEntry: Codable, Equatable, Identifiable, Sendable {
  public var id: String { path }
  public var name: String
  public var path: String
  public var source: String

  public init(name: String, path: String, source: String = "") {
    self.name = name
    self.path = path
    self.source = source
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    path = (try? c.decodeIfPresent(String.self, forKey: .path)) ?? ""
    name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? URL(fileURLWithPath: path).lastPathComponent
    source = (try? c.decodeIfPresent(String.self, forKey: .source)) ?? ""
  }
}

public struct RunTailResponse: Codable, Equatable, Sendable {
  public var ok: Bool
  public var runID: String
  public var status: String?
  public var source: String
  public var output: String

  enum CodingKeys: String, CodingKey {
    case ok, status, source, output
    case runID = "run_id"
  }

  public init(ok: Bool = true, runID: String, status: String? = nil, source: String = "log", output: String = "") {
    self.ok = ok
    self.runID = runID
    self.status = status
    self.source = source
    self.output = output
  }
}

public struct RunActionResponse: Codable, Equatable, Sendable {
  public var ok: Bool
  public var dryRun: Bool?
  public var run: ManagedRunEntry?
  public var handoffPath: String?

  enum CodingKeys: String, CodingKey {
    case ok, run
    case dryRun = "dry_run"
    case handoffPath = "handoff_path"
  }

  public init(ok: Bool = true, dryRun: Bool? = nil, run: ManagedRunEntry? = nil, handoffPath: String? = nil) {
    self.ok = ok
    self.dryRun = dryRun
    self.run = run
    self.handoffPath = handoffPath
  }
}

public struct FSRoot: Codable, Equatable, Identifiable, Sendable {
  public var id: String { path }
  public var name: String
  public var path: String
  public var icon: String
  public var source: String

  public init(name: String, path: String, icon: String = "folder", source: String = "core") {
    self.name = name
    self.path = path
    self.icon = icon
    self.source = source
  }
}

public struct FSRootsResponse: Codable, Equatable, Sendable {
  public var ok: Bool
  public var roots: [FSRoot]

  public init(ok: Bool = true, roots: [FSRoot] = []) {
    self.ok = ok
    self.roots = roots
  }
}

public struct FSBreadcrumb: Codable, Equatable, Identifiable, Sendable {
  public var id: String { path }
  public var name: String
  public var path: String

  public init(name: String, path: String) {
    self.name = name
    self.path = path
  }
}

public struct FSEntry: Codable, Equatable, Identifiable, Sendable {
  public var id: String { path }
  public var name: String
  public var path: String
  public var isDir: Bool
  public var size: Int64
  public var modified: String
  public var kind: String
  public var ext: String
  public var isHidden: Bool

  enum CodingKeys: String, CodingKey {
    case name, path, size, modified, kind, ext
    case isDir = "is_dir"
    case isHidden = "is_hidden"
  }

  public init(
    name: String,
    path: String,
    isDir: Bool,
    size: Int64 = 0,
    modified: String = "",
    kind: String = "other",
    ext: String = "",
    isHidden: Bool = false
  ) {
    self.name = name
    self.path = path
    self.isDir = isDir
    self.size = size
    self.modified = modified
    self.kind = kind
    self.ext = ext
    self.isHidden = isHidden
  }

  public var symbolName: String {
    if isDir { return "folder.fill" }
    switch kind {
    case "images": return "photo"
    case "video": return "film"
    case "code": return "curlybraces"
    case "docs": return ext == "pdf" ? "doc.richtext" : "doc.text"
    default: return "doc"
    }
  }
}

public struct FSListResponse: Codable, Equatable, Sendable {
  public var ok: Bool
  public var path: String
  public var parent: String
  public var breadcrumbs: [FSBreadcrumb]
  public var truncated: Bool
  public var entries: [FSEntry]

  public init(
    ok: Bool = true,
    path: String,
    parent: String = "",
    breadcrumbs: [FSBreadcrumb] = [],
    truncated: Bool = false,
    entries: [FSEntry] = []
  ) {
    self.ok = ok
    self.path = path
    self.parent = parent
    self.breadcrumbs = breadcrumbs
    self.truncated = truncated
    self.entries = entries
  }
}

public struct FSSearchResponse: Codable, Equatable, Sendable {
  public var ok: Bool
  public var query: String
  public var entries: [FSEntry]
  public var timedOut: Bool

  enum CodingKeys: String, CodingKey {
    case ok, query, entries
    case timedOut = "timed_out"
  }

  public init(ok: Bool = true, query: String, entries: [FSEntry] = [], timedOut: Bool = false) {
    self.ok = ok
    self.query = query
    self.entries = entries
    self.timedOut = timedOut
  }
}

public struct FSUploadResponse: Codable, Equatable, Sendable {
  public var ok: Bool
  public var path: String
  public var name: String
  public var size: Int

  public init(ok: Bool = true, path: String, name: String, size: Int) {
    self.ok = ok
    self.path = path
    self.name = name
    self.size = size
  }
}

public struct PairStatusResponse: Codable, Equatable, Sendable {
  public var ok: Bool
  public var hostname: String
  public var magicDNS: String
  public var tailscaleIP: String
  public var port: Int

  enum CodingKeys: String, CodingKey {
    case ok, hostname, port
    case magicDNS = "magic_dns"
    case tailscaleIP = "tailscale_ip"
  }

  public init(ok: Bool = true, hostname: String, magicDNS: String = "", tailscaleIP: String = "", port: Int) {
    self.ok = ok
    self.hostname = hostname
    self.magicDNS = magicDNS
    self.tailscaleIP = tailscaleIP
    self.port = port
  }
}

public struct BaristaSSEEvent: Codable, Equatable, Sendable {
  public var event: String
  public var runID: String?
  public var path: String?
  public var time: String

  enum CodingKeys: String, CodingKey {
    case event, path, time
    case runID = "run_id"
  }

  public init(event: String, runID: String? = nil, path: String? = nil, time: String = "") {
    self.event = event
    self.runID = runID
    self.path = path
    self.time = time
  }
}

public struct AFSMessageEntry: Codable, Equatable, Identifiable, Sendable {
  public var id: String
  public var fromAgent: String
  public var toRaw: String
  public var broadcast: Bool
  public var msgType: String
  public var topic: String
  public var text: String
  public var timestamp: String
  public var scopeID: String
  public var project: String
  public var replyTo: String
  public var acked: Bool

  enum CodingKeys: String, CodingKey {
    case id, broadcast, topic, text, timestamp, project, acked
    case fromAgent = "from_agent"
    case toRaw = "to_raw"
    case msgType = "msg_type"
    case scopeID = "scope_id"
    case replyTo = "reply_to"
  }

  public init(
    id: String = UUID().uuidString,
    fromAgent: String = "",
    toRaw: String = "",
    broadcast: Bool = false,
    msgType: String = "status",
    topic: String = "",
    text: String = "",
    timestamp: String = "",
    scopeID: String = "",
    project: String = "",
    replyTo: String = "",
    acked: Bool = false
  ) {
    self.id = id
    self.fromAgent = fromAgent
    self.toRaw = toRaw
    self.broadcast = broadcast
    self.msgType = msgType
    self.topic = topic
    self.text = text
    self.timestamp = timestamp
    self.scopeID = scopeID
    self.project = project
    self.replyTo = replyTo
    self.acked = acked
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? UUID().uuidString
    fromAgent = (try? c.decodeIfPresent(String.self, forKey: .fromAgent)) ?? ""
    toRaw = (try? c.decodeIfPresent(String.self, forKey: .toRaw)) ?? ""
    broadcast = (try? c.decodeIfPresent(Bool.self, forKey: .broadcast)) ?? false
    msgType = (try? c.decodeIfPresent(String.self, forKey: .msgType)) ?? "status"
    topic = (try? c.decodeIfPresent(String.self, forKey: .topic)) ?? ""
    text = (try? c.decodeIfPresent(String.self, forKey: .text)) ?? ""
    timestamp = (try? c.decodeIfPresent(String.self, forKey: .timestamp)) ?? ""
    scopeID = (try? c.decodeIfPresent(String.self, forKey: .scopeID)) ?? ""
    project = (try? c.decodeIfPresent(String.self, forKey: .project)) ?? ""
    replyTo = (try? c.decodeIfPresent(String.self, forKey: .replyTo)) ?? ""
    acked = (try? c.decodeIfPresent(Bool.self, forKey: .acked)) ?? false
  }
}

public struct AFSMessagesResponse: Codable, Equatable, Sendable {
  public var ok: Bool
  public var messages: [AFSMessageEntry]
  public var targets: [String]

  public init(ok: Bool = true, messages: [AFSMessageEntry] = [], targets: [String] = []) {
    self.ok = ok
    self.messages = messages
    self.targets = targets
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    ok = (try? c.decodeIfPresent(Bool.self, forKey: .ok)) ?? true
    messages = (try? c.decodeIfPresent([AFSMessageEntry].self, forKey: .messages)) ?? []
    targets = (try? c.decodeIfPresent([String].self, forKey: .targets)) ?? []
  }
}

public struct AFSSendResponse: Codable, Equatable, Sendable {
  public var ok: Bool
  public var message: AFSMessageEntry?
  public var detail: String
  public var deliverySummary: String

  enum CodingKeys: String, CodingKey {
    case ok, message, detail
    case deliverySummary = "delivery_summary"
  }

  public init(
    ok: Bool = true,
    message: AFSMessageEntry? = nil,
    detail: String = "",
    deliverySummary: String = ""
  ) {
    self.ok = ok
    self.message = message
    self.detail = detail
    self.deliverySummary = deliverySummary
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    ok = (try? c.decodeIfPresent(Bool.self, forKey: .ok)) ?? true
    message = try? c.decodeIfPresent(AFSMessageEntry.self, forKey: .message)
    detail = (try? c.decodeIfPresent(String.self, forKey: .detail)) ?? ""
    deliverySummary = (try? c.decodeIfPresent(String.self, forKey: .deliverySummary)) ?? ""
  }
}

public struct SteerResponse: Codable, Equatable, Sendable {
  public var ok: Bool
  public var mode: String
  public var detail: String
  public var run: ManagedRunEntry?
  public var message: AFSMessageEntry?

  public init(
    ok: Bool = true,
    mode: String = "",
    detail: String = "",
    run: ManagedRunEntry? = nil,
    message: AFSMessageEntry? = nil
  ) {
    self.ok = ok
    self.mode = mode
    self.detail = detail
    self.run = run
    self.message = message
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    ok = (try? c.decodeIfPresent(Bool.self, forKey: .ok)) ?? true
    mode = (try? c.decodeIfPresent(String.self, forKey: .mode)) ?? ""
    detail = (try? c.decodeIfPresent(String.self, forKey: .detail)) ?? ""
    run = try? c.decodeIfPresent(ManagedRunEntry.self, forKey: .run)
    message = try? c.decodeIfPresent(AFSMessageEntry.self, forKey: .message)
  }
}

public struct SessionTranscriptLine: Codable, Equatable, Identifiable, Sendable {
  public var id: String
  public var role: String
  public var text: String
  public var time: String
  public var model: String

  public init(
    id: String = UUID().uuidString,
    role: String = "system",
    text: String = "",
    time: String = "",
    model: String = ""
  ) {
    self.id = id
    self.role = role
    self.text = text
    self.time = time
    self.model = model
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? UUID().uuidString
    role = (try? c.decodeIfPresent(String.self, forKey: .role)) ?? "system"
    text = (try? c.decodeIfPresent(String.self, forKey: .text)) ?? ""
    time = (try? c.decodeIfPresent(String.self, forKey: .time)) ?? ""
    model = (try? c.decodeIfPresent(String.self, forKey: .model)) ?? ""
  }
}

public struct SessionTailResponse: Codable, Equatable, Sendable {
  public var ok: Bool
  public var title: String
  public var app: String
  public var status: String
  public var lines: [SessionTranscriptLine]
  public var rawOutput: String

  enum CodingKeys: String, CodingKey {
    case ok, title, app, status, lines
    case rawOutput = "raw_output"
  }

  public init(
    ok: Bool = true,
    title: String = "",
    app: String = "",
    status: String = "",
    lines: [SessionTranscriptLine] = [],
    rawOutput: String = ""
  ) {
    self.ok = ok
    self.title = title
    self.app = app
    self.status = status
    self.lines = lines
    self.rawOutput = rawOutput
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    ok = (try? c.decodeIfPresent(Bool.self, forKey: .ok)) ?? true
    title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
    app = (try? c.decodeIfPresent(String.self, forKey: .app)) ?? ""
    status = (try? c.decodeIfPresent(String.self, forKey: .status)) ?? ""
    lines = (try? c.decodeIfPresent([SessionTranscriptLine].self, forKey: .lines)) ?? []
    rawOutput = (try? c.decodeIfPresent(String.self, forKey: .rawOutput)) ?? ""
  }
}

public struct LocalModelEntry: Codable, Equatable, Hashable, Identifiable, Sendable {
  public var id: String
  public var displayName: String
  public var backend: String
  public var kind: String
  public var loaded: Bool
  public var identifier: String
  public var architecture: String
  public var params: String
  public var quantization: String
  public var sizeBytes: Int64
  public var maxContextLength: Int
  public var loadedContextLength: Int
  public var vision: Bool
  public var toolUse: Bool

  enum CodingKeys: String, CodingKey {
    case id, backend, kind, loaded, identifier, architecture, params, quantization, vision
    case displayName = "display_name"
    case sizeBytes = "size_bytes"
    case maxContextLength = "max_context_length"
    case loadedContextLength = "loaded_context_length"
    case toolUse = "tool_use"
  }

  public init(
    id: String,
    displayName: String = "",
    backend: String = "lmstudio",
    kind: String = "llm",
    loaded: Bool = false,
    identifier: String = "",
    architecture: String = "",
    params: String = "",
    quantization: String = "",
    sizeBytes: Int64 = 0,
    maxContextLength: Int = 0,
    loadedContextLength: Int = 0,
    vision: Bool = false,
    toolUse: Bool = false
  ) {
    self.id = id
    self.displayName = displayName.isEmpty ? id : displayName
    self.backend = backend
    self.kind = kind
    self.loaded = loaded
    self.identifier = identifier.isEmpty ? id : identifier
    self.architecture = architecture
    self.params = params
    self.quantization = quantization
    self.sizeBytes = sizeBytes
    self.maxContextLength = maxContextLength
    self.loadedContextLength = loadedContextLength
    self.vision = vision
    self.toolUse = toolUse
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? ""
    let rawDisplay = (try? c.decodeIfPresent(String.self, forKey: .displayName)) ?? ""
    displayName = rawDisplay.isEmpty ? id : rawDisplay
    backend = (try? c.decodeIfPresent(String.self, forKey: .backend)) ?? "lmstudio"
    kind = (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? "llm"
    loaded = (try? c.decodeIfPresent(Bool.self, forKey: .loaded)) ?? false
    let rawIdentifier = (try? c.decodeIfPresent(String.self, forKey: .identifier)) ?? ""
    identifier = rawIdentifier.isEmpty ? id : rawIdentifier
    architecture = (try? c.decodeIfPresent(String.self, forKey: .architecture)) ?? ""
    params = (try? c.decodeIfPresent(String.self, forKey: .params)) ?? ""
    quantization = (try? c.decodeIfPresent(String.self, forKey: .quantization)) ?? ""
    sizeBytes = (try? c.decodeIfPresent(Int64.self, forKey: .sizeBytes)) ?? 0
    maxContextLength = (try? c.decodeIfPresent(Int.self, forKey: .maxContextLength)) ?? 0
    loadedContextLength = (try? c.decodeIfPresent(Int.self, forKey: .loadedContextLength)) ?? 0
    vision = (try? c.decodeIfPresent(Bool.self, forKey: .vision)) ?? false
    toolUse = (try? c.decodeIfPresent(Bool.self, forKey: .toolUse)) ?? false
  }
}

public struct LocalModelsResponse: Codable, Equatable, Sendable {
  public var ok: Bool
  public var lmStudioReachable: Bool
  public var ollamaReachable: Bool
  public var lmsAvailable: Bool
  public var detail: String
  public var models: [LocalModelEntry]

  enum CodingKeys: String, CodingKey {
    case ok, detail, models
    case lmStudioReachable = "lmstudio_reachable"
    case ollamaReachable = "ollama_reachable"
    case lmsAvailable = "lms_available"
  }

  public init(
    ok: Bool = true,
    lmStudioReachable: Bool = false,
    ollamaReachable: Bool = false,
    lmsAvailable: Bool = false,
    detail: String = "",
    models: [LocalModelEntry] = []
  ) {
    self.ok = ok
    self.lmStudioReachable = lmStudioReachable
    self.ollamaReachable = ollamaReachable
    self.lmsAvailable = lmsAvailable
    self.detail = detail
    self.models = models
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    ok = (try? c.decodeIfPresent(Bool.self, forKey: .ok)) ?? true
    lmStudioReachable = (try? c.decodeIfPresent(Bool.self, forKey: .lmStudioReachable)) ?? false
    ollamaReachable = (try? c.decodeIfPresent(Bool.self, forKey: .ollamaReachable)) ?? false
    lmsAvailable = (try? c.decodeIfPresent(Bool.self, forKey: .lmsAvailable)) ?? false
    detail = (try? c.decodeIfPresent(String.self, forKey: .detail)) ?? ""
    models = (try? c.decodeIfPresent([LocalModelEntry].self, forKey: .models)) ?? []
  }
}

public struct ChatTurnEntry: Codable, Equatable, Hashable, Identifiable, Sendable {
  public var id: String
  public var role: String
  public var text: String
  public var model: String
  public var timestamp: String
  public var status: String
  public var tokensIn: Int?
  public var tokensOut: Int?
  public var durationMs: Int?
  public var replyTo: String
  public var deliveryNote: String

  enum CodingKeys: String, CodingKey {
    case id, role, text, model, timestamp, status
    case tokensIn = "tokens_in"
    case tokensOut = "tokens_out"
    case durationMs = "duration_ms"
    case replyTo = "reply_to"
    case deliveryNote = "delivery_note"
  }

  public init(
    id: String = UUID().uuidString,
    role: String = "user",
    text: String = "",
    model: String = "",
    timestamp: String = "",
    status: String = "done",
    tokensIn: Int? = nil,
    tokensOut: Int? = nil,
    durationMs: Int? = nil,
    replyTo: String = "",
    deliveryNote: String = ""
  ) {
    self.id = id
    self.role = role
    self.text = text
    self.model = model
    self.timestamp = timestamp
    self.status = status
    self.tokensIn = tokensIn
    self.tokensOut = tokensOut
    self.durationMs = durationMs
    self.replyTo = replyTo
    self.deliveryNote = deliveryNote
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? UUID().uuidString
    role = (try? c.decodeIfPresent(String.self, forKey: .role)) ?? "user"
    text = (try? c.decodeIfPresent(String.self, forKey: .text)) ?? ""
    model = (try? c.decodeIfPresent(String.self, forKey: .model)) ?? ""
    timestamp = (try? c.decodeIfPresent(String.self, forKey: .timestamp)) ?? ""
    status = (try? c.decodeIfPresent(String.self, forKey: .status)) ?? "done"
    tokensIn = try? c.decodeIfPresent(Int.self, forKey: .tokensIn)
    tokensOut = try? c.decodeIfPresent(Int.self, forKey: .tokensOut)
    durationMs = try? c.decodeIfPresent(Int.self, forKey: .durationMs)
    replyTo = (try? c.decodeIfPresent(String.self, forKey: .replyTo)) ?? ""
    deliveryNote = (try? c.decodeIfPresent(String.self, forKey: .deliveryNote)) ?? ""
  }
}

public struct ChatThreadEntry: Codable, Equatable, Hashable, Identifiable, Sendable {
  public var id: String
  public var title: String
  public var provider: String
  public var model: String
  public var cwd: String
  public var systemPrompt: String
  public var externalSessionID: String
  public var status: String
  public var createdAt: String
  public var updatedAt: String
  public var lastMessagePreview: String
  public var messageCount: Int
  public var messages: [ChatTurnEntry]

  enum CodingKeys: String, CodingKey {
    case id, title, provider, model, cwd, status, messages
    case systemPrompt = "system_prompt"
    case externalSessionID = "external_session_id"
    case createdAt = "created_at"
    case updatedAt = "updated_at"
    case lastMessagePreview = "last_message_preview"
    case messageCount = "message_count"
  }

  public init(
    id: String = UUID().uuidString,
    title: String = "",
    provider: String = "local",
    model: String = "",
    cwd: String = "",
    systemPrompt: String = "",
    externalSessionID: String = "",
    status: String = "idle",
    createdAt: String = "",
    updatedAt: String = "",
    lastMessagePreview: String = "",
    messageCount: Int = 0,
    messages: [ChatTurnEntry] = []
  ) {
    self.id = id
    self.title = title
    self.provider = provider
    self.model = model
    self.cwd = cwd
    self.systemPrompt = systemPrompt
    self.externalSessionID = externalSessionID
    self.status = status
    self.createdAt = createdAt
    self.updatedAt = updatedAt
    self.lastMessagePreview = lastMessagePreview
    self.messageCount = messageCount
    self.messages = messages
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? UUID().uuidString
    title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
    provider = (try? c.decodeIfPresent(String.self, forKey: .provider)) ?? "local"
    model = (try? c.decodeIfPresent(String.self, forKey: .model)) ?? ""
    cwd = (try? c.decodeIfPresent(String.self, forKey: .cwd)) ?? ""
    systemPrompt = (try? c.decodeIfPresent(String.self, forKey: .systemPrompt)) ?? ""
    externalSessionID = (try? c.decodeIfPresent(String.self, forKey: .externalSessionID)) ?? ""
    status = (try? c.decodeIfPresent(String.self, forKey: .status)) ?? "idle"
    createdAt = (try? c.decodeIfPresent(String.self, forKey: .createdAt)) ?? ""
    updatedAt = (try? c.decodeIfPresent(String.self, forKey: .updatedAt)) ?? ""
    lastMessagePreview = (try? c.decodeIfPresent(String.self, forKey: .lastMessagePreview)) ?? ""
    messages = (try? c.decodeIfPresent([ChatTurnEntry].self, forKey: .messages)) ?? []
    messageCount = (try? c.decodeIfPresent(Int.self, forKey: .messageCount)) ?? messages.count
  }
}

public struct ChatThreadsResponse: Codable, Equatable, Sendable {
  public var ok: Bool
  public var threads: [ChatThreadEntry]

  public init(ok: Bool = true, threads: [ChatThreadEntry] = []) {
    self.ok = ok
    self.threads = threads
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    ok = (try? c.decodeIfPresent(Bool.self, forKey: .ok)) ?? true
    threads = (try? c.decodeIfPresent([ChatThreadEntry].self, forKey: .threads)) ?? []
  }
}

public struct ChatThreadResponse: Codable, Equatable, Sendable {
  public var ok: Bool
  public var thread: ChatThreadEntry?
  public var detail: String

  public init(ok: Bool = true, thread: ChatThreadEntry? = nil, detail: String = "") {
    self.ok = ok
    self.thread = thread
    self.detail = detail
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    ok = (try? c.decodeIfPresent(Bool.self, forKey: .ok)) ?? true
    thread = try? c.decodeIfPresent(ChatThreadEntry.self, forKey: .thread)
    detail = (try? c.decodeIfPresent(String.self, forKey: .detail)) ?? ""
  }
}

// MARK: - Infrastructure & Model Training Overview

public struct MachineGPUInfo: Codable, Equatable, Hashable, Sendable {
  public var name: String
  public var vramUsedMiB: Int
  public var vramTotalMiB: Int
  public var utilizationPct: Int
  public var tempC: Int?
  public var powerW: Double?

  enum CodingKeys: String, CodingKey {
    case name
    case vramUsedMiB = "vram_used_mib"
    case vramTotalMiB = "vram_total_mib"
    case utilizationPct = "utilization_pct"
    case tempC = "temp_c"
    case powerW = "power_w"
  }

  public init(
    name: String = "",
    vramUsedMiB: Int = 0,
    vramTotalMiB: Int = 0,
    utilizationPct: Int = 0,
    tempC: Int? = nil,
    powerW: Double? = nil
  ) {
    self.name = name
    self.vramUsedMiB = vramUsedMiB
    self.vramTotalMiB = vramTotalMiB
    self.utilizationPct = utilizationPct
    self.tempC = tempC
    self.powerW = powerW
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
    vramUsedMiB = (try? c.decodeIfPresent(Int.self, forKey: .vramUsedMiB)) ?? 0
    vramTotalMiB = (try? c.decodeIfPresent(Int.self, forKey: .vramTotalMiB)) ?? 0
    utilizationPct = (try? c.decodeIfPresent(Int.self, forKey: .utilizationPct)) ?? 0
    tempC = try? c.decodeIfPresent(Int.self, forKey: .tempC)
    powerW = try? c.decodeIfPresent(Double.self, forKey: .powerW)
  }
}

public struct MachineModelEntry: Codable, Equatable, Hashable, Identifiable, Sendable {
  public var id: String
  public var name: String
  public var backend: String
  public var format: String?
  public var sizeBytes: Int64?
  public var loaded: Bool
  public var path: String?

  enum CodingKeys: String, CodingKey {
    case id, name, backend, format, loaded, path
    case sizeBytes = "size_bytes"
  }

  public init(
    id: String,
    name: String = "",
    backend: String = "dir",
    format: String? = nil,
    sizeBytes: Int64? = nil,
    loaded: Bool = false,
    path: String? = nil
  ) {
    self.id = id
    self.name = name.isEmpty ? id : name
    self.backend = backend
    self.format = format
    self.sizeBytes = sizeBytes
    self.loaded = loaded
    self.path = path
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? UUID().uuidString
    let decodedName = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
    name = decodedName.isEmpty ? id : decodedName
    backend = (try? c.decodeIfPresent(String.self, forKey: .backend)) ?? "dir"
    format = try? c.decodeIfPresent(String.self, forKey: .format)
    sizeBytes = try? c.decodeIfPresent(Int64.self, forKey: .sizeBytes)
    loaded = (try? c.decodeIfPresent(Bool.self, forKey: .loaded)) ?? false
    path = try? c.decodeIfPresent(String.self, forKey: .path)
  }
}

public struct MachineNodeEntry: Codable, Equatable, Hashable, Identifiable, Sendable {
  public var id: String
  public var name: String
  public var role: String
  public var os: String
  public var host: String
  public var lanHost: String?
  public var online: Bool
  public var route: String
  public var gpu: MachineGPUInfo?
  public var uptime: String?
  public var services: [String]
  public var models: [MachineModelEntry]
  public var modelCount: Int
  public var error: String?
  public var updatedAt: String

  enum CodingKeys: String, CodingKey {
    case id, name, role, os, host, online, route, gpu, uptime, services, models, error
    case lanHost = "lan_host"
    case modelCount = "model_count"
    case updatedAt = "updated_at"
  }

  public init(
    id: String,
    name: String = "",
    role: String = "",
    os: String = "",
    host: String = "",
    lanHost: String? = nil,
    online: Bool = false,
    route: String = "offline",
    gpu: MachineGPUInfo? = nil,
    uptime: String? = nil,
    services: [String] = [],
    models: [MachineModelEntry] = [],
    modelCount: Int? = nil,
    error: String? = nil,
    updatedAt: String = ""
  ) {
    self.id = id
    self.name = name.isEmpty ? id : name
    self.role = role
    self.os = os
    self.host = host
    self.lanHost = lanHost
    self.online = online
    self.route = route
    self.gpu = gpu
    self.uptime = uptime
    self.services = services
    self.models = models
    self.modelCount = modelCount ?? models.count
    self.error = error
    self.updatedAt = updatedAt
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? "unknown"
    let decodedName = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
    name = decodedName.isEmpty ? id : decodedName
    role = (try? c.decodeIfPresent(String.self, forKey: .role)) ?? ""
    os = (try? c.decodeIfPresent(String.self, forKey: .os)) ?? ""
    host = (try? c.decodeIfPresent(String.self, forKey: .host)) ?? ""
    lanHost = try? c.decodeIfPresent(String.self, forKey: .lanHost)
    online = (try? c.decodeIfPresent(Bool.self, forKey: .online)) ?? false
    route = (try? c.decodeIfPresent(String.self, forKey: .route)) ?? (online ? "ssh" : "offline")
    gpu = try? c.decodeIfPresent(MachineGPUInfo.self, forKey: .gpu)
    uptime = try? c.decodeIfPresent(String.self, forKey: .uptime)
    services = (try? c.decodeIfPresent([String].self, forKey: .services)) ?? []
    models = (try? c.decodeIfPresent([MachineModelEntry].self, forKey: .models)) ?? []
    modelCount = (try? c.decodeIfPresent(Int.self, forKey: .modelCount)) ?? models.count
    error = try? c.decodeIfPresent(String.self, forKey: .error)
    updatedAt = (try? c.decodeIfPresent(String.self, forKey: .updatedAt)) ?? ""
  }
}

public struct TrainingMetricPoint: Codable, Equatable, Hashable, Identifiable, Sendable {
  public var id: Int { step }
  public var step: Int
  public var epoch: Double?
  public var loss: Double
  public var learningRate: Double?
  public var gradNorm: Double?
  public var vramAllocatedMiB: Int?
  public var vramReservedMiB: Int?
  public var timestamp: String?

  enum CodingKeys: String, CodingKey {
    case step, epoch, loss, timestamp
    case learningRate = "learning_rate"
    case gradNorm = "grad_norm"
    case vramAllocatedMiB = "vram_allocated_mib"
    case vramReservedMiB = "vram_reserved_mib"
  }

  public init(
    step: Int,
    epoch: Double? = nil,
    loss: Double,
    learningRate: Double? = nil,
    gradNorm: Double? = nil,
    vramAllocatedMiB: Int? = nil,
    vramReservedMiB: Int? = nil,
    timestamp: String? = nil
  ) {
    self.step = step
    self.epoch = epoch
    self.loss = loss
    self.learningRate = learningRate
    self.gradNorm = gradNorm
    self.vramAllocatedMiB = vramAllocatedMiB
    self.vramReservedMiB = vramReservedMiB
    self.timestamp = timestamp
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    step = (try? c.decodeIfPresent(Int.self, forKey: .step)) ?? 0
    epoch = try? c.decodeIfPresent(Double.self, forKey: .epoch)
    loss = (try? c.decodeIfPresent(Double.self, forKey: .loss)) ?? 0
    learningRate = try? c.decodeIfPresent(Double.self, forKey: .learningRate)
    gradNorm = try? c.decodeIfPresent(Double.self, forKey: .gradNorm)
    vramAllocatedMiB = try? c.decodeIfPresent(Int.self, forKey: .vramAllocatedMiB)
    vramReservedMiB = try? c.decodeIfPresent(Int.self, forKey: .vramReservedMiB)
    timestamp = try? c.decodeIfPresent(String.self, forKey: .timestamp)
  }
}

public struct TrainingRunEntry: Codable, Equatable, Hashable, Identifiable, Sendable {
  public var id: String
  public var name: String
  public var host: String
  public var backend: String
  public var status: String
  public var step: Int
  public var maxSteps: Int?
  public var epoch: Double?
  public var latestLoss: Double?
  public var minLoss: Double?
  public var lossHistory: [TrainingMetricPoint]
  public var peakVramMiB: Int?
  public var peakPowerW: Double?
  public var peakTempC: Int?
  public var elapsedSec: Int?
  public var summary: String
  public var evalSummary: String?
  public var path: String
  public var logPath: String?
  public var updatedAt: String
  public var isRemote: Bool
  public var campaign: String?
  public var stage: String?

  enum CodingKeys: String, CodingKey {
    case id, name, host, backend, status, step, epoch, summary, path, campaign, stage
    case maxSteps = "max_steps"
    case latestLoss = "latest_loss"
    case minLoss = "min_loss"
    case lossHistory = "loss_history"
    case peakVramMiB = "peak_vram_mib"
    case peakPowerW = "peak_power_w"
    case peakTempC = "peak_temp_c"
    case elapsedSec = "elapsed_sec"
    case evalSummary = "eval_summary"
    case logPath = "log_path"
    case updatedAt = "updated_at"
    case isRemote = "is_remote"
  }

  public init(
    id: String,
    name: String = "",
    host: String = "medical-mechanica",
    backend: String = "local-rtx",
    status: String = "unknown",
    step: Int = 0,
    maxSteps: Int? = nil,
    epoch: Double? = nil,
    latestLoss: Double? = nil,
    minLoss: Double? = nil,
    lossHistory: [TrainingMetricPoint] = [],
    peakVramMiB: Int? = nil,
    peakPowerW: Double? = nil,
    peakTempC: Int? = nil,
    elapsedSec: Int? = nil,
    summary: String = "",
    evalSummary: String? = nil,
    path: String = "",
    logPath: String? = nil,
    updatedAt: String = "",
    isRemote: Bool = false,
    campaign: String? = nil,
    stage: String? = nil
  ) {
    self.id = id
    self.name = name.isEmpty ? id : name
    self.host = host
    self.backend = backend
    self.status = status
    self.step = step
    self.maxSteps = maxSteps
    self.epoch = epoch
    self.latestLoss = latestLoss
    self.minLoss = minLoss
    self.lossHistory = lossHistory
    self.peakVramMiB = peakVramMiB
    self.peakPowerW = peakPowerW
    self.peakTempC = peakTempC
    self.elapsedSec = elapsedSec
    self.summary = summary
    self.evalSummary = evalSummary
    self.path = path
    self.logPath = logPath
    self.updatedAt = updatedAt
    self.isRemote = isRemote
    self.campaign = campaign
    self.stage = stage
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? UUID().uuidString
    let decodedName = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
    name = decodedName.isEmpty ? id : decodedName
    host = (try? c.decodeIfPresent(String.self, forKey: .host)) ?? "unknown"
    backend = (try? c.decodeIfPresent(String.self, forKey: .backend)) ?? "local-rtx"
    status = (try? c.decodeIfPresent(String.self, forKey: .status)) ?? "unknown"
    step = (try? c.decodeIfPresent(Int.self, forKey: .step)) ?? 0
    maxSteps = try? c.decodeIfPresent(Int.self, forKey: .maxSteps)
    epoch = try? c.decodeIfPresent(Double.self, forKey: .epoch)
    latestLoss = try? c.decodeIfPresent(Double.self, forKey: .latestLoss)
    minLoss = try? c.decodeIfPresent(Double.self, forKey: .minLoss)
    lossHistory = (try? c.decodeIfPresent([TrainingMetricPoint].self, forKey: .lossHistory)) ?? []
    peakVramMiB = try? c.decodeIfPresent(Int.self, forKey: .peakVramMiB)
    peakPowerW = try? c.decodeIfPresent(Double.self, forKey: .peakPowerW)
    peakTempC = try? c.decodeIfPresent(Int.self, forKey: .peakTempC)
    elapsedSec = try? c.decodeIfPresent(Int.self, forKey: .elapsedSec)
    summary = (try? c.decodeIfPresent(String.self, forKey: .summary)) ?? ""
    evalSummary = try? c.decodeIfPresent(String.self, forKey: .evalSummary)
    path = (try? c.decodeIfPresent(String.self, forKey: .path)) ?? ""
    logPath = try? c.decodeIfPresent(String.self, forKey: .logPath)
    updatedAt = (try? c.decodeIfPresent(String.self, forKey: .updatedAt)) ?? ""
    isRemote = (try? c.decodeIfPresent(Bool.self, forKey: .isRemote)) ?? false
    campaign = try? c.decodeIfPresent(String.self, forKey: .campaign)
    stage = try? c.decodeIfPresent(String.self, forKey: .stage)
  }
}

public struct ModelRegistryEntry: Codable, Equatable, Hashable, Identifiable, Sendable {
  public var id: String
  public var lane: String
  public var status: String
  public var format: String
  public var path: String
  public var existsOnDisk: Bool
  public var sizeBytes: Int64?
  public var retentionDecision: String?
  public var retentionReason: String?
  public var loaded: Bool

  enum CodingKeys: String, CodingKey {
    case id, lane, status, format, path, loaded
    case existsOnDisk = "exists_on_disk"
    case sizeBytes = "size_bytes"
    case retentionDecision = "retention_decision"
    case retentionReason = "retention_reason"
  }

  public init(
    id: String,
    lane: String = "",
    status: String = "active",
    format: String = "",
    path: String = "",
    existsOnDisk: Bool = false,
    sizeBytes: Int64? = nil,
    retentionDecision: String? = nil,
    retentionReason: String? = nil,
    loaded: Bool = false
  ) {
    self.id = id
    self.lane = lane
    self.status = status
    self.format = format
    self.path = path
    self.existsOnDisk = existsOnDisk
    self.sizeBytes = sizeBytes
    self.retentionDecision = retentionDecision
    self.retentionReason = retentionReason
    self.loaded = loaded
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? UUID().uuidString
    lane = (try? c.decodeIfPresent(String.self, forKey: .lane)) ?? ""
    status = (try? c.decodeIfPresent(String.self, forKey: .status)) ?? "active"
    format = (try? c.decodeIfPresent(String.self, forKey: .format)) ?? ""
    path = (try? c.decodeIfPresent(String.self, forKey: .path)) ?? ""
    existsOnDisk = (try? c.decodeIfPresent(Bool.self, forKey: .existsOnDisk)) ?? false
    sizeBytes = try? c.decodeIfPresent(Int64.self, forKey: .sizeBytes)
    retentionDecision = try? c.decodeIfPresent(String.self, forKey: .retentionDecision)
    retentionReason = try? c.decodeIfPresent(String.self, forKey: .retentionReason)
    loaded = (try? c.decodeIfPresent(Bool.self, forKey: .loaded)) ?? false
  }
}

public struct ModelPlanSlot: Codable, Equatable, Hashable, Identifiable, Sendable {
  public var id: String
  public var slot: String
  public var pillar: String
  public var targetModel: String
  public var status: String
  public var priority: Int?
  public var detail: String
  public var activeRunID: String?

  enum CodingKeys: String, CodingKey {
    case id, slot, pillar, status, priority, detail
    case targetModel = "target_model"
    case activeRunID = "active_run_id"
  }

  public init(
    id: String = "",
    slot: String,
    pillar: String = "Oracle Family",
    targetModel: String = "",
    status: String = "planned",
    priority: Int? = nil,
    detail: String = "",
    activeRunID: String? = nil
  ) {
    self.id = id.isEmpty ? "\(pillar):\(slot)" : id
    self.slot = slot
    self.pillar = pillar
    self.targetModel = targetModel
    self.status = status
    self.priority = priority
    self.detail = detail
    self.activeRunID = activeRunID
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    slot = (try? c.decodeIfPresent(String.self, forKey: .slot)) ?? ""
    pillar = (try? c.decodeIfPresent(String.self, forKey: .pillar)) ?? "Oracle Family"
    let decodedID = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? ""
    id = decodedID.isEmpty ? "\(pillar):\(slot)" : decodedID
    targetModel = (try? c.decodeIfPresent(String.self, forKey: .targetModel)) ?? ""
    status = (try? c.decodeIfPresent(String.self, forKey: .status)) ?? "planned"
    priority = try? c.decodeIfPresent(Int.self, forKey: .priority)
    detail = (try? c.decodeIfPresent(String.self, forKey: .detail)) ?? ""
    activeRunID = try? c.decodeIfPresent(String.self, forKey: .activeRunID)
  }
}

public struct TrainingDatasetEntry: Codable, Equatable, Hashable, Identifiable, Sendable {
  public var id: String
  public var path: String
  public var rowCount: Int?
  public var summary: String
  public var updatedAt: String

  enum CodingKeys: String, CodingKey {
    case id, path, summary
    case rowCount = "row_count"
    case updatedAt = "updated_at"
  }

  public init(
    id: String,
    path: String = "",
    rowCount: Int? = nil,
    summary: String = "",
    updatedAt: String = ""
  ) {
    self.id = id
    self.path = path
    self.rowCount = rowCount
    self.summary = summary
    self.updatedAt = updatedAt
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? UUID().uuidString
    path = (try? c.decodeIfPresent(String.self, forKey: .path)) ?? ""
    rowCount = try? c.decodeIfPresent(Int.self, forKey: .rowCount)
    summary = (try? c.decodeIfPresent(String.self, forKey: .summary)) ?? ""
    updatedAt = (try? c.decodeIfPresent(String.self, forKey: .updatedAt)) ?? ""
  }
}

public struct VastInstanceEntry: Codable, Equatable, Hashable, Identifiable, Sendable {
  public var id: String
  public var label: String
  public var gpuName: String
  public var numGpus: Int
  public var status: String
  public var dphTotal: Double?
  public var sshHost: String?
  public var sshPort: Int?

  enum CodingKeys: String, CodingKey {
    case id, label, status
    case gpuName = "gpu_name"
    case numGpus = "num_gpus"
    case dphTotal = "dph_total"
    case sshHost = "ssh_host"
    case sshPort = "ssh_port"
  }

  public init(
    id: String,
    label: String = "",
    gpuName: String = "",
    numGpus: Int = 1,
    status: String = "unknown",
    dphTotal: Double? = nil,
    sshHost: String? = nil,
    sshPort: Int? = nil
  ) {
    self.id = id
    self.label = label
    self.gpuName = gpuName
    self.numGpus = numGpus
    self.status = status
    self.dphTotal = dphTotal
    self.sshHost = sshHost
    self.sshPort = sshPort
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    if let s = try? c.decodeIfPresent(String.self, forKey: .id) {
      id = s
    } else if let n = try? c.decodeIfPresent(Int.self, forKey: .id) {
      id = String(n)
    } else {
      id = UUID().uuidString
    }
    label = (try? c.decodeIfPresent(String.self, forKey: .label)) ?? ""
    gpuName = (try? c.decodeIfPresent(String.self, forKey: .gpuName)) ?? ""
    numGpus = (try? c.decodeIfPresent(Int.self, forKey: .numGpus)) ?? 1
    status = (try? c.decodeIfPresent(String.self, forKey: .status)) ?? "unknown"
    dphTotal = try? c.decodeIfPresent(Double.self, forKey: .dphTotal)
    sshHost = try? c.decodeIfPresent(String.self, forKey: .sshHost)
    sshPort = try? c.decodeIfPresent(Int.self, forKey: .sshPort)
  }
}

public struct InfraSnapshotResponse: Codable, Equatable, Sendable {
  public var ok: Bool
  public var generatedAt: String
  public var stale: Bool
  public var machines: [MachineNodeEntry]
  public var trainings: [TrainingRunEntry]
  public var vastInstances: [VastInstanceEntry]
  public var modelRegistry: [ModelRegistryEntry]
  public var modelPlan: [ModelPlanSlot]
  public var datasets: [TrainingDatasetEntry]
  public var planSourcePath: String?
  public var catalogSourcePath: String?
  public var registrySourcePath: String?

  enum CodingKeys: String, CodingKey {
    case ok, stale, machines, trainings, datasets
    case generatedAt = "generated_at"
    case vastInstances = "vast_instances"
    case modelRegistry = "model_registry"
    case modelPlan = "model_plan"
    case planSourcePath = "plan_source_path"
    case catalogSourcePath = "catalog_source_path"
    case registrySourcePath = "registry_source_path"
  }

  public init(
    ok: Bool = true,
    generatedAt: String = "",
    stale: Bool = false,
    machines: [MachineNodeEntry] = [],
    trainings: [TrainingRunEntry] = [],
    vastInstances: [VastInstanceEntry] = [],
    modelRegistry: [ModelRegistryEntry] = [],
    modelPlan: [ModelPlanSlot] = [],
    datasets: [TrainingDatasetEntry] = [],
    planSourcePath: String? = nil,
    catalogSourcePath: String? = nil,
    registrySourcePath: String? = nil
  ) {
    self.ok = ok
    self.generatedAt = generatedAt
    self.stale = stale
    self.machines = machines
    self.trainings = trainings
    self.vastInstances = vastInstances
    self.modelRegistry = modelRegistry
    self.modelPlan = modelPlan
    self.datasets = datasets
    self.planSourcePath = planSourcePath
    self.catalogSourcePath = catalogSourcePath
    self.registrySourcePath = registrySourcePath
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    ok = (try? c.decodeIfPresent(Bool.self, forKey: .ok)) ?? true
    generatedAt = (try? c.decodeIfPresent(String.self, forKey: .generatedAt)) ?? ""
    stale = (try? c.decodeIfPresent(Bool.self, forKey: .stale)) ?? false
    machines = (try? c.decodeIfPresent([MachineNodeEntry].self, forKey: .machines)) ?? []
    trainings = (try? c.decodeIfPresent([TrainingRunEntry].self, forKey: .trainings)) ?? []
    vastInstances = (try? c.decodeIfPresent([VastInstanceEntry].self, forKey: .vastInstances)) ?? []
    modelRegistry = (try? c.decodeIfPresent([ModelRegistryEntry].self, forKey: .modelRegistry)) ?? []
    modelPlan = (try? c.decodeIfPresent([ModelPlanSlot].self, forKey: .modelPlan)) ?? []
    datasets = (try? c.decodeIfPresent([TrainingDatasetEntry].self, forKey: .datasets)) ?? []
    planSourcePath = try? c.decodeIfPresent(String.self, forKey: .planSourcePath)
    catalogSourcePath = try? c.decodeIfPresent(String.self, forKey: .catalogSourcePath)
    registrySourcePath = try? c.decodeIfPresent(String.self, forKey: .registrySourcePath)
  }
}

public struct TrainingRunsResponse: Codable, Equatable, Sendable {
  public var ok: Bool
  public var trainings: [TrainingRunEntry]

  public init(ok: Bool = true, trainings: [TrainingRunEntry] = []) {
    self.ok = ok
    self.trainings = trainings
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    ok = (try? c.decodeIfPresent(Bool.self, forKey: .ok)) ?? true
    trainings = (try? c.decodeIfPresent([TrainingRunEntry].self, forKey: .trainings)) ?? []
  }
}

public struct TrainingLogResponse: Codable, Equatable, Sendable {
  public var ok: Bool
  public var runID: String
  public var logPath: String
  public var lines: [String]

  enum CodingKeys: String, CodingKey {
    case ok, lines
    case runID = "run_id"
    case logPath = "log_path"
  }

  public init(ok: Bool = true, runID: String = "", logPath: String = "", lines: [String] = []) {
    self.ok = ok
    self.runID = runID
    self.logPath = logPath
    self.lines = lines
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    ok = (try? c.decodeIfPresent(Bool.self, forKey: .ok)) ?? true
    runID = (try? c.decodeIfPresent(String.self, forKey: .runID)) ?? ""
    logPath = (try? c.decodeIfPresent(String.self, forKey: .logPath)) ?? ""
    lines = (try? c.decodeIfPresent([String].self, forKey: .lines)) ?? []
  }
}

// MARK: - AFS Explorer

public struct AFSContextSummary: Codable, Equatable, Hashable, Identifiable, Sendable {
  public var id: String
  public var name: String
  public var rootPath: String
  public var messageCount: Int
  public var unackedCount: Int
  public var sessionCount: Int
  public var subscriptionCount: Int
  public var knowledgeCount: Int
  public var memoryCount: Int
  public var scratchpadCount: Int
  public var handoffCount: Int
  public var activeTaskCount: Int
  public var proposalCount: Int

  enum CodingKeys: String, CodingKey {
    case id, name
    case rootPath = "root_path"
    case messageCount = "message_count"
    case unackedCount = "unacked_count"
    case sessionCount = "session_count"
    case subscriptionCount = "subscription_count"
    case knowledgeCount = "knowledge_count"
    case memoryCount = "memory_count"
    case scratchpadCount = "scratchpad_count"
    case handoffCount = "handoff_count"
    case activeTaskCount = "active_task_count"
    case proposalCount = "proposal_count"
  }

  public init(
    id: String = UUID().uuidString,
    name: String = "",
    rootPath: String = "",
    messageCount: Int = 0,
    unackedCount: Int = 0,
    sessionCount: Int = 0,
    subscriptionCount: Int = 0,
    knowledgeCount: Int = 0,
    memoryCount: Int = 0,
    scratchpadCount: Int = 0,
    handoffCount: Int = 0,
    activeTaskCount: Int = 0,
    proposalCount: Int = 0
  ) {
    self.id = id
    self.name = name
    self.rootPath = rootPath
    self.messageCount = messageCount
    self.unackedCount = unackedCount
    self.sessionCount = sessionCount
    self.subscriptionCount = subscriptionCount
    self.knowledgeCount = knowledgeCount
    self.memoryCount = memoryCount
    self.scratchpadCount = scratchpadCount
    self.handoffCount = handoffCount
    self.activeTaskCount = activeTaskCount
    self.proposalCount = proposalCount
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
    rootPath = (try? c.decodeIfPresent(String.self, forKey: .rootPath)) ?? ""
    let decodedID = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? ""
    id = decodedID.isEmpty ? (rootPath.isEmpty ? (name.isEmpty ? UUID().uuidString : name) : rootPath) : decodedID
    messageCount = (try? c.decodeIfPresent(Int.self, forKey: .messageCount)) ?? 0
    unackedCount = (try? c.decodeIfPresent(Int.self, forKey: .unackedCount)) ?? 0
    sessionCount = (try? c.decodeIfPresent(Int.self, forKey: .sessionCount)) ?? 0
    subscriptionCount = (try? c.decodeIfPresent(Int.self, forKey: .subscriptionCount)) ?? 0
    knowledgeCount = (try? c.decodeIfPresent(Int.self, forKey: .knowledgeCount)) ?? 0
    memoryCount = (try? c.decodeIfPresent(Int.self, forKey: .memoryCount)) ?? 0
    scratchpadCount = (try? c.decodeIfPresent(Int.self, forKey: .scratchpadCount)) ?? 0
    handoffCount = (try? c.decodeIfPresent(Int.self, forKey: .handoffCount)) ?? 0
    activeTaskCount = (try? c.decodeIfPresent(Int.self, forKey: .activeTaskCount)) ?? 0
    proposalCount = (try? c.decodeIfPresent(Int.self, forKey: .proposalCount)) ?? 0
  }
}

public struct AFSSessionEntry: Codable, Equatable, Hashable, Identifiable, Sendable {
  public var id: String
  public var agent: String
  public var host: String
  public var project: String
  public var registeredAt: String
  public var lastSeenAt: String

  enum CodingKeys: String, CodingKey {
    case id, agent, host, project
    case registeredAt = "registered_at"
    case lastSeenAt = "last_seen_at"
  }

  public init(
    id: String = UUID().uuidString,
    agent: String = "",
    host: String = "",
    project: String = "",
    registeredAt: String = "",
    lastSeenAt: String = ""
  ) {
    self.id = id
    self.agent = agent
    self.host = host
    self.project = project
    self.registeredAt = registeredAt
    self.lastSeenAt = lastSeenAt
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? UUID().uuidString
    agent = (try? c.decodeIfPresent(String.self, forKey: .agent)) ?? ""
    host = (try? c.decodeIfPresent(String.self, forKey: .host)) ?? ""
    project = (try? c.decodeIfPresent(String.self, forKey: .project)) ?? ""
    registeredAt = (try? c.decodeIfPresent(String.self, forKey: .registeredAt)) ?? ""
    lastSeenAt = (try? c.decodeIfPresent(String.self, forKey: .lastSeenAt)) ?? ""
  }
}

public struct AFSSubscriptionEntry: Codable, Equatable, Hashable, Identifiable, Sendable {
  public var id: String
  public var agent: String
  public var topics: [String]
  public var project: String
  public var updatedAt: String

  enum CodingKeys: String, CodingKey {
    case id, agent, topics, project
    case updatedAt = "updated_at"
  }

  public init(
    id: String = UUID().uuidString,
    agent: String = "",
    topics: [String] = [],
    project: String = "",
    updatedAt: String = ""
  ) {
    self.id = id
    self.agent = agent
    self.topics = topics
    self.project = project
    self.updatedAt = updatedAt
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    agent = (try? c.decodeIfPresent(String.self, forKey: .agent)) ?? ""
    let decodedID = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? ""
    id = decodedID.isEmpty ? (agent.isEmpty ? UUID().uuidString : agent) : decodedID
    topics = (try? c.decodeIfPresent([String].self, forKey: .topics)) ?? []
    project = (try? c.decodeIfPresent(String.self, forKey: .project)) ?? ""
    updatedAt = (try? c.decodeIfPresent(String.self, forKey: .updatedAt)) ?? ""
  }
}

public struct AFSDocumentEntry: Codable, Equatable, Hashable, Identifiable, Sendable {
  public var id: String
  public var title: String
  public var category: String // "knowledge", "memory", "scratchpad", "handoffs", "proposals"
  public var project: String
  public var path: String
  public var modifiedAt: String
  public var sizeBytes: Int64
  public var snippet: String

  enum CodingKeys: String, CodingKey {
    case id, title, category, project, path, snippet
    case modifiedAt = "modified_at"
    case sizeBytes = "size_bytes"
  }

  public init(
    id: String = UUID().uuidString,
    title: String = "",
    category: String = "knowledge",
    project: String = "",
    path: String = "",
    modifiedAt: String = "",
    sizeBytes: Int64 = 0,
    snippet: String = ""
  ) {
    self.id = id
    self.title = title
    self.category = category
    self.project = project
    self.path = path
    self.modifiedAt = modifiedAt
    self.sizeBytes = sizeBytes
    self.snippet = snippet
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    path = (try? c.decodeIfPresent(String.self, forKey: .path)) ?? ""
    let decodedID = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? ""
    id = decodedID.isEmpty ? (path.isEmpty ? UUID().uuidString : path) : decodedID
    title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
    category = (try? c.decodeIfPresent(String.self, forKey: .category)) ?? "knowledge"
    project = (try? c.decodeIfPresent(String.self, forKey: .project)) ?? ""
    modifiedAt = (try? c.decodeIfPresent(String.self, forKey: .modifiedAt)) ?? ""
    sizeBytes = (try? c.decodeIfPresent(Int64.self, forKey: .sizeBytes)) ?? 0
    snippet = (try? c.decodeIfPresent(String.self, forKey: .snippet)) ?? ""
  }
}

public struct AFSTaskEntry: Codable, Equatable, Hashable, Identifiable, Sendable {
  public var id: String
  public var taskID: String?
  public var title: String
  public var status: String
  public var owner: String
  public var priority: Int?
  public var project: String
  public var path: String
  public var updatedAt: String

  enum CodingKeys: String, CodingKey {
    case id, title, status, owner, priority, project, path
    case taskID = "task_id"
    case updatedAt = "updated_at"
  }

  public init(
    id: String = UUID().uuidString,
    taskID: String? = nil,
    title: String = "",
    status: String = "pending",
    owner: String = "",
    priority: Int? = nil,
    project: String = "",
    path: String = "",
    updatedAt: String = ""
  ) {
    self.id = id
    self.taskID = taskID
    self.title = title
    self.status = status
    self.owner = owner
    self.priority = priority
    self.project = project
    self.path = path
    self.updatedAt = updatedAt
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    taskID = try? c.decodeIfPresent(String.self, forKey: .taskID)
    path = (try? c.decodeIfPresent(String.self, forKey: .path)) ?? ""
    let decodedID = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? ""
    id = decodedID.isEmpty ? (taskID ?? (path.isEmpty ? UUID().uuidString : path)) : decodedID
    title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
    status = (try? c.decodeIfPresent(String.self, forKey: .status)) ?? "pending"
    owner = (try? c.decodeIfPresent(String.self, forKey: .owner)) ?? ""
    priority = try? c.decodeIfPresent(Int.self, forKey: .priority)
    project = (try? c.decodeIfPresent(String.self, forKey: .project)) ?? ""
    updatedAt = (try? c.decodeIfPresent(String.self, forKey: .updatedAt)) ?? ""
  }
}

public struct AFSExplorerResponse: Codable, Equatable, Sendable {
  public var ok: Bool
  public var generatedAt: String
  public var scope: String
  public var contexts: [AFSContextSummary]
  public var topics: [String]
  public var messages: [AFSMessageEntry]
  public var sessions: [AFSSessionEntry]
  public var subscriptions: [AFSSubscriptionEntry]
  public var documents: [AFSDocumentEntry]
  public var tasks: [AFSTaskEntry]

  enum CodingKeys: String, CodingKey {
    case ok, scope, contexts, topics, messages, sessions, subscriptions, documents, tasks
    case generatedAt = "generated_at"
  }

  public init(
    ok: Bool = true,
    generatedAt: String = "",
    scope: String = "all",
    contexts: [AFSContextSummary] = [],
    topics: [String] = [],
    messages: [AFSMessageEntry] = [],
    sessions: [AFSSessionEntry] = [],
    subscriptions: [AFSSubscriptionEntry] = [],
    documents: [AFSDocumentEntry] = [],
    tasks: [AFSTaskEntry] = []
  ) {
    self.ok = ok
    self.generatedAt = generatedAt
    self.scope = scope
    self.contexts = contexts
    self.topics = topics
    self.messages = messages
    self.sessions = sessions
    self.subscriptions = subscriptions
    self.documents = documents
    self.tasks = tasks
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    ok = (try? c.decodeIfPresent(Bool.self, forKey: .ok)) ?? true
    generatedAt = (try? c.decodeIfPresent(String.self, forKey: .generatedAt)) ?? ""
    scope = (try? c.decodeIfPresent(String.self, forKey: .scope)) ?? "all"
    contexts = (try? c.decodeIfPresent([AFSContextSummary].self, forKey: .contexts)) ?? []
    topics = (try? c.decodeIfPresent([String].self, forKey: .topics)) ?? []
    messages = (try? c.decodeIfPresent([AFSMessageEntry].self, forKey: .messages)) ?? []
    sessions = (try? c.decodeIfPresent([AFSSessionEntry].self, forKey: .sessions)) ?? []
    subscriptions = (try? c.decodeIfPresent([AFSSubscriptionEntry].self, forKey: .subscriptions)) ?? []
    documents = (try? c.decodeIfPresent([AFSDocumentEntry].self, forKey: .documents)) ?? []
    tasks = (try? c.decodeIfPresent([AFSTaskEntry].self, forKey: .tasks)) ?? []
  }
}
