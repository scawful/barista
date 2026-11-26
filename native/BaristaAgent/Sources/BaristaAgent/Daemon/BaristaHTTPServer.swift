import BaristaCore
import Darwin
import Foundation
import Security

public struct BaristaServerConfig: Sendable {
  public var hosts: [String]
  public var port: UInt16
  public var token: String
  public var tokenFile: URL
  public var urlFile: URL
  public var magicDNS: String?
  public var tailscaleIP: String?
  public var lanIP: String?
  public var publicOriginHosts: Set<String>

  public init(
    hosts: [String] = ["127.0.0.1"],
    port: UInt16 = 55270,
    token: String,
    tokenFile: URL,
    urlFile: URL,
    magicDNS: String? = nil,
    tailscaleIP: String? = nil,
    lanIP: String? = nil,
    publicOriginHosts: Set<String> = ["127.0.0.1", "localhost", "::1"]
  ) {
    self.hosts = hosts
    self.port = port
    self.token = token
    self.tokenFile = tokenFile
    self.urlFile = urlFile
    self.magicDNS = magicDNS
    self.tailscaleIP = tailscaleIP
    self.lanIP = lanIP
    self.publicOriginHosts = publicOriginHosts
  }

  public static func fromEnvironment(
    env: [String: String] = ProcessInfo.processInfo.environment,
    portOverride: UInt16? = nil,
    localOnly: Bool = false
  ) -> BaristaServerConfig {
    let fm = FileManager.default
    let home = (env["BARISTA_AGENTS_HOME"].flatMap { $0.isEmpty ? nil : $0 })
      ?? fm.homeDirectoryForCurrentUser.path
    let stateDir = URL(fileURLWithPath: home).appendingPathComponent(".local/state/barista")
    try? fm.createDirectory(at: stateDir, withIntermediateDirectories: true)

    let tokenFile = stateDir.appendingPathComponent("pocket_hub.token")
    let urlFile = stateDir.appendingPathComponent("pocket_hub.url")

    let token: String
    if let envTok = env["BARISTA_POCKET_TOKEN"], !envTok.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      token = envTok.trimmingCharacters(in: .whitespacesAndNewlines)
    } else if let existing = try? String(contentsOf: tokenFile, encoding: .utf8) {
      let clean = existing.trimmingCharacters(in: .whitespacesAndNewlines)
      token = clean.isEmpty ? generateAndSaveToken(to: tokenFile) : clean
    } else {
      token = generateAndSaveToken(to: tokenFile)
    }

    let port = portOverride ?? UInt16(env["BARISTA_POCKET_PORT"] ?? "") ?? 55270
    let tsIP = localOnly ? nil : BaristaTailscale.tailscaleIP()
    let magic = localOnly ? nil : BaristaTailscale.magicDNS()
    let lanIP = localOnly ? nil : BaristaTailscale.lanIPv4()
    let localHost = localOnly ? nil : BaristaTailscale.localHostname()
    var hosts = ["127.0.0.1"]
    var originHosts: Set<String> = ["127.0.0.1", "localhost", "::1"]
    if let tsIP, !hosts.contains(tsIP) {
      hosts.append(tsIP)
      originHosts.insert(tsIP)
    }
    if let lanIP, !hosts.contains(lanIP) {
      hosts.append(lanIP)
      originHosts.insert(lanIP)
    }
    if let magic {
      originHosts.insert(magic.lowercased())
    }
    if let localHost {
      originHosts.insert(localHost.lowercased())
    }

    return BaristaServerConfig(
      hosts: hosts,
      port: port,
      token: token,
      tokenFile: tokenFile,
      urlFile: urlFile,
      magicDNS: magic,
      tailscaleIP: tsIP,
      lanIP: lanIP,
      publicOriginHosts: originHosts
    )
  }

  public static func generateAndSaveToken(to url: URL) -> String {
    var bytes = [UInt8](repeating: 0, count: 32)
    _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
    let encoded = Data(bytes).base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? encoded.write(to: url, atomically: true, encoding: .utf8)
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    return encoded
  }
}

private struct ParsedHTTPRequest {
  var method: String
  var rawTarget: String
  var path: String
  var queryItems: [URLQueryItem]
  var headers: [String: String]
  var body: Data

  func queryValue(_ name: String) -> String? {
    queryItems.first { $0.name == name }?.value
  }
}

private final class BonjourPublisher: NSObject, NetServiceDelegate {
  private let lock = NSLock()
  private var thread: Thread?
  private var runLoop: CFRunLoop?
  private var service: NetService?
  private var stopped = false

  func start(name: String, port: Int32, txtDict: [String: Data]) {
    lock.lock()
    defer { lock.unlock() }
    guard thread == nil else { return }
    stopped = false
    let t = Thread { [weak self] in
      self?.run(name: name, port: port, txtDict: txtDict)
    }
    t.name = "barista-bonjour"
    thread = t
    t.start()
  }

  private func run(name: String, port: Int32, txtDict: [String: Data]) {
    let rl = RunLoop.current
    let cfRL = CFRunLoopGetCurrent()
    let keepAlivePort = Port()
    rl.add(keepAlivePort, forMode: .default)

    let netService = NetService(domain: "local.", type: "_barista._tcp.", name: name, port: port)
    netService.delegate = self
    netService.setTXTRecord(NetService.data(fromTXTRecord: txtDict))
    netService.schedule(in: rl, forMode: .common)

    lock.lock()
    let alreadyStopped = stopped
    if !alreadyStopped {
      runLoop = cfRL
      service = netService
    }
    lock.unlock()

    if alreadyStopped {
      netService.remove(from: rl, forMode: .common)
      rl.remove(keepAlivePort, forMode: .default)
      return
    }

    netService.publish()
    while true {
      lock.lock()
      let done = stopped
      lock.unlock()
      if done { break }
      _ = rl.run(mode: .default, before: Date(timeIntervalSinceNow: 0.5))
    }

    netService.stop()
    netService.remove(from: rl, forMode: .common)
    rl.remove(keepAlivePort, forMode: .default)
    lock.lock()
    service = nil
    runLoop = nil
    lock.unlock()
  }

  func stop() {
    lock.lock()
    stopped = true
    let cfRL = runLoop
    thread = nil
    lock.unlock()
    if let cfRL {
      CFRunLoopStop(cfRL)
      CFRunLoopWakeUp(cfRL)
    }
  }

  func netServiceDidPublish(_ sender: NetService) {
    fputs("barista-agent serve: Bonjour published \(sender.name).\(sender.type)\(sender.domain) port \(sender.port)\n", stderr)
  }

  func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
    fputs("barista-agent serve: Bonjour publish failed: \(errorDict)\n", stderr)
  }
}

public final class BaristaHTTPServer {
  public private(set) var config: BaristaServerConfig
  public let hubEngine: BaristaHubEngine
  public let fsService: BaristaFSService
  public let afsService: BaristaAFSService
  public let localAIService: BaristaLocalAIService
  public let chatService: BaristaChatService
  public let infraService: BaristaInfraService
  public private(set) var boundPort: UInt16 = 0
  public private(set) var boundHosts: [String] = []

  private var listenSockets: [Int32] = []
  private var acceptThreads: [Thread] = []
  private var sseClients: Set<Int32> = []
  private let sseLock = NSLock()
  private let stateLock = NSLock()
  private var running = false
  private var heartbeatThread: Thread?
  private var bonjourPublisher: BonjourPublisher?
  private var shownStamp: Date?

  private let workerQueue = DispatchQueue(label: "dev.barista.http.worker", attributes: .concurrent)

