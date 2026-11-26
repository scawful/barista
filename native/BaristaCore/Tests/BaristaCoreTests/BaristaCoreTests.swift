import XCTest
@testable import BaristaCore

final class BaristaCoreTests: XCTestCase {
  func testPairingRoundTripAndParsing() {
    let uri = BaristaPairing.makePairURI(
      host: "oracle-m5.tail23ff5d.ts.net",
      ip: "100.115.9.3",
      port: 55270,
      token: "tok_abc_123"
    )
    let parsed = BaristaPairing.parse(uri: uri)
    XCTAssertEqual(parsed?.host, "oracle-m5.tail23ff5d.ts.net")
    XCTAssertEqual(parsed?.fallbackIP, "100.115.9.3")
    XCTAssertEqual(parsed?.port, 55270)
    XCTAssertEqual(parsed?.token, "tok_abc_123")

    let http = BaristaPairing.parse(uri: "http://100.115.9.3:55270/?token=tok_http")
    XCTAssertEqual(http?.host, "100.115.9.3")
    XCTAssertEqual(http?.token, "tok_http")
  }

  func testPocketSnapshotEnvelopeRoundTripAndSSEParser() throws {
    let envelope = PocketSnapshotEnvelope(
      ok: true,
      hostname: "oracle-m5",
      magicDNS: "oracle-m5.tail23ff5d.ts.net",
      tailscaleIP: "100.115.9.3",
      port: 55270,
      report: HubReport(
        generatedAt: "2026-11-23T23:00:00Z",
        review: [ReviewEntry(project: "afs", title: "Push", reason: "approval pending: git_push", requestID: "req_1")],
        agents: [AgentSessionEntry(name: "Run 1", app: "local", status: "waiting", needs: "Reply", runID: "r1", tmux: "t1")],
        runs: [ManagedRunEntry(runID: "r1", provider: "local", status: "waiting", alive: true)],
        providers: [ProviderEntry(id: "agy-sdk", label: "Antigravity SDK", available: true)],
        tokens: TokenReportEntry(
          today: TokenTotalsEntry(input: 10, output: 5, total: 15),
          codexQuota: CodexQuotaEntry(primaryUsedPercent: 20, primaryRemainingPercent: 80, secondaryUsedPercent: 12, secondaryRemainingPercent: 88, planType: "promax")
        )
      ),
      shown: [ShownEntry(id: "s1", path: "/tmp/a.png")],
      projects: [HubProjectEntry(name: "barista", path: "/Users/scawful/src/lab/barista", source: "src")],
      messages: [AFSMessageEntry(id: "m1", fromAgent: "scawful", toRaw: "agy", msgType: "ask", topic: "barista", text: "Check status")]
    )
    let data = try JSONEncoder().encode(envelope)
    let decoded = try JSONDecoder().decode(PocketSnapshotEnvelope.self, from: data)
    XCTAssertEqual(decoded.magicDNS, "oracle-m5.tail23ff5d.ts.net")
    XCTAssertEqual(decoded.report.review.first?.requestID, "req_1")
    XCTAssertEqual(decoded.report.agents.first?.runID, "r1")
    XCTAssertEqual(decoded.report.tokens.today.total, 15)
    XCTAssertEqual(decoded.report.tokens.codexQuota?.primaryRemainingPercent, 80)
    XCTAssertEqual(decoded.messages.first?.toRaw, "agy")

    let agyAgent = AgentSessionEntry(name: "barista", app: "agy", status: "working", title: "agy Thread", sessionID: "conv-123")
    XCTAssertFalse(agyAgent.isManaged)
    XCTAssertEqual(agyAgent.id, "agy:conv-123")
    XCTAssertEqual(agyAgent.displayAppName, "agy")

    let steerData = Data("{\"ok\":true,\"mode\":\"direct\",\"detail\":\"Launched agy\",\"run\":{\"run_id\":\"run-1\",\"provider\":\"agy\",\"status\":\"running\",\"alive\":true}}".utf8)
    let steerResp = try JSONDecoder().decode(SteerResponse.self, from: steerData)
    XCTAssertEqual(steerResp.mode, "direct")
    XCTAssertEqual(steerResp.run?.runID, "run-1")

    let tailData = Data("{\"ok\":true,\"title\":\"Barista\",\"app\":\"agy\",\"status\":\"working\",\"lines\":[{\"id\":\"1\",\"role\":\"user\",\"text\":\"hi\"}]}".utf8)
    let tailResp = try JSONDecoder().decode(SessionTailResponse.self, from: tailData)
    XCTAssertEqual(tailResp.lines.first?.role, "user")

    var parser = BaristaSSEParser()
    XCTAssertNil(parser.feed(line: ": keepalive"))
    XCTAssertNil(parser.feed(line: "event: run_updated"))
    XCTAssertNil(parser.feed(line: "data: {\"event\":\"run_updated\",\"run_id\":\"r1\",\"time\":\"2026-11-23T23:00:00Z\"}"))
    let ev = parser.feed(line: "")
    XCTAssertEqual(ev?.event, "run_updated")
    XCTAssertEqual(ev?.runID, "r1")

    var byteParser = BaristaSSEParser()
    let rawSSE = "event: fs_changed\r\ndata: {\"event\":\"fs_changed\",\"path\":\"/tmp/a\",\"time\":\"2026-11-24T00:00:00Z\"}\r\n\r\n"
    var parsedFromBytes: [BaristaSSEEvent] = []
    for b in rawSSE.utf8 {
      if let out = byteParser.feed(byte: b) {
        parsedFromBytes.append(out)
      }
    }
    XCTAssertEqual(parsedFromBytes.count, 1)
    XCTAssertEqual(parsedFromBytes.first?.event, "fs_changed")
    XCTAssertEqual(parsedFromBytes.first?.path, "/tmp/a")
  }

