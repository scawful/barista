import Foundation
import XCTest
@testable import barista_agent

final class HubTests: XCTestCase {
  private var folder: URL!

  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("barista-hub-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: folder)
  }

  // MARK: Decoding

  private let full = """
  {"generated_at": "2026-11-23T10:00:00Z",
   "afs": [{"time": "2026-11-23T09:58:00.123456+00:00", "project": "barista", "kind": "handoff",
            "title": "Hub page", "path": "~/src/lab/barista/.context/handoffs/hub.md", "agent": "claude"},
           {"time": 1763891000, "project": "oracle", "kind": "message", "title": "Ping", "path": "/tmp/m.json",
            "agent": "codex"}],
   "handoffs": [{"time": "2026-11-23T08:00:00Z", "project": "barista", "title": "Dock polish",
                 "path": "/tmp/dock.md", "from": "codex", "status": "open"},
                {"time": "2026-11-22T08:00:00Z", "project": "oracle", "title": "Old", "path": "/tmp/old.md",
                 "from": "gemini", "status": "acked"}],
   "review": [{"time": "2026-11-23T07:00:00Z", "project": "afs", "title": "Spec", "path": "/tmp/spec.md",
               "reason": "draft ready"}],
   "agents": [{"name": "claude-1", "app": "claude", "status": "working", "title": "Hub", "cwd": "~/src/lab",
               "updated": "2026-11-23T09:59:00Z", "path": ""},
              {"name": "codex-2", "app": "codex", "status": "waiting", "title": "Approve?", "cwd": "/tmp",
               "updated": "2026-11-23T09:30:00Z", "path": "/tmp/codex.jsonl"},
              {"name": "agy", "app": "agy", "status": "done", "title": "", "cwd": "", "updated": null, "path": ""}],
   "tokens": {"today": {"input": 1000, "output": 200, "cache_read": 50000, "cache_write": 3000,
                        "total": 54200, "cost_usd": 1.25},
              "week": {"input": 9000, "output": 2000, "cache_read": 900000, "cache_write": 40000, "cost_usd": null},
              "by_app": [{"app": "claude", "today": 50000, "week": 800000},
                         {"app": "codex", "today": {"total": 4200}, "week": {"total": 151000}}],
              "by_model": [{"model": "claude-opus-5-5", "week": 700000}],
              "daily": [{"date": "2026-11-22", "total": 400000}, {"date": "2026-11-23", "total": 54200}]},
   "errors": ["cursor: no database"],
   "future_key": {"ignored": true}}
  """

  func testDecodesAFullSnapshot() throws {
    let snapshot = try HubSnapshot.decode(Data(full.utf8))
    let home = FileManager.default.homeDirectoryForCurrentUser.path

    XCTAssertEqual(snapshot.generatedAt, Date(timeIntervalSince1970: 1_795_428_000))
    XCTAssertEqual(snapshot.afs.count, 2)
    XCTAssertEqual(snapshot.afs[0].path, home + "/src/lab/barista/.context/handoffs/hub.md")
    XCTAssertEqual(snapshot.afs[0].time, Date(timeIntervalSince1970: 1_795_427_880))
    XCTAssertEqual(snapshot.afs[0].symbol, "arrow.right.circle")
    XCTAssertEqual(snapshot.afs[1].time, Date(timeIntervalSince1970: 1_763_891_000))
    XCTAssertEqual(snapshot.afs[1].symbol, "bubble.left")

    XCTAssertEqual(snapshot.handoffs.map(\.title), ["Dock polish", "Old"])
    XCTAssertEqual(snapshot.handoffs.map(\.isOpen), [true, false])
    XCTAssertEqual(snapshot.review.first?.reason, "draft ready")

    XCTAssertEqual(snapshot.agents.map(\.app), [.claude, .codex, .agy])
    XCTAssertEqual(snapshot.agents.map(\.status), [.working, .waiting, .done])
    XCTAssertEqual(snapshot.agents[0].cwd, home + "/src/lab")
    XCTAssertEqual(snapshot.agents[0].target, home + "/src/lab")
    XCTAssertEqual(snapshot.agents[1].target, "/tmp/codex.jsonl")
    XCTAssertNil(snapshot.agents[2].updated)
    XCTAssertEqual(snapshot.agents[2].shownTitle, "agy")

    let tokens = snapshot.tokens
    XCTAssertEqual(tokens.today.total, 54200)
    XCTAssertEqual(tokens.today.cost, 1.25)
    XCTAssertEqual(tokens.today.cacheRead, 50000)
    // A missing total is the sum of the parts; a null cost stays unknown.
    XCTAssertEqual(tokens.week.total, 951_000)
    XCTAssertNil(tokens.week.cost)
    XCTAssertEqual(tokens.byApp.map(\.app), ["claude", "codex"])
    XCTAssertEqual(tokens.byApp.map(\.today.total), [50000, 4200])
    XCTAssertEqual(tokens.byApp.map(\.week.total), [800_000, 151_000])
    XCTAssertEqual(tokens.byModel.first?.week.total, 700_000)
    XCTAssertEqual(tokens.daily.count, 2)
    XCTAssertFalse(tokens.isEmpty)
    XCTAssertEqual(snapshot.errors, ["cursor: no database"])
  }

