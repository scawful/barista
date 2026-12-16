import XCTest
@testable import BaristaCore

final class PlanTests: XCTestCase {
  let now = Date(timeIntervalSince1970: 1_800_000_000)

  func read(_ limits: String, age: Double = 0, kind: String = "event_msg") -> CodexQuotaEntry? {
    let data = Data(#"{"type":"\#(kind)","payload":{"rate_limits":\#(limits)}}"#.utf8)
    return CodexQuotaEntry.reading(data, modified: now.addingTimeInterval(-age), now: now)?.1
  }

  func testWeeklyOnlyPrimaryAndOldClientCompatibility() throws {
    let q = try XCTUnwrap(read(#"{"limit_id":"codex","primary":{"used_percent":59,"window_minutes":10080,"resets_at":1800000010}}"#))
    XCTAssertEqual(q.compactLabel(at: now), "7d 41% left")
    XCTAssertNil(q.primaryUsedPercent)
    XCTAssertEqual(q.secondaryRemainingPercent, 41)
    let reopened = try JSONDecoder().decode(CodexQuotaEntry.self, from: JSONEncoder().encode(q))
    XCTAssertEqual(reopened, q)
    XCTAssertNil(reopened.compactLabel(at: now.addingTimeInterval(10)))
  }

  func testTwoWindowsAndLegacy() {
    let q = read(#"{"primary":{"used_percent":99.6,"window_minutes":300},"secondary":{"used_percent":0,"window_minutes":10080}}"#)
    XCTAssertEqual(q?.compactLabel(at: now), "5h <1% left · 7d 100% left")
    XCTAssertEqual(CodexQuotaEntry(primaryUsedPercent: 8).compactLabel(), "Plan 92% left")
    XCTAssertEqual(read(#"{"primary":{"used_percent":100,"window_minutes":90}}"#)?.compactLabel(at: now), "90m 0% left")
  }

  func testInvalidExpiredAndUnrelated() {
    let q = #"{"primary":{"used_percent":10}}"#
    XCTAssertNil(read(q, age: 3601))
    XCTAssertNil(read(q, kind: "response_item"))
    XCTAssertNil(read(#"{"primary":{"used_percent":true}}"#))
    XCTAssertNil(read(#"{"primary":{"used_percent":110}}"#))
    XCTAssertNil(read(#"{"limit_id":"other","primary":{"used_percent":60}}"#))
    XCTAssertNil(read(#"{"primary":{"used_percent":60,"resets_at":1800000000}}"#))
  }
}
