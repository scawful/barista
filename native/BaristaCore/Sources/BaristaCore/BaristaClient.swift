import Foundation

public enum BaristaAPIError: LocalizedError, Sendable {
  case notConfigured
  case invalidURL
  case server(Int, String)
  case network(String)

  public var errorDescription: String? {
    switch self {
    case .notConfigured: return "Not paired with a Mac yet. Open Settings to scan a QR code or paste your link."
    case .invalidURL: return "Invalid Barista host or path."
    case .server(let code, let msg): return msg.isEmpty ? "Server error (\(code))." : msg
    case .network(let msg): return "Could not reach Mac: \(msg)"
    }
  }
}

private struct ErrorEnvelope: Decodable {
  let ok: Bool?
  let error: String?
}

/// Incremental parser for `text/event-stream` bytes or lines.
public struct BaristaSSEParser: Sendable {
  private var currentEvent = ""
  private var dataLines: [String] = []
  private var byteBuffer: [UInt8] = []

  public init() {}

  public mutating func feed(byte: UInt8) -> BaristaSSEEvent? {
    if byte == 0x0A { // '\n'
      if byteBuffer.last == 0x0D { // '\r'
        byteBuffer.removeLast()
      }
      let line = String(decoding: byteBuffer, as: UTF8.self)
      byteBuffer.removeAll(keepingCapacity: true)
      return feed(line: line)
    }
    byteBuffer.append(byte)
    return nil
  }

  public mutating func feed(line rawLine: String) -> BaristaSSEEvent? {
    let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: "\r\n"))
    if line.isEmpty {
      guard !dataLines.isEmpty else {
        currentEvent = ""
        return nil
      }
      let joined = dataLines.joined(separator: "\n")
      let eventName = currentEvent
      currentEvent = ""
      dataLines = []
      if let data = joined.data(using: .utf8),
         var decoded = try? JSONDecoder().decode(BaristaSSEEvent.self, from: data) {
        if decoded.event.isEmpty && !eventName.isEmpty { decoded.event = eventName }
        return decoded
      }
      return BaristaSSEEvent(event: eventName.isEmpty ? "message" : eventName)
    }
    if line.hasPrefix(":") { return nil }
    if line.hasPrefix("event:") {
      currentEvent = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
    } else if line.hasPrefix("data:") {
      let body = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
      dataLines.append(body)
    }
    return nil
  }
}

private enum ProbeOutcome: Sendable {
  case result(host: String, isLocal: Bool, ok: Bool)
  case graceExpired
  case overallTimeout
}

public final class BaristaClient: @unchecked Sendable {
  private let session: URLSession
  public var configProvider: @Sendable () -> BaristaConnectionConfig
  private let hostLock = NSLock()
  private var _preferredHost: String?
  private var _preferredConfig: BaristaConnectionConfig?
  private var _dynamicHostsProvider: (@Sendable () -> [String])?

  public var activeHost: String? {
    get {
      hostLock.lock()
      defer { hostLock.unlock() }
      return _preferredHost
    }
    set {
      let clean = newValue?.trimmingCharacters(in: .whitespacesAndNewlines)
      hostLock.lock()
      _preferredHost = (clean?.isEmpty == false) ? clean : nil
      _preferredConfig = (_preferredHost != nil) ? configProvider() : nil
      hostLock.unlock()
    }
  }

  public var dynamicHostsProvider: (@Sendable () -> [String])? {
    get {
      hostLock.lock()
      defer { hostLock.unlock() }
      return _dynamicHostsProvider
    }
    set {
      hostLock.lock()
      _dynamicHostsProvider = newValue
      hostLock.unlock()
    }
  }

  public init(
    configProvider: @escaping @Sendable () -> BaristaConnectionConfig,
    session: URLSession? = nil
  ) {
    self.configProvider = configProvider
    if let session {
      self.session = session
    } else {
      let cfg = URLSessionConfiguration.default
      cfg.timeoutIntervalForRequest = 10
      cfg.timeoutIntervalForResource = 120
      self.session = URLSession(configuration: cfg)
    }
  }

