import BaristaCore
import SwiftUI
import XCTest
@testable import BaristaMobile

final class BaristaMobileTests: XCTestCase {
  func testPairingParsesBaristaURIAndHTTPURL() {
    let uri = "barista://pair?host=oracle-m5.tail23ff5d.ts.net&ip=100.115.9.3&port=55270&token=secret_abc_123"
    let parsed = BaristaPairing.parse(uri: uri)
    XCTAssertEqual(parsed?.host, "oracle-m5.tail23ff5d.ts.net")
    XCTAssertEqual(parsed?.fallbackIP, "100.115.9.3")
    XCTAssertEqual(parsed?.port, 55270)
    XCTAssertEqual(parsed?.token, "secret_abc_123")

    let http = "http://100.115.9.3:55270/?token=secret_xyz_456"
    let parsedHTTP = BaristaPairing.parse(uri: http)
    XCTAssertEqual(parsedHTTP?.host, "100.115.9.3")
    XCTAssertEqual(parsedHTTP?.port, 55270)
    XCTAssertEqual(parsedHTTP?.token, "secret_xyz_456")

    XCTAssertNil(BaristaPairing.parse(uri: "barista://pair?host=only"))
    XCTAssertNil(BaristaPairing.parse(uri: "not a url"))
  }

  func testClientBuildsExpectedURLAndCandidateFailoverOrder() {
    let cfg = BaristaConnectionConfig(host: "oracle-m5.tail23ff5d.ts.net", fallbackIP: "100.115.9.3", port: 55270, token: "tok")
    XCTAssertEqual(cfg.candidateHosts, ["oracle-m5.tail23ff5d.ts.net", "100.115.9.3"])

    let url = BaristaClient.makeURL(host: "100.115.9.3", port: 55270, path: "/api/fs/list", query: [
      URLQueryItem(name: "path", value: "/Users/scawful/src"),
    ])
    XCTAssertEqual(url?.host, "100.115.9.3")
    XCTAssertEqual(url?.port, 55270)
    XCTAssertEqual(url?.path, "/api/fs/list")
  }

  func testDecodesPocketSnapshotAndFilesystemListing() throws {
    let snapJSON = """
    {
      "ok": true,
      "hostname": "oracle-m5",
      "magic_dns": "oracle-m5.tail23ff5d.ts.net",
      "tailscale_ip": "100.115.9.3",
      "port": 55270,
      "report": {
        "generated_at": "2026-11-23T23:00:00Z",
        "review": [{"title": "Push branch", "reason": "approval pending: git_push", "request_id": "req_123"}],
        "agents": [{"name": "Run 1", "app": "local", "status": "waiting", "needs": "Confirm", "run_id": "local-1", "tmux": "barista-local-1"}],
        "runs": [{"run_id": "local-1", "provider": "local", "status": "waiting", "alive": true}],
        "providers": [{"id": "agy-sdk", "label": "Antigravity SDK", "available": true}],
        "tokens": {"today": {"input": 100, "output": 50, "total": 150}, "daily": [{"date": "2026-11-23", "total": 150}]}
      },
      "shown": [{"id": "s1", "path": "/Users/scawful/src/a.png", "name": "a.png", "note": "Check"}],
      "projects": [{"name": "barista", "path": "/Users/scawful/src/lab/barista", "source": "src"}]
    }
    """
    let snap = try JSONDecoder().decode(PocketSnapshotEnvelope.self, from: Data(snapJSON.utf8))
    XCTAssertEqual(snap.magicDNS, "oracle-m5.tail23ff5d.ts.net")
    XCTAssertEqual(snap.report.review.first?.requestID, "req_123")
    XCTAssertEqual(snap.report.agents.first?.isManaged, true)
    XCTAssertEqual(snap.report.runs.first?.alive, true)
    XCTAssertEqual(snap.report.providers.first?.displayTitle, "Antigravity SDK")
    XCTAssertEqual(snap.shown.first?.name, "a.png")

    let fsJSON = """
    {
      "ok": true,
      "path": "/Users/scawful/src/barista",
      "parent": "/Users/scawful/src",
      "breadcrumbs": [{"name": "src", "path": "/Users/scawful/src"}, {"name": "barista", "path": "/Users/scawful/src/barista"}],
      "truncated": false,
      "entries": [{"name": "main.swift", "path": "/Users/scawful/src/barista/main.swift", "is_dir": false, "size": 420, "modified": "2026-11-23T23:00:00Z", "kind": "code", "ext": "swift", "is_hidden": false}]
    }
    """
    let listing = try JSONDecoder().decode(FSListResponse.self, from: Data(fsJSON.utf8))
    XCTAssertEqual(listing.entries.first?.symbolName, "curlybraces")
    XCTAssertEqual(listing.breadcrumbs.count, 2)
  }