  func testDecodesSparseAndMistypedFieldsLeniently() throws {
    let sparse = """
    {"afs": "not a list",
     "handoffs": [1, "two", {"title": 5, "status": "Open"}],
     "agents": [{"app": "Mystery", "status": "WAITING"}, {"status": true}],
     "tokens": {"today": 1200, "week": {"input": "100", "output": 50}, "daily": [{"date": "bad"}, {"total": 4}]},
     "errors": "one problem"}
    """
    let snapshot = try HubSnapshot.decode(Data(sparse.utf8))
    XCTAssertTrue(snapshot.afs.isEmpty)
    XCTAssertEqual(snapshot.handoffs.count, 1)
    XCTAssertEqual(snapshot.handoffs[0].title, "5")
    XCTAssertTrue(snapshot.handoffs[0].isOpen)
    XCTAssertEqual(snapshot.handoffs[0].path, "")
    XCTAssertNil(snapshot.handoffs[0].url)
    XCTAssertEqual(snapshot.agents.map(\.app), [.other, .other])
    XCTAssertEqual(snapshot.agents.map(\.status), [.waiting, .idle])
    XCTAssertEqual(snapshot.tokens.today.total, 1200)
    XCTAssertFalse(snapshot.tokens.today.hasSplit)
    XCTAssertEqual(snapshot.tokens.week.total, 150)
    XCTAssertTrue(snapshot.tokens.daily.isEmpty)
    XCTAssertEqual(snapshot.errors, ["one problem"])

    XCTAssertEqual(try HubSnapshot.decode(Data("{}".utf8)), HubSnapshot())
    XCTAssertTrue(try HubSnapshot.decode(Data("{}".utf8)).tokens.isEmpty)
  }

  func testOutputThatIsNotAnObjectThrows() {
    XCTAssertThrowsError(try HubSnapshot.decode(Data("Traceback (most recent call last):\n  boom".utf8))) {
      XCTAssertEqual($0 as? HubSnapshot.DecodeError, .notJSON("Traceback (most recent call last):"))
    }
    XCTAssertThrowsError(try HubSnapshot.decode(Data())) {
      XCTAssertEqual($0 as? HubSnapshot.DecodeError, .notJSON(""))
    }
    XCTAssertThrowsError(try HubSnapshot.decode(Data("[1, 2]".utf8))) {
      XCTAssertEqual($0 as? HubSnapshot.DecodeError, .notAnObject)
    }
  }

