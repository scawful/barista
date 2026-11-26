import BaristaCore
import XCTest
@testable import barista_agent

final class BaristaAFSExplorerTests: XCTestCase {
  private var tmpDir: URL!

  override func setUpWithError() throws {
    tmpDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("barista-afs-explorer-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    if let tmpDir {
      try? FileManager.default.removeItem(at: tmpDir)
    }
  }

  func testExplorerSnapshotMultiContextFTSAndPromoteToKnowledge() async throws {
    let fm = FileManager.default
    let globalCtx = tmpDir.appendingPathComponent(".context", isDirectory: true)
    let projDir = tmpDir.appendingPathComponent("src/hobby/oracle-of-secrets", isDirectory: true)
    let projCtx = projDir.appendingPathComponent(".context", isDirectory: true)

    try fm.createDirectory(at: globalCtx.appendingPathComponent("hivemind"), withIntermediateDirectories: true)
    try fm.createDirectory(at: globalCtx.appendingPathComponent("knowledge"), withIntermediateDirectories: true)
    try fm.createDirectory(at: globalCtx.appendingPathComponent("memory"), withIntermediateDirectories: true)
    try fm.createDirectory(at: globalCtx.appendingPathComponent("scratchpad/briefings"), withIntermediateDirectories: true)
    try fm.createDirectory(at: globalCtx.appendingPathComponent("global"), withIntermediateDirectories: true)

    try fm.createDirectory(at: projCtx.appendingPathComponent("hivemind"), withIntermediateDirectories: true)
    try fm.createDirectory(at: projCtx.appendingPathComponent("knowledge"), withIntermediateDirectories: true)
    try fm.createDirectory(at: projCtx.appendingPathComponent("scratchpad/handoffs"), withIntermediateDirectories: true)
    try fm.createDirectory(at: projCtx.appendingPathComponent("handoffs"), withIntermediateDirectories: true)
    try fm.createDirectory(at: projCtx.appendingPathComponent("proposals"), withIntermediateDirectories: true)
    try fm.createDirectory(at: projCtx.appendingPathComponent("items"), withIntermediateDirectories: true)

    // Seed global sqlite with sessions, subscriptions, messages, and FTS5 index
    let dispatcher = BaristaDispatcher(config: BaristaDispatcherConfig(
      home: tmpDir.path,
      runsDir: tmpDir.appendingPathComponent("runs").path,
      baristaRoot: tmpDir.path,
      noLocalProbe: true
    ))
    let service = BaristaAFSService(
      config: BaristaAFSConfig(home: tmpDir.path, baristaRoot: tmpDir.path, afsBinary: nil),
      dispatcher: dispatcher
    )

    _ = try service.sendMessage(
      from: "agy",
      to: "claude",
      text: "Global status check",
      msgType: "status",
      topic: "afs-barista-coordination",
      project: "global"
    )

    let globalDB = try BaristaSQLite.openReadWrite(path: globalCtx.appendingPathComponent("hivemind/messages.sqlite3").path)
    _ = try globalDB.execute(
      "INSERT INTO sessions (host, session_id, scope_id, cwd, source, registered_at, extra_json) VALUES (?, ?, ?, ?, ?, ?, ?)",
      bindings: [
        .text("codex"),
        .text("sess-global-1"),
        .text("common"),
        .text(tmpDir.path),
        .text("hook"),
        .text("2026-11-26T03:00:00Z"),
        .text("{}"),
      ]
    )
    _ = try globalDB.execute(
      "INSERT INTO subscriptions (agent_name, topics_json, created_at, updated_at, ttl_hours) VALUES (?, ?, ?, ?, ?)",
      bindings: [
        .text("Claude-Coordinator"),
        .text("[\"afs-barista-coordination\",\"glacia-handoff\"]"),
        .text("2026-11-26T02:00:00Z"),
        .text("2026-11-26T04:00:00Z"),
        .int(24),
      ]
    )

    // Seed project sqlite with a message + ack + session
    let projDBPath = projCtx.appendingPathComponent("hivemind/messages.sqlite3").path
    let projDB = try BaristaSQLite.openReadWrite(path: projDBPath, create: true)
    _ = try projDB.execute("""
      CREATE TABLE messages (
        id TEXT PRIMARY KEY, from_agent TEXT NOT NULL, from_norm TEXT NOT NULL,
        to_raw TEXT, broadcast INTEGER NOT NULL DEFAULT 0, msg_type TEXT NOT NULL,
        topic TEXT, payload_json TEXT NOT NULL, timestamp TEXT NOT NULL,
        expires_at TEXT, scope_id TEXT NOT NULL DEFAULT '', reply_to TEXT,
        revision INTEGER NOT NULL DEFAULT 1
      )
      """)
    _ = try projDB.execute("""
      CREATE TABLE message_acks (
        id INTEGER PRIMARY KEY AUTOINCREMENT, message_id TEXT NOT NULL,
        by_norm TEXT NOT NULL, status TEXT NOT NULL, note TEXT NOT NULL DEFAULT '', at TEXT NOT NULL
      )
      """)
    _ = try projDB.execute("""
      CREATE TABLE sessions (
        host TEXT NOT NULL, session_id TEXT NOT NULL, scope_id TEXT NOT NULL DEFAULT '',
        cwd TEXT NOT NULL DEFAULT '', source TEXT NOT NULL DEFAULT '',
        registered_at TEXT NOT NULL, extra_json TEXT NOT NULL DEFAULT '{}',
        PRIMARY KEY (host, session_id)
      )
      """)
    _ = try projDB.execute("""
      CREATE TABLE subscriptions (
        agent_name TEXT PRIMARY KEY, topics_json TEXT NOT NULL,
        created_at TEXT NOT NULL, updated_at TEXT NOT NULL, ttl_hours INTEGER
      )
      """)
    _ = try projDB.execute(
      "INSERT INTO messages VALUES ('msg-oos-1','claude','claude','codex',0,'request','glacia-handoff','{\"text\":\"Verify D5 boss gate\"}','2026-11-26T04:10:00Z',NULL,'oracle-of-secrets',NULL,1)"
    )
    _ = try projDB.execute(
      "INSERT INTO messages VALUES ('msg-oos-2','codex','codex','claude',0,'status','d5-audit','{\"text\":\"D5 gate verified\"}','2026-11-26T04:15:00Z',NULL,'oracle-of-secrets',NULL,1)"
    )
    _ = try projDB.execute(
      "INSERT INTO message_acks (message_id, by_norm, status, note, at) VALUES ('msg-oos-2', 'claude', 'done', '', '2026-11-26T04:16:00Z')"
    )
    _ = try projDB.execute(
      "INSERT INTO sessions VALUES ('claude','sess-oos-1','oracle-of-secrets','\(projDir.path)','hook','2026-11-26T04:05:00Z','{}')"
    )

    // Seed docs across categories
    let briefURL = globalCtx.appendingPathComponent("scratchpad/briefings/daily.md")
    try "# Daily Briefing\n\nAll coordination actions synced cleanly.".write(to: briefURL, atomically: true, encoding: .utf8)

    let deepDocURL = globalCtx.appendingPathComponent("memory/deep_archive_note.md")
    try "# Archive Note\n\n\(String(repeating: "padding ", count: 60))\nneedle_fts_match inside body".write(to: deepDocURL, atomically: true, encoding: .utf8)

    let handoffURL = projCtx.appendingPathComponent("scratchpad/handoffs/glacia_handoff.md")
    try "# Glacia Handoff\n\nUpper walls and 3bpp tileset review.".write(to: handoffURL, atomically: true, encoding: .utf8)

    let proposalURL = projCtx.appendingPathComponent("proposals/room77.json")
    try "{\"title\":\"Room 77 Cart Gate\",\"summary\":\"Park track 3 before switch\"}".write(to: proposalURL, atomically: true, encoding: .utf8)

    // Seed items/task-*.json
    let activeTaskURL = projCtx.appendingPathComponent("items/task-abc123.json")
    try """
    {"id":"abc123","title":"Audit Goron minecart collision","status":"in_progress","assigned_to":"codex","priority":2,"updated_at":"2026-11-26T04:12:00Z"}
    """.write(to: activeTaskURL, atomically: true, encoding: .utf8)

    let doneTaskURL = projCtx.appendingPathComponent("items/task-def456.json")
    try """
    {"id":"def456","title":"Already finished task","status":"done","assigned_to":"claude","priority":4,"updated_at":"2026-11-25T10:00:00Z"}
    """.write(to: doneTaskURL, atomically: true, encoding: .utf8)

    // Seed FTS5 index in global/context_index.sqlite3
    let ftsDB = try BaristaSQLite.openReadWrite(path: globalCtx.appendingPathComponent("global/context_index.sqlite3").path, create: true)
    _ = try ftsDB.execute("""
      CREATE TABLE file_index (
        id INTEGER PRIMARY KEY, context_path TEXT NOT NULL, mount_type TEXT NOT NULL,
        relative_path TEXT NOT NULL, absolute_path TEXT NOT NULL, is_dir INTEGER NOT NULL,
        size_bytes INTEGER NOT NULL, modified_at TEXT, content_text TEXT,
        content_hash TEXT, indexed_at TEXT NOT NULL
      )
      """)
    _ = try ftsDB.execute("""
      CREATE VIRTUAL TABLE file_index_fts USING fts5(
        relative_path, content_text, content='file_index', content_rowid='id'
      )
      """)
    _ = try ftsDB.execute(
      "INSERT INTO file_index VALUES (1, ?, 'memory', 'deep_archive_note.md', ?, 0, 500, '2026-11-26T04:00:00Z', 'needle_fts_match inside body', 'h1', '2026-11-26T04:00:00Z')",
      bindings: [.text(globalCtx.path), .text(deepDocURL.path)]
    )
    _ = try ftsDB.execute(
      "INSERT INTO file_index_fts (rowid, relative_path, content_text) VALUES (1, 'deep_archive_note.md', 'needle_fts_match inside body')"
    )

    // 1. Full explorer snapshot across discovered contexts
    let snap = service.explorerSnapshot(scope: "all", query: "", limit: 80)
    XCTAssertTrue(snap.ok)
    XCTAssertEqual(snap.contexts.map(\.name), ["global", "oracle-of-secrets"])

    let globalSummary = try XCTUnwrap(snap.contexts.first(where: { $0.name == "global" }))
    XCTAssertEqual(globalSummary.messageCount, 1)
    XCTAssertEqual(globalSummary.unackedCount, 1)
    XCTAssertEqual(globalSummary.sessionCount, 1)
    XCTAssertEqual(globalSummary.subscriptionCount, 1)
    XCTAssertEqual(globalSummary.scratchpadCount, 1)
    XCTAssertEqual(globalSummary.memoryCount, 1)

    let oosSummary = try XCTUnwrap(snap.contexts.first(where: { $0.name == "oracle-of-secrets" }))
    XCTAssertEqual(oosSummary.messageCount, 2)
    XCTAssertEqual(oosSummary.unackedCount, 1)
    XCTAssertEqual(oosSummary.sessionCount, 1)
    XCTAssertEqual(oosSummary.handoffCount, 1)
    XCTAssertEqual(oosSummary.proposalCount, 1)
    XCTAssertEqual(oosSummary.activeTaskCount, 1)

    XCTAssertEqual(snap.topics, ["afs-barista-coordination", "d5-audit", "glacia-handoff"])
    XCTAssertEqual(snap.messages.count, 3)
    XCTAssertEqual(snap.sessions.count, 2)
    XCTAssertEqual(snap.subscriptions.count, 1)
    XCTAssertEqual(snap.tasks.count, 2)
    XCTAssertEqual(snap.documents.first(where: { $0.path == handoffURL.path })?.category, "handoffs")
    XCTAssertEqual(snap.documents.first(where: { $0.path == proposalURL.path })?.title, "Room 77 Cart Gate")

    // 2. Scope filtering keeps all contexts in switcher, filters payloads
    let scoped = service.explorerSnapshot(scope: "oracle-of-secrets", query: "", limit: 80)
    XCTAssertEqual(scoped.contexts.count, 2)
    XCTAssertEqual(scoped.messages.count, 2)
    XCTAssertTrue(scoped.messages.allSatisfy { $0.project == "oracle-of-secrets" })
    XCTAssertEqual(scoped.sessions.map(\.project), ["oracle-of-secrets"])
    XCTAssertEqual(scoped.tasks.map(\.taskID), ["abc123", "def456"])

    // 3. FTS5 query matches deep body term beyond first 240 chars
    let ftsSnap = service.explorerSnapshot(scope: "all", query: "needle_fts_match", limit: 80)
    XCTAssertTrue(ftsSnap.documents.contains(where: { $0.path == deepDocURL.path }))

    // 4. Promote scratchpad note to knowledge + HTTP E2E
    let server = BaristaHTTPServer(
      config: BaristaServerConfig(
        hosts: ["127.0.0.1"],
        port: 0,
        token: "afs_explorer_test_tok",
        tokenFile: tmpDir.appendingPathComponent("token"),
        urlFile: tmpDir.appendingPathComponent("url")
      ),
      hubEngine: BaristaHubEngine(
        config: BaristaHubConfig(
          home: tmpDir.path,
          baristaRoot: tmpDir.path,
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
        baristaRoot: tmpDir.path,
        shownFile: tmpDir.appendingPathComponent("shown.json")
      )),
      afsService: service,
      localAIService: BaristaLocalAIService(config: BaristaLocalAIConfig(
        home: tmpDir.path,
        lmStudioURL: "http://127.0.0.1:1",
        ollamaURL: "http://127.0.0.1:1"
      )),
      chatService: BaristaChatService(
        config: BaristaChatConfig(
          home: tmpDir.path,
          chatsDir: tmpDir.appendingPathComponent("chats").path,
          baristaRoot: tmpDir.path
        )
      )
    )
    try server.start()
    defer { server.stop() }

    let client = BaristaClient(configProvider: {
      BaristaConnectionConfig(host: "127.0.0.1", port: Int(server.boundPort), token: "afs_explorer_test_tok")
    })
    let httpExplorer = try await client.afsExplorer(scope: "oracle-of-secrets", query: "Glacia", limit: 40)
    XCTAssertTrue(httpExplorer.ok)
    XCTAssertEqual(httpExplorer.scope, "oracle-of-secrets")
    XCTAssertTrue(httpExplorer.documents.contains(where: { $0.path == handoffURL.path }))

    // POST /api/afs/knowledge/promote
    var promoteReq = URLRequest(url: URL(string: "http://127.0.0.1:\(server.boundPort)/api/afs/knowledge/promote")!)
    promoteReq.httpMethod = "POST"
    promoteReq.setValue("Bearer afs_explorer_test_tok", forHTTPHeaderField: "Authorization")
    promoteReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
    promoteReq.httpBody = try JSONSerialization.data(withJSONObject: [
      "source_path": handoffURL.path,
      "title": "Glacia Architecture Study",
    ])
    let (promoData, promoResp) = try await URLSession(configuration: .ephemeral).data(for: promoteReq)
    XCTAssertEqual((promoResp as? HTTPURLResponse)?.statusCode, 200)
    let promoJSON = try XCTUnwrap((try JSONSerialization.jsonObject(with: promoData)) as? [String: Any])
    let docObj = try XCTUnwrap(promoJSON["document"] as? [String: Any])
    let promotedPath = try XCTUnwrap(docObj["path"] as? String)
    XCTAssertTrue(promotedPath.hasPrefix(projCtx.appendingPathComponent("knowledge").path))
    XCTAssertTrue(fm.fileExists(atPath: promotedPath))
    XCTAssertEqual(docObj["category"] as? String, "knowledge")

    // 5. Injectable roots & BARISTA_CONTEXT_ROOTS environment override
    let explicitSnap = service.explorerSnapshot(
      roots: [(name: "custom-oos", rootPath: projCtx.path)],
      scope: "all",
      query: "",
      limit: 20
    )
    XCTAssertEqual(explicitSnap.contexts.map(\.name), ["custom-oos"])

    let envCfg = BaristaAFSConfig.fromEnvironment([
      "BARISTA_AGENTS_HOME": tmpDir.path,
      "BARISTA_CONTEXT_ROOTS": "\(projCtx.path):\(globalCtx.path)",
    ])
    let envService = BaristaAFSService(config: envCfg, dispatcher: dispatcher)
    let envSnap = envService.explorerSnapshot(scope: "all", query: "", limit: 20)
    XCTAssertEqual(envSnap.contexts.map(\.name), ["global", "oracle-of-secrets"])
  }
}