  func testMarkdownParserAndSyntaxTokenizer() {
    let md = """
    ---
    title: Barista Plan
    owner: scawful
    ---

    # Heading One

    - [x] Ship Markdown viewer
    - [ ] Add Org viewer

    | Lane | Label |
    | :--- | ---: |
    | agy | Gemini |

    ```swift
    let x = 42 // answer
    ```
    """
    let blocks = BaristaMarkdown.parse(md)
    XCTAssertEqual(blocks.count, 5)
    if case .frontmatter(let pairs, _) = blocks[0] {
      XCTAssertEqual(pairs.first?.key, "title")
      XCTAssertEqual(pairs.first?.value, "Barista Plan")
    } else {
      XCTFail("Expected frontmatter")
    }
    XCTAssertEqual(blocks[1], .heading(level: 1, text: "Heading One"))
    XCTAssertEqual(BaristaMarkdown.headings(in: blocks).map(\.text), ["Heading One"])

    if case .list(let items) = blocks[2] {
      XCTAssertEqual(items.count, 2)
      XCTAssertEqual(items[0].checked, true)
      XCTAssertEqual(items[1].checked, false)
    } else {
      XCTFail("Expected checklist")
    }

    if case .table(let header, let align, let rows) = blocks[3] {
      XCTAssertEqual(header, ["Lane", "Label"])
      XCTAssertEqual(align, [.leading, .trailing])
      XCTAssertEqual(rows, [["agy", "Gemini"]])
    } else {
      XCTFail("Expected table")
    }

    if case .code(let lang, let code) = blocks[4] {
      XCTAssertEqual(lang, "swift")
      XCTAssertTrue(code.contains("let x = 42"))
    } else {
      XCTFail("Expected code block")
    }

    let swiftSyntax = BaristaSyntax.of(extension: "swift")
    XCTAssertNotNil(swiftSyntax)
    let swiftSpans = swiftSyntax?.spans("let count = 42 // note") ?? []
    XCTAssertTrue(swiftSpans.contains(where: { $0.token == .keyword }))
    XCTAssertTrue(swiftSpans.contains(where: { $0.token == .number }))
    XCTAssertTrue(swiftSpans.contains(where: { $0.token == .comment }))

    let asmSyntax = BaristaSyntax.of(extension: "asm")
    let asmSpans = asmSyntax?.spans("MainLoop:\n  LDA #$7E ; ram bank") ?? []
    XCTAssertTrue(asmSpans.contains(where: { $0.token == .label }))
    XCTAssertTrue(asmSpans.contains(where: { $0.token == .keyword }))
    XCTAssertTrue(asmSpans.contains(where: { $0.token == .number }))
    XCTAssertTrue(asmSpans.contains(where: { $0.token == .comment }))

    XCTAssertNotNil(BaristaSyntax.of(fileName: ".zshrc"))
    XCTAssertNotNil(BaristaSyntax.of(fileName: "Makefile"))
  }

