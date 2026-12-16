import BaristaCore
import XCTest
@testable import barista_agent

private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}

final class BaristaDaemonTests: XCTestCase {
  private var tmpDir: URL!

  override func setUpWithError() throws {
    tmpDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("barista-daemon-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    if let tmpDir {
      try? FileManager.default.removeItem(at: tmpDir)
    }
  }

  func testSQLiteReadOnlyWithWALAndReadWrite() throws {
    let dbURL = tmpDir.appendingPathComponent("test.sqlite3")
    let rw = try BaristaSQLite.openReadWrite(path: dbURL.path, create: true)
    _ = try rw.execute("PRAGMA journal_mode=WAL")
    _ = try rw.execute("CREATE TABLE items (id TEXT PRIMARY KEY, status TEXT NOT NULL)")
    _ = try rw.execute("INSERT INTO items (id, status) VALUES (?, ?)", bindings: [.text("r1"), .text("pending")])

    let rows = try BaristaSQLite.queryReadOnly(path: dbURL.path, sql: "SELECT id, status FROM items WHERE id = ?", bindings: [.text("r1")])
    XCTAssertEqual(rows.count, 1)
    XCTAssertEqual(rows.first?["status"]?.stringValue, "pending")

    let changed = try rw.execute("UPDATE items SET status = ? WHERE id = ?", bindings: [.text("approved"), .text("r1")])
    XCTAssertEqual(changed, 1)
    let after = try BaristaSQLite.queryReadOnly(path: dbURL.path, sql: "SELECT status FROM items WHERE id = 'r1'")
    XCTAssertEqual(after.first?["status"]?.stringValue, "approved")
  }

  func testSessionsSnapshotAndBadgesRoundTripWithAgentFeed() throws {
    let now = Date()
    let cal = Calendar.current
    let comps = cal.dateComponents([.year, .month, .day], from: now)
    let dayDir = tmpDir
      .appendingPathComponent(".codex/sessions/\(String(format: "%04d/%02d/%02d", comps.year!, comps.month!, comps.day!))", isDirectory: true)
    try FileManager.default.createDirectory(at: dayDir, withIntermediateDirectories: true)

    let rolloutURL = dayDir.appendingPathComponent("rollout-test.jsonl")
    let iso = ISO8601DateFormatter().string(from: now)
    let lines = [
      "{\"timestamp\":\"\(iso)\",\"type\":\"session_meta\",\"payload\":{\"id\":\"sess-1\",\"cwd\":\"\(tmpDir.path)\"}}",
      "{\"timestamp\":\"\(iso)\",\"type\":\"event_msg\",\"payload\":{\"type\":\"user_message\",\"message\":\"Fix viewer black bars\"}}",
      "{\"timestamp\":\"\(iso)\",\"type\":\"event_msg\",\"payload\":{\"type\":\"request_user_input_async\"}}",
    ].joined(separator: "\n") + "\n"
    try lines.write(to: rolloutURL, atomically: true, encoding: .utf8)

    let badgesURL = tmpDir.appendingPathComponent("cache/agent_sessions.json")
    let runsURL = tmpDir.appendingPathComponent("runs")
    let cfg = BaristaSessionsConfig(
      home: tmpDir.path,
      badgesFile: badgesURL.path,
      runsDir: runsURL.path,
      noLocalProbe: true
    )
    let svc = BaristaSessions(config: cfg)
    let snap = try svc.writeBadges(now: now)

    XCTAssertTrue(snap.sessions.contains(where: { $0.app == "codex" && $0.status == "waiting" }))

    let data = try Data(contentsOf: badgesURL)
    let feed = AgentFeed.decode(data, now: now)
    XCTAssertEqual(feed.needs["com.openai.codex"], 1)
    XCTAssertFalse(feed.sessions.isEmpty)
    XCTAssertEqual(feed.sessions.first?.app, "com.openai.codex")
    XCTAssertEqual(feed.sessions.first?.needs, "Input requested")
  }

