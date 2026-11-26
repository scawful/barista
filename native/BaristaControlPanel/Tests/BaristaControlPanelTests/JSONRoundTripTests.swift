import Foundation
import XCTest
@testable import BaristaControlPanelCore

/// Parse then serialize must give back the same bytes for every writer that
/// touches state.json and dock.json (Objective-C, Swift, Python, Lua, jq).
final class JSONRoundTripTests: XCTestCase {
  /// `%u` stands for a JSON `\\u` escape, so the source holds no escape a tool might decode.
  private func escaped(_ text: String) -> String {
    text.replacingOccurrences(of: "%u", with: "\\u")
  }

  private func assertRoundTrip(_ text: String, file: StaticString = #filePath, line: UInt = #line) throws {
    let parsed = try JSONParser.parse(text)
    let output = JSONSerializer.string(parsed.value, style: parsed.style)
    XCTAssertEqual(output, text, file: file, line: line)
  }

  private func assertRoundTrip(_ data: Data, file: StaticString = #filePath, line: UInt = #line) throws {
    let parsed = try JSONParser.parse(data)
    let output = JSONSerializer.data(parsed.value, style: parsed.style)
    XCTAssertEqual(String(decoding: output, as: UTF8.self), String(decoding: data, as: UTF8.self),
                   file: file, line: line)
  }

  private let sample: [String: Any] = [
    "appearance": ["bar_height": 28, "bar_color": "0xC021162F", "widget_scale": 1.05, "font_text": "Source Code Pro"],
    "menus": ["apple": ["items": [:], "sections": [] as [Any]]],
    "paths": ["scripts_dir": "~/.config/sketchybar/scripts", "code_dir": "/Users/x/src"],
    "widgets": ["clock": true, "battery": false],
    "nothing": NSNull(),
    "icons": ["apple": "\u{F179}", "wifi": "\u{F05A9}"],
  ]

  func testNSJSONSerializationPretty() throws {
    try assertRoundTrip(try JSONSerialization.data(withJSONObject: sample, options: [.prettyPrinted]))
  }