  public init(
    config: BaristaServerConfig = .fromEnvironment(),
    hubEngine: BaristaHubEngine = BaristaHubEngine(),
    fsService: BaristaFSService = BaristaFSService(),
    afsService: BaristaAFSService? = nil,
    localAIService: BaristaLocalAIService = BaristaLocalAIService(),
    chatService: BaristaChatService? = nil,
    infraService: BaristaInfraService? = nil
  ) {
    self.config = config
    self.hubEngine = hubEngine
    self.fsService = fsService
    let afs = afsService ?? BaristaAFSService(dispatcher: hubEngine.dispatcher)
    self.afsService = afs
    self.localAIService = localAIService
    let chats = chatService ?? BaristaChatService(localAI: localAIService)
    self.chatService = chats
    let infra = infraService ?? BaristaInfraService(localAI: localAIService)
    self.infraService = infra

    self.hubEngine.dispatcher.onMutation = { [weak self] event, runID in
      self?.hubEngine.invalidateCache()
      self?.broadcastEvent(BaristaSSEEvent(event: event, runID: runID, path: nil, time: Self.isoNow()))
    }
    self.fsService.onMutation = { [weak self] event, path in
      self?.broadcastEvent(BaristaSSEEvent(event: event, runID: nil, path: path, time: Self.isoNow()))
    }
    self.afsService.onMutation = { [weak self] event, msgID in
      self?.broadcastEvent(BaristaSSEEvent(event: event, runID: msgID, path: nil, time: Self.isoNow()))
    }
    self.localAIService.onMutation = { [weak self] event, modelID in
      self?.hubEngine.invalidateCache()
      self?.broadcastEvent(BaristaSSEEvent(event: event, runID: modelID, path: nil, time: Self.isoNow()))
    }
    self.chatService.onMutation = { [weak self] event, threadID in
      self?.broadcastEvent(BaristaSSEEvent(event: event, runID: threadID, path: nil, time: Self.isoNow()))
    }
    self.infraService.onMutation = { [weak self] event, runID in
      self?.broadcastEvent(BaristaSSEEvent(event: event, runID: runID, path: nil, time: Self.isoNow()))
    }
  }

  deinit {
    stop()
  }

  public func start() throws {
    stateLock.lock()
    defer { stateLock.unlock() }
    guard !running else { return }

    var activePort = config.port
    var boundSockets: [Int32] = []
    var activeHosts: [String] = []

    do {
      for (index, host) in config.hosts.enumerated() {
        let targetPort = (index == 0) ? config.port : activePort
        if index == 0 || host == "127.0.0.1" {
          let fd = try createBoundSocket(host: host, port: targetPort)
          if index == 0 {
            activePort = try readSocketPort(fd: fd)
          }
          boundSockets.append(fd)
          activeHosts.append(host)
        } else {
          do {
            let fd = try createBoundSocket(host: host, port: activePort)
            boundSockets.append(fd)
            activeHosts.append(host)
          } catch {
            fputs("barista-agent serve: skipping bind on \(host): \(error.localizedDescription)\n", stderr)
          }
        }
      }
    } catch {
      for fd in boundSockets { Darwin.close(fd) }
      throw error
    }

    listenSockets = boundSockets
    boundPort = activePort
    boundHosts = activeHosts
    running = true
    writeURLFile()

    for fd in boundSockets {
      let thread = Thread { [weak self] in
        self?.acceptLoop(listenFD: fd)
      }
      thread.name = "barista-http-accept-\(fd)"
      thread.start()
      acceptThreads.append(thread)
    }

    let hb = Thread { [weak self] in
      self?.sseWatchAndHeartbeatLoop()
    }
    hb.name = "barista-sse-heartbeat"
    hb.start()
    heartbeatThread = hb

    let isEphemeralTestSingleHost = config.hosts.count <= 1
      && config.hosts.first == "127.0.0.1"
      && config.magicDNS == nil
      && config.lanIP == nil
      && config.tailscaleIP == nil
    if !config.hosts.isEmpty && config.port != 0 && activePort > 0 && !isEphemeralTestSingleHost {
      var txtDict: [String: Data] = [
        "port": Data(String(activePort).utf8),
      ]
      if let magic = config.magicDNS, !magic.isEmpty {
        txtDict["magic_dns"] = Data(magic.utf8)
      }
      let publisher = BonjourPublisher()
      publisher.start(name: BaristaTailscale.hostName(), port: Int32(activePort), txtDict: txtDict)
      bonjourPublisher = publisher
    }

    if config.port != 0 {
      DispatchQueue.global(qos: .utility).async { [weak self] in
        _ = self?.hubEngine.buildReport(limit: 25, forceRefresh: false)
      }
    }
  }

  public func stop() {
    stateLock.lock()
    guard running else {
      stateLock.unlock()
      return
    }
    running = false
    let fds = listenSockets
    listenSockets = []
    boundHosts = []
    acceptThreads = []
    heartbeatThread = nil
    let publisher = bonjourPublisher
    bonjourPublisher = nil
    stateLock.unlock()

    publisher?.stop()

    for fd in fds {
      Darwin.shutdown(fd, SHUT_RDWR)
      Darwin.close(fd)
    }

    sseLock.lock()
    let clients = sseClients
    sseClients.removeAll()
    sseLock.unlock()
    for client in clients {
      Darwin.shutdown(client, SHUT_RDWR)
      Darwin.close(client)
    }
  }

  public func primaryURLString() -> String {
    let host = config.magicDNS ?? config.tailscaleIP ?? config.hosts.first ?? "127.0.0.1"
    return "http://\(host):\(boundPort)"
  }

  public func pairURIString() -> String {
    let lan = config.lanIP ?? config.hosts.first(where: { BaristaPairing.isPrivateLANIPv4($0) })
    let primaryHost = lan ?? config.magicDNS ?? config.tailscaleIP ?? "127.0.0.1"
    let portValue = Int(boundPort != 0 ? boundPort : config.port)
    return BaristaPairing.makePairURI(
      host: primaryHost,
      lanHost: lan ?? "",
      tailscale: config.magicDNS ?? "",
      ip: config.tailscaleIP ?? "",
      port: portValue,
      token: config.token
    )
  }

  public func broadcastEvent(_ event: BaristaSSEEvent) {
    guard let data = try? JSONEncoder().encode(event),
          let jsonText = String(data: data, encoding: .utf8)
    else { return }
    let payload = Data("event: \(event.event)\ndata: \(jsonText)\n\n".utf8)
    sendToAllSSEClients(payload)
  }

  // MARK: - Socket Lifecycle