  func testDispatcherDryRunLifecycleAndApproval() throws {
    let dbURL = tmpDir.appendingPathComponent("approvals.sqlite3")
    let db = try BaristaSQLite.openReadWrite(path: dbURL.path, create: true)
    _ = try db.execute("""
      CREATE TABLE approvals (
        request_id TEXT PRIMARY KEY,
        title TEXT,
        reason TEXT,
        project TEXT,
        status TEXT,
        decision TEXT,
        decision_note TEXT,
        decided_at TEXT,
        created_at TEXT
      )
      """)
    _ = try db.execute(
      "INSERT INTO approvals (request_id, title, reason, project, status, created_at) VALUES (?, ?, ?, ?, ?, ?)",
      bindings: [.text("req_1"), .text("Push fix"), .text("git push"), .text("barista"), .text("pending"), .text("2026-11-24T00:00:00Z")]
    )

    let runsDir = tmpDir.appendingPathComponent("runs")
    let dispatcher = BaristaDispatcher(config: BaristaDispatcherConfig(
      home: tmpDir.path,
      runsDir: runsDir.path,
      baristaRoot: tmpDir.path,
      noLocalProbe: true,
      approvalsDBOverride: dbURL.path
    ))

    XCTAssertFalse(dispatcher.probeProviders().isEmpty)

    let run = try dispatcher.dispatch(BaristaDispatchRequest(
      provider: "auto",
      prompt: "Check repository status",
      cwd: tmpDir.path,
      dryRun: true
    ))
    XCTAssertEqual(run.status, "dry_run")
    XCTAssertEqual(dispatcher.listRuns().map(\.runID), [run.runID])

    let replied = try dispatcher.replyRun(runID: run.runID, text: "Proceed")
    XCTAssertEqual(replied.replies.count, 1)
    XCTAssertEqual(replied.replies.first?.message, "Proceed")

    try dispatcher.finishRun(runID: run.runID, exitCode: 0)
    XCTAssertEqual(dispatcher.loadRun(runID: run.runID)?.status, "done")

    let stopped = try dispatcher.stopRun(runID: run.runID)
    XCTAssertEqual(stopped.status, "stopped")

    let res = try dispatcher.decideApproval(requestID: "req_1", decision: "approve", note: "verified")
    XCTAssertEqual(res["decision"], "approved")
  }

  func testHubEngineBuildReportDecodesAsHubSnapshot() throws {
    let contextDir = tmpDir.appendingPathComponent(".context", isDirectory: true)
    let handoffsDir = contextDir.appendingPathComponent("handoffs", isDirectory: true)
    try FileManager.default.createDirectory(at: handoffsDir, withIntermediateDirectories: true)
    let handoffJSON = """
    {"title":"Finish daemon migration","from":"codex","status":"open","updated_at":"2026-11-24T00:00:00Z"}
    """
    try handoffJSON.write(to: handoffsDir.appendingPathComponent("h1.json"), atomically: true, encoding: .utf8)

    let dbURL = contextDir.appendingPathComponent("approvals.sqlite3")
    let db = try BaristaSQLite.openReadWrite(path: dbURL.path, create: true)
    _ = try db.execute("CREATE TABLE approvals (request_id TEXT PRIMARY KEY, title TEXT, reason TEXT, project TEXT, status TEXT, created_at TEXT)")
    _ = try db.execute("INSERT INTO approvals VALUES ('req_hub', 'Approve deploy', 'prod rollout', 'barista', 'pending', '2026-11-24T00:00:00Z')")

    let sessionsCfg = BaristaSessionsConfig(
      home: tmpDir.path,
      badgesFile: tmpDir.appendingPathComponent("badges.json").path,
      runsDir: tmpDir.appendingPathComponent("runs").path,
      noLocalProbe: true
    )
    let dispatchCfg = BaristaDispatcherConfig(
      home: tmpDir.path,
      runsDir: tmpDir.appendingPathComponent("runs").path,
      baristaRoot: tmpDir.path,
      noLocalProbe: true,
      approvalsDBOverride: dbURL.path
    )
    let hubCfg = BaristaHubConfig(
      home: tmpDir.path,
      baristaRoot: tmpDir.path,
      cacheFile: tmpDir.appendingPathComponent("hub_cache.json").path,
      tokensCacheFile: tmpDir.appendingPathComponent("tokens_cache.json").path,
      approvalsDBOverride: dbURL.path
    )
    let engine = BaristaHubEngine(
      config: hubCfg,
      sessions: BaristaSessions(config: sessionsCfg),
      dispatcher: BaristaDispatcher(config: dispatchCfg)
    )

    let report = engine.buildReport(limit: 10, forceRefresh: true)
    XCTAssertEqual(report.handoffs.first?.title, "Finish daemon migration")
    XCTAssertEqual(report.review.first?.requestID, "req_hub")
    XCTAssertTrue(report.review.first?.isApproval == true)

    let encoded = try JSONEncoder().encode(report)
    let decoded = try HubSnapshot.decode(encoded)
    XCTAssertEqual(decoded.handoffs.count, 1)
    XCTAssertEqual(decoded.review.first?.requestID, "req_hub")
  }