  func testDecodesAntigravityAFSQuotaAndFormats() throws {
    let json = """
    {
      "ok": true,
      "hostname": "oracle-m5",
      "port": 55270,
      "report": {
        "generated_at": "2026-11-24T08:00:00Z",
        "agents": [
          {
            "name": "Antigravity",
            "app": "agy",
            "status": "working",
            "title": "Unified Mobile Chat",
            "cwd": "/Users/scawful/src/lab/barista",
            "path": "/Users/scawful/.gemini/antigravity/brain/conv-1/.system_generated/logs/transcript.jsonl",
            "run_id": "",
            "session_id": "conv-1"
          }
        ],
        "tokens": {
          "today": {"input": 1500, "output": 300, "cache_read": 500, "total": 2300, "cost_usd": 0.008},
          "week": {"input": 15000, "output": 3000, "cache_read": 5000, "total": 23000, "cost_usd": 1.25},
          "by_app": [
            {"app": "agy", "today": {"input": 1500, "output": 300, "cache_read": 500, "total": 2300, "cost_usd": 0.008}, "week": {"input": 15000, "output": 3000, "cache_read": 5000, "total": 23000, "cost_usd": 1.25}}
          ],
          "codex_quota": {
            "primary_used_percent": 20,
            "primary_remaining_percent": 80,
            "secondary_used_percent": 15,
            "secondary_remaining_percent": 85,
            "plan_type": "pro"
          }
        }
      },
      "messages": [
        {
          "id": "msg-1",
          "from_agent": "agy",
          "to_raw": "scawful",
          "broadcast": false,
          "msg_type": "ask",
          "topic": "barista",
          "text": "Ready for verification",
          "timestamp": "2026-11-24T08:05:00Z",
          "project": "barista",
          "acked": false
        }
      ]
    }
    """
    let snap = try JSONDecoder().decode(PocketSnapshotEnvelope.self, from: Data(json.utf8))
    let agy = try XCTUnwrap(snap.report.agents.first)
    XCTAssertFalse(agy.isManaged)
    XCTAssertEqual(agy.sessionID, "conv-1")
    XCTAssertEqual(agy.displayAppName, "agy")
    XCTAssertEqual(snap.report.tokens.byApp.first?.app, "agy")
    XCTAssertEqual(snap.report.tokens.codexQuota?.primaryRemainingPercent, 80)
    XCTAssertEqual(snap.messages.first?.id, "msg-1")

    XCTAssertEqual(BaristaFormat.cost(nil), "—")
    XCTAssertEqual(BaristaFormat.cost(0), "$0.00")
    XCTAssertEqual(BaristaFormat.cost(0.004), "<$0.01")
    XCTAssertEqual(BaristaFormat.cost(1.25), "$1.25")
    XCTAssertEqual(BaristaFormat.count(1_280_000_000), "1.28B")
    XCTAssertFalse(BaristaFormat.shortTimestamp("2026-11-24T08:05:00Z").isEmpty)
  }