  private func createBoundSocket(host: String, port: UInt16) throws -> Int32 {
    let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else {
      throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }

    var reuse: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
    _ = fcntl(fd, F_SETFD, FD_CLOEXEC)

    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = port.bigEndian
    if inet_pton(AF_INET, host, &addr.sin_addr) != 1 {
      Darwin.close(fd)
      throw NSError(domain: NSPOSIXErrorDomain, code: Int(EINVAL), userInfo: [NSLocalizedDescriptionKey: "Invalid IPv4 bind host: \(host)"])
    }

    let bindResult = withUnsafePointer(to: &addr) { ptr -> Int32 in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
        Darwin.bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    guard bindResult == 0 else {
      let err = Int(errno)
      Darwin.close(fd)
      throw NSError(domain: NSPOSIXErrorDomain, code: err, userInfo: [NSLocalizedDescriptionKey: "bind(\(host):\(port)) failed: \(String(cString: strerror(Int32(err))))"])
    }

    guard Darwin.listen(fd, 64) == 0 else {
      let err = Int(errno)
      Darwin.close(fd)
      throw NSError(domain: NSPOSIXErrorDomain, code: err)
    }

    return fd
  }

  private func readSocketPort(fd: Int32) throws -> UInt16 {
    var addr = sockaddr_in()
    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
    let rc = withUnsafeMutablePointer(to: &addr) { ptr -> Int32 in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
        Darwin.getsockname(fd, sa, &len)
      }
    }
    guard rc == 0 else {
      throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
    return UInt16(bigEndian: addr.sin_port)
  }

  private func acceptLoop(listenFD: Int32) {
    while isRunning() {
      var clientAddr = sockaddr_storage()
      var addrLen = socklen_t(MemoryLayout<sockaddr_storage>.size)
      let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr -> Int32 in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
          Darwin.accept(listenFD, sa, &addrLen)
        }
      }
      if clientFD < 0 {
        if errno == EINTR { continue }
        break
      }
      var noSigPipe: Int32 = 1
      setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
      _ = fcntl(clientFD, F_SETFD, FD_CLOEXEC)

      workerQueue.async { [weak self] in
        self?.handleClient(fd: clientFD)
      }
    }
  }

  private func isRunning() -> Bool {
    stateLock.lock()
    defer { stateLock.unlock() }
    return running
  }

  private func handleClient(fd: Int32) {
    var keepOpenForSSE = false
    defer {
      if !keepOpenForSSE {
        Darwin.close(fd)
      }
    }

    guard let request = readRequest(fd: fd) else { return }

    if request.method == "GET" && request.path == "/health" {
      sendJSON(fd: fd, status: 200, object: ["ok": true])
      return
    }

    if request.method == "POST" && request.path == "/auth" {
      handleAuthFormPost(fd: fd, request: request)
      return
    }

    if request.method == "GET",
       let queryToken = request.queryValue("token"),
       timingSafeEqual(queryToken, config.token) {
      let cleanLocation = strippedTokenLocation(from: request)
      let cookie = "barista_hub=\(config.token); Path=/; HttpOnly; SameSite=Lax"
      sendResponse(
        fd: fd,
        status: 302,
        reason: "Found",
        headers: [
          "Location": cleanLocation,
          "Set-Cookie": cookie,
          "Cache-Control": "no-store",
        ],
        body: Data()
      )
      return
    }

    let authed = isAuthenticated(request)
    if request.path == "/" && !authed {
      sendHTML(fd: fd, status: 401, html: Self.loginHTML())
      return
    }

    if !authed {
      sendJSON(fd: fd, status: 401, object: ["ok": false, "error": "unauthorized"])
      return
    }

    if request.method != "GET" && request.method != "HEAD" && request.path.hasPrefix("/api/") {
      if !isOriginAllowed(request) {
        sendJSON(fd: fd, status: 403, object: ["ok": false, "error": "origin_forbidden"])
        return
      }
    }

    if request.method == "GET" && request.path == "/api/events" {
      keepOpenForSSE = upgradeToSSE(fd: fd)
      return
    }

    routeAuthenticated(fd: fd, request: request)
  }

  // MARK: - HTTP Parsing

  private func readRequest(fd: Int32) -> ParsedHTTPRequest? {
    var buffer = Data()
    var chunk = [UInt8](repeating: 0, count: 16384)
    let delimiter = Data("\r\n\r\n".utf8)
    let maxHeaderBytes = 65536

    var headerRange: Range<Data.Index>?
    while buffer.count < maxHeaderBytes {
      if let found = buffer.range(of: delimiter) {
        headerRange = found
        break
      }
      let n = Darwin.recv(fd, &chunk, chunk.count, 0)
      if n <= 0 { return nil }
      buffer.append(contentsOf: chunk[0..<n])
    }

    guard let headerRange else {
      sendJSON(fd: fd, status: 431, object: ["ok": false, "error": "headers_too_large"])
      return nil
    }

    let headerData = buffer[..<headerRange.lowerBound]
    let headerStr = String(decoding: headerData, as: UTF8.self)
    let lines = headerStr.components(separatedBy: "\r\n")
    guard let requestLine = lines.first else { return nil }
    let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
    guard parts.count >= 2 else { return nil }
    let method = String(parts[0]).uppercased()
    let rawTarget = String(parts[1])

    var headers: [String: String] = [:]
    for line in lines.dropFirst() {
      guard let colon = line.firstIndex(of: ":") else { continue }
      let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
      let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
      headers[key] = val
    }

    let contentLength = Int(headers["content-length"] ?? "") ?? 0
    if contentLength < 0 || contentLength > 32 * 1024 * 1024 {
      sendJSON(fd: fd, status: 413, object: ["ok": false, "error": "payload_too_large"])
      return nil
    }

    var body = Data(buffer[headerRange.upperBound...])
    while body.count < contentLength {
      let remaining = min(65536, contentLength - body.count)
      var bodyChunk = [UInt8](repeating: 0, count: remaining)
      let n = Darwin.recv(fd, &bodyChunk, remaining, 0)
      if n <= 0 { break }
      body.append(contentsOf: bodyChunk[0..<n])
    }
    if body.count > contentLength && contentLength >= 0 {
      body = body.prefix(contentLength)
    }

    let components = URLComponents(string: "http://barista.local\(rawTarget)")
    let path = components?.path ?? rawTarget.split(separator: "?", maxSplits: 1).first.map(String.init) ?? "/"
    let queryItems = components?.queryItems ?? []

    return ParsedHTTPRequest(
      method: method,
      rawTarget: rawTarget,
      path: path,
      queryItems: queryItems,
      headers: headers,
      body: body
    )
  }

  // MARK: - Auth & Origin

  private func isAuthenticated(_ request: ParsedHTTPRequest) -> Bool {
    if let auth = request.headers["authorization"], auth.lowercased().hasPrefix("bearer ") {
      let bearer = String(auth.dropFirst(7)).trimmingCharacters(in: .whitespaces)
      if timingSafeEqual(bearer, config.token) {
        return true
      }
    }
    if let cookieHeader = request.headers["cookie"] {
      for pair in cookieHeader.split(separator: ";") {
        let trimmed = pair.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("barista_hub=") {
          let val = String(trimmed.dropFirst("barista_hub=".count))
          if timingSafeEqual(val, config.token) {
            return true
          }
        }
      }
    }
    return false
  }

  private func handleAuthFormPost(fd: Int32, request: ParsedHTTPRequest) {
    let bodyStr = String(decoding: request.body, as: UTF8.self)
    var components = URLComponents()
    components.query = bodyStr
    let submitted = components.queryItems?.first { $0.name == "token" }?.value ?? ""
    if timingSafeEqual(submitted.trimmingCharacters(in: .whitespacesAndNewlines), config.token) {
      sendResponse(
        fd: fd,
        status: 302,
        reason: "Found",
        headers: [
          "Location": "/",
          "Set-Cookie": "barista_hub=\(config.token); Path=/; HttpOnly; SameSite=Lax",
          "Cache-Control": "no-store",
        ],
        body: Data()
      )
    } else {
      sendHTML(fd: fd, status: 401, html: Self.loginHTML(errorMessage: "Invalid token"))
    }
  }

  private func strippedTokenLocation(from request: ParsedHTTPRequest) -> String {
    guard var comps = URLComponents(string: "http://barista.local\(request.rawTarget)") else {
      return request.path.isEmpty ? "/" : request.path
    }
    let filtered = (comps.queryItems ?? []).filter { $0.name != "token" }
    comps.queryItems = filtered.isEmpty ? nil : filtered
    var out = comps.path.isEmpty ? "/" : comps.path
    if let q = comps.percentEncodedQuery, !q.isEmpty {
      out += "?\(q)"
    }
    return out
  }

  private func isOriginAllowed(_ request: ParsedHTTPRequest) -> Bool {
    guard let origin = request.headers["origin"], !origin.isEmpty else {
      return true
    }
    guard let originURL = URL(string: origin),
          let originHost = originURL.host?.lowercased()
    else { return false }

    if config.publicOriginHosts.contains(originHost) {
      return true
    }
    if let hostHeader = request.headers["host"]?.lowercased() {
      let hostOnly = hostHeader.split(separator: ":").first.map(String.init) ?? hostHeader
      if originHost == hostOnly {
        return true
      }
    }
    return false
  }

  private func timingSafeEqual(_ a: String, _ b: String) -> Bool {
    let aBytes = Array(a.utf8)
    let bBytes = Array(b.utf8)
    guard aBytes.count == bBytes.count, !aBytes.isEmpty else { return false }
    var diff: UInt8 = 0
    for idx in 0..<aBytes.count {
      diff |= aBytes[idx] ^ bBytes[idx]
    }
    return diff == 0
  }

  // MARK: - Router

  private func routeAuthenticated(fd: Int32, request: ParsedHTTPRequest) {
    do {
      switch (request.method, request.path) {
      case ("GET", "/"):
        sendHTML(fd: fd, status: 200, html: Self.appHTML())

      case ("GET", "/api/snapshot"), ("GET", "/api/hub"):
        let refresh = request.queryValue("refresh") == "1" || request.queryValue("force") == "1"
        let limit = Int(request.queryValue("limit") ?? "") ?? 25
        let report = hubEngine.buildReport(limit: limit, forceRefresh: refresh)
        let envelope = PocketSnapshotEnvelope(
          ok: true,
          hostname: BaristaTailscale.hostName(),
          magicDNS: config.magicDNS,
          tailscaleIP: config.tailscaleIP,
          port: Int(boundPort),
          report: report,
          shown: fsService.shownList(),
          projects: hubEngine.dispatcher.listProjects(),
          messages: afsService.listMessages(limit: 40)
        )
        try sendEncodable(fd: fd, status: 200, value: envelope)

      case ("GET", "/api/pair"), ("GET", "/api/pair/status"):
        let status = PairStatusResponse(
          ok: true,
          hostname: BaristaTailscale.hostName(),
          magicDNS: config.magicDNS ?? "",
          tailscaleIP: config.tailscaleIP ?? "",
          port: Int(boundPort)
        )
        try sendEncodable(fd: fd, status: 200, value: status)

      case ("GET", "/api/providers"):
        let providers = hubEngine.dispatcher.probeProviders()
        try sendEncodable(fd: fd, status: 200, value: ProvidersEnvelope(ok: true, providers: providers))

      case ("GET", "/api/projects"):
        let projects = hubEngine.dispatcher.listProjects()
        try sendEncodable(fd: fd, status: 200, value: ProjectsEnvelope(ok: true, projects: projects))

      case ("GET", "/api/runs"):
        let limit = Int(request.queryValue("limit") ?? "") ?? 40
        let statusFilter = request.queryValue("status")
        let runs = hubEngine.dispatcher.listRuns(limit: limit, statusFilter: statusFilter)
        try sendEncodable(fd: fd, status: 200, value: RunsEnvelope(ok: true, runs: runs))

      case ("GET", "/api/run/tail"):
        let runID = request.queryValue("run_id") ?? ""
        let lines = Int(request.queryValue("lines") ?? "") ?? 120
        try sendRunTail(fd: fd, runID: runID, lines: lines)

      case ("GET", _) where (request.path.hasPrefix("/api/run/") || request.path.hasPrefix("/api/runs/")) && request.path.hasSuffix("/tail"):
        let prefixLen = request.path.hasPrefix("/api/runs/") ? "/api/runs/".count : "/api/run/".count
        let runID = String(request.path.dropFirst(prefixLen).dropLast("/tail".count))
          .removingPercentEncoding ?? ""
        let lines = Int(request.queryValue("lines") ?? "") ?? 120
        try sendRunTail(fd: fd, runID: runID, lines: lines)

      case ("POST", "/api/dispatch"):
        let req = try JSONDecoder().decode(BaristaDispatchRequest.self, from: request.body)
        let run = try hubEngine.dispatcher.dispatch(req)
        try sendEncodable(fd: fd, status: 200, value: RunActionResponse(ok: true, run: run))

      case ("POST", "/api/reply"):
        let body = try decodeJSONDict(request.body)
        let runID = (body["run_id"] as? String) ?? ""
        let text = (body["message"] as? String) ?? (body["text"] as? String) ?? ""
        let run = try hubEngine.dispatcher.replyRun(runID: runID, text: text)
        try sendEncodable(fd: fd, status: 200, value: RunActionResponse(ok: true, run: run))

      case ("POST", _) where (request.path.hasPrefix("/api/run/") || request.path.hasPrefix("/api/runs/")) && request.path.hasSuffix("/reply"):
        let prefixLen = request.path.hasPrefix("/api/runs/") ? "/api/runs/".count : "/api/run/".count
        let runID = String(request.path.dropFirst(prefixLen).dropLast("/reply".count))
          .removingPercentEncoding ?? ""
        let body = try decodeJSONDict(request.body)
        let text = (body["message"] as? String) ?? (body["text"] as? String) ?? ""
        let run = try hubEngine.dispatcher.replyRun(runID: runID, text: text)
        try sendEncodable(fd: fd, status: 200, value: RunActionResponse(ok: true, run: run))

      case ("POST", "/api/stop"):
        let body = try decodeJSONDict(request.body)
        let runID = (body["run_id"] as? String) ?? ""
        let run = try hubEngine.dispatcher.stopRun(runID: runID)
        try sendEncodable(fd: fd, status: 200, value: RunActionResponse(ok: true, run: run))

      case ("POST", _) where (request.path.hasPrefix("/api/run/") || request.path.hasPrefix("/api/runs/")) && request.path.hasSuffix("/stop"):
        let prefixLen = request.path.hasPrefix("/api/runs/") ? "/api/runs/".count : "/api/run/".count
        let runID = String(request.path.dropFirst(prefixLen).dropLast("/stop".count))
          .removingPercentEncoding ?? ""
        let run = try hubEngine.dispatcher.stopRun(runID: runID)
        try sendEncodable(fd: fd, status: 200, value: RunActionResponse(ok: true, run: run))

      case ("POST", "/api/handoff"):
        let body = try decodeJSONDict(request.body)
        let runID = (body["run_id"] as? String) ?? ""
        let provider = (body["to"] as? String) ?? (body["provider"] as? String)
        let title = (body["note"] as? String) ?? (body["title"] as? String)
        let run = try hubEngine.dispatcher.handoffRun(runID: runID, targetProvider: provider, title: title)
        try sendEncodable(fd: fd, status: 200, value: RunActionResponse(ok: true, run: run))

      case ("POST", _) where (request.path.hasPrefix("/api/run/") || request.path.hasPrefix("/api/runs/")) && request.path.hasSuffix("/handoff"):
        let prefixLen = request.path.hasPrefix("/api/runs/") ? "/api/runs/".count : "/api/run/".count
        let runID = String(request.path.dropFirst(prefixLen).dropLast("/handoff".count))
          .removingPercentEncoding ?? ""
        let body = try decodeJSONDict(request.body)
        let provider = (body["to"] as? String) ?? (body["provider"] as? String)
        let title = (body["note"] as? String) ?? (body["title"] as? String)
        let run = try hubEngine.dispatcher.handoffRun(runID: runID, targetProvider: provider, title: title)
        try sendEncodable(fd: fd, status: 200, value: RunActionResponse(ok: true, run: run))

      case ("POST", "/api/approve"):
        let body = try decodeJSONDict(request.body)
        let requestID = (body["request_id"] as? String) ?? ""
        let decision = (body["decision"] as? String) ?? ""
        let note = (body["because"] as? String) ?? (body["note"] as? String)
        let result = try hubEngine.dispatcher.decideApproval(requestID: requestID, decision: decision, note: note)
        sendJSON(fd: fd, status: 200, object: ["ok": true, "result": result])

      case ("POST", _) where request.path.hasPrefix("/api/approval/"):
        let requestID = String(request.path.dropFirst("/api/approval/".count)).removingPercentEncoding ?? ""
        let body = try decodeJSONDict(request.body)
        let decision = (body["decision"] as? String) ?? ""
        let note = (body["because"] as? String) ?? (body["note"] as? String)
        let result = try hubEngine.dispatcher.decideApproval(requestID: requestID, decision: decision, note: note)
        sendJSON(fd: fd, status: 200, object: ["ok": true, "result": result])

      case ("POST", "/api/shown/dismiss"):
        let body = try decodeJSONDict(request.body)
        let id = (body["id"] as? String) ?? ""
        fsService.dismissShown(id: id)
        sendJSON(fd: fd, status: 200, object: ["ok": true])

      case ("POST", "/api/show"), ("POST", "/api/fs/show"):
        let body = try decodeJSONDict(request.body)
        let path = (body["path"] as? String) ?? ""
        let note = body["note"] as? String
        let from = body["from"] as? String
        let openViewer = (body["open"] as? Bool) ?? false
        let item = try fsService.showOnMac(path: path, note: note, from: from, openViewer: openViewer)
        try sendEncodable(fd: fd, status: 200, value: ShownItemEnvelope(ok: true, item: item))

      case ("GET", "/api/file"), ("GET", "/api/fs/download"):
        let rawPath = request.queryValue("path") ?? ""
        let download = request.queryValue("download") == "1" || request.path == "/api/fs/download"
        try serveConfinedFile(fd: fd, request: request, rawPath: rawPath, download: download)

      case ("GET", "/api/fs/roots"):
        let roots = fsService.roots()
        try sendEncodable(fd: fd, status: 200, value: FSRootsResponse(ok: true, roots: roots))

      case ("GET", "/api/fs/list"):
        let listResp = try fsService.list(
          path: request.queryValue("path"),
          hidden: request.queryValue("hidden") == "1",
          sort: request.queryValue("sort") ?? "name",
          kind: request.queryValue("kind") ?? "all"
        )
        try sendEncodable(fd: fd, status: 200, value: listResp)

      case ("GET", "/api/fs/search"):
        let q = request.queryValue("q") ?? ""
        let root = request.queryValue("root")
        let limit = Int(request.queryValue("limit") ?? "") ?? 80
        let searchResp = try fsService.search(query: q, rootPath: root, limit: limit)
        try sendEncodable(fd: fd, status: 200, value: searchResp)

      case ("POST", "/api/fs/upload"):
        try handleUpload(fd: fd, request: request)

      case ("POST", "/api/fs/mkdir"):
        let body = try decodeJSONDict(request.body)
        let parentPath = (body["parent"] as? String) ?? (body["path"] as? String) ?? ""
        let name = (body["name"] as? String) ?? ""
        let entry = try fsService.mkdir(parentPath: parentPath, name: name)
        try sendEncodable(fd: fd, status: 200, value: FSEntryEnvelope(ok: true, entry: entry))

      case ("POST", "/api/fs/rename"):
        let body = try decodeJSONDict(request.body)
        let path = (body["path"] as? String) ?? ""
        let name = (body["new_name"] as? String) ?? (body["name"] as? String) ?? ""
        let entry = try fsService.rename(path: path, newName: name)
        try sendEncodable(fd: fd, status: 200, value: FSEntryEnvelope(ok: true, entry: entry))

      case ("POST", "/api/fs/trash"):
        let body = try decodeJSONDict(request.body)
        let path = (body["path"] as? String) ?? ""
        try fsService.trash(path: path)
        sendJSON(fd: fd, status: 200, object: ["ok": true])

      case ("GET", "/api/afs/messages"):
        let project = request.queryValue("project") ?? ""
        let limit = Int(request.queryValue("limit") ?? "") ?? 60
        let msgs = afsService.listMessages(project: project, limit: limit)
        let targets = afsService.targets(from: msgs)
        try sendEncodable(fd: fd, status: 200, value: AFSMessagesResponse(ok: true, messages: msgs, targets: targets))

      case ("POST", "/api/afs/messages"):
        let body = try decodeJSONDict(request.body)
        let from = (body["from"] as? String) ?? "scawful"
        let to = (body["to"] as? String) ?? "all"
        let text = (body["text"] as? String) ?? (body["message"] as? String) ?? ""
        let msgType = (body["msg_type"] as? String) ?? (body["type"] as? String) ?? "ask"
        let topic = (body["topic"] as? String) ?? ""
        let project = (body["project"] as? String) ?? ""
        let ring = (body["ring"] as? Bool) ?? false
        let replyTo = (body["reply_to"] as? String) ?? ""
        let res = try afsService.sendMessage(
          from: from,
          to: to,
          text: text,
          msgType: msgType,
          topic: topic,
          project: project,
          ring: ring,
          replyTo: replyTo
        )
        try sendEncodable(
          fd: fd,
          status: 200,
          value: AFSSendResponse(ok: true, message: res.message, detail: res.detail, deliverySummary: res.deliverySummary)
        )

      case ("POST", "/api/afs/ack"):
        let body = try decodeJSONDict(request.body)
        let id = (body["id"] as? String) ?? ""
        let by = (body["by"] as? String) ?? "scawful"
        let status = (body["status"] as? String) ?? "done"
        let project = (body["project"] as? String) ?? ""
        try afsService.ackMessage(id: id, by: by, status: status, project: project)
        sendJSON(fd: fd, status: 200, object: ["ok": true])

      case ("GET", "/api/afs/explorer"):
        let scope = request.queryValue("scope") ?? "all"
        let query = request.queryValue("q") ?? ""
        let limit = Int(request.queryValue("limit") ?? "") ?? 80
        let explorer = afsService.explorerSnapshot(scope: scope, query: query, limit: limit)
        try sendEncodable(fd: fd, status: 200, value: explorer)

      case ("POST", "/api/afs/knowledge/promote"):
        let body = try decodeJSONDict(request.body)
        let sourcePath = (body["source_path"] as? String) ?? (body["path"] as? String) ?? ""
        let title = body["title"] as? String
        let targetRoot = (body["target_context_root"] as? String) ?? (body["context_root"] as? String)
        let doc = try afsService.promoteToKnowledge(
          sourcePath: sourcePath,
          title: title,
          targetContextRoot: targetRoot
        )
        try sendEncodable(fd: fd, status: 200, value: AFSPromoteEnvelope(ok: true, document: doc))

      case ("POST", "/api/steer"):
        let resp = try handleSteerRequest(bodyData: request.body)
        try sendEncodable(fd: fd, status: 200, value: resp)

      case ("GET", "/api/session/tail"):
        let path = request.queryValue("path") ?? ""
        let app = request.queryValue("app") ?? ""
        let lines = Int(request.queryValue("lines") ?? "") ?? 80
        let tail = try afsService.readSessionTranscript(path: path, app: app, lines: lines)
        try sendEncodable(fd: fd, status: 200, value: tail)

      case ("GET", "/api/local/models"):
        let resp = localAIService.listModels()
        try sendEncodable(fd: fd, status: 200, value: resp)

      case ("POST", "/api/local/models/load"):
        let body = try decodeJSONDict(request.body)
        let model = (body["model"] as? String) ?? ""
        let backend = (body["backend"] as? String) ?? "lmstudio"
        let ctx = (body["context_length"] as? NSNumber)?.intValue
        let gpu = (body["gpu"] as? String) ?? "max"
        let resp = try localAIService.loadModel(model: model, backend: backend, contextLength: ctx, gpu: gpu)
        try sendEncodable(fd: fd, status: 200, value: resp)

      case ("POST", "/api/local/models/unload"):
        let body = try decodeJSONDict(request.body)
        let identifier = (body["identifier"] as? String) ?? (body["model"] as? String) ?? ""
        let all = (body["all"] as? Bool) ?? false
        let backend = (body["backend"] as? String) ?? "lmstudio"
        let resp = try localAIService.unloadModel(identifier: identifier, all: all, backend: backend)
        try sendEncodable(fd: fd, status: 200, value: resp)

      case ("GET", "/api/chats"):
        let threads = chatService.listThreads()
        try sendEncodable(fd: fd, status: 200, value: ChatThreadsResponse(ok: true, threads: threads))

      case ("POST", "/api/chats"):
        let body = try decodeJSONDict(request.body)
        let provider = (body["provider"] as? String) ?? "local"
        let model = (body["model"] as? String) ?? ""
        let title = (body["title"] as? String) ?? ""
        let cwd = (body["cwd"] as? String) ?? ""
        let sys = (body["system_prompt"] as? String) ?? ""
        let initial = (body["initial_message"] as? String) ?? ""
        let created = try chatService.createThread(
          provider: provider,
          model: model,
          title: title,
          cwd: cwd,
          systemPrompt: sys,
          initialMessage: initial
        )
        try sendEncodable(fd: fd, status: 200, value: ChatThreadResponse(ok: true, thread: created, detail: "Created \(created.provider) chat"))

      case ("GET", _) where request.path.hasPrefix("/api/chats/") && !request.path.dropFirst("/api/chats/".count).contains("/"):
        let id = String(request.path.dropFirst("/api/chats/".count)).removingPercentEncoding ?? ""
        let thread = try chatService.getThread(id: id)
        try sendEncodable(fd: fd, status: 200, value: ChatThreadResponse(ok: true, thread: thread))

      case ("DELETE", _) where request.path.hasPrefix("/api/chats/") && !request.path.dropFirst("/api/chats/".count).contains("/"):
        let id = String(request.path.dropFirst("/api/chats/".count)).removingPercentEncoding ?? ""
        try chatService.deleteThread(id: id)
        sendJSON(fd: fd, status: 200, object: ["ok": true])

      case ("POST", _) where request.path.hasPrefix("/api/chats/") && request.path.hasSuffix("/send"):
        let id = String(request.path.dropFirst("/api/chats/".count).dropLast("/send".count)).removingPercentEncoding ?? ""
        let body = try decodeJSONDict(request.body)
        let text = (body["text"] as? String) ?? (body["message"] as? String) ?? ""
        let model = (body["model"] as? String) ?? ""
        let replyTo = (body["reply_to"] as? String) ?? ""
        let attachedFile = (body["attached_file"] as? String) ?? ""
        let updated = try chatService.sendMessage(threadID: id, text: text, modelOverride: model, replyTo: replyTo, attachedFile: attachedFile)
        try sendEncodable(fd: fd, status: 200, value: ChatThreadResponse(ok: true, thread: updated))

      case ("POST", _) where request.path.hasPrefix("/api/chats/") && request.path.hasSuffix("/cancel"):
        let id = String(request.path.dropFirst("/api/chats/".count).dropLast("/cancel".count)).removingPercentEncoding ?? ""
        let updated = try chatService.cancelTurn(threadID: id)
        try sendEncodable(fd: fd, status: 200, value: ChatThreadResponse(ok: true, thread: updated))

      case ("GET", "/api/infra"):
        let force = request.queryValue("force") == "1" || request.queryValue("refresh") == "1"
        let snap = infraService.snapshot(force: force)
        try sendEncodable(fd: fd, status: 200, value: snap)

      case ("GET", "/api/trainings"):
        let force = request.queryValue("force") == "1" || request.queryValue("refresh") == "1"
        let runs = infraService.listTrainings(force: force)
        try sendEncodable(fd: fd, status: 200, value: TrainingRunsResponse(ok: true, trainings: runs))

      case ("GET", _) where request.path.hasPrefix("/api/trainings/") && request.path.hasSuffix("/log"):
        let id = String(request.path.dropFirst("/api/trainings/".count).dropLast("/log".count)).removingPercentEncoding ?? ""
        let lines = Int(request.queryValue("lines") ?? "") ?? 120
        let logResp = try infraService.tailLog(runID: id, lines: lines)
        try sendEncodable(fd: fd, status: 200, value: logResp)

      default:
        sendJSON(fd: fd, status: 404, object: ["ok": false, "error": "not_found"])
      }
    } catch let err as BaristaInfraError {
      let status: Int
      switch err {
      case .notFound: status = 404
      case .invalidRequest: status = 400
      }
      sendJSON(fd: fd, status: status, object: ["ok": false, "error": err.localizedDescription])
    } catch let err as BaristaLocalAIError {
      let status: Int
      switch err {
      case .invalidRequest: status = 400
      case .unavailable, .commandFailed: status = 502
      }
      sendJSON(fd: fd, status: status, object: ["ok": false, "error": err.localizedDescription])
    } catch let err as BaristaChatError {
      let status: Int
      switch err {
      case .notFound: status = 404
      case .conflict: status = 409
      case .invalidRequest: status = 400
      case .commandFailed: status = 502
      }
      sendJSON(fd: fd, status: status, object: ["ok": false, "error": err.localizedDescription])
    } catch let err as BaristaAFSError {
      let status: Int
      switch err {
      case .forbidden: status = 403
      case .notFound: status = 404
      case .invalidRequest, .commandFailed: status = 400
      }
      sendJSON(fd: fd, status: status, object: ["ok": false, "error": err.localizedDescription])
    } catch let err as BaristaFSError {
      let status: Int
      switch err {
      case .forbidden: status = 403
      case .notFound: status = 404
      case .invalidInput, .conflict: status = 400
      }
      sendJSON(fd: fd, status: status, object: ["ok": false, "error": err.localizedDescription])
    } catch let err as BaristaDispatchError {
      let status: Int
      switch err {
      case .runNotFound: status = 404
      default: status = 400
      }
      sendJSON(fd: fd, status: status, object: ["ok": false, "error": err.localizedDescription])
    } catch {
      sendJSON(fd: fd, status: 400, object: ["ok": false, "error": error.localizedDescription])
    }
  }

  private func handleSteerRequest(bodyData: Data) throws -> SteerResponse {
    let body = try decodeJSONDict(bodyData)
    let rawMessage = (body["message"] as? String) ?? (body["text"] as? String) ?? ""
    let message = rawMessage.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !message.isEmpty else {
      throw BaristaAFSError.invalidRequest("message cannot be empty")
    }
    let mode = ((body["mode"] as? String) ?? "auto").lowercased()
    let target = ((body["target"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let app = ((body["app"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let sessionID = ((body["session_id"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let runID = ((body["run_id"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let project = ((body["project"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let ringExplicit = body["ring"] as? Bool

    if !runID.isEmpty,
       mode != "afs",
       let existing = hubEngine.dispatcher.loadRun(runID: runID),
       existing.alive && !existing.tmux.isEmpty {
      let updated = try hubEngine.dispatcher.replyRun(runID: runID, text: message)
      return SteerResponse(ok: true, mode: "reply", detail: "Sent reply to tmux session \(updated.tmux)", run: updated)
    }

    if mode == "dispatch" {
      let provider = target.isEmpty || target == "all" ? (app.isEmpty ? "auto" : app) : target
      let run = try hubEngine.dispatcher.dispatch(BaristaDispatchRequest(
        provider: provider,
        prompt: message,
        cwd: project.isEmpty ? nil : project,
        mode: "interactive"
      ))
      return SteerResponse(ok: true, mode: "dispatch", detail: "Launched \(run.provider) run \(run.runID)", run: run)
    }

    let effApp = app.isEmpty ? target.lowercased() : app.lowercased()
    if mode == "direct" && (effApp == "agy" || effApp == "antigravity" || effApp == "agy-sdk") && !sessionID.isEmpty {
      let run = try hubEngine.dispatcher.steerAntigravity(
        conversationID: sessionID,
        message: message,
        cwd: project.isEmpty ? nil : project
      )
      return SteerResponse(ok: true, mode: "direct", detail: "Steered agy via run \(run.runID)", run: run)
    }

    let recipient = !target.isEmpty ? target : (!app.isEmpty ? app : "all")
    let lowerRec = recipient.lowercased()
    let shouldRing = ringExplicit ?? (lowerRec == "codex" || lowerRec == "all")
    let topic = project.isEmpty ? "" : URL(fileURLWithPath: project).lastPathComponent
    let sent = try afsService.sendMessage(
      from: "scawful",
      to: recipient,
      text: message,
      msgType: "ask",
      topic: topic,
      project: project,
      ring: shouldRing,
      replyTo: ""
    )
    return SteerResponse(ok: true, mode: "afs", detail: sent.deliverySummary, message: sent.message)
  }

  private func sendRunTail(fd: Int32, runID: String, lines: Int) throws {
    guard let tail = hubEngine.dispatcher.tailRun(runID: runID, lines: lines) else {
      sendJSON(fd: fd, status: 404, object: ["ok": false, "error": "run_not_found"])
      return
    }
    try sendEncodable(
      fd: fd,
      status: 200,
      value: RunTailResponse(ok: true, runID: tail.run.runID, status: tail.run.status, source: "log", output: tail.log)
    )
  }

  private func handleUpload(fd: Int32, request: ParsedHTTPRequest) throws {
    let dirPath = request.queryValue("dir") ?? request.queryValue("path") ?? ""
    let overwrite = request.queryValue("overwrite") == "1"
    let headerName = request.headers["x-filename"]?.removingPercentEncoding
    let queryName = request.queryValue("name") ?? request.queryValue("filename") ?? headerName
    if let filename = queryName, !filename.isEmpty {
      let resp = try fsService.saveUpload(directoryPath: dirPath, filename: filename, data: request.body, overwrite: overwrite)
      try sendEncodable(fd: fd, status: 200, value: resp)
      return
    }
    let dict = try decodeJSONDict(request.body)
    let jsonDir = (dict["dir"] as? String) ?? (dict["path"] as? String) ?? dirPath
    let filename = (dict["name"] as? String) ?? (dict["filename"] as? String) ?? "upload.bin"
    let b64 = (dict["base64"] as? String) ?? ""
    guard let rawData = Data(base64Encoded: b64) else {
      throw BaristaFSError.invalidInput("Missing filename query or valid base64 payload")
    }
    let resp = try fsService.saveUpload(directoryPath: jsonDir, filename: filename, data: rawData, overwrite: overwrite)
    try sendEncodable(fd: fd, status: 200, value: resp)
  }

  private func serveConfinedFile(fd: Int32, request: ParsedHTTPRequest, rawPath: String, download: Bool) throws {
    let fileURL = try fsService.resolveConfinedPath(rawPath, requireWritable: false)
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &isDir), !isDir.boolValue else {
      throw BaristaFSError.notFound("File not found")
    }
    let data = try Data(contentsOf: fileURL)
    let mime = BaristaFSService.mimeType(for: fileURL)
    var headers: [String: String] = [
      "Content-Type": mime,
      "Accept-Ranges": "bytes",
      "Cache-Control": "no-store",
    ]
    if download {
      headers["Content-Disposition"] = "attachment; filename=\"\(fileURL.lastPathComponent)\""
    }

    if let rangeHeader = request.headers["range"], rangeHeader.hasPrefix("bytes="), !data.isEmpty {
      let spec = String(rangeHeader.dropFirst(6))
      let bounds = spec.split(separator: "-", omittingEmptySubsequences: false)
      if bounds.count == 2 {
        let start = Int(bounds[0]) ?? 0
        let rawEnd = bounds[1].isEmpty ? (data.count - 1) : (Int(bounds[1]) ?? (data.count - 1))
        let clampedStart = max(0, min(start, data.count - 1))
        let clampedEnd = max(clampedStart, min(rawEnd, data.count - 1))
        let slice = data[clampedStart...clampedEnd]
        headers["Content-Range"] = "bytes \(clampedStart)-\(clampedEnd)/\(data.count)"
        sendResponse(fd: fd, status: 206, reason: "Partial Content", headers: headers, body: Data(slice))
        return
      }
    }

    sendResponse(fd: fd, status: 200, reason: "OK", headers: headers, body: data)
  }

  // MARK: - SSE Streamer

  private func upgradeToSSE(fd: Int32) -> Bool {
    let head = "HTTP/1.1 200 OK\r\n"
      + "Content-Type: text/event-stream; charset=utf-8\r\n"
      + "Cache-Control: no-cache, no-store\r\n"
      + "Connection: keep-alive\r\n"
      + "X-Accel-Buffering: no\r\n\r\n"
    guard writeAll(fd: fd, data: Data(head.utf8)) else {
      return false
    }

    let helloEvent = BaristaSSEEvent(event: "connected", runID: nil, path: nil, time: Self.isoNow())
    if let jsonData = try? JSONEncoder().encode(helloEvent),
       let jsonStr = String(data: jsonData, encoding: .utf8) {
      let hello = "event: connected\ndata: \(jsonStr)\n\n"
      if !writeAll(fd: fd, data: Data(hello.utf8)) {
        return false
      }
    }

    sseLock.lock()
    sseClients.insert(fd)
    sseLock.unlock()
    return true
  }

  private func sendToAllSSEClients(_ data: Data) {
    sseLock.lock()
    let clients = Array(sseClients)
    sseLock.unlock()
    guard !clients.isEmpty else { return }

    var dead: [Int32] = []
    for fd in clients {
      if !writeAll(fd: fd, data: data) {
        dead.append(fd)
      }
    }
    if !dead.isEmpty {
      sseLock.lock()
      for fd in dead {
        sseClients.remove(fd)
        Darwin.close(fd)
      }
      sseLock.unlock()
    }
  }

  private func sseWatchAndHeartbeatLoop() {
    var tick = 0
    while isRunning() {
      Thread.sleep(forTimeInterval: 1.0)
      tick += 1

      sseLock.lock()
      let hasClients = !sseClients.isEmpty
      sseLock.unlock()
      guard hasClients else { continue }

      if let attrs = try? FileManager.default.attributesOfItem(atPath: fsService.config.shownFile.path),
         let mod = attrs[.modificationDate] as? Date {
        if let prev = shownStamp, prev != mod {
          shownStamp = mod
          broadcastEvent(BaristaSSEEvent(event: "shown_updated", runID: nil, path: fsService.config.shownFile.path, time: Self.isoNow()))
        } else if shownStamp == nil {
          shownStamp = mod
        }
      }

      if tick % 15 == 0 {
        sendToAllSSEClients(Data(": ping\n\n".utf8))
      }
    }
  }

  // MARK: - Low-level Responses

  private func decodeJSONDict(_ data: Data) throws -> [String: Any] {
    guard !data.isEmpty else { return [:] }
    let obj = try JSONSerialization.jsonObject(with: data)
    guard let dict = obj as? [String: Any] else {
      throw BaristaFSError.invalidInput("Expected JSON object")
    }
    return dict
  }

  private func sendEncodable<T: Encodable>(fd: Int32, status: Int, value: T) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = try encoder.encode(value)
    sendResponse(
      fd: fd,
      status: status,
      reason: reasonPhrase(for: status),
      headers: [
        "Content-Type": "application/json; charset=utf-8",
        "Cache-Control": "no-store",
      ],
      body: data
    )
  }

  private func sendJSON(fd: Int32, status: Int, object: [String: Any]) {
    let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{\"ok\":false}".utf8)
    sendResponse(
      fd: fd,
      status: status,
      reason: reasonPhrase(for: status),
      headers: [
        "Content-Type": "application/json; charset=utf-8",
        "Cache-Control": "no-store",
      ],
      body: data
    )
  }

  private func sendHTML(fd: Int32, status: Int, html: String) {
    sendResponse(
      fd: fd,
      status: status,
      reason: reasonPhrase(for: status),
      headers: [
        "Content-Type": "text/html; charset=utf-8",
        "Cache-Control": "no-store",
      ],
      body: Data(html.utf8)
    )
  }

  private func sendResponse(fd: Int32, status: Int, reason: String, headers: [String: String], body: Data) {
    var head = "HTTP/1.1 \(status) \(reason)\r\n"
    var allHeaders = headers
    allHeaders["Content-Length"] = "\(body.count)"
    allHeaders["Connection"] = "close"
    for (k, v) in allHeaders {
      head += "\(k): \(v)\r\n"
    }
    head += "\r\n"
    var packet = Data(head.utf8)
    packet.append(body)
    _ = writeAll(fd: fd, data: packet)
  }

  @discardableResult
  private func writeAll(fd: Int32, data: Data) -> Bool {
    data.withUnsafeBytes { raw -> Bool in
      guard let base = raw.baseAddress else { return true }
      var sent = 0
      while sent < raw.count {
        let written = Darwin.send(fd, base.advanced(by: sent), raw.count - sent, 0)
        if written <= 0 {
          if errno == EINTR { continue }
          return false
        }
        sent += written
      }
      return true
    }
  }

  private func writeURLFile() {
    let urlString = primaryURLString()
    try? FileManager.default.createDirectory(at: config.urlFile.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? (urlString + "\n").write(to: config.urlFile, atomically: true, encoding: .utf8)
  }

  private func reasonPhrase(for status: Int) -> String {
    switch status {
    case 200: return "OK"
    case 206: return "Partial Content"
    case 302: return "Found"
    case 400: return "Bad Request"
    case 401: return "Unauthorized"
    case 403: return "Forbidden"
    case 404: return "Not Found"
    case 413: return "Payload Too Large"
    case 431: return "Request Header Fields Too Large"
    default: return "Error"
    }
  }

  private static func isoNow() -> String {
    isoFormatter.string(from: Date())
  }

  private static let isoFormatter: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    return f
  }()

  // MARK: - Embedded Web UI

  private static func loginHTML(errorMessage: String? = nil) -> String {
    let errBlock = errorMessage.map { "<p style='color:#ed8796'>\($0)</p>" } ?? ""
    return """
    <!doctype html>
    <html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
    <title>Barista Pocket Hub</title>
    <style>
      body{background:#181926;color:#cad3f5;font-family:-apple-system,BlinkMacSystemFont,sans-serif;display:flex;align-items:center;justify-content:center;min-height:100vh;margin:0}
      .card{background:#24273a;border:1px solid #363a4f;border-radius:14px;padding:24px;width:min(360px,90vw)}
      input,button{width:100%;box-sizing:border-box;padding:10px 12px;border-radius:8px;border:1px solid #494d64;font-size:15px}
      input{background:#1e2030;color:#cad3f5;margin:12px 0}
      button{background:#8aadf4;color:#181926;font-weight:600;border:none;cursor:pointer}
    </style></head>
    <body><form class="card" method="POST" action="/auth">
      <h2>Barista Pocket Hub</h2>
      <p>Enter pairing token from your Mac:</p>
      \(errBlock)
      <input name="token" type="password" placeholder="Pairing token" autocomplete="current-password" required>
      <button type="submit">Unlock</button>
    </form></body></html>
    """
  }

  private static func appHTML() -> String {
    """
    <!doctype html>
    <html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
    <title>Barista Pocket Hub</title>
    <style>
      :root{color-scheme:dark;--bg:#181926;--card:#24273a;--muted:#a5adcb;--text:#cad3f5;--accent:#8aadf4;--ok:#a6da95;--warn:#eed49f;--err:#ed8796}
      body{background:var(--bg);color:var(--text);font-family:-apple-system,BlinkMacSystemFont,sans-serif;margin:0;padding:16px}
      header{display:flex;justify-content:space-between;align-items:center;margin-bottom:16px}
      .grid{display:grid;gap:12px;grid-template-columns:repeat(auto-fit,minmax(300px,1fr))}
      .card{background:var(--card);border:1px solid #363a4f;border-radius:12px;padding:14px}
      .pill{display:inline-block;padding:2px 8px;border-radius:999px;font-size:12px;background:#363a4f}
      .row{display:flex;justify-content:space-between;gap:8px;padding:8px 0;border-bottom:1px solid #363a4f}
      .row:last-child{border-bottom:none}
      textarea,select,input{width:100%;box-sizing:border-box;background:#1e2030;color:var(--text);border:1px solid #494d64;border-radius:8px;padding:8px;margin:6px 0}
      button{background:var(--accent);color:#181926;border:none;border-radius:8px;padding:8px 12px;font-weight:600;cursor:pointer}
    </style></head>
    <body>
      <header>
        <div><strong>Barista Pocket Hub</strong> <span id="host" class="pill">connecting...</span></div>
        <button onclick="refresh()">Refresh</button>
      </header>
      <div class="grid">
        <div class="card">
          <h3>Dispatch Task</h3>
          <select id="provider"></select>
          <select id="cwd"></select>
          <textarea id="prompt" rows="3" placeholder="What should your Mac agent do?"></textarea>
          <button onclick="dispatchRun()">Launch Run</button>
        </div>
        <div class="card">
          <h3>Agents</h3>
          <div id="agents"></div>
        </div>
        <div class="card">
          <h3>Managed Runs</h3>
          <div id="runs"></div>
        </div>
        <div class="card">
          <h3>Approvals & Handoffs</h3>
          <div id="approvals"></div>
        </div>
      </div>
      <div class="card" style="margin-top:12px">
        <h3>Mac Files</h3>
        <div id="files"></div>
      </div>
      <script>
        async function api(url, opts){ const r = await fetch(url, opts); return r.json(); }
        async function refresh(){
          const snap = await api('/api/snapshot');
          document.getElementById('host').textContent = (snap.hostname||'Mac') + ' · live';
          const prov = document.getElementById('provider');
          prov.innerHTML = (snap.report.providers||[]).map(p=>`<option value="${p.id}">${p.label||p.id}${p.available?'':' (offline)'}</option>`).join('');
          const cwd = document.getElementById('cwd');
          cwd.innerHTML = (snap.projects||[]).map(p=>`<option value="${p.path}">${p.name}</option>`).join('');
          document.getElementById('agents').innerHTML = (snap.report.agents||[]).map(a=>`<div class="row"><span>${a.app}: ${a.title||a.name}</span><span class="pill">${a.status}</span></div>`).join('') || 'No active agents';
          document.getElementById('runs').innerHTML = (snap.report.runs||[]).map(r=>`<div class="row"><span>${r.provider}: ${r.title}</span><span class="pill">${r.status}</span></div>`).join('') || 'No managed runs';
          document.getElementById('approvals').innerHTML = (snap.report.review||[]).map(v=>`<div class="row"><span>${v.title}</span><span class="pill">${v.reason||'pending'}</span></div>`).join('') || 'No pending approvals';
          const fs = await api('/api/fs/list');
          document.getElementById('files').innerHTML = (fs.entries||[]).slice(0,25).map(e=>`<div class="row"><span>${e.is_dir?'[dir] ':''}${e.name}</span><span class="pill">${e.kind}</span></div>`).join('');
        }
        async function dispatchRun(){
          const payload = { provider: document.getElementById('provider').value, cwd: document.getElementById('cwd').value, prompt: document.getElementById('prompt').value };
          await api('/api/dispatch', { method:'POST', headers:{'Content-Type':'application/json'}, body: JSON.stringify(payload) });
          document.getElementById('prompt').value = '';
          refresh();
        }
        refresh();
        const es = new EventSource('/api/events');
        es.onmessage = () => refresh();
        es.addEventListener('run_started', refresh);
        es.addEventListener('run_finished', refresh);
        es.addEventListener('shown_updated', refresh);
        es.addEventListener('fs_changed', refresh);
      </script>
    </body></html>
    """
  }
}

private struct ProvidersEnvelope: Encodable {
  var ok: Bool
  var providers: [ProviderEntry]
}

private struct ProjectsEnvelope: Encodable {
  var ok: Bool
  var projects: [HubProjectEntry]
}

private struct RunsEnvelope: Encodable {
  var ok: Bool
  var runs: [ManagedRunEntry]
}

private struct ShownItemEnvelope: Encodable {
  var ok: Bool
  var item: ShownEntry
}

private struct FSEntryEnvelope: Encodable {
  var ok: Bool
  var entry: FSEntry
}

private struct AFSPromoteEnvelope: Encodable {
  var ok: Bool
  var document: AFSDocumentEntry
}
