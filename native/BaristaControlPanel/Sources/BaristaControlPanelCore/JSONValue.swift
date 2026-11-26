import Foundation

/// A JSON number kept as the literal text it was read as, so a value the
/// panel never touches is written back exactly (`0.080000000000000002`
/// stays as it was instead of becoming `0.08`).
public struct JSONNumber: Hashable, CustomStringConvertible {
  public let literal: String

  public init(literal: String) {
    self.literal = literal
  }

  /// `integer` writes `28`; otherwise the shortest text that reads back as `value`.
  public init(_ value: Double, integer: Bool) {
    if integer, abs(value) < 1e15 {
      literal = String(Int(value.rounded()))
    } else {
      literal = String(value)
    }
  }

  public var doubleValue: Double { Double(literal) ?? 0 }
  public var description: String { literal }
}

/// An object whose members keep the order they were read in. New members
/// are appended; replaced members keep their position.
public struct JSONObject: Equatable {
  public struct Entry: Equatable {
    public var key: String
    public var value: JSONValue

    public init(key: String, value: JSONValue) {
      self.key = key
      self.value = value
    }
  }

  public var entries: [Entry]

  public init(_ entries: [Entry] = []) {
    self.entries = entries
  }

  public init(_ pairs: KeyValuePairs<String, JSONValue>) {
    entries = pairs.map { Entry(key: $0.key, value: $0.value) }
  }

  public var keys: [String] { entries.map(\.key) }
  public var isEmpty: Bool { entries.isEmpty }

  public subscript(key: String) -> JSONValue? {
    get { entries.first { $0.key == key }?.value }
    set {
      if let index = entries.firstIndex(where: { $0.key == key }) {
        if let newValue {
          entries[index].value = newValue
        } else {
          entries.remove(at: index)
        }
      } else if let newValue {
        entries.append(Entry(key: key, value: newValue))
      }
    }
  }
}

public enum JSONValue: Equatable {
  case object(JSONObject)
  case array([JSONValue])
  case string(String)
  case number(JSONNumber)
  case bool(Bool)
  case null

  public static let emptyObject = JSONValue.object(JSONObject())

  public static func double(_ value: Double, integer: Bool = false) -> JSONValue {
    .number(JSONNumber(value, integer: integer))
  }

  public static func int(_ value: Int) -> JSONValue {
    .number(JSONNumber(literal: String(value)))
  }

  /// Numbers compare by value, so writing `28` over `28.0` is not a change.
  public static func == (lhs: JSONValue, rhs: JSONValue) -> Bool {
    switch (lhs, rhs) {
    case let (.object(a), .object(b)): return a == b
    case let (.array(a), .array(b)): return a == b
    case let (.string(a), .string(b)): return a == b
    case let (.number(a), .number(b)): return a.literal == b.literal || a.doubleValue == b.doubleValue
    case let (.bool(a), .bool(b)): return a == b
    case (.null, .null): return true
    default: return false
    }
  }

  public var objectValue: JSONObject? {
    if case let .object(object) = self { return object }
    return nil
  }

  public var arrayValue: [JSONValue]? {
    if case let .array(array) = self { return array }
    return nil
  }

  public var stringValue: String? {
    if case let .string(string) = self { return string }
    return nil
  }

  /// Booleans as written by Lua, shell scripts (`"true"`), and C helpers (`1`).
  public var boolValue: Bool? {
    switch self {
    case let .bool(value): return value
    case let .number(number): return number.doubleValue != 0
    case let .string(string):
      switch string.lowercased() {
      case "true", "yes", "on", "1": return true
      case "false", "no", "off", "0": return false
      default: return nil
      }
    default: return nil
    }
  }

  public var doubleValue: Double? {
    switch self {
    case let .number(number): return number.doubleValue
    case let .string(string): return Double(string.trimmingCharacters(in: .whitespaces))
    default: return nil
    }
  }

  /// Strings, and numbers as their literal text (order fields are sometimes either).
  public var textValue: String? {
    switch self {
    case let .string(string): return string
    case let .number(number): return number.literal
    default: return nil
    }
  }