  func testFileViewerDetectionMentionParserAndNaming() {
    XCTAssertEqual(FileViewerKind.detect(path: "/tmp/README.md"), .markdown)
    XCTAssertEqual(FileViewerKind.detect(path: "/tmp/notes.org"), .org)
    XCTAssertEqual(FileViewerKind.detect(path: "/tmp/patch.diff"), .diff)
    XCTAssertEqual(FileViewerKind.detect(path: "/tmp/report.json"), .json)
    XCTAssertEqual(FileViewerKind.detect(path: "/tmp/transcript.jsonl"), .jsonl)
    XCTAssertEqual(FileViewerKind.detect(path: "/tmp/table.csv"), .csv(delimiter: ","))
    XCTAssertEqual(FileViewerKind.detect(path: "/tmp/table.tsv"), .csv(delimiter: "\t"))
    XCTAssertEqual(FileViewerKind.detect(path: "/tmp/sprite.png"), .image)
    XCTAssertEqual(FileViewerKind.detect(path: "/tmp/clip.mp4"), .video)
    XCTAssertEqual(FileViewerKind.detect(path: "/tmp/song.m4a"), .audio)
    XCTAssertEqual(FileViewerKind.detect(path: "/tmp/manual.pdf"), .pdf)
    XCTAssertEqual(FileViewerKind.detect(path: "/tmp/main.asm"), .code(language: "asm"))
    XCTAssertEqual(FileViewerKind.detect(path: "/Users/scawful/.zshrc"), .code(language: ".zshrc"))

    XCTAssertEqual(AgentIdentity.modelLaneName(for: "agy"), "Gemini")
    XCTAssertEqual(AgentIdentity.displayName(for: "agy"), "agy")
    XCTAssertEqual(AgentIdentity.displayName(for: "agy-sdk"), "agy")
    XCTAssertEqual(AgentIdentity.chatProviderName(for: "gemini"), "Gemini")
    XCTAssertEqual(AgentIdentity.chatProviderName(for: "local"), "Local AI")
    XCTAssertEqual(AgentIdentity.chatProviderName(for: "agy"), "agy")

    XCTAssertEqual(ChatMentionParser.activeMentionQuery(in: "hello @ag"), "ag")
    XCTAssertEqual(ChatMentionParser.activeMentionQuery(in: "@"), "")
    XCTAssertNil(ChatMentionParser.activeMentionQuery(in: "user@example.com"))
    XCTAssertEqual(ChatMentionParser.applyMention("agy", to: "ping @ag"), "ping @agy ")

    let routed = ChatMentionParser.resolveRouting(
      text: "@codex run tests",
      defaultTarget: "all",
      knownTargets: ["all", "agy", "claude", "codex"]
    )
    XCTAssertEqual(routed.target, "codex")
    XCTAssertEqual(routed.cleanedText, "run tests")

    let agyAlias = ChatMentionParser.resolveRouting(
      text: "@gemini inspect UI",
      defaultTarget: "all",
      knownTargets: ["all", "agy", "codex"]
    )
    XCTAssertEqual(agyAlias.target, "agy")
    XCTAssertEqual(agyAlias.cleanedText, "inspect UI")

    let now = Date()
    let isoNow = ISO8601DateFormatter().string(from: now)
    XCTAssertEqual(BaristaFormat.dayBucket(isoNow), "Today")
    XCTAssertEqual(BaristaFormat.relativeAge(isoNow, now: now), "now")
  }