  func testFSServiceConfinementAndFileOperations() throws {
    let allowedRoot = tmpDir.appendingPathComponent("workspace", isDirectory: true)
    let outsideFile = tmpDir.appendingPathComponent("outside-secret.txt")
    try FileManager.default.createDirectory(at: allowedRoot, withIntermediateDirectories: true)
    try "top secret".write(to: outsideFile, atomically: true, encoding: .utf8)

    let symlinkEscape = allowedRoot.appendingPathComponent("escape")
    try FileManager.default.createSymbolicLink(at: symlinkEscape, withDestinationURL: outsideFile)

    let shownFile = tmpDir.appendingPathComponent("shown.json")
    let fs = BaristaFSService(config: BaristaFSConfig(
      home: tmpDir.path,
      baristaRoot: allowedRoot.path,
      shownFile: shownFile,
      explicitRoots: [FSRoot(name: "Workspace", path: allowedRoot.path, icon: "folder", source: "default")]
    ))

    XCTAssertThrowsError(try fs.resolveConfinedPath(outsideFile.path)) { error in
      guard case BaristaFSError.forbidden = error else {
        return XCTFail("Expected forbidden, got \(error)")
      }
    }
    XCTAssertThrowsError(try fs.resolveConfinedPath(symlinkEscape.path))
    XCTAssertThrowsError(try fs.resolveConfinedPath("\(allowedRoot.path)/../outside-secret.txt"))

    let folder = try fs.mkdir(parentPath: allowedRoot.path, name: "notes")
    XCTAssertTrue(folder.isDir)

    let uploaded = try fs.saveUpload(directoryPath: folder.path, filename: "hello.txt", data: Data("world".utf8))
    XCTAssertEqual(uploaded.size, 5)

    let renamed = try fs.rename(path: uploaded.path, newName: "greeting.txt")
    XCTAssertEqual(renamed.name, "greeting.txt")

    let search = try fs.search(query: "greeting", rootPath: allowedRoot.path)
    XCTAssertEqual(search.entries.map(\.name), ["greeting.txt"])

    let shown = try fs.showOnMac(path: renamed.path, note: "Read me", from: "Test")
    XCTAssertEqual(shown.name, "greeting.txt")
    XCTAssertEqual(fs.shownList().count, 1)

    fs.dismissShown(id: shown.id)
    XCTAssertEqual(fs.shownList().count, 0)
  }