  /// Lua's JSON encoder writes an empty table as `[]` even where an object belongs.
  public var isEmptyContainer: Bool {
    switch self {
    case let .object(object): return object.isEmpty
    case let .array(array): return array.isEmpty
    default: return false
    }
  }

  public subscript(path: [String]) -> JSONValue? {
    var current: JSONValue? = self
    for key in path {
      guard case let .object(object)? = current else { return nil }
      current = object[key]
    }
    return current
  }

  /// Sets or (with `nil`) removes the member at `path`, creating objects on
  /// the way. An empty array or `null` on the way becomes an object; any
  /// other non-object refuses, so a write never discards data.
  public mutating func set(_ value: JSONValue?, at path: [String]) throws {
    guard let key = path.first else {
      if let value { self = value }
      return
    }
    var object: JSONObject
    switch self {
    case let .object(existing):
      object = existing
    case .null, .array([]):
      guard value != nil else { return }
      object = JSONObject()
    default:
      // Removing beneath a scalar removes nothing; writing beneath one would lose it.
      guard value != nil else { return }
      throw JSONPatchError.notAnObject(path: path)
    }
    if path.count == 1 {
      object[key] = value
    } else {
      guard let existing = object[key] else {
        guard value != nil else { return }
        var child = JSONValue.null
        try child.set(value, at: Array(path.dropFirst()))
        object[key] = child
        self = .object(object)
        return
      }
      var child = existing
      do {
        try child.set(value, at: Array(path.dropFirst()))
      } catch JSONPatchError.notAnObject {
        throw JSONPatchError.notAnObject(path: path)
      }
      object[key] = child
    }
    self = .object(object)
  }
}

public enum JSONPatchError: Error, CustomStringConvertible, Equatable {
  case notAnObject(path: [String])

  public var description: String {
    switch self {
    case let .notAnObject(path):
      return "Cannot write \(path.joined(separator: ".")): a parent value is not an object"
    }
  }
}

/// A dotted key path such as `appearance.bar_height`.
public func jsonPath(_ dotted: String) -> [String] {
  dotted.split(separator: ".", omittingEmptySubsequences: true).map(String.init)
}

// MARK: - Style

/// How a file was written, detected while reading it, so a save keeps the
/// writer's formatting: NSJSONSerialization (`"key" : value`, `\/`, blank
/// line in empty containers), JSONEncoder (`"key": value`), Python
/// (`{"key": value, ...}` on one line), or Lua (`{"key":value}`).
public struct JSONStyle: Equatable {
  public var pretty: Bool
  public var indent: String
  /// Text between a key and its value, e.g. `" : "`, `": "`, or `":"`.
  public var colon: String
  /// Text after a comma on one-line files, e.g. `", "` or `","`.
  public var comma: String
  /// NSJSONSerialization writes `[\n\n    ]` for an empty container.
  public var emptyContainerBreak: Bool
  public var escapeSlashes: Bool
  /// Python's default `ensure_ascii` writes `\uXXXX` for every non-ASCII character.
  public var asciiOnly: Bool
  public var trailingNewline: Bool

  public init(pretty: Bool = true, indent: String = "  ", colon: String = ": ", comma: String = ",",
              emptyContainerBreak: Bool = false, escapeSlashes: Bool = false, asciiOnly: Bool = false,
              trailingNewline: Bool = true) {
    self.pretty = pretty
    self.indent = indent
    self.colon = colon
    self.comma = comma
    self.emptyContainerBreak = emptyContainerBreak
    self.escapeSlashes = escapeSlashes
    self.asciiOnly = asciiOnly
    self.trailingNewline = trailingNewline
  }

  public static let standard = JSONStyle()
}

// MARK: - Parser

public enum JSONParseError: Error, CustomStringConvertible, Equatable {
  case unexpectedEnd
  case unexpected(character: String, offset: Int)
  case invalidNumber(offset: Int)
  case invalidEscape(offset: Int)
  case trailingContent(offset: Int)

  public var description: String {
    switch self {
    case .unexpectedEnd: return "Unexpected end of JSON"
    case let .unexpected(character, offset): return "Unexpected \(character) at byte \(offset)"
    case let .invalidNumber(offset): return "Invalid number at byte \(offset)"
    case let .invalidEscape(offset): return "Invalid escape at byte \(offset)"
    case let .trailingContent(offset): return "Extra content after the JSON value at byte \(offset)"
    }
  }
}

