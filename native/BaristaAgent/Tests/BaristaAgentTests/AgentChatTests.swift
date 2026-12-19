import BaristaCore
import XCTest
@testable import barista_agent

final class AgentChatTests: XCTestCase {
  private func line(_ id: String, _ role: String, _ text: String) -> SessionTranscriptLine {
    SessionTranscriptLine(id: id, role: role, text: text, time: "", model: "")
  }

  func testToolMarkersFoldIntoOneRow() {
    let chunks = TranscriptChunk.chunks([
      line("1", "assistant", "Reading the file.\n[tool: Read]"),
      line("2", "assistant", "[tool: Bash]"),
      line("3", "assistant", "[tool: Bash]"),
      line("4", "assistant", "Done."),
    ])
    XCTAssertEqual(chunks.map(\.kind), [.assistant, .tools(["Read", "Bash", "Bash"]), .assistant])
    XCTAssertEqual(chunks.first?.text, "Reading the file.")
  }

  func testHarnessTextIsANoteNotTheUser() {
    let chunks = TranscriptChunk.chunks([
      line("1", "user", "Tool loaded."),
      line("2", "user", "<system-reminder>x</system-reminder>"),
      line("3", "user", "Extend BaristaAgent"),
    ])
    XCTAssertEqual(chunks.map(\.kind), [.note, .note, .user])
  }

  func testRepeatedBlocksShowOnceAndEnvironmentNotesAreNotes() {
    let chunks = TranscriptChunk.chunks([
      line("1", "assistant", "Rebuilt."),
      line("2", "assistant", "[tool: Bash]"),
      line("3", "assistant", "Rebuilt."),
      line("4", "assistant", "# Environment update\n - Primary working directory: /tmp"),
    ])
    XCTAssertEqual(chunks.map(\.kind), [.assistant, .tools(["Bash"]), .note])
  }

  func testAgyToolLinesBecomeToolRows() {
    let chunks = TranscriptChunk.chunks([
      line("1", "tool", "Tools: view_file, run_command"),
      line("2", "system", "Waiting for user input"),
    ])
    XCTAssertEqual(chunks.map(\.kind), [.tools(["view_file", "run_command"]), .note])
  }

  func testProviderStylesCoverEveryHarness() {
    XCTAssertEqual(AgentProviderStyle.of("claude").key, "claude")
    XCTAssertEqual(AgentProviderStyle.of("Claude-Coordinator").key, "claude")
    XCTAssertEqual(AgentProviderStyle.of("codex").key, "codex")
    XCTAssertEqual(AgentProviderStyle.of("agy-sdk").key, "agy")
    XCTAssertEqual(AgentProviderStyle.of("gemini").key, "gemini")
    XCTAssertEqual(AgentProviderStyle.of("cursor").key, "cursor")
    XCTAssertEqual(AgentProviderStyle.of("local").key, "local")
    XCTAssertEqual(AgentProviderStyle.of("scawful").key, "you")
  }

  func testAgentsRequestParses() {
    let url = HubApp.request("agents")
    XCTAssertEqual(url.scheme, HubApp.scheme)
    XCTAssertEqual(url.host, "agents")
  }

  func testSpeakerNameShowsOncePerRunAndNotesHideByDefault() {
    let chunks = TranscriptChunk.chunks([
      line("1", "user", "Fix the build"),
      line("2", "assistant", "Looking.\n[tool: Read]"),
      line("3", "assistant", "Found it."),
      line("4", "user", "Tool loaded."),
      line("5", "assistant", "Fixed."),
      line("6", "user", "Thanks"),
    ])
    let hidden = TranscriptChunk.rows(chunks, notes: false)
    XCTAssertEqual(hidden.map(\.header), [true, true, false, false, false, true])
    XCTAssertFalse(hidden.contains { $0.chunk.kind == .note })
    let shown = TranscriptChunk.rows(chunks, notes: true)
    XCTAssertEqual(shown.count, hidden.count + 1)
  }

  func testIdleDaysReadLeniently() {
    let store = UserDefaults(suiteName: "AgentChatTests-\(UUID().uuidString)")!
    XCTAssertEqual(AgentChatKeys.idleDays(store), AgentChatKeys.defaultIdleDays)
    store.set(30, forKey: AgentChatKeys.idleDays)
    XCTAssertEqual(AgentChatKeys.idleDays(store), 30)
    store.set(13, forKey: AgentChatKeys.idleDays)
    XCTAssertEqual(AgentChatKeys.idleDays(store), AgentChatKeys.defaultIdleDays)
    store.set(0, forKey: AgentChatKeys.idleDays)
    XCTAssertEqual(AgentChatKeys.idleDays(store), 0)
    XCTAssertTrue(AgentChatKeys.preferDirect(store))
    store.set("codex\ncursor", forKey: AgentChatKeys.hiddenProviders)
    XCTAssertEqual(AgentChatKeys.hiddenProviders(store), ["codex", "cursor"])
  }

  @MainActor
  func testModeIsKeptAndUnknownModeFallsBackToChat() {
    let store = UserDefaults(suiteName: "AgentChatTests-\(UUID().uuidString)")!
    XCTAssertEqual(AgentChatModel(store: store).mode, .chat)
    AgentChatModel(store: store).mode = .fleet
    XCTAssertEqual(AgentChatModel(store: store).mode, .fleet)
    store.set("kanban", forKey: AgentChatKeys.mode)
    XCTAssertEqual(AgentChatModel(store: store).mode, .chat)
    XCTAssertEqual(AgentChatMode.allCases.map(\.number), [1, 2, 3, 4])
  }

  @MainActor
  func testStatusBoardAlwaysHasThreeColumns() {
    let model = AgentChatModel(store: UserDefaults(suiteName: "AgentChatTests-\(UUID().uuidString)")!)
    XCTAssertEqual(model.boardColumns(.status).map(\.id), ["needs", "working", "idle"])
    XCTAssertTrue(model.boardColumns(.provider).isEmpty)
  }

  func testTokenCountsAreShort() {
    XCTAssertEqual(ChatTokenCount.short(845), "845")
    XCTAssertEqual(ChatTokenCount.short(12_400), "12K")
    XCTAssertEqual(ChatTokenCount.short(1_240_000), "1.2M")
    XCTAssertEqual(ChatTokenCount.short(3_400_000_000), "3.4B")
  }
}