  func testNSJSONSerializationSortedUnescapedSlashes() throws {
    try assertRoundTrip(try JSONSerialization.data(withJSONObject: sample,
                                                   options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]))
  }

  func testNSJSONSerializationCompact() throws {
    try assertRoundTrip(try JSONSerialization.data(withJSONObject: sample))
  }

  func testJSONEncoderPrettySorted() throws {
    struct Settings: Encodable {
      var icon_size = 44
      var magnification = 1.6
      var theme = "barista"
      var window_sizes: [String: String] = [:]
      var path = "/Applications/Ghostty.app"
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try assertRoundTrip(try encoder.encode(["settings": Settings()]))
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    try assertRoundTrip(try encoder.encode(["settings": Settings()]))
  }

  func testPythonCompactAndIndented() throws {
    // json.dumps(d) and json.dumps(d, indent=2), ensure_ascii default.
    try assertRoundTrip(escaped(#"{"widgets": {"clock": true, "battery": false}, "icons": {"wifi": "%udb81%udda9"}, "n": 0.25}"#))
    try assertRoundTrip("{\n  \"widgets\": {\n    \"clock\": true\n  },\n  \"empty\": {},\n  \"list\": []\n}\n")
  }

  func testLuaCompact() throws {
    try assertRoundTrip(#"{"widget_colors":[],"space_icons":{"1":"󰊠"},"bar_height":28,"blur":1.5e1}"#)
  }

  func testNumberLiteralsKeepTheirText() throws {
    try assertRoundTrip(#"{"a": 1.0, "b": 1e5, "c": -0.25, "d": 0.30000000000000004, "e": 1E-7, "f": -0}"#)
  }

  func testEscapes() throws {
    try assertRoundTrip(#"{"tab": "a\tb", "quote": "\"", "slash": "\/x", "nl": "\n", "ctl": "\u0001"}"#)
  }

  func testUnicodeDecoding() throws {
    let parsed = try JSONParser.parse(escaped(#"{"wifi": "%udb81%udda9", "apple": "%uf179"}"#))
    XCTAssertEqual(parsed.value[["wifi"]]?.stringValue, "\u{F05A9}")
    XCTAssertEqual(parsed.value[["apple"]]?.stringValue, "\u{F179}")
    XCTAssertTrue(parsed.style.asciiOnly)
  }

  func testOrderIsPreserved() throws {
    let parsed = try JSONParser.parse(#"{"z": 1, "a": 2, "m": {"y": 1, "b": 2}}"#)
    XCTAssertEqual(parsed.value.objectValue?.keys, ["z", "a", "m"])
    XCTAssertEqual(parsed.value[["m"]]?.objectValue?.keys, ["y", "b"])
  }

  func testRejectsInvalidJSON() {
    XCTAssertThrowsError(try JSONParser.parse(#"{"a": 1,}"#))
    XCTAssertThrowsError(try JSONParser.parse(#"{"a": tru}"#))
    XCTAssertThrowsError(try JSONParser.parse(#"{"a": 1} x"#))
  }

  /// Read-only: the user's real files must survive a parse/serialize cycle byte for byte.
  func testRealFilesRoundTrip() throws {
    let paths = BaristaPaths()
    var checked = 0
    for url in [paths.stateURL, paths.dockURL, paths.config("config/icon_map.json")] {
      guard let data = try? Data(contentsOf: url) else { continue }
      try assertRoundTrip(data)
      checked += 1
    }
    if checked == 0 { throw XCTSkip("No Barista files on this machine") }
  }
}

final class JSONPatchTests: XCTestCase {
  func testSetCreatesAndReplacesInPlace() throws {
    var value = try JSONParser.parse(#"{"a": {"x": 1, "y": 2}, "b": 3}"#).value
    try value.set(.int(9), at: ["a", "x"])
    try value.set(.string("new"), at: ["a", "z"])
    try value.set(.bool(true), at: ["c", "d", "e"])
    XCTAssertEqual(JSONSerializer.string(value, style: JSONStyle(pretty: false, colon: ": ", comma: ", ", trailingNewline: false)),
                   #"{"a": {"x": 9, "y": 2, "z": "new"}, "b": 3, "c": {"d": {"e": true}}}"#)
  }

  func testRemove() throws {
    var value = try JSONParser.parse(#"{"a": {"x": 1, "y": 2}}"#).value
    try value.set(nil, at: ["a", "x"])
    try value.set(nil, at: ["missing", "deep"])
    XCTAssertEqual(value[["a"]]?.objectValue?.keys, ["y"])
    XCTAssertNil(value[["missing"]])
  }

  func testEmptyArrayBecomesObject() throws {
    // Lua's encoder writes empty tables as [].
    var value = try JSONParser.parse(#"{"widget_colors": []}"#).value
    try value.set(.string("0xFF00FF00"), at: ["widget_colors", "clock"])
    XCTAssertEqual(value[["widget_colors", "clock"]]?.stringValue, "0xFF00FF00")
  }

  func testWritingBelowAScalarThrows() throws {
    var value = try JSONParser.parse(#"{"a": 5, "b": [1, 2]}"#).value
    XCTAssertThrowsError(try value.set(.int(1), at: ["a", "x"]))
    XCTAssertThrowsError(try value.set(.int(1), at: ["b", "x"]))
    XCTAssertEqual(value[["a"]], .int(5))
    XCTAssertEqual(value[["b"]]?.arrayValue?.count, 2)
  }

  func testNumbersCompareByValue() {
    XCTAssertEqual(JSONValue.number(JSONNumber(literal: "1.0")), JSONValue.number(JSONNumber(literal: "1")))
    XCTAssertEqual(JSONValue.double(28, integer: true), .number(JSONNumber(literal: "28")))
    XCTAssertEqual(JSONValue.double(0.25).doubleValue, 0.25)
  }
}
