import Foundation

/// Count an assistant message once, even when multiple content blocks repeat
/// the same receipt. Some providers report increasing counts during streaming.
public struct TokenUsage: Codable, Equatable, Sendable {
  public var input: Int
  public var output: Int
  public var read: Int
  public var write: Int

  public init(input: Int = 0, output: Int = 0, read: Int = 0, write: Int = 0) {
    self.input = input
    self.output = output
    self.read = read
    self.write = write
  }

  public var total: Int { input + output + read + write }

  public static func count(_ value: Any?) -> Int {
    guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
          let i = Int(exactly: n.doubleValue), (0...1_000_000_000_000).contains(i) else { return 0 }
    return i
  }

  public static func claude(_ usage: [String: Any]) -> Self {
    Self(input: count(usage["input_tokens"]), output: count(usage["output_tokens"]),
         read: count(usage["cache_read_input_tokens"]), write: count(usage["cache_creation_input_tokens"]))
  }

  public mutating func delta(to sample: Self) -> Self {
    let delta = Self(input: max(0, sample.input - input), output: max(0, sample.output - output),
                     read: max(0, sample.read - read), write: max(0, sample.write - write))
    add(delta)
    return delta
  }

  public mutating func add(_ sample: Self) {
    input += sample.input
    output += sample.output
    read += sample.read
    write += sample.write
  }

  /// In Codex receipts cached tokens are a subset of the reported input.
  /// A repeated cumulative event may update only the quota.
  public mutating func codexDelta(_ info: [String: Any]) -> Self {
    func sample(_ fields: [String: Any]) -> Self {
      Self(input: Self.count(fields["input_tokens"]), output: Self.count(fields["output_tokens"]),
           read: Self.count(fields["cached_input_tokens"]), write: Self.count(fields["cache_write_input_tokens"]))
    }
    var result = Self()
    if let cumulative = info["total_token_usage"] as? [String: Any], !cumulative.isEmpty {
      let current = sample(cumulative)
      if current == self { return result }
      if current.input < input || current.output < output { self = Self() }
      result = delta(to: current)
    }
    if let last = info["last_token_usage"] as? [String: Any], !last.isEmpty {
      let recent = sample(last)
      if recent.total > 0 { result = recent }
    }
    result.read = min(result.read, result.input)
    result.write = min(result.write, result.input - result.read)
    result.input -= result.read + result.write
    return result
  }
}