  func testLocalModelsChatThreadsAndAFSSendDecoding() throws {
    let modelsJSON = """
    {
      "ok": true,
      "lmstudio_reachable": true,
      "ollama_reachable": false,
      "lms_available": true,
      "models": [
        {
          "id": "oracle-campaign-opening-2b",
          "display_name": "Oracle Campaign Opening 2B",
          "backend": "lmstudio",
          "kind": "vlm",
          "loaded": true,
          "identifier": "oracle-campaign-opening-2b",
          "architecture": "qwen3_5",
          "params": "2B",
          "quantization": "4bit",
          "size_bytes": 1749079691,
          "max_context_length": 262144,
          "loaded_context_length": 4096,
          "vision": true,
          "tool_use": true
        }
      ]
    }
    """
    let models = try JSONDecoder().decode(LocalModelsResponse.self, from: Data(modelsJSON.utf8))
    XCTAssertTrue(models.lmStudioReachable)
    XCTAssertEqual(models.models.first?.loaded, true)
    XCTAssertEqual(models.models.first?.vision, true)
    XCTAssertEqual(models.models.first?.loadedContextLength, 4096)

    let chatJSON = """
    {
      "ok": true,
      "thread": {
        "id": "chat-1",
        "title": "Oracle 2B",
        "provider": "local",
        "model": "oracle-campaign-opening-2b",
        "status": "thinking",
        "message_count": 2,
        "messages": [
          {"id": "u1", "role": "user", "text": "hi", "status": "sent"},
          {"id": "a1", "role": "assistant", "text": "hello", "model": "oracle-campaign-opening-2b", "status": "streaming", "tokens_in": 12, "tokens_out": 4, "duration_ms": 210}
        ]
      }
    }
    """
    let chatResp = try JSONDecoder().decode(ChatThreadResponse.self, from: Data(chatJSON.utf8))
    XCTAssertEqual(chatResp.thread?.status, "thinking")
    XCTAssertEqual(chatResp.thread?.messages.last?.tokensOut, 4)

    let sendJSON = """
    {"ok":true,"detail":"Sent via AFS","delivery_summary":"Saved to AFS · Rang Codex (thread t1)"}
    """
    let sendResp = try JSONDecoder().decode(AFSSendResponse.self, from: Data(sendJSON.utf8))
    XCTAssertEqual(sendResp.deliverySummary, "Saved to AFS · Rang Codex (thread t1)")
  }

