import XCTest
@testable import BaristaCore

final class TokenUsageTests: XCTestCase {
  func testClaudeStreamingAndCacheWrites() {
    var known = TokenUsage()
    let first = TokenUsage.claude(["input_tokens": 2, "output_tokens": 6,
                                  "cache_creation_input_tokens": 55, "cache_read_input_tokens": 11])
    XCTAssertEqual(known.delta(to: first).total, 74)
    XCTAssertEqual(known.delta(to: first).total, 0)
    XCTAssertEqual(known.delta(to: TokenUsage(input: 2, output: 9)).total, 3)
    XCTAssertEqual(known.total, 77)
    XCTAssertEqual(TokenUsage.claude(["input_tokens": -1, "output_tokens": true]).total, 0)
  }

  func testCodexReplaysResetsAndOverlappingCache() {
    var totals = TokenUsage()
    let event = ["total_token_usage": ["input_tokens": 1000, "cached_input_tokens": 600, "output_tokens": 200]]
    XCTAssertEqual(totals.codexDelta(event), TokenUsage(input: 400, output: 200, read: 600))
    XCTAssertEqual(totals.codexDelta(event).total, 0)
    XCTAssertEqual(totals.codexDelta(["total_token_usage": ["input_tokens": 10, "output_tokens": 1]]).total, 11)
    XCTAssertEqual(totals.codexDelta(["last_token_usage": ["input_tokens": 90, "cached_input_tokens": 100]]).total, 90)
  }

  func testFirstCumulativeReadingMayIncludePreexistingHistory() {
    var totals = TokenUsage()
    let event = ["total_token_usage": ["input_tokens": 1_000_000, "output_tokens": 200_000],
                 "last_token_usage": ["input_tokens": 40, "output_tokens": 6, "cached_input_tokens": 10]]
    XCTAssertEqual(totals.codexDelta(event), TokenUsage(input: 30, output: 6, read: 10))
    XCTAssertEqual(totals.codexDelta(event).total, 0)
  }
}