  func testLiveHTTPServerAuthClientE2EAndSSE() async throws {
    let rootDir = tmpDir.appendingPathComponent("files", isDirectory: true)
    try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
    let shownFile = tmpDir.appendingPathComponent("shown.json")

    let sessions = BaristaSessions(config: BaristaSessionsConfig(
      home: tmpDir.path,
      badgesFile: tmpDir.appendingPathComponent("badges.json").path,
      runsDir: tmpDir.appendingPathComponent("runs").path,
      noLocalProbe: true
    ))
    let dispatcher = BaristaDispatcher(config: BaristaDispatcherConfig(
      home: tmpDir.path,
      runsDir: tmpDir.appendingPathComponent("runs").path,
      baristaRoot: rootDir.path,
      noLocalProbe: true
    ))
    let hubEngine = BaristaHubEngine(
      config: BaristaHubConfig(
        home: tmpDir.path,
        baristaRoot: rootDir.path,
        cacheFile: tmpDir.appendingPathComponent("hub.json").path,
        tokensCacheFile: tmpDir.appendingPathComponent("tokens.json").path
      ),
      sessions: sessions,
      dispatcher: dispatcher
    )
    let fsService = BaristaFSService(config: BaristaFSConfig(
      home: tmpDir.path,
      baristaRoot: rootDir.path,
      shownFile: shownFile,
      explicitRoots: [FSRoot(name: "Files", path: rootDir.path, icon: "folder", source: "default")]
    ))

    let token = "test_secret_token_value"
    let serverConfig = BaristaServerConfig(
      hosts: ["127.0.0.1"],
      port: 0,
      token: token,
      tokenFile: tmpDir.appendingPathComponent("pocket_hub.token"),
      urlFile: tmpDir.appendingPathComponent("pocket_hub.url")
    )
    let isolatedLocalAI = BaristaLocalAIService(config: BaristaLocalAIConfig(
      home: tmpDir.path,
      lmStudioURL: "http://127.0.0.1:1",
      ollamaURL: "http://127.0.0.1:1",
      lmsBinary: nil
    ))
    let server = BaristaHTTPServer(
      config: serverConfig,
      hubEngine: hubEngine,
      fsService: fsService,
      afsService: BaristaAFSService(
        config: BaristaAFSConfig(home: tmpDir.path, baristaRoot: rootDir.path, afsBinary: nil),
        dispatcher: dispatcher
      ),
      localAIService: isolatedLocalAI,
      chatService: BaristaChatService(
        config: BaristaChatConfig(
          home: tmpDir.path,
          chatsDir: tmpDir.appendingPathComponent("chats").path,
          baristaRoot: rootDir.path
        ),
        localAI: isolatedLocalAI
      )
    )
    try server.start()
    defer { server.stop() }

    let port = Int(server.boundPort)
    XCTAssertGreaterThan(port, 0)

    let session = URLSession(configuration: .ephemeral)
    let noRedirect = URLSession(configuration: .ephemeral, delegate: NoRedirectDelegate(), delegateQueue: nil)

    // 1. Unauthenticated / and /api/snapshot return 401
    let (_, rootUnauthResp) = try await session.data(from: URL(string: "http://127.0.0.1:\(port)/")!)
    XCTAssertEqual((rootUnauthResp as? HTTPURLResponse)?.statusCode, 401)

    let (_, apiUnauthResp) = try await session.data(from: URL(string: "http://127.0.0.1:\(port)/api/snapshot")!)
    XCTAssertEqual((apiUnauthResp as? HTTPURLResponse)?.statusCode, 401)

    // 2. ?token= issues 302 Set-Cookie, then cookie accesses 200
    let (_, redirectResp) = try await noRedirect.data(from: URL(string: "http://127.0.0.1:\(port)/?token=\(token)")!)
    let redirHTTP = try XCTUnwrap(redirectResp as? HTTPURLResponse)
    XCTAssertEqual(redirHTTP.statusCode, 302)
    XCTAssertEqual(redirHTTP.value(forHTTPHeaderField: "Location"), "/")
    let cookieVal = try XCTUnwrap(redirHTTP.value(forHTTPHeaderField: "Set-Cookie"))
    XCTAssertTrue(cookieVal.contains("barista_hub=\(token)"))

    var cookieReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/")!)
    cookieReq.setValue("barista_hub=\(token)", forHTTPHeaderField: "Cookie")
    let (_, authedHTMLResp) = try await session.data(for: cookieReq)
    XCTAssertEqual((authedHTMLResp as? HTTPURLResponse)?.statusCode, 200)

    // 3. Disallowed Origin returns 403 on POST /api/*
    var evilReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/fs/mkdir")!)
    evilReq.httpMethod = "POST"
    evilReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    evilReq.setValue("https://evil.example", forHTTPHeaderField: "Origin")
    evilReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
    evilReq.httpBody = Data("{\"parent\":\"\(rootDir.path)\",\"name\":\"nope\"}".utf8)
    let (_, evilResp) = try await session.data(for: evilReq)
    XCTAssertEqual((evilResp as? HTTPURLResponse)?.statusCode, 403)

    // 4. BaristaClient E2E
    let client = BaristaClient(
      configProvider: {
        BaristaConnectionConfig(host: "127.0.0.1", port: port, token: token)
      },
      session: session
    )
    let pair = try await client.testPair()
    XCTAssertTrue(pair.ok)
    XCTAssertEqual(pair.port, port)

    let roots = try await client.fsRoots()
    XCTAssertEqual(roots.map(\.name), ["Files"])

    // 5. SSE /api/events receives connected and fs_changed after mkdir
    actor EventCollector {
      var events: [BaristaSSEEvent] = []
      func append(_ ev: BaristaSSEEvent) { events.append(ev) }
      func all() -> [BaristaSSEEvent] { events }
    }
    let collector = EventCollector()
    let sseTask = Task {
      await client.streamEvents { ev in
        await collector.append(ev)
      }
    }

    // Wait briefly for `connected`, then trigger fs mutation
    for _ in 0..<40 {
      if await collector.all().contains(where: { $0.event == "connected" }) { break }
      try await Task.sleep(nanoseconds: 50_000_000)
    }

    try await client.mkdir(parent: rootDir.path, name: "inbox")
    let up = try await client.upload(data: Data("abc123".utf8), fileName: "note.txt", toDir: rootDir.appendingPathComponent("inbox").path)
    XCTAssertEqual(up.name, "note.txt")

    let listing = try await client.fsList(path: rootDir.appendingPathComponent("inbox").path)
    XCTAssertEqual(listing.entries.map(\.name), ["note.txt"])

    try await client.showOnMac(path: up.path, note: "hi", from: "iPhone")
    let snap = try await client.snapshot(force: true)
    XCTAssertEqual(snap.shown.first?.name, "note.txt")

    let localDownload = try await client.downloadToTemp(remotePath: up.path)
    XCTAssertEqual(try String(contentsOf: localDownload), "abc123")
    try? FileManager.default.removeItem(at: localDownload.deletingLastPathComponent())

    try await client.rename(path: up.path, newName: "renamed.txt")
    let search = try await client.fsSearch(query: "renamed")
    XCTAssertEqual(search.entries.count, 1)

    if let firstShown = snap.shown.first {
      try await client.dismissShown(id: firstShown.id)
    }
    try await client.trash(path: rootDir.appendingPathComponent("inbox/renamed.txt").path)

    // 6. AFS messaging, steering, session transcript tail, and afs_message SSE event
    let agyTranscript = tmpDir
      .appendingPathComponent(".gemini/antigravity/brain/conv-e2e/.system_generated/logs", isDirectory: true)
    try FileManager.default.createDirectory(at: agyTranscript, withIntermediateDirectories: true)
    let transcriptFile = agyTranscript.appendingPathComponent("transcript.jsonl")
    let transcriptBody = [
      "{\"type\":\"USER_INPUT\",\"content\":\"Inspect iOS pairing\",\"created_at\":\"2026-11-24T08:00:00Z\"}",
      "{\"type\":\"PLANNER_RESPONSE\",\"content\":\"Added Pair QR button\",\"model\":\"gemini-4-hydrogen-xhigh\",\"created_at\":\"2026-11-24T08:00:05Z\"}"
    ].joined(separator: "\n") + "\n"
    try transcriptBody.write(to: transcriptFile, atomically: true, encoding: .utf8)

    let sent = try await client.sendAFSMessage(to: "agy", text: "Check mobile HUD", topic: "barista")
    XCTAssertTrue(sent.ok)
    let afsList = try await client.afsMessages()
    XCTAssertTrue(afsList.messages.contains(where: { $0.text == "Check mobile HUD" }))
    XCTAssertTrue(afsList.targets.contains("agy"))
    if let msgID = sent.message?.id {
      try await client.ackAFSMessage(id: msgID, status: "done", project: "global")
      let afterAck = try await client.afsMessages()
      XCTAssertEqual(afterAck.messages.first(where: { $0.id == msgID })?.acked, true)
    }

    let steered = try await client.steer(target: "codex", app: "codex", message: "Verify SSE", mode: "afs", ring: false)
    XCTAssertEqual(steered.mode, "afs")
    XCTAssertTrue(steered.ok)

    let tail = try await client.sessionTail(path: transcriptFile.path, app: "agy", lines: 20)
    XCTAssertEqual(tail.lines.count, 2)
    XCTAssertEqual(tail.lines.first?.role, "user")
    XCTAssertEqual(tail.lines.last?.role, "assistant")

    // 7. Local AI inventory & Chat Thread HTTP CRUD routes
    let modelsResp = try await client.localModels()
    XCTAssertTrue(modelsResp.ok)

    let createdChat = try await client.createChatThread(provider: "local", model: "demo-2b", title: "Test Local Chat")
    let chatID = try XCTUnwrap(createdChat.thread?.id)
    let listedChats = try await client.chatThreads()
    XCTAssertEqual(listedChats.threads.map(\.id), [chatID])
    let fetchedChat = try await client.chatThread(id: chatID)
    XCTAssertEqual(fetchedChat.thread?.title, "Test Local Chat")
    try await client.deleteChatThread(id: chatID)
    let emptyChats = try await client.chatThreads()
    XCTAssertTrue(emptyChats.threads.isEmpty)

    for _ in 0..<40 {
      let names = await collector.all().map(\.event)
      if names.contains("fs_changed") && names.contains("afs_message") && names.contains("chat_updated") { break }
      try await Task.sleep(nanoseconds: 50_000_000)
    }
    sseTask.cancel()

    let collectedNames = await collector.all().map(\.event)
    XCTAssertTrue(collectedNames.contains("connected"), "Expected connected in \(collectedNames)")
    XCTAssertTrue(collectedNames.contains("fs_changed"), "Expected fs_changed in \(collectedNames)")
    XCTAssertTrue(collectedNames.contains("afs_message"), "Expected afs_message in \(collectedNames)")
    XCTAssertTrue(collectedNames.contains("chat_updated"), "Expected chat_updated in \(collectedNames)")
  }