  func testPairingTailscaleLanHostAndCandidateDeduplication() throws {
    // Legacy config without lanHost preserves exact [host, fallbackIP]
    let legacy = BaristaConnectionConfig(
      host: "oracle-m5.tail23ff5d.ts.net",
      fallbackIP: "100.115.9.3",
      port: 55270,
      token: "tok"
    )
    XCTAssertEqual(legacy.lanHost, "")
    XCTAssertEqual(legacy.candidateHosts, ["oracle-m5.tail23ff5d.ts.net", "100.115.9.3"])

    // Backwards-compatible Codable decode when lanHost is absent in persisted JSON
    let legacyJSON = Data("""
    {"host":"oracle-m5.tail23ff5d.ts.net","fallbackIP":"100.115.9.3","port":55270,"token":"tok","defaultProvider":"auto","defaultProject":""}
    """.utf8)
    let decodedLegacy = try JSONDecoder().decode(BaristaConnectionConfig.self, from: legacyJSON)
    XCTAssertEqual(decodedLegacy.lanHost, "")
    XCTAssertEqual(decodedLegacy.candidateHosts, ["oracle-m5.tail23ff5d.ts.net", "100.115.9.3"])

    // Deduplication and whitespace trimming across [host, lanHost, fallbackIP]
    let multi = BaristaConnectionConfig(
      host: " oracle-m5.tail23ff5d.ts.net ",
      lanHost: " 192.168.1.216 ",
      fallbackIP: " 192.168.1.216 ",
      port: 55270,
      token: "tok"
    )
    XCTAssertEqual(multi.candidateHosts, ["oracle-m5.tail23ff5d.ts.net", "192.168.1.216"])

    // Parsing barista://pair with host=<lan>&tailscale=<magicdns>&ip=<tsip>
    let pairURL = "barista://pair?host=192.168.1.216&tailscale=oracle-m5.tail23ff5d.ts.net&ip=100.115.9.3&port=55270&token=tok_lan_1"
    let parsed = BaristaPairing.parse(uri: pairURL)
    XCTAssertEqual(parsed?.host, "oracle-m5.tail23ff5d.ts.net")
    XCTAssertEqual(parsed?.lanHost, "192.168.1.216")
    XCTAssertEqual(parsed?.fallbackIP, "100.115.9.3")
    XCTAssertEqual(parsed?.port, 55270)
    XCTAssertEqual(parsed?.token, "tok_lan_1")

    // Round-trip makePairURI with lanHost + MagicDNS
    let emitted = BaristaPairing.makePairURI(
      host: "oracle-m5.tail23ff5d.ts.net",
      lanHost: "192.168.1.216",
      ip: "100.115.9.3",
      port: 55270,
      token: "tok_rt"
    )
    let comps = URLComponents(string: emitted)
    XCTAssertEqual(comps?.queryItems?.first(where: { $0.name == "host" })?.value, "192.168.1.216")
    XCTAssertEqual(comps?.queryItems?.first(where: { $0.name == "tailscale" })?.value, "oracle-m5.tail23ff5d.ts.net")
    let roundTripped = BaristaPairing.parse(uri: emitted)
    XCTAssertEqual(roundTripped?.host, "oracle-m5.tail23ff5d.ts.net")
    XCTAssertEqual(roundTripped?.lanHost, "192.168.1.216")
    XCTAssertEqual(roundTripped?.fallbackIP, "100.115.9.3")

    XCTAssertTrue(BaristaPairing.isPrivateLANIPv4("10.0.0.5"))
    XCTAssertTrue(BaristaPairing.isPrivateLANIPv4("172.16.4.2"))
    XCTAssertTrue(BaristaPairing.isPrivateLANIPv4("192.168.1.216"))
    XCTAssertFalse(BaristaPairing.isPrivateLANIPv4("100.115.9.3"))
    XCTAssertFalse(BaristaPairing.isPrivateLANIPv4("172.32.0.1"))
    XCTAssertTrue(BaristaPairing.isTailscaleIPv4("100.115.9.3"))
    XCTAssertTrue(BaristaPairing.isLocalOrLANHost("Oracle-M5.local"))
  }