public struct JSONParser {
  private let bytes: [UInt8]
  private var index = 0
  private var style = JSONStyle()
  private var sawLayout = false
  private var sawColon = false
  private var sawComma = false
  private var sawEmptyContainer = false
  private var sawNonASCIIEscape = false
  private var sawRawNonASCII = false

  public static func parse(_ data: Data) throws -> (value: JSONValue, style: JSONStyle) {
    var parser = JSONParser(bytes: Array(data))
    return try parser.parseDocument()
  }

  public static func parse(_ text: String) throws -> (value: JSONValue, style: JSONStyle) {
    try parse(Data(text.utf8))
  }

  private init(bytes: [UInt8]) {
    var bytes = bytes
    if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
    self.bytes = bytes
  }

  private mutating func parseDocument() throws -> (value: JSONValue, style: JSONStyle) {
    _ = skipWhitespace()
    let value = try parseValue()
    _ = skipWhitespace()
    guard index == bytes.count else { throw JSONParseError.trailingContent(offset: index) }
    style.trailingNewline = bytes.last == UInt8(ascii: "\n")
    style.asciiOnly = sawNonASCIIEscape && !sawRawNonASCII
    if !sawLayout { style.pretty = true }
    return (value, style)
  }

  /// Skips whitespace and returns it, for style detection.
  private mutating func skipWhitespace() -> ArraySlice<UInt8> {
    let start = index
    while index < bytes.count {
      switch bytes[index] {
      case 0x20, 0x09, 0x0A, 0x0D: index += 1
      default: return bytes[start..<index]
      }
    }
    return bytes[start..<index]
  }

  private func peek() throws -> UInt8 {
    guard index < bytes.count else { throw JSONParseError.unexpectedEnd }
    return bytes[index]
  }

  private func unexpected() -> JSONParseError {
    guard index < bytes.count else { return .unexpectedEnd }
    let scalar = Unicode.Scalar(bytes[index])
    return .unexpected(character: "'\(Character(scalar))'", offset: index)
  }

  private mutating func expect(_ literal: String) throws {
    for byte in literal.utf8 {
      guard index < bytes.count, bytes[index] == byte else { throw unexpected() }
      index += 1
    }
  }

  private mutating func parseValue() throws -> JSONValue {
    switch try peek() {
    case UInt8(ascii: "{"): return try parseObject()
    case UInt8(ascii: "["): return try parseArray()
    case UInt8(ascii: "\""): return .string(try parseString())
    case UInt8(ascii: "t"): try expect("true"); return .bool(true)
    case UInt8(ascii: "f"): try expect("false"); return .bool(false)
    case UInt8(ascii: "n"): try expect("null"); return .null
    case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"): return .number(try parseNumber())
    default: throw unexpected()
    }
  }

  /// The whitespace after `{` or `[` tells a pretty file from a one-line one.
  private mutating func noteLayout(_ whitespace: ArraySlice<UInt8>) {
    guard !sawLayout else { return }
    sawLayout = true
    if let newline = whitespace.lastIndex(of: UInt8(ascii: "\n")) {
      style.pretty = true
      let indent = whitespace[(newline + 1)...]
      style.indent = indent.isEmpty ? "  " : String(decoding: indent, as: UTF8.self)
    } else {
      style.pretty = false
    }
  }

  private mutating func noteEmpty(_ whitespace: ArraySlice<UInt8>) {
    guard !sawEmptyContainer else { return }
    sawEmptyContainer = true
    style.emptyContainerBreak = whitespace.contains(UInt8(ascii: "\n"))
  }

  private mutating func noteComma(_ whitespace: ArraySlice<UInt8>) {
    guard !sawComma else { return }
    sawComma = true
    if !whitespace.contains(UInt8(ascii: "\n")) {
      style.comma = "," + String(decoding: whitespace, as: UTF8.self)
    }
  }