  func testAntigravitySessionsAndTokenomics() throws {
    let now = Date()
    let isoNow = ISO8601DateFormatter().string(from: now)
    let cid = "11111111-2222-3333-4444-555555555555"

    let agyDir = tmpDir.appendingPathComponent(".gemini/antigravity", isDirectory: true)
    try FileManager.default.createDirectory(at: agyDir, withIntermediateDirectories: true)
    let logDir = agyDir.appendingPathComponent("brain/\(cid)/.system_generated/logs", isDirectory: true)
    try FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
    let projDir = tmpDir.appendingPathComponent("src/lab/barista", isDirectory: true)
    try FileManager.default.createDirectory(at: projDir, withIntermediateDirectories: true)

    let transcriptURL = logDir.appendingPathComponent("transcript.jsonl")
    let transcriptLines = [
      "{\"type\":\"USER_INPUT\",\"content\":\"Steer Antigravity from iPhone\",\"created_at\":\"\(isoNow)\"}",
      "{\"type\":\"PLANNER_RESPONSE\",\"step_index\":1,\"content\":\"Working on it\",\"model\":\"gemini-4-hydrogen-xhigh\",\"input_tokens\":1500,\"output_tokens\":300,\"cache_read_tokens\":500,\"created_at\":\"\(isoNow)\"}"
    ].joined(separator: "\n") + "\n"
    try transcriptLines.write(to: transcriptURL, atomically: true, encoding: .utf8)

    let dbURL = agyDir.appendingPathComponent("conversation_summaries.db")
    let db = try BaristaSQLite.openReadWrite(path: dbURL.path, create: true)
    _ = try db.execute("""
      CREATE TABLE conversation_summaries (
        conversation_id TEXT PRIMARY KEY,
        title TEXT,
        preview TEXT,
        status TEXT,
        not_fully_idle INTEGER,
        last_modified_time TEXT,
        workspace_uris TEXT,
        parent_conversation_id TEXT,
        nesting_depth INTEGER,
        killed INTEGER
      )
      """)
    _ = try db.execute(
      "INSERT INTO conversation_summaries VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
      bindings: [
        .text(cid),
        .text("Unify AFS Mobile Steering"),
        .text("Steer Antigravity from iPhone"),
        .text("CASCADE_RUN_STATUS_IDLE"),
        .int(0),
        .text("2026-11-24 08:05:00.123456+00:00"),
        .text("[\"file://\(projDir.path)\"]"),
        .text(""),
        .int(0),
        .int(0),
      ]
    )

    // Synthetic Codex rollout to verify non-cached input vs cached_input_tokens separation
    let cal = Calendar.current
    let comps = cal.dateComponents([.year, .month, .day], from: now)
    let codexDir = tmpDir.appendingPathComponent(
      ".codex/sessions/\(String(format: "%04d/%02d/%02d", comps.year!, comps.month!, comps.day!))",
      isDirectory: true
    )
    try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)
    let codexLines = [
      "{\"timestamp\":\"\(isoNow)\",\"type\":\"turn_context\",\"payload\":{\"model\":\"gpt-5-codex\"}}",
      "{\"timestamp\":\"\(isoNow)\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":{\"total_token_usage\":{\"input_tokens\":1000,\"output_tokens\":200,\"cached_input_tokens\":600}}}}"
    ].joined(separator: "\n") + "\n"
    try codexLines.write(to: codexDir.appendingPathComponent("rollout-codex.jsonl"), atomically: true, encoding: .utf8)

    let sessions = BaristaSessions(config: BaristaSessionsConfig(
      home: tmpDir.path,
      badgesFile: tmpDir.appendingPathComponent("badges.json").path,
      runsDir: tmpDir.appendingPathComponent("runs").path,
      noLocalProbe: true
    ))
    let dispatcher = BaristaDispatcher(config: BaristaDispatcherConfig(
      home: tmpDir.path,
      runsDir: tmpDir.appendingPathComponent("runs").path,
      baristaRoot: projDir.path,
      noLocalProbe: true
    ))
    let engine = BaristaHubEngine(
      config: BaristaHubConfig(
        home: tmpDir.path,
        baristaRoot: projDir.path,
        cacheFile: tmpDir.appendingPathComponent("hub.json").path,
        tokensCacheFile: tmpDir.appendingPathComponent("tokens.json").path
      ),
      sessions: sessions,
      dispatcher: dispatcher
    )

    let report = engine.buildReport(limit: 20, forceRefresh: true)
    let agyAgent = try XCTUnwrap(report.agents.first(where: { $0.app == "agy" }))
    XCTAssertEqual(agyAgent.runID, "")
    XCTAssertEqual(agyAgent.sessionID, cid)
    XCTAssertEqual(agyAgent.title, "Unify AFS Mobile Steering")
    XCTAssertEqual(agyAgent.cwd, projDir.path)

    let agyTokens = try XCTUnwrap(report.tokens.byApp.first(where: { $0.app == "agy" }))
    XCTAssertEqual(agyTokens.today.input, 1500)
    XCTAssertEqual(agyTokens.today.output, 300)
    XCTAssertEqual(agyTokens.today.cacheRead, 500)
    XCTAssertEqual(agyTokens.today.total, 2300)
    XCTAssertNil(agyTokens.today.costUSD, "A plan receipt should never imply a dollar price")
    XCTAssertTrue(report.tokens.byModel.contains(where: { $0.model == "gemini-4-hydrogen-xhigh" }))

    let codexTokens = try XCTUnwrap(report.tokens.byApp.first(where: { $0.app == "codex" }))
    XCTAssertEqual(codexTokens.today.input, 400)
    XCTAssertEqual(codexTokens.today.output, 200)
    XCTAssertEqual(codexTokens.today.cacheRead, 600)
    XCTAssertEqual(codexTokens.today.total, 1200)
  }