  func testClientProbeFastestHostPreferredCacheAndRequestTimeouts() async throws {
    MockTransportURLProtocol.reset()
    defer { MockTransportURLProtocol.reset() }

    let cfg = URLSessionConfiguration.ephemeral
    cfg.protocolClasses = [MockTransportURLProtocol.self]
    let mockSession = URLSession(configuration: cfg)

    final class RecordedCalls: @unchecked Sendable {
      private let lock = NSLock()
      var items: [(host: String, path: String, timeout: TimeInterval)] = []
      func append(host: String, path: String, timeout: TimeInterval) {
        lock.lock()
        items.append((host, path, timeout))
        lock.unlock()
      }
      func snapshot() -> [(host: String, path: String, timeout: TimeInterval)] {
        lock.lock()
        defer { lock.unlock() }
        return items
      }
    }
    let recorded = RecordedCalls()

    MockTransportURLProtocol.setHandler { request in
      let host = request.url?.host ?? ""
      let path = request.url?.path ?? ""
      recorded.append(host: host, path: path, timeout: request.timeoutInterval)

      if host == "10.255.255.1" {
        throw URLError(.cannotConnectToHost)
      }
      if host == "192.168.1.216" && path == "/api/pair/status" {
        Thread.sleep(forTimeInterval: 0.03)
      }
      let payload: String
      switch path {
      case "/api/pair/status", "/api/pair":
        payload = "{\"ok\":true,\"hostname\":\"Oracle-M5\",\"magic_dns\":\"oracle-m5.tail23ff5d.ts.net\",\"tailscale_ip\":\"100.115.9.3\",\"port\":55270}"
      case "/api/snapshot":
        payload = "{\"ok\":true,\"hostname\":\"Oracle-M5\",\"report\":{}}"
      case "/api/local/models/load", "/api/local/models/unload":
        payload = "{\"ok\":true,\"models\":[]}"
      case "/api/chats", "/api/chats/thr-1/send":
        payload = "{\"ok\":true,\"thread\":{\"id\":\"thr-1\",\"title\":\"Chat\",\"provider\":\"local\"}}"
      case "/api/afs/explorer":
        payload = "{\"ok\":true,\"scope\":\"oracle-of-secrets\",\"contexts\":[],\"topics\":[]}"
      default:
        payload = "{\"ok\":true}"
      }
      let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
      return (resp, Data(payload.utf8))
    }

    let client = BaristaClient(
      configProvider: {
        BaristaConnectionConfig(
          host: "oracle-m5.tail23ff5d.ts.net",
          lanHost: "192.168.1.216",
          fallbackIP: "100.115.9.3",
          port: 55270,
          token: "tok"
        )
      },
      session: mockSession
    )
    client.dynamicHostsProvider = { ["10.255.255.1"] }

    // Even though Tailscale replies slightly faster than LAN, LAN wins within the grace window.
    let winner = await client.probeFastestHost(timeout: 2.0)
    XCTAssertEqual(winner, "192.168.1.216")
    XCTAssertEqual(client.activeHost, "192.168.1.216")

    // Verify preferredHost is used first and endpoint timeouts match requirements.
    _ = try await client.testPair()
    _ = try await client.snapshot()
    _ = try await client.loadLocalModel(model: "demo")
    _ = try await client.unloadLocalModel(identifier: "demo")
    _ = try await client.createChatThread(provider: "local")
    _ = try await client.sendChatMessage(threadID: "thr-1", text: "hi")
    let explorerResp = try await client.afsExplorer(scope: "oracle-of-secrets", query: "Glacia", limit: 40)
    XCTAssertEqual(explorerResp.scope, "oracle-of-secrets")
    _ = try await client.executeRaw(path: "/api/pair", timeout: 42)

    let calls = recorded.snapshot().filter { $0.path != "/api/pair/status" }
    XCTAssertTrue(calls.allSatisfy { $0.host == "192.168.1.216" })
    XCTAssertEqual(calls.first(where: { $0.path == "/api/pair" && $0.timeout == 10 })?.timeout, 10)
    XCTAssertEqual(calls.first(where: { $0.path == "/api/snapshot" })?.timeout, 30)
    XCTAssertEqual(calls.first(where: { $0.path == "/api/local/models/load" })?.timeout, 90)
    XCTAssertEqual(calls.first(where: { $0.path == "/api/local/models/unload" })?.timeout, 90)
    XCTAssertEqual(calls.first(where: { $0.path == "/api/chats" })?.timeout, 30)
    XCTAssertEqual(calls.first(where: { $0.path == "/api/chats/thr-1/send" })?.timeout, 30)
    XCTAssertEqual(calls.first(where: { $0.path == "/api/afs/explorer" })?.timeout, 20)
    XCTAssertTrue(calls.contains(where: { $0.path == "/api/pair" && $0.timeout == 42 }))

    // If cached preferredHost goes offline, failover promotes next working host.
    MockTransportURLProtocol.setHandler { request in
      let host = request.url?.host ?? ""
      if host == "192.168.1.216" {
        throw URLError(.cannotConnectToHost)
      }
      let payload = "{\"ok\":true,\"hostname\":\"Oracle-M5\",\"magic_dns\":\"oracle-m5.tail23ff5d.ts.net\",\"tailscale_ip\":\"100.115.9.3\",\"port\":55270}"
      let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
      return (resp, Data(payload.utf8))
    }
    let pairAfterFailover = try await client.testPair()
    XCTAssertTrue(pairAfterFailover.ok)
    XCTAssertEqual(client.activeHost, "oracle-m5.tail23ff5d.ts.net")

    // Dynamic Bonjour .local host via dynamicHostsProvider is discovered when config hosts fail.
    MockTransportURLProtocol.setHandler { request in
      let host = request.url?.host ?? ""
      if host == "10.255.255.1" {
        throw URLError(.cannotConnectToHost)
      }
      let payload = "{\"ok\":true,\"hostname\":\"Oracle-M5\",\"magic_dns\":\"oracle-m5.tail23ff5d.ts.net\",\"tailscale_ip\":\"100.115.9.3\",\"port\":55270}"
      let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
      return (resp, Data(payload.utf8))
    }
    let dynamicClient = BaristaClient(
      configProvider: {
        BaristaConnectionConfig(host: "10.255.255.1", port: 55270, token: "tok")
      },
      session: mockSession
    )
    dynamicClient.dynamicHostsProvider = { ["Oracle-M5.local"] }
    let bonjourWinner = await dynamicClient.probeFastestHost(timeout: 2.0)
    XCTAssertEqual(bonjourWinner, "Oracle-M5.local")
    XCTAssertEqual(dynamicClient.activeHost, "Oracle-M5.local")
  }