  public static func makeURL(host: String, port: Int, path: String, query: [URLQueryItem] = []) -> URL? {
    var comps = URLComponents()
    comps.scheme = "http"
    comps.host = host
    comps.port = port
    comps.path = path.hasPrefix("/") ? path : "/\(path)"
    if !query.isEmpty { comps.queryItems = query }
    return comps.url
  }

  private func deduplicatedHosts(config: BaristaConnectionConfig, extraHosts: [String] = []) -> [String] {
    let dynamic = dynamicHostsProvider?() ?? []
    var seen = Set<String>()
    var list: [String] = []
    for raw in config.candidateHosts + extraHosts + dynamic {
      let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      if !clean.isEmpty, seen.insert(clean).inserted {
        list.append(clean)
      }
    }
    return list
  }

  private func orderedHosts(for config: BaristaConnectionConfig, extraHosts: [String] = []) -> [String] {
    let pool = deduplicatedHosts(config: config, extraHosts: extraHosts)
    hostLock.lock()
    if let pref = _preferredHost, let prevCfg = _preferredConfig, config != prevCfg {
      if !pool.contains(pref) || config.port != prevCfg.port || config.token != prevCfg.token {
        _preferredHost = nil
        _preferredConfig = nil
      }
    }
    let preferred = _preferredHost
    hostLock.unlock()

    guard let preferred, !preferred.isEmpty else {
      return pool
    }
    var ordered = [preferred]
    for host in pool where host != preferred {
      ordered.append(host)
    }
    return ordered
  }

  private func setPreferredHost(_ host: String, for config: BaristaConnectionConfig) {
    let clean = host.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !clean.isEmpty else { return }
    hostLock.lock()
    _preferredHost = clean
    _preferredConfig = config
    hostLock.unlock()
  }

  private func clearPreferredHost(ifMatching host: String) {
    hostLock.lock()
    if _preferredHost == host {
      _preferredHost = nil
      _preferredConfig = nil
    }
    hostLock.unlock()
  }

