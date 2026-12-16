import Foundation

/// The plan is separate from token traffic and from API spending.
public struct CodexPlanWindow: Codable, Equatable, Sendable, Identifiable {
  public var id: String
  public var minutes: Int?
  public var remaining: Double
  public var reset: TimeInterval?

  public var duration: String {
    guard let minutes, minutes > 0 else { return id == "primary" ? "Plan" : "Other" }
    if minutes == 10_080 { return "7d" }
    if minutes % 1440 == 0 { return "\(minutes / 1440)d" }
    if minutes % 60 == 0 { return "\(minutes / 60)h" }
    return "\(minutes)m"
  }

  public var label: String {
    let value = remaining > 0 && remaining < 1 ? "<1" : String(Int(remaining.rounded(.down)))
    return "\(duration) \(value)% left"
  }

  public var resetDate: Date? { reset.map(Date.init(timeIntervalSince1970:)) }
}

extension CodexQuotaEntry {
  /// Existing hubs sent two anonymous slots. Preserve the reading without guessing the window.
  public func activeWindows(at now: Date = Date()) -> [CodexPlanWindow] {
    let legacy = [
      CodexPlanWindow(id: "primary", remaining: primaryRemainingPercent ?? primaryUsedPercent.map { 100 - $0 } ?? -1),
      CodexPlanWindow(id: "secondary", remaining: secondaryRemainingPercent ?? secondaryUsedPercent.map { 100 - $0 } ?? -1)
    ]
    return (windows ?? legacy).filter {
      (0...100).contains($0.remaining) && ($0.resetDate.map { $0 > now } ?? true)
    }
  }

  public func compactLabel(at now: Date = Date()) -> String? {
    let labels = activeWindows(at: now).map(\.label)
    return labels.isEmpty ? nil : labels.joined(separator: " · ")
  }

  public static func reading(_ data: Data, modified: Date, now: Date) -> (Date, Self)? {
    guard let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          event["type"] as? String == "event_msg",
          let payload = event["payload"] as? [String: Any],
          let limits = payload["rate_limits"] as? [String: Any],
          limits["limit_id"] == nil || limits["limit_id"] is NSNull || limits["limit_id"] as? String == "codex"
    else { return nil }
    let observed: Date
    if let stamp = event["timestamp"] as? String {
      let format = ISO8601DateFormatter()
      if stamp.contains(".") { format.formatOptions.insert(.withFractionalSeconds) }
      guard let date = format.date(from: stamp) else { return nil }
      observed = date
    } else { observed = modified }
    guard (-60...3600).contains(now.timeIntervalSince(observed)) else { return nil }

    func number(_ raw: Any?) -> Double? {
      guard let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
            n.doubleValue.isFinite else { return nil }
      return n.doubleValue
    }
    var rows: [CodexPlanWindow] = []
    for slot in ["primary", "secondary"] {
      guard let row = limits[slot] as? [String: Any],
            let used = number(row["used_percent"]), (0...100).contains(used) else { continue }
      let minutes = number(row["window_minutes"]).flatMap { Int(exactly: $0) }
      let reset = number(row["resets_at"])
      if let raw = row["resets_at"], !(raw is NSNull), reset == nil { continue }
      if let reset, reset <= now.timeIntervalSince1970 { continue }
      rows.append(CodexPlanWindow(id: slot, minutes: minutes, remaining: 100 - used, reset: reset))
    }
    guard !rows.isEmpty else { return nil }
    // Older clients hardcode 5 h and 7 d for these fields. Keep their labels truthful.
    let short = rows.first { $0.minutes == 300 }?.remaining
    let week = rows.first { $0.minutes == 10_080 }?.remaining
    var report = Self(primaryUsedPercent: short.map { 100 - $0 }, primaryRemainingPercent: short,
                      secondaryUsedPercent: week.map { 100 - $0 }, secondaryRemainingPercent: week,
                      planType: limits["plan_type"] as? String,
                      updatedAt: ISO8601DateFormatter().string(from: observed))
    report.windows = rows
    return (observed, report)
  }
}