  func testTimesInEveryShapeTheScriptMightWrite() {
    let utc = Date(timeIntervalSince1970: 1_795_428_000)  // 2026-11-23T10:00:00Z
    XCTAssertEqual(HubTime.parse("2026-11-23T10:00:00Z"), utc)
    XCTAssertEqual(HubTime.parse("2026-11-23T10:00:00.654321+00:00"), utc)
    XCTAssertEqual(HubTime.parse("2026-11-23T11:00:00+01:00"), utc)
    XCTAssertEqual(HubTime.parse(1_795_428_000), utc)
    XCTAssertEqual(HubTime.parse(1_795_428_000_000), utc)
    XCTAssertEqual(HubTime.parse("1795428000"), utc)

    var local = DateComponents()
    local.year = 2026; local.month = 11; local.day = 23; local.hour = 10
    let naive = Calendar.current.date(from: local)
    XCTAssertEqual(HubTime.parse("2026-11-23T10:00:00"), naive)
    XCTAssertEqual(HubTime.parse("2026-11-23 10:00:00.5"), naive)
    XCTAssertEqual(HubTime.parse("2026-11-23"), Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 23)))

    XCTAssertNil(HubTime.parse(nil))
    XCTAssertNil(HubTime.parse(""))
    XCTAssertNil(HubTime.parse("yesterday"))
    XCTAssertNil(HubTime.parse(true))
  }

  // MARK: Derived data

  func testNeedsPutWaitingSessionsFirstThenNewestAndHonorDismissals() throws {
    let snapshot = try HubSnapshot.decode(Data(full.utf8))
    let needs = snapshot.needs()
    XCTAssertEqual(needs.map(\.id).count, 3)
    guard case .agent(let agent) = needs[0] else { return XCTFail("a waiting session comes first") }
    XCTAssertEqual(agent.name, "codex-2")
    guard case .handoff(let handoff) = needs[1] else { return XCTFail("the open handoff is newer than the review") }
    XCTAssertEqual(handoff.title, "Dock polish")
    guard case .review = needs[2] else { return XCTFail("then the review") }

    let dismissed = snapshot.needs(dismissed: [snapshot.handoffs[0].key, snapshot.review[0].key])
    XCTAssertEqual(dismissed.count, 1)
    XCTAssertEqual(dismissed.first?.time, agent.updated)
  }

  func testAgentsGroupByAppThenStatusThenNewest() {
    let older = Date(timeIntervalSince1970: 100)
    let newer = Date(timeIntervalSince1970: 200)
    let agents = [
      HubAgent(id: 0, name: "c-idle", app: .codex, status: .idle, updated: newer),
      HubAgent(id: 1, name: "a-old", app: .claude, status: .working, updated: older),
      HubAgent(id: 2, name: "a-new", app: .claude, status: .working, updated: newer),
      HubAgent(id: 3, name: "a-wait", app: .claude, status: .waiting, updated: older),
      HubAgent(id: 4, name: "x", app: .other, status: .done),
    ]
    let groups = HubAgent.grouped(agents)
    XCTAssertEqual(groups.map(\.app), [.claude, .codex, .other])
    XCTAssertEqual(groups[0].agents.map(\.name), ["a-wait", "a-new", "a-old"])
    XCTAssertEqual(HubAgentApp.title("agy"), "agy")
    XCTAssertEqual(HubAgentApp.title("windsurf"), "windsurf")
  }

  func testLastDaysFillsGapsAndAddsRepeats() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    func day(_ d: Int) -> Date { calendar.date(from: DateComponents(year: 2026, month: 11, day: d))! }
    let days = [HubTokens.Day(date: day(23), total: 5), HubTokens.Day(date: day(20), total: 2),
                HubTokens.Day(date: day(20), total: 3), HubTokens.Day(date: day(1), total: 99)]
    let shown = HubTokens.lastDays(days, count: 5, calendar: calendar)
    XCTAssertEqual(shown.map(\.date), (19...23).map(day))
    XCTAssertEqual(shown.map(\.total), [0, 5, 0, 0, 5])
    XCTAssertTrue(HubTokens.lastDays([], calendar: calendar).isEmpty)
    XCTAssertEqual(HubTokens.lastDays(days, calendar: calendar).count, 14)
  }

  func testColumnsFollowTheWidth() {
    XCTAssertEqual(HubLayout.columns(width: 600).count, 1)
    XCTAssertEqual(HubLayout.columns(width: 900).count, 2)
    XCTAssertEqual(HubLayout.columns(width: 1400).count, 3)
    for width in [600, 900, 1400] as [CGFloat] {
      XCTAssertEqual(Set(HubLayout.columns(width: width).flatMap { $0 }), Set(HubSection.allCases))
      XCTAssertEqual(HubLayout.columns(width: width).flatMap { $0 }.count, HubSection.allCases.count)
    }
  }

  // MARK: Formatting

  func testTokenCounts() {
    XCTAssertEqual(HubFormat.count(0), "0")
    XCTAssertEqual(HubFormat.count(42), "42")
    XCTAssertEqual(HubFormat.count(999), "999")
    XCTAssertEqual(HubFormat.count(999.6), "1K")
    XCTAssertEqual(HubFormat.count(1_000), "1K")
    XCTAssertEqual(HubFormat.count(1_250), "1.3K")
    XCTAssertEqual(HubFormat.count(12_345), "12K")
    XCTAssertEqual(HubFormat.count(340_000), "340K")
    XCTAssertEqual(HubFormat.count(999_999), "1M")
    XCTAssertEqual(HubFormat.count(1_234_567), "1.2M")
    XCTAssertEqual(HubFormat.count(56_000_000), "56M")
    XCTAssertEqual(HubFormat.count(3_400_000_000), "3.4B")
    XCTAssertEqual(HubFormat.count(-1_500), "-1.5K")
    XCTAssertEqual(HubFormat.count(.nan), "–")
  }

  func testCosts() {
    XCTAssertEqual(HubFormat.cost(0), "$0.00")
    XCTAssertEqual(HubFormat.cost(0.004), "<$0.01")
    XCTAssertEqual(HubFormat.cost(1.25), "$1.25")
    XCTAssertEqual(HubFormat.cost(99.5), "$99.50")
    XCTAssertTrue(HubFormat.cost(1234.4).hasPrefix("$1"))
    XCTAssertTrue(HubFormat.cost(1234.4).hasSuffix("234"))
  }

  func testAges() {
    let now = Date(timeIntervalSince1970: 1_795_428_000)
    XCTAssertEqual(HubFormat.age(now.addingTimeInterval(-10), now: now), "now")
    XCTAssertEqual(HubFormat.age(now.addingTimeInterval(30), now: now), "now")
    XCTAssertEqual(HubFormat.age(now.addingTimeInterval(-50), now: now), "1m")
    XCTAssertEqual(HubFormat.age(now.addingTimeInterval(-125), now: now), "2m")
    XCTAssertEqual(HubFormat.age(now.addingTimeInterval(-3 * 3600 - 59), now: now), "3h")
    XCTAssertEqual(HubFormat.age(now.addingTimeInterval(-2 * 86_400), now: now), "2d")
    XCTAssertFalse(HubFormat.age(now.addingTimeInterval(-30 * 86_400), now: now).hasSuffix("d"))
  }

  // MARK: Shown to you

  func testRecordPutsNewestFirstAndMovesARepeatToTheTop() throws {
    let file = folder.appendingPathComponent("state/shown.json")
    let start = Date(timeIntervalSince1970: 1_795_428_000)
    try ShownItems.record(path: "/tmp/a.md", note: "first", from: "codex", file: file, now: start)
    try ShownItems.record(path: "~/b.png", note: nil, from: nil, file: file, now: start.addingTimeInterval(1))
    try ShownItems.record(path: "/tmp/a.md", note: " again ", from: "claude", file: file, now: start.addingTimeInterval(2))

    let items = ShownItems.load(file)
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    XCTAssertEqual(items.map(\.path), ["/tmp/a.md", home + "/b.png"])
    XCTAssertEqual(items[0].note, "again")
    XCTAssertEqual(items[0].from, "claude")
    XCTAssertEqual(items[0].time?.timeIntervalSince1970 ?? 0, start.timeIntervalSince1970 + 2, accuracy: 0.01)
    XCTAssertEqual(items[1].note, "")
    XCTAssertNotEqual(items[0].id, items[1].id)

    // The file is the documented shape.
    let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]]
    XCTAssertEqual(Set(raw?.first?.keys ?? [:].keys), ["id", "time", "path", "note", "from"])
  }

  func testRecordKeepsTheNewestHundred() throws {
    let file = folder.appendingPathComponent("shown.json")
    let start = Date(timeIntervalSince1970: 1_795_428_000)
    for index in 0..<(ShownItems.limit + 5) {
      try ShownItems.record(path: "/tmp/file-\(index).md", file: file, now: start.addingTimeInterval(Double(index)))
    }
    let items = ShownItems.load(file)
    XCTAssertEqual(items.count, ShownItems.limit)
    XCTAssertEqual(items.first?.path, "/tmp/file-104.md")
    XCTAssertEqual(items.last?.path, "/tmp/file-5.md")
  }

  func testStoreReloadsWhenTheFileChangesAndRemovesAndClears() throws {
    let file = folder.appendingPathComponent("shown.json")
    let store = ShownItems(url: file)
    XCTAssertTrue(store.items.isEmpty)

    try ShownItems.record(path: "/tmp/one.md", note: "look", from: "codex", file: file)
    store.reload()
    XCTAssertEqual(store.items.map(\.path), ["/tmp/one.md"])
    try ShownItems.record(path: "/tmp/two.md", file: file)
    store.reload()
    XCTAssertEqual(store.items.map(\.path), ["/tmp/two.md", "/tmp/one.md"])

    store.remove(store.items[0].id)
    XCTAssertEqual(store.items.map(\.path), ["/tmp/one.md"])
    XCTAssertEqual(ShownItems.load(file).map(\.path), ["/tmp/one.md"])

    store.clear()
    XCTAssertTrue(store.items.isEmpty)
    XCTAssertTrue(ShownItems.load(file).isEmpty)
  }

  func testLoadSkipsEntriesWithoutAPathAndToleratesGarbage() throws {
    let file = folder.appendingPathComponent("shown.json")
    try Data("""
    [{"path": "/tmp/kept.md", "time": 1763892000, "note": 7},
     {"note": "no path"}, "text", 3,
     {"id": "x", "path": "/tmp/second.md", "time": "never"}]
    """.utf8).write(to: file)
    let items = ShownItems.load(file)
    XCTAssertEqual(items.map(\.path), ["/tmp/kept.md", "/tmp/second.md"])
    XCTAssertEqual(items[0].note, "7")
    XCTAssertFalse(items[0].id.isEmpty)
    XCTAssertEqual(items[1].id, "x")
    XCTAssertNil(items[1].time)

    try Data("not json".utf8).write(to: file)
    XCTAssertTrue(ShownItems.load(file).isEmpty)
    XCTAssertTrue(ShownItems.load(folder.appendingPathComponent("missing.json")).isEmpty)
  }

  // MARK: Running the script

  private func script(_ body: String) throws -> URL {
    let url = folder.appendingPathComponent("hub-\(UUID().uuidString).py")
    try Data(body.utf8).write(to: url)
    return url
  }

  func testMissingScriptIsAFailureNotACrash() {
    let missing = folder.appendingPathComponent("agent_hub.py")
    XCTAssertEqual(HubFeed.load(script: missing, timeout: 2).failure, .missing(missing.path))
  }

  func testScriptOutputIsDecoded() throws {
    let url = try script("import json\nprint(json.dumps({'agents': [{'name': 'n', 'status': 'working'}]}))\n")
    let snapshot = try HubFeed.load(script: url, timeout: 8).get()
    XCTAssertEqual(snapshot.agents.map(\.status), [.working])
  }

  func testBadOutputAndFailuresSayWhy() throws {
    let garbage = try script("print('hello')\n")
    XCTAssertEqual(HubFeed.load(script: garbage, timeout: 8).failure, .bad(.notJSON("hello")))

    let crash = try script("raise SystemExit('no afs root')\n")
    XCTAssertEqual(HubFeed.load(script: crash, timeout: 8).failure, .failed(1, "no afs root"))

    // JSON printed before a failing exit is kept, and the failure joins its errors.
    let partial = try script("import sys\nprint('{\"errors\": [\"a\"]}')\nsys.exit('b broke')\n")
    XCTAssertEqual(try HubFeed.load(script: partial, timeout: 8).get().errors, ["a", "b broke"])
  }

  func testSlowScriptTimesOut() throws {
    let slow = try script("import time\ntime.sleep(30)\n")
    let started = Date()
    XCTAssertEqual(HubFeed.load(script: slow, timeout: 0.5).failure, .timedOut(0.5))
    XCTAssertLessThan(Date().timeIntervalSince(started), 5)
  }

  func testScriptEnvironmentFindsHomebrewTools() {
    let environment = HubFeed.environment(["PATH": "/usr/bin:/bin", "HOME": "/x"])
    let path = environment["PATH"]?.split(separator: ":").map(String.init) ?? []
    XCTAssertEqual(path.first, "/opt/homebrew/bin")
    XCTAssertEqual(Set(path).count, path.count)
    XCTAssertTrue(path.contains("/usr/bin"))
    XCTAssertEqual(environment["PYTHONIOENCODING"], "utf-8")
    XCTAssertEqual(environment["HOME"], "/x")
  }

  func testNeedsDeduplicatesSharedHandoffAndReviewAndSupportsBoardInboxSymbols() throws {
    let payload = """
    {"afs": [{"kind": "board", "title": "Board", "path": "/tmp/board.md"},
             {"kind": "inbox", "title": "Inbox", "path": "/tmp/inbox.md"}],
     "handoffs": [{"time": "2026-11-23T08:00:00Z", "project": "barista", "title": "Dock",
                   "path": "/tmp/shared.md", "from": "codex", "status": "open"}],
     "review": [{"time": "2026-11-23T08:00:00Z", "project": "barista", "title": "Dock",
                 "path": "/tmp/shared.md", "reason": "handoff open"}],
     "agents": [{"name": "Agy Session", "app": "agy", "status": "waiting", "title": "Pick option?",
                 "needs": "Pick option?", "focus": "agent_sessions.py focus agy:1"}]}
    """
    let snapshot = try HubSnapshot.decode(Data(payload.utf8))
    XCTAssertEqual(snapshot.afs.map(\.symbol), ["rectangle.3.group", "tray"])
    XCTAssertEqual(snapshot.agents.first?.needs, "Pick option?")
    XCTAssertEqual(snapshot.agents.first?.focus, "agent_sessions.py focus agy:1")

    let needs = snapshot.needs()
    XCTAssertEqual(needs.count, 2, "open handoff shared with review must not appear twice")
    let afterDismiss = snapshot.needs(dismissed: [snapshot.handoffs[0].key])
    XCTAssertEqual(afterDismiss.count, 1, "dismissing the handoff key also dismisses its review counterpart")
  }

  func testFeedPassesNoCacheWhenRequested() throws {
    let url = try script("import json, sys\nprint(json.dumps({'errors': sys.argv[1:]}))\n")
    let cached = try HubFeed.load(script: url, timeout: 8, noCache: false).get()
    XCTAssertEqual(cached.errors, [])
    let forced = try HubFeed.load(script: url, timeout: 8, noCache: true).get()
    XCTAssertEqual(forced.errors, ["--no-cache"])
  }

  func testDecodesLocalManagedRunsProvidersAndApprovalRequestID() throws {
    XCTAssertEqual(HubAgentApp.title("local"), "Local AI")
    let payload = """
    {"review": [{"time": "2026-11-23T11:00:00Z", "project": "afs", "title": "Push branch",
                 "path": "/tmp/approvals.sqlite3", "reason": "approval pending: git_push",
                 "request_id": "req_hub_99"}],
     "agents": [{"name": "Run 1", "app": "local", "status": "waiting", "title": "Refactor helper",
                 "needs": "Waiting for follow-up", "cwd": "~/src/lab/barista",
                 "run_id": "local-20261123-abc123", "tmux": "barista-local-20261123-abc123"}],
     "providers": [{"id": "agy-sdk", "label": "Antigravity SDK", "available": true,
                    "detail": "Ready (Gemini API)", "kind": "sdk"},
                   {"id": "local", "label": "Local AI", "available": false,
                    "detail": "Start LM Studio or Ollama", "kind": "local"}]}
    """
    let snapshot = try HubSnapshot.decode(Data(payload.utf8))
    XCTAssertEqual(snapshot.review.first?.requestID, "req_hub_99")
    XCTAssertEqual(snapshot.agents.first?.app, .local)
    XCTAssertEqual(snapshot.agents.first?.app.title, "Local AI")
    XCTAssertTrue(snapshot.agents.first?.isManaged == true)
    XCTAssertEqual(snapshot.agents.first?.runID, "local-20261123-abc123")
    XCTAssertEqual(snapshot.agents.first?.tmux, "barista-local-20261123-abc123")
    XCTAssertEqual(snapshot.providers.map(\.id), ["agy-sdk", "local"])
    XCTAssertEqual(snapshot.providers.map(\.available), [true, false])
    XCTAssertEqual(snapshot.providers.first?.title, "Antigravity SDK")
  }
}

private extension Result {
  var failure: Failure? {
    if case .failure(let failure) = self { return failure }
    return nil
  }
}