  /// Probes all known/dynamic/extra hosts concurrently via `/api/pair/status`,
  /// prioritizing LAN / Bonjour `.local` routes over Tailscale when reachable.
  @discardableResult
  public func probeFastestHost(extraHosts: [String] = [], timeout: TimeInterval = 3.0) async -> String? {
    let config = configProvider()
    guard !config.token.isEmpty, config.port > 0 else { return nil }
    let hosts = deduplicatedHosts(config: config, extraHosts: extraHosts)
    guard !hosts.isEmpty else { return nil }

    let clampedTimeout = max(0.05, timeout)
    let localCount = hosts.filter { BaristaPairing.isLocalOrLANHost($0) }.count

    return await withTaskGroup(of: ProbeOutcome.self, returning: String?.self) { group in
      for host in hosts {
        let isLocal = BaristaPairing.isLocalOrLANHost(host)
        group.addTask { [session] in
          guard let url = Self.makeURL(host: host, port: config.port, path: "/api/pair/status") else {
            return .result(host: host, isLocal: isLocal, ok: false)
          }
          var req = URLRequest(url: url)
          req.httpMethod = "GET"
          req.timeoutInterval = clampedTimeout
          req.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
          do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse,
                  http.statusCode >= 200 && http.statusCode < 300,
                  (try? JSONDecoder().decode(ErrorEnvelope.self, from: data))?.ok == true
            else {
              return .result(host: host, isLocal: isLocal, ok: false)
            }
            return .result(host: host, isLocal: isLocal, ok: true)
          } catch {
            return .result(host: host, isLocal: isLocal, ok: false)
          }
        }
      }

      group.addTask {
        try? await Task.sleep(nanoseconds: UInt64(clampedTimeout * 1_000_000_000))
        return .overallTimeout
      }

      var pendingLocal = localCount
      var remoteWinner: String?
      var graceStarted = false

      for await outcome in group {
        switch outcome {
        case .result(let host, let isLocal, let ok):
          if isLocal {
            pendingLocal -= 1
          }
          if ok {
            if isLocal {
              setPreferredHost(host, for: config)
              group.cancelAll()
              return host
            }
            if remoteWinner == nil {
              remoteWinner = host
            }
            if pendingLocal <= 0 {
              setPreferredHost(remoteWinner!, for: config)
              group.cancelAll()
              return remoteWinner
            }
            if !graceStarted {
              graceStarted = true
              let graceSeconds = min(0.25, max(0.05, clampedTimeout * 0.25))
              group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(graceSeconds * 1_000_000_000))
                return .graceExpired
              }
            }
          } else if isLocal && pendingLocal <= 0, let winner = remoteWinner {
            setPreferredHost(winner, for: config)
            group.cancelAll()
            return winner
          }

        case .graceExpired, .overallTimeout:
          group.cancelAll()
          if let winner = remoteWinner {
            setPreferredHost(winner, for: config)
            return winner
          }
          return nil
        }
      }

      if let winner = remoteWinner {
        setPreferredHost(winner, for: config)
        return winner
      }
      return nil
    }
  }

  func executeRaw(
    path: String,
    query: [URLQueryItem] = [],
    method: String = "GET",
    body: Data? = nil,
    headers: [String: String] = [:],
    timeout: TimeInterval? = nil
  ) async throws -> (Data, HTTPURLResponse, String) {
    let config = configProvider()
    let hosts = orderedHosts(for: config)
    guard !hosts.isEmpty, !config.token.isEmpty else {
      throw BaristaAPIError.notConfigured
    }

    var lastError: Error = BaristaAPIError.invalidURL
    for host in hosts {
      guard let url = Self.makeURL(host: host, port: config.port, path: path, query: query) else {
        continue
      }
      var req = URLRequest(url: url)
      req.httpMethod = method
      req.timeoutInterval = timeout ?? 10
      req.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
      for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
      req.httpBody = body

      do {
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
          throw BaristaAPIError.network("Non-HTTP response")
        }
        if http.statusCode >= 200 && http.statusCode < 300 {
          setPreferredHost(host, for: config)
          return (data, http, host)
        }
        let errText = (try? JSONDecoder().decode(ErrorEnvelope.self, from: data))?.error ?? ""
        throw BaristaAPIError.server(http.statusCode, errText)
      } catch let err as BaristaAPIError {
        if case .server = err { throw err }
        clearPreferredHost(ifMatching: host)
        lastError = err
      } catch {
        clearPreferredHost(ifMatching: host)
        lastError = error
      }
    }

    if let apiErr = lastError as? BaristaAPIError { throw apiErr }
    throw BaristaAPIError.network(lastError.localizedDescription)
  }

  private func requestJSON<T: Decodable>(
    _ type: T.Type,
    path: String,
    query: [URLQueryItem] = [],
    method: String = "GET",
    jsonBody: [String: Any]? = nil,
    timeout: TimeInterval? = nil
  ) async throws -> T {
    var bodyData: Data?
    var headers: [String: String] = [:]
    if let jsonBody {
      bodyData = try JSONSerialization.data(withJSONObject: jsonBody, options: [])
      headers["Content-Type"] = "application/json"
    }
    let (data, _, _) = try await executeRaw(
      path: path, query: query, method: method, body: bodyData, headers: headers, timeout: timeout
    )
    return try JSONDecoder().decode(T.self, from: data)
  }

  // MARK: - Live SSE stream

  public func streamEvents(onEvent: @escaping @Sendable (BaristaSSEEvent) async -> Void) async {
    let config = configProvider()
    guard config.isConfigured else { return }
    let hosts = orderedHosts(for: config)
    guard !hosts.isEmpty else { return }
    let streamCfg = URLSessionConfiguration.default
    streamCfg.timeoutIntervalForRequest = 60
    streamCfg.timeoutIntervalForResource = 3600
    let streamSession = URLSession(configuration: streamCfg)
    defer { streamSession.invalidateAndCancel() }

    for host in hosts {
      guard !Task.isCancelled,
            let url = Self.makeURL(host: host, port: config.port, path: "/api/events")
      else { continue }
      var req = URLRequest(url: url)
      req.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
      req.setValue("text/event-stream", forHTTPHeaderField: "Accept")

      do {
        let (bytes, response) = try await streamSession.bytes(for: req)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { continue }
        setPreferredHost(host, for: config)
        var parser = BaristaSSEParser()
        for try await byte in bytes {
          if Task.isCancelled { break }
          if let ev = parser.feed(byte: byte) {
            await onEvent(ev)
          }
        }
        return
      } catch {
        clearPreferredHost(ifMatching: host)
        continue
      }
    }
  }

  // MARK: - Hub & Pairing

  public func testPair() async throws -> PairStatusResponse {
    try await requestJSON(PairStatusResponse.self, path: "/api/pair")
  }

  public func snapshot(force: Bool = false) async throws -> PocketSnapshotEnvelope {
    let query = force ? [URLQueryItem(name: "force", value: "1")] : []
    return try await requestJSON(PocketSnapshotEnvelope.self, path: "/api/snapshot", query: query, timeout: 30)
  }

  public func dispatch(
    provider: String,
    prompt: String,
    cwd: String,
    model: String = "",
    mode: String = "interactive",
    files: [String] = []
  ) async throws -> RunActionResponse {
    var body: [String: Any] = [
      "provider": provider,
      "prompt": prompt,
      "cwd": cwd,
      "mode": mode,
    ]
    if !model.isEmpty { body["model"] = model }
    if !files.isEmpty { body["files"] = files }
    return try await requestJSON(RunActionResponse.self, path: "/api/dispatch", method: "POST", jsonBody: body)
  }

  public func tailRun(_ runID: String, lines: Int = 160) async throws -> RunTailResponse {
    let safeID = runID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? runID
    return try await requestJSON(
      RunTailResponse.self,
      path: "/api/run/\(safeID)/tail",
      query: [URLQueryItem(name: "lines", value: String(lines))]
    )
  }

  public func replyRun(_ runID: String, message: String) async throws -> RunActionResponse {
    let safeID = runID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? runID
    return try await requestJSON(
      RunActionResponse.self,
      path: "/api/run/\(safeID)/reply",
      method: "POST",
      jsonBody: ["message": message]
    )
  }

  public func handoffRun(_ runID: String, to provider: String, note: String = "") async throws -> RunActionResponse {
    let safeID = runID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? runID
    return try await requestJSON(
      RunActionResponse.self,
      path: "/api/run/\(safeID)/handoff",
      method: "POST",
      jsonBody: ["to": provider, "note": note]
    )
  }

  public func stopRun(_ runID: String) async throws -> RunActionResponse {
    let safeID = runID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? runID
    return try await requestJSON(
      RunActionResponse.self,
      path: "/api/run/\(safeID)/stop",
      method: "POST",
      jsonBody: [:]
    )
  }

  public func decideApproval(requestID: String, decision: String, because: String) async throws {
    let safeID = requestID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? requestID
    let _ = try await executeRaw(
      path: "/api/approval/\(safeID)",
      method: "POST",
      body: try JSONSerialization.data(withJSONObject: ["decision": decision, "because": because]),
      headers: ["Content-Type": "application/json"]
    )
  }

  public func dismissShown(id: String) async throws {
    let _ = try await executeRaw(
      path: "/api/shown/dismiss",
      method: "POST",
      body: try JSONSerialization.data(withJSONObject: ["id": id]),
      headers: ["Content-Type": "application/json"]
    )
  }

  // MARK: - Filesystem

  public func fsRoots() async throws -> [FSRoot] {
    try await requestJSON(FSRootsResponse.self, path: "/api/fs/roots").roots
  }

  public func fsList(
    path: String,
    includeHidden: Bool = false,
    sortBy: String = "name",
    kind: String = "all"
  ) async throws -> FSListResponse {
    try await requestJSON(
      FSListResponse.self,
      path: "/api/fs/list",
      query: [
        URLQueryItem(name: "path", value: path),
        URLQueryItem(name: "hidden", value: includeHidden ? "1" : "0"),
        URLQueryItem(name: "sort", value: sortBy),
        URLQueryItem(name: "kind", value: kind),
      ]
    )
  }

  public func fsSearch(query: String, root: String = "", limit: Int = 60) async throws -> FSSearchResponse {
    var items = [
      URLQueryItem(name: "q", value: query),
      URLQueryItem(name: "limit", value: String(limit)),
    ]
    if !root.isEmpty { items.append(URLQueryItem(name: "root", value: root)) }
    return try await requestJSON(FSSearchResponse.self, path: "/api/fs/search", query: items)
  }

  public func downloadToTemp(remotePath: String) async throws -> URL {
    let config = configProvider()
    let hosts = orderedHosts(for: config)
    guard !hosts.isEmpty, !config.token.isEmpty else {
      throw BaristaAPIError.notConfigured
    }
    var lastError: Error = BaristaAPIError.invalidURL
    for host in hosts {
      guard let url = Self.makeURL(
        host: host,
        port: config.port,
        path: "/api/fs/download",
        query: [URLQueryItem(name: "path", value: remotePath)]
      ) else { continue }

      var req = URLRequest(url: url)
      req.timeoutInterval = 30
      req.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
      do {
        let (tempFile, response) = try await session.download(for: req)
        guard let http = response as? HTTPURLResponse else {
          throw BaristaAPIError.network("Non-HTTP download response")
        }
        if http.statusCode >= 200 && http.statusCode < 300 {
          setPreferredHost(host, for: config)
          let fileName = URL(fileURLWithPath: remotePath).lastPathComponent
          let previewDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("barista-preview-\(UUID().uuidString)", isDirectory: true)
          try FileManager.default.createDirectory(at: previewDir, withIntermediateDirectories: true)
          let dest = previewDir.appendingPathComponent(fileName.isEmpty ? "file" : fileName)
          try? FileManager.default.removeItem(at: dest)
          try FileManager.default.moveItem(at: tempFile, to: dest)
          return dest
        }
        throw BaristaAPIError.server(http.statusCode, "Download failed (\(http.statusCode))")
      } catch let err as BaristaAPIError {
        if case .server = err { throw err }
        clearPreferredHost(ifMatching: host)
        lastError = err
      } catch {
        clearPreferredHost(ifMatching: host)
        lastError = error
      }
    }
    if let apiErr = lastError as? BaristaAPIError { throw apiErr }
    throw BaristaAPIError.network(lastError.localizedDescription)
  }

  public func upload(data: Data, fileName: String, toDir dir: String, overwrite: Bool = false) async throws -> FSUploadResponse {
    let (respData, _, _) = try await executeRaw(
      path: "/api/fs/upload",
      query: [
        URLQueryItem(name: "dir", value: dir),
        URLQueryItem(name: "name", value: fileName),
        URLQueryItem(name: "overwrite", value: overwrite ? "1" : "0"),
      ],
      method: "POST",
      body: data,
      headers: [
        "Content-Type": "application/octet-stream",
        "X-Filename": fileName.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? fileName,
      ]
    )
    return try JSONDecoder().decode(FSUploadResponse.self, from: respData)
  }

  public func mkdir(parent: String, name: String) async throws {
    let _ = try await executeRaw(
      path: "/api/fs/mkdir",
      method: "POST",
      body: try JSONSerialization.data(withJSONObject: ["parent": parent, "name": name]),
      headers: ["Content-Type": "application/json"]
    )
  }

  public func rename(path: String, newName: String) async throws {
    let _ = try await executeRaw(
      path: "/api/fs/rename",
      method: "POST",
      body: try JSONSerialization.data(withJSONObject: ["path": path, "new_name": newName]),
      headers: ["Content-Type": "application/json"]
    )
  }

  public func trash(path: String) async throws {
    let _ = try await executeRaw(
      path: "/api/fs/trash",
      method: "POST",
      body: try JSONSerialization.data(withJSONObject: ["path": path]),
      headers: ["Content-Type": "application/json"]
    )
  }

  public func showOnMac(path: String, note: String = "", from: String = "Barista iOS") async throws {
    let _ = try await executeRaw(
      path: "/api/fs/show",
      method: "POST",
      body: try JSONSerialization.data(withJSONObject: ["path": path, "note": note, "from": from]),
      headers: ["Content-Type": "application/json"]
    )
  }

  // MARK: - AFS & Unified Steering

  public func afsMessages(project: String = "", limit: Int = 60) async throws -> AFSMessagesResponse {
    var query = [URLQueryItem(name: "limit", value: String(limit))]
    if !project.isEmpty { query.append(URLQueryItem(name: "project", value: project)) }
    return try await requestJSON(AFSMessagesResponse.self, path: "/api/afs/messages", query: query)
  }

  public func sendAFSMessage(
    to: String,
    text: String,
    msgType: String = "ask",
    topic: String = "",
    project: String = "",
    ring: Bool = false,
    replyTo: String = ""
  ) async throws -> AFSSendResponse {
    var body: [String: Any] = [
      "to": to,
      "text": text,
      "msg_type": msgType,
      "ring": ring,
    ]
    if !topic.isEmpty { body["topic"] = topic }
    if !project.isEmpty { body["project"] = project }
    if !replyTo.isEmpty { body["reply_to"] = replyTo }
    return try await requestJSON(AFSSendResponse.self, path: "/api/afs/messages", method: "POST", jsonBody: body)
  }

  public func ackAFSMessage(id: String, status: String = "done", project: String = "") async throws {
    var body: [String: Any] = ["id": id, "status": status]
    if !project.isEmpty { body["project"] = project }
    let _ = try await executeRaw(
      path: "/api/afs/ack",
      method: "POST",
      body: try JSONSerialization.data(withJSONObject: body),
      headers: ["Content-Type": "application/json"]
    )
  }

  public func afsExplorer(scope: String = "all", query: String = "", limit: Int = 80) async throws -> AFSExplorerResponse {
    let items = [
      URLQueryItem(name: "scope", value: scope.isEmpty ? "all" : scope),
      URLQueryItem(name: "q", value: query),
      URLQueryItem(name: "limit", value: String(max(1, limit))),
    ]
    return try await requestJSON(AFSExplorerResponse.self, path: "/api/afs/explorer", query: items, timeout: 20)
  }

  public func steer(
    target: String,
    app: String = "",
    sessionID: String = "",
    runID: String = "",
    project: String = "",
    message: String,
    mode: String = "auto",
    ring: Bool = true
  ) async throws -> SteerResponse {
    var body: [String: Any] = [
      "target": target,
      "message": message,
      "mode": mode,
      "ring": ring,
    ]
    if !app.isEmpty { body["app"] = app }
    if !sessionID.isEmpty { body["session_id"] = sessionID }
    if !runID.isEmpty { body["run_id"] = runID }
    if !project.isEmpty { body["project"] = project }
    return try await requestJSON(SteerResponse.self, path: "/api/steer", method: "POST", jsonBody: body)
  }

  public func sessionTail(path: String, app: String = "", lines: Int = 80) async throws -> SessionTailResponse {
    var query = [
      URLQueryItem(name: "path", value: path),
      URLQueryItem(name: "lines", value: String(lines)),
    ]
    if !app.isEmpty { query.append(URLQueryItem(name: "app", value: app)) }
    return try await requestJSON(SessionTailResponse.self, path: "/api/session/tail", query: query)
  }

  // MARK: - Local Models & Direct Provider Chats

  public func localModels() async throws -> LocalModelsResponse {
    try await requestJSON(LocalModelsResponse.self, path: "/api/local/models")
  }

  public func loadLocalModel(
    model: String,
    backend: String = "lmstudio",
    contextLength: Int? = nil,
    gpu: String = "max"
  ) async throws -> LocalModelsResponse {
    var body: [String: Any] = [
      "model": model,
      "backend": backend,
      "gpu": gpu,
    ]
    if let contextLength { body["context_length"] = contextLength }
    return try await requestJSON(LocalModelsResponse.self, path: "/api/local/models/load", method: "POST", jsonBody: body, timeout: 90)
  }

  public func unloadLocalModel(
    identifier: String = "",
    all: Bool = false,
    backend: String = "lmstudio"
  ) async throws -> LocalModelsResponse {
    var body: [String: Any] = [
      "all": all,
      "backend": backend,
    ]
    if !identifier.isEmpty { body["identifier"] = identifier }
    return try await requestJSON(LocalModelsResponse.self, path: "/api/local/models/unload", method: "POST", jsonBody: body, timeout: 90)
  }

  public func chatThreads() async throws -> ChatThreadsResponse {
    try await requestJSON(ChatThreadsResponse.self, path: "/api/chats")
  }

  public func createChatThread(
    provider: String,
    model: String = "",
    title: String = "",
    cwd: String = "",
    systemPrompt: String = "",
    initialMessage: String = ""
  ) async throws -> ChatThreadResponse {
    var body: [String: Any] = ["provider": provider]
    if !model.isEmpty { body["model"] = model }
    if !title.isEmpty { body["title"] = title }
    if !cwd.isEmpty { body["cwd"] = cwd }
    if !systemPrompt.isEmpty { body["system_prompt"] = systemPrompt }
    if !initialMessage.isEmpty { body["initial_message"] = initialMessage }
    return try await requestJSON(ChatThreadResponse.self, path: "/api/chats", method: "POST", jsonBody: body, timeout: 30)
  }

  public func chatThread(id: String) async throws -> ChatThreadResponse {
    let safeID = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
    return try await requestJSON(ChatThreadResponse.self, path: "/api/chats/\(safeID)")
  }

  public func deleteChatThread(id: String) async throws {
    let safeID = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
    let _ = try await executeRaw(path: "/api/chats/\(safeID)", method: "DELETE")
  }

  public func sendChatMessage(
    threadID: String,
    text: String,
    model: String = "",
    replyTo: String = "",
    attachedFile: String = ""
  ) async throws -> ChatThreadResponse {
    let safeID = threadID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? threadID
    var body: [String: Any] = ["text": text]
    if !model.isEmpty { body["model"] = model }
    if !replyTo.isEmpty { body["reply_to"] = replyTo }
    if !attachedFile.isEmpty { body["attached_file"] = attachedFile }
    return try await requestJSON(ChatThreadResponse.self, path: "/api/chats/\(safeID)/send", method: "POST", jsonBody: body, timeout: 30)
  }

  public func cancelChatTurn(threadID: String) async throws -> ChatThreadResponse {
    let safeID = threadID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? threadID
    return try await requestJSON(ChatThreadResponse.self, path: "/api/chats/\(safeID)/cancel", method: "POST", jsonBody: [:])
  }

  // MARK: - Infrastructure & Model Trainings

  public func infra(force: Bool = false) async throws -> InfraSnapshotResponse {
    let query = force ? [URLQueryItem(name: "force", value: "1")] : []
    return try await requestJSON(InfraSnapshotResponse.self, path: "/api/infra", query: query, timeout: 25)
  }

  public func trainings(force: Bool = false) async throws -> [TrainingRunEntry] {
    let query = force ? [URLQueryItem(name: "force", value: "1")] : []
    return try await requestJSON(TrainingRunsResponse.self, path: "/api/trainings", query: query, timeout: 20).trainings
  }

  public func trainingLog(id: String, lines: Int = 120) async throws -> TrainingLogResponse {
    let safeID = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
    return try await requestJSON(
      TrainingLogResponse.self,
      path: "/api/trainings/\(safeID)/log",
      query: [URLQueryItem(name: "lines", value: String(max(1, lines)))],
      timeout: 15
    )
  }
}