  func testLocalModelsChatThreadsAndDeliverySummaryDecoding() throws {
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
          "kind": "llm",
          "loaded": true,
          "identifier": "oracle-campaign-opening-2b",
          "params": "2B",
          "loaded_context_length": 4096
        }
      ]
    }
    """.data(using: .utf8)!
    let decodedModels = try JSONDecoder().decode(LocalModelsResponse.self, from: modelsJSON)
    XCTAssertTrue(decodedModels.lmStudioReachable)
    XCTAssertEqual(decodedModels.models.first?.identifier, "oracle-campaign-opening-2b")
    XCTAssertEqual(decodedModels.models.first?.loaded, true)

    let threadJSON = """
    {
      "ok": true,
      "thread": {
        "id": "thr-1",
        "title": "Local Qwen",
        "provider": "local",
        "model": "oracle-campaign-opening-2b",
        "status": "idle",
        "messages": [
          {
            "id": "turn-1",
            "role": "assistant",
            "text": "Ready.",
            "status": "done",
            "tokens_out": 2,
            "duration_ms": 180
          }
        ]
      }
    }
    """.data(using: .utf8)!
    let decodedThread = try JSONDecoder().decode(ChatThreadResponse.self, from: threadJSON)
    XCTAssertEqual(decodedThread.thread?.provider, "local")
    XCTAssertEqual(decodedThread.thread?.messages.first?.tokensOut, 2)

    let sendJSON = """
    {
      "ok": true,
      "detail": "Sent",
      "delivery_summary": "Saved in AFS · ringed agy, codex · queued for claude, cursor"
    }
    """.data(using: .utf8)!
    let decodedSend = try JSONDecoder().decode(AFSSendResponse.self, from: sendJSON)
    XCTAssertEqual(decodedSend.deliverySummary, "Saved in AFS · ringed agy, codex · queued for claude, cursor")
  }

  func testAdaptiveThemePairingAndConnectivityHelpers() {
    XCTAssertEqual(BaristaTheme.tonalOpacity(for: .light), 0.12, accuracy: 0.0001)
    XCTAssertEqual(BaristaTheme.tonalOpacity(for: .dark), 0.18, accuracy: 0.0001)
    XCTAssertEqual(BaristaTheme.hairlineOpacity(for: .light), 0.22, accuracy: 0.0001)
    XCTAssertEqual(BaristaTheme.hairlineOpacity(for: .dark), 0.30, accuracy: 0.0001)

    let uri = BaristaPairing.makePairURI(
      host: "192.168.1.216",
      lanHost: "192.168.1.216",
      tailscale: "oracle-m5.tail23ff5d.ts.net",
      ip: "100.115.9.3",
      port: 55270,
      token: "tok_wave4"
    )
    XCTAssertTrue(uri.contains("tailscale=oracle-m5.tail23ff5d.ts.net"))
    let parsed = BaristaPairing.parse(uri: uri)
    XCTAssertEqual(parsed?.host, "oracle-m5.tail23ff5d.ts.net")
    XCTAssertEqual(parsed?.lanHost, "192.168.1.216")
    XCTAssertEqual(parsed?.fallbackIP, "100.115.9.3")
    XCTAssertEqual(parsed?.port, 55270)
    XCTAssertEqual(parsed?.token, "tok_wave4")

    let cfg = BaristaConnectionConfig(
      host: parsed?.host ?? "",
      lanHost: parsed?.lanHost ?? "",
      fallbackIP: parsed?.fallbackIP ?? "",
      port: parsed?.port ?? 55270,
      token: parsed?.token ?? ""
    )
    XCTAssertEqual(cfg.candidateHosts, ["oracle-m5.tail23ff5d.ts.net", "192.168.1.216", "100.115.9.3"])

    XCTAssertEqual(BaristaConnectivityMonitor.sanitizeHost("[192.168.1.216%en0]"), "192.168.1.216")
    XCTAssertEqual(BaristaConnectivityMonitor.sanitizeHost("[192.168.1.216%en0]."), "192.168.1.216")
    XCTAssertEqual(BaristaConnectivityMonitor.sanitizeHost("192.168.1.216%en0"), "192.168.1.216")
    XCTAssertEqual(BaristaConnectivityMonitor.sanitizeHost("Oracle-M5.local."), "Oracle-M5.local")
    XCTAssertEqual(BaristaConnectivityMonitor.sanitizeHost("fe80::1%lo0"), "")
    XCTAssertEqual(BaristaConnectivityMonitor.localHostname(from: "Oracle-M5."), "Oracle-M5.local")
    XCTAssertEqual(BaristaConnectivityMonitor.localHostname(from: "Oracle-M5.local"), "Oracle-M5.local")
    XCTAssertNil(BaristaConnectivityMonitor.localHostname(from: "Oracle M5"))
  }
}