  func testAFSServiceAndTranscriptConfinement() throws {
    let outside = tmpDir.appendingPathComponent("secret.txt")
    try "hidden".write(to: outside, atomically: true, encoding: .utf8)

    let dispatcher = BaristaDispatcher(config: BaristaDispatcherConfig(
      home: tmpDir.path,
      runsDir: tmpDir.appendingPathComponent("runs").path,
      baristaRoot: tmpDir.path,
      noLocalProbe: true
    ))
    let afs = BaristaAFSService(
      config: BaristaAFSConfig(home: tmpDir.path, baristaRoot: tmpDir.path, afsBinary: nil),
      dispatcher: dispatcher
    )

    let sent = try afs.sendMessage(from: "scawful", to: "agy", text: "Steer check", msgType: "ask", topic: "barista", project: "global")
    XCTAssertEqual(sent.message.project, "global")
    let listed = afs.listMessages(limit: 20)
    XCTAssertEqual(listed.first?.text, "Steer check")
    XCTAssertEqual(listed.first?.acked, false)

    try afs.ackMessage(id: sent.message.id, by: "scawful", status: "done", project: "global")
    let afterAck = afs.listMessages(limit: 20)
    XCTAssertEqual(afterAck.first?.acked, true)

    XCTAssertThrowsError(try afs.readSessionTranscript(path: outside.path, app: "agy")) { err in
      guard case BaristaAFSError.forbidden = err else {
        return XCTFail("Expected forbidden, got \(err)")
      }
    }
  }