  func testInfraAndTrainingModelsRoundTrip() throws {
    let raw = """
    {
      "ok": true,
      "generated_at": "2026-11-26T03:30:00Z",
      "stale": false,
      "machines": [
        {
          "id": "medical-mechanica",
          "name": "Medical-Mechanica",
          "role": "Primary Trainer",
          "os": "Windows",
          "host": "100.104.53.21",
          "lan_host": "192.168.1.234",
          "online": true,
          "route": "ssh",
          "gpu": {
            "name": "NVIDIA GeForce RTX 5090",
            "vram_used_mib": 1330,
            "vram_total_mib": 32607,
            "utilization_pct": 11,
            "temp_c": 31,
            "power_w": 53.2
          },
          "services": ["ssh", "cuda"],
          "models": [
            {
              "id": "mm:gguf:qwen38.gguf",
              "name": "qwen38.gguf",
              "backend": "gguf",
              "format": "GGUF",
              "loaded": false
            }
          ],
          "model_count": 1,
          "updated_at": "2026-11-26T03:30:00Z"
        }
      ],
      "trainings": [
        {
          "id": "zelda-v2p2-wave3-20261125",
          "name": "zelda-v2p2-wave3-20261125",
          "host": "medical-mechanica",
          "backend": "local-rtx",
          "status": "failed",
          "step": 50,
          "max_steps": 177,
          "epoch": 0.2829,
          "latest_loss": 0.2765,
          "min_loss": 0.2501,
          "loss_history": [
            {"step": 5, "loss": 0.439, "vram_allocated_mib": 22052}
          ],
          "peak_vram_mib": 31977,
          "peak_power_w": 417.3,
          "peak_temp_c": 56,
          "elapsed_sec": 1070,
          "summary": "step 50/177 · loss 0.277 · rcSftTrain=1",
          "path": "/Users/scawful/src/training/runs/zelda-v2p2-wave3-20261125",
          "log_path": "/Users/scawful/src/training/runs/zelda-v2p2-wave3-20261125/wave3.log",
          "updated_at": "2026-11-26T03:38:00Z"
        }
      ],
      "vast_instances": []
    }
    """
    let decoded = try JSONDecoder().decode(InfraSnapshotResponse.self, from: Data(raw.utf8))
    XCTAssertTrue(decoded.ok)
    XCTAssertEqual(decoded.machines.first?.gpu?.vramTotalMiB, 32607)
    XCTAssertEqual(decoded.machines.first?.models.first?.backend, "gguf")
    XCTAssertEqual(decoded.trainings.first?.peakVramMiB, 31977)
    XCTAssertEqual(decoded.trainings.first?.lossHistory.first?.step, 5)
    XCTAssertFalse(decoded.trainings.first?.isRemote ?? true)
    XCTAssertTrue(decoded.modelRegistry.isEmpty)
    XCTAssertTrue(decoded.modelPlan.isEmpty)
    XCTAssertTrue(decoded.datasets.isEmpty)
    let encoded = try JSONEncoder().encode(decoded)
    let redecoded = try JSONDecoder().decode(InfraSnapshotResponse.self, from: encoded)
    XCTAssertEqual(redecoded, decoded)

    let extended = InfraSnapshotResponse(
      ok: true,
      generatedAt: "2026-11-26T06:30:00Z",
      stale: false,
      machines: decoded.machines,
      trainings: [
        TrainingRunEntry(
          id: "somaria-27b-v2p2-20261125:somaria-27b-v2p2-sft",
          name: "somaria-27b-v2p2-sft",
          host: "medical-mechanica",
          status: "running",
          step: 90,
          maxSteps: 177,
          isRemote: true,
          campaign: "somaria-27b-v2p2-20261125",
          stage: "somaria-27b-v2p2-sft"
        ),
      ],
      modelRegistry: [
        ModelRegistryEntry(
          id: "Qwen3-Embedding-0.6B-4bit-DWQ",
          lane: "embeddings",
          status: "active",
          format: "MLX",
          path: "/Users/scawful/models/mlx/embeddings/Qwen3-Embedding-0.6B-4bit-DWQ",
          existsOnDisk: true,
          sizeBytes: 350_000_000,
          retentionDecision: "keep",
          retentionReason: "Apple Silicon MLX embeddings",
          loaded: true
        ),
      ],
      modelPlan: [
        ModelPlanSlot(
          slot: "oracle-mythic",
          pillar: "Oracle Family",
          targetModel: "somaria-27b",
          status: "running · step 90/177",
          priority: 1,
          detail: "Flagship 65816 engineer",
          activeRunID: "somaria-27b-v2p2-20261125:somaria-27b-v2p2-sft"
        ),
      ],
      datasets: [
        TrainingDatasetEntry(
          id: "oracle_orchestrator_v0",
          path: "/Users/scawful/src/training/datasets/oracle_orchestrator_v0",
          rowCount: 1261,
          summary: "422 planning · 817 coordination · 22 DPO",
          updatedAt: "2026-11-26T05:53:00Z"
        ),
      ],
      planSourcePath: "/Users/scawful/src/docs/MODEL_PORTFOLIO_PLAN.md"
    )
    let extData = try JSONEncoder().encode(extended)
    let extDecoded = try JSONDecoder().decode(InfraSnapshotResponse.self, from: extData)
    XCTAssertEqual(extDecoded, extended)
  }