  private mutating func parseObject() throws -> JSONValue {
    index += 1
    var object = JSONObject()
    let leading = skipWhitespace()
    if try peek() == UInt8(ascii: "}") {
      noteEmpty(leading)
      index += 1
      return .object(object)
    }
    noteLayout(leading)
    while true {
      guard try peek() == UInt8(ascii: "\"") else { throw unexpected() }
      let key = try parseString()
      let before = skipWhitespace()
      guard try peek() == UInt8(ascii: ":") else { throw unexpected() }
      index += 1
      let after = skipWhitespace()
      if !sawColon {
        sawColon = true
        let gap = { (ws: ArraySlice<UInt8>) in ws.contains(UInt8(ascii: "\n")) ? "" : String(decoding: ws, as: UTF8.self) }
        style.colon = gap(before) + ":" + gap(after)
      }
      object.entries.append(JSONObject.Entry(key: key, value: try parseValue()))
      _ = skipWhitespace()
      let next = try peek()
      index += 1
      if next == UInt8(ascii: "}") { return .object(object) }
      guard next == UInt8(ascii: ",") else { index -= 1; throw unexpected() }
      noteComma(skipWhitespace())
    }
  }

  private mutating func parseArray() throws -> JSONValue {
    index += 1
    var array: [JSONValue] = []
    let leading = skipWhitespace()
    if try peek() == UInt8(ascii: "]") {
      noteEmpty(leading)
      index += 1
      return .array(array)
    }
    noteLayout(leading)
    while true {
      array.append(try parseValue())
      _ = skipWhitespace()
      let next = try peek()
      index += 1
      if next == UInt8(ascii: "]") { return .array(array) }
      guard next == UInt8(ascii: ",") else { index -= 1; throw unexpected() }
      noteComma(skipWhitespace())
    }
  }

  private mutating func parseNumber() throws -> JSONNumber {
    let start = index
    func digits() -> Int {
      let from = index
      while index < bytes.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[index]) { index += 1 }
      return index - from
    }
    if bytes[index] == UInt8(ascii: "-") { index += 1 }
    guard digits() > 0 else { throw JSONParseError.invalidNumber(offset: start) }
    if index < bytes.count, bytes[index] == UInt8(ascii: ".") {
      index += 1
      guard digits() > 0 else { throw JSONParseError.invalidNumber(offset: start) }
    }
    if index < bytes.count, bytes[index] == UInt8(ascii: "e") || bytes[index] == UInt8(ascii: "E") {
      index += 1
      if index < bytes.count, bytes[index] == UInt8(ascii: "+") || bytes[index] == UInt8(ascii: "-") { index += 1 }
      guard digits() > 0 else { throw JSONParseError.invalidNumber(offset: start) }
    }
    return JSONNumber(literal: String(decoding: bytes[start..<index], as: UTF8.self))
  }

  private mutating func parseHex4() throws -> UInt32 {
    guard index + 4 <= bytes.count,
          let value = UInt32(String(decoding: bytes[index..<index + 4], as: UTF8.self), radix: 16)
    else { throw JSONParseError.invalidEscape(offset: index) }
    index += 4
    return value
  }

  private mutating func parseString() throws -> String {
    index += 1
    var buffer: [UInt8] = []
    while true {
      guard index < bytes.count else { throw JSONParseError.unexpectedEnd }
      let byte = bytes[index]
      if byte == UInt8(ascii: "\"") {
        index += 1
        return String(decoding: buffer, as: UTF8.self)
      }
      if byte >= 0x80 { sawRawNonASCII = true }
      guard byte == UInt8(ascii: "\\") else {
        buffer.append(byte)
        index += 1
        continue
      }
      let escapeOffset = index
      index += 1
      guard index < bytes.count else { throw JSONParseError.unexpectedEnd }
      let escape = bytes[index]
      index += 1
      switch escape {
      case UInt8(ascii: "\""): buffer.append(UInt8(ascii: "\""))
      case UInt8(ascii: "\\"): buffer.append(UInt8(ascii: "\\"))
      case UInt8(ascii: "/"):
        style.escapeSlashes = true
        buffer.append(UInt8(ascii: "/"))
      case UInt8(ascii: "b"): buffer.append(0x08)
      case UInt8(ascii: "f"): buffer.append(0x0C)
      case UInt8(ascii: "n"): buffer.append(0x0A)
      case UInt8(ascii: "r"): buffer.append(0x0D)
      case UInt8(ascii: "t"): buffer.append(0x09)
      case UInt8(ascii: "u"):
        var code = try parseHex4()
        if (0xD800...0xDBFF).contains(code), index + 6 <= bytes.count,
           bytes[index] == UInt8(ascii: "\\"), bytes[index + 1] == UInt8(ascii: "u") {
          index += 2
          let low = try parseHex4()
          if (0xDC00...0xDFFF).contains(low) {
            code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
          } else {
            buffer.append(contentsOf: Array(String(Unicode.Scalar(0xFFFD)!).utf8))
            code = low
          }
        }
        if code >= 0x80 { sawNonASCIIEscape = true }
        let scalar = Unicode.Scalar(code) ?? Unicode.Scalar(0xFFFD)!
        buffer.append(contentsOf: Array(String(Character(scalar)).utf8))
      default:
        throw JSONParseError.invalidEscape(offset: escapeOffset)
      }
    }
  }
}