  func testClaudeTranscriptSkipsRequestBlobsAndMetaLines() throws {
    let projects = tmpDir.appendingPathComponent(".claude/projects/p")
    try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
    let file = projects.appendingPathComponent("s.jsonl")
    let entries: [[String: Any]] = [
      ["type": "api-request-blob", "message": ["role": "system", "content": [["type": "text", "text": "SYSTEM PROMPT"]]]],
      ["type": "user", "isMeta": true, "message": ["role": "user", "content": "Caveat: local command"]],
      ["type": "user", "message": ["role": "user", "content": "Fix the bug"], "timestamp": "2026-11-24T18:00:00Z"],
      ["type": "api-request-blob", "message": ["role": "assistant", "content": [["type": "text", "text": "On it."]]]],
      ["type": "assistant", "message": ["role": "assistant", "content": [["type": "text", "text": "On it."]]]],
    ]
    let text = try entries.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }
      .joined(separator: "\n") + "\n"
    try text.write(to: file, atomically: true, encoding: .utf8)

    let dispatcher = BaristaDispatcher(config: BaristaDispatcherConfig(
      home: tmpDir.path, runsDir: tmpDir.appendingPathComponent("runs").path, baristaRoot: tmpDir.path, noLocalProbe: true))
    let afs = BaristaAFSService(
      config: BaristaAFSConfig(home: tmpDir.path, baristaRoot: tmpDir.path, afsBinary: nil), dispatcher: dispatcher)
    let tail = try afs.readSessionTranscript(path: file.path, app: "claude")
    XCTAssertEqual(tail.lines.map(\.role), ["user", "assistant"])
    XCTAssertEqual(tail.lines.map(\.text), ["Fix the bug", "On it."])
  }

  func testLocalAIModelParsingAndChatThreadPersistence() throws {
    let lsJSON = Data("""
    [
      {
        "type": "llm",
        "modelKey": "qwen3-8b",
        "displayName": "Qwen3 8B",
        "sizeBytes": 4619329674,
        "paramsString": "8B",
        "architecture": "qwen3",
        "quantization": {"name": "4bit"},
        "vision": false,
        "trainedForToolUse": true,
        "maxContextLength": 40960
      }
    ]
    """.utf8)
    let psJSON = Data("""
    [
      {"modelKey": "qwen3-8b", "identifier": "qwen3-8b", "contextLength": 8192, "status": "idle"}
    ]
    """.utf8)
    let parsed = BaristaLocalAIService.parseLMStudioModels(lsData: lsJSON, psData: psJSON, v0Data: nil)
    XCTAssertEqual(parsed.count, 1)
    XCTAssertEqual(parsed.first?.loaded, true)
    XCTAssertEqual(parsed.first?.loadedContextLength, 8192)
    XCTAssertEqual(parsed.first?.toolUse, true)

    let ollamaTags = Data("{\"models\":[{\"name\":\"llama3:8b\",\"size\":4000000,\"details\":{\"family\":\"llama\",\"parameter_size\":\"8B\",\"quantization_level\":\"Q4_0\"}}]}".utf8)
    let ollamaPS = Data("{\"models\":[{\"name\":\"llama3:8b\"}]}".utf8)
    let ollamaParsed = BaristaLocalAIService.parseOllamaModels(tagsData: ollamaTags, psData: ollamaPS)
    XCTAssertEqual(ollamaParsed.first?.loaded, true)
    XCTAssertEqual(ollamaParsed.first?.backend, "ollama")

    let chatSvc = BaristaChatService(
      config: BaristaChatConfig(
        home: tmpDir.path,
        chatsDir: tmpDir.appendingPathComponent("chats").path,
        baristaRoot: tmpDir.path
      ),
      localAI: BaristaLocalAIService(config: BaristaLocalAIConfig(home: tmpDir.path, lmStudioURL: "http://127.0.0.1:1", ollamaURL: "http://127.0.0.1:1"))
    )
    let created = try chatSvc.createThread(provider: "agy", title: "Shader Chat", cwd: tmpDir.path)
    XCTAssertEqual(chatSvc.listThreads().map(\.id), [created.id])
    let cancelled = try chatSvc.cancelTurn(threadID: created.id)
    XCTAssertEqual(cancelled.status, "idle")
    try chatSvc.deleteThread(id: created.id)
    XCTAssertTrue(chatSvc.listThreads().isEmpty)
  }

  func testLanIPv4LocalHostnameAndNonFatalSecondaryBind() throws {
    XCTAssertEqual(BaristaTailscale.normalizeLocalHostname("Oracle-M5"), "Oracle-M5.local")
    XCTAssertEqual(BaristaTailscale.normalizeLocalHostname("Oracle-M5.local"), "Oracle-M5.local")
    XCTAssertEqual(BaristaTailscale.normalizeLocalHostname("Scawful's MacBook Pro"), "Scawfuls-MacBook-Pro.local")
    XCTAssertNil(BaristaTailscale.normalizeLocalHostname("   "))

    let localHost = BaristaTailscale.localHostname()
    XCTAssertNotNil(localHost)
    XCTAssertTrue(localHost?.hasSuffix(".local") == true)

    if let lanIP = BaristaTailscale.lanIPv4() {
      XCTAssertTrue(BaristaPairing.isPrivateLANIPv4(lanIP), "Expected RFC1918 LAN IPv4, got \(lanIP)")
    }

    let envCfg = BaristaServerConfig.fromEnvironment(
      env: [
        "BARISTA_AGENTS_HOME": tmpDir.path,
        "BARISTA_POCKET_TOKEN": "test_env_token",
      ],
      portOverride: 0,
      localOnly: false
    )
    if let localHost {
      XCTAssertTrue(envCfg.publicOriginHosts.contains(localHost.lowercased()))
    }
    if let lanIP = envCfg.lanIP {
      XCTAssertTrue(envCfg.hosts.contains(lanIP))
      XCTAssertTrue(envCfg.publicOriginHosts.contains(lanIP))
    }

    // Secondary unbindable IP (TEST-NET-1) must not abort startup once 127.0.0.1 succeeds
    let rootDir = tmpDir.appendingPathComponent("files", isDirectory: true)
    try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
    let dispatcher = BaristaDispatcher(config: BaristaDispatcherConfig(
      home: tmpDir.path,
      runsDir: tmpDir.appendingPathComponent("runs").path,
      baristaRoot: rootDir.path,
      noLocalProbe: true
    ))
    let serverConfig = BaristaServerConfig(
      hosts: ["127.0.0.1", "192.0.2.254"],
      port: 0,
      token: "test_token_secondary",
      tokenFile: tmpDir.appendingPathComponent("pocket_hub.token"),
      urlFile: tmpDir.appendingPathComponent("pocket_hub.url"),
      magicDNS: "oracle-m5.tail23ff5d.ts.net",
      tailscaleIP: "100.115.9.3",
      lanIP: "192.168.1.216"
    )
    let isolatedLocalAI = BaristaLocalAIService(config: BaristaLocalAIConfig(
      home: tmpDir.path,
      lmStudioURL: "http://127.0.0.1:1",
      ollamaURL: "http://127.0.0.1:1",
      lmsBinary: nil
    ))
    let server = BaristaHTTPServer(
      config: serverConfig,
      hubEngine: BaristaHubEngine(
        config: BaristaHubConfig(
          home: tmpDir.path,
          baristaRoot: rootDir.path,
          cacheFile: tmpDir.appendingPathComponent("hub.json").path,
          tokensCacheFile: tmpDir.appendingPathComponent("tokens.json").path
        ),
        sessions: BaristaSessions(config: BaristaSessionsConfig(
          home: tmpDir.path,
          badgesFile: tmpDir.appendingPathComponent("badges.json").path,
          runsDir: tmpDir.appendingPathComponent("runs").path,
          noLocalProbe: true
        )),
        dispatcher: dispatcher
      ),
      fsService: BaristaFSService(config: BaristaFSConfig(
        home: tmpDir.path,
        baristaRoot: rootDir.path,
        shownFile: tmpDir.appendingPathComponent("shown.json"),
        explicitRoots: [FSRoot(name: "Files", path: rootDir.path, icon: "folder", source: "default")]
      )),
      afsService: BaristaAFSService(
        config: BaristaAFSConfig(home: tmpDir.path, baristaRoot: rootDir.path, afsBinary: nil),
        dispatcher: dispatcher
      ),
      localAIService: isolatedLocalAI,
      chatService: BaristaChatService(
        config: BaristaChatConfig(home: tmpDir.path, chatsDir: tmpDir.appendingPathComponent("chats").path, baristaRoot: rootDir.path),
        localAI: isolatedLocalAI
      )
    )
    try server.start()
    defer { server.stop() }

    XCTAssertGreaterThan(server.boundPort, 0)
    XCTAssertEqual(server.boundHosts, ["127.0.0.1"])

    let uri = server.pairURIString()
    let parsed = BaristaPairing.parse(uri: uri)
    XCTAssertEqual(parsed?.host, "oracle-m5.tail23ff5d.ts.net")
    XCTAssertEqual(parsed?.lanHost, "192.168.1.216")
    XCTAssertEqual(parsed?.fallbackIP, "100.115.9.3")
    XCTAssertEqual(parsed?.port, Int(server.boundPort))
    XCTAssertEqual(parsed?.token, "test_token_secondary")
  }
}