  func testAFSExplorerResponseRoundTrip() throws {
    let raw = """
    {
      "ok": true,
      "generated_at": "2026-11-26T04:20:00Z",
      "scope": "oracle-of-secrets",
      "contexts": [
        {
          "id": "oracle-of-secrets",
          "name": "oracle-of-secrets",
          "root_path": "/Users/scawful/src/hobby/oracle-of-secrets/.context",
          "message_count": 8146,
          "unacked_count": 120,
          "session_count": 280,
          "subscription_count": 2,
          "knowledge_count": 25,
          "memory_count": 14,
          "scratchpad_count": 300,
          "handoff_count": 4,
          "active_task_count": 5,
          "proposal_count": 1
        }
      ],
      "topics": ["afs-barista-coordination", "glacia-handoff"],
      "messages": [
        {
          "id": "m1",
          "from_agent": "agy",
          "to_raw": "claude",
          "broadcast": false,
          "msg_type": "status",
          "topic": "afs-barista-coordination",
          "text": "Synced AUTO_APPROVE",
          "timestamp": "2026-11-26T04:20:00Z",
          "scope_id": "common",
          "project": "global",
          "reply_to": "",
          "acked": false
        }
      ],
      "sessions": [
        {
          "id": "codex:sess-1",
          "agent": "codex",
          "host": "codex",
          "project": "oracle-of-secrets",
          "registered_at": "2026-11-26T01:00:00Z",
          "last_seen_at": "2026-11-26T04:00:00Z"
        }
      ],
      "subscriptions": [
        {
          "id": "Claude-Oracle-Content-Nov14",
          "agent": "Claude-Oracle-Content-Nov14",
          "topics": ["glacia-handoff"],
          "project": "global",
          "updated_at": "2026-11-15T06:54:25Z"
        }
      ],
      "documents": [
        {
          "id": "doc-1",
          "title": "Architecture",
          "category": "knowledge",
          "project": "oracle-of-secrets",
          "path": "/Users/scawful/src/hobby/oracle-of-secrets/.context/knowledge/architecture.md",
          "modified_at": "2026-11-24T11:22:00Z",
          "size_bytes": 1206,
          "snippet": "Dungeon object architecture"
        }
      ],
      "tasks": [
        {
          "id": "task-1",
          "task_id": "6e72927895a5",
          "title": "Dungeon walking route and interaction audit",
          "status": "in_progress",
          "owner": "codex",
          "priority": 5,
          "project": "oracle-of-secrets",
          "path": "/Users/scawful/src/hobby/oracle-of-secrets/.context/items/task-6e72927895a5.json",
          "updated_at": "2026-11-22T02:36:31Z"
        }
      ]
    }
    """
    let decoded = try JSONDecoder().decode(AFSExplorerResponse.self, from: Data(raw.utf8))
    XCTAssertTrue(decoded.ok)
    XCTAssertEqual(decoded.scope, "oracle-of-secrets")
    XCTAssertEqual(decoded.contexts.first?.messageCount, 8146)
    XCTAssertEqual(decoded.contexts.first?.activeTaskCount, 5)
    XCTAssertEqual(decoded.topics, ["afs-barista-coordination", "glacia-handoff"])
    XCTAssertEqual(decoded.messages.first?.topic, "afs-barista-coordination")
    XCTAssertEqual(decoded.sessions.first?.host, "codex")
    XCTAssertEqual(decoded.subscriptions.first?.topics, ["glacia-handoff"])
    XCTAssertEqual(decoded.documents.first?.category, "knowledge")
    XCTAssertEqual(decoded.tasks.first?.taskID, "6e72927895a5")
    XCTAssertEqual(decoded.tasks.first?.priority, 5)

    let encoded = try JSONEncoder().encode(decoded)
    let redecoded = try JSONDecoder().decode(AFSExplorerResponse.self, from: encoded)
    XCTAssertEqual(redecoded, decoded)

    // Lenient decoding with empty JSON object
    let emptyDecoded = try JSONDecoder().decode(AFSExplorerResponse.self, from: Data("{}".utf8))
    XCTAssertTrue(emptyDecoded.ok)
    XCTAssertEqual(emptyDecoded.scope, "all")
    XCTAssertTrue(emptyDecoded.contexts.isEmpty)
  }
}

private final class MockTransportURLProtocol: URLProtocol {
  private static let lock = NSLock()
  private static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

  static func setHandler(_ block: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)) {
    lock.lock()
    handler = block
    lock.unlock()
  }

  static func reset() {
    lock.lock()
    handler = nil
    lock.unlock()
  }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    Self.lock.lock()
    let block = Self.handler
    Self.lock.unlock()
    guard let block else {
      client?.urlProtocol(self, didFailWithError: URLError(.badURL))
      return
    }
    do {
      let (resp, data) = try block(request)
      client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: data)
      client?.urlProtocolDidFinishLoading(self)
    } catch {
      client?.urlProtocol(self, didFailWithError: error)
    }
  }

  override func stopLoading() {}
}