// MARK: - Serializer

public enum JSONSerializer {
  public static func data(_ value: JSONValue, style: JSONStyle = .standard) -> Data {
    Data(string(value, style: style).utf8)
  }

  public static func string(_ value: JSONValue, style: JSONStyle = .standard) -> String {
    var out = ""
    write(value, depth: 0, style: style, into: &out)
    if style.trailingNewline { out += "\n" }
    return out
  }

  private static func write(_ value: JSONValue, depth: Int, style: JSONStyle, into out: inout String) {
    switch value {
    case let .object(object):
      guard !object.isEmpty else { return empty("{", "}", depth: depth, style: style, into: &out) }
      out += "{"
      for (offset, entry) in object.entries.enumerated() {
        separator(first: offset == 0, depth: depth + 1, style: style, into: &out)
        quote(entry.key, style: style, into: &out)
        out += style.colon
        write(entry.value, depth: depth + 1, style: style, into: &out)
      }
      close("}", depth: depth, style: style, into: &out)
    case let .array(array):
      guard !array.isEmpty else { return empty("[", "]", depth: depth, style: style, into: &out) }
      out += "["
      for (offset, element) in array.enumerated() {
        separator(first: offset == 0, depth: depth + 1, style: style, into: &out)
        write(element, depth: depth + 1, style: style, into: &out)
      }
      close("]", depth: depth, style: style, into: &out)
    case let .string(string):
      quote(string, style: style, into: &out)
    case let .number(number):
      out += number.literal
    case let .bool(bool):
      out += bool ? "true" : "false"
    case .null:
      out += "null"
    }
  }

  private static func separator(first: Bool, depth: Int, style: JSONStyle, into out: inout String) {
    if style.pretty {
      out += first ? "\n" : ",\n"
      out += String(repeating: style.indent, count: depth)
    } else if !first {
      out += style.comma
    }
  }

  private static func close(_ bracket: String, depth: Int, style: JSONStyle, into out: inout String) {
    if style.pretty {
      out += "\n" + String(repeating: style.indent, count: depth)
    }
    out += bracket
  }

  private static func empty(_ open: String, _ close: String, depth: Int, style: JSONStyle, into out: inout String) {
    out += open
    if style.pretty && style.emptyContainerBreak {
      out += "\n\n" + String(repeating: style.indent, count: depth)
    }
    out += close
  }

  private static func quote(_ string: String, style: JSONStyle, into out: inout String) {
    out += "\""
    for scalar in string.unicodeScalars {
      switch scalar {
      case "\"": out += "\\\""
      case "\\": out += "\\\\"
      case "/": out += style.escapeSlashes ? "\\/" : "/"
      case "\n": out += "\\n"
      case "\r": out += "\\r"
      case "\t": out += "\\t"
      case "\u{08}": out += "\\b"
      case "\u{0C}": out += "\\f"
      default:
        if scalar.value < 0x20 {
          out += String(format: "\\u%04x", scalar.value)
        } else if style.asciiOnly && scalar.value > 0x7E {
          for unit in String(scalar).utf16 { out += String(format: "\\u%04x", unit) }
        } else {
          out.unicodeScalars.append(scalar)
        }
      }
    }
    out += "\""
  }
}
