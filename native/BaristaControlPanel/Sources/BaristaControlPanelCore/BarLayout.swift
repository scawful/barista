import Foundation

public enum BarZone: String, CaseIterable, Identifiable {
  case left, center, right
  public var id: String { rawValue }
  public var title: String { rawValue.capitalized }
}

/// An item the bar draws, with the state.json switch that shows or hides it.
public struct BarItem: Identifiable, Hashable {
  public let id: String
  public let title: String
  /// SF Symbol for chips and the inspector.
  public let symbol: String
  /// A Nerd Font glyph for the preview.
  public let glyph: String
  public let zone: BarZone
  /// Dotted path of the visibility switch, or nil when the item is always drawn.
  public let toggle: String?
  public let visibleByDefault: Bool
  /// `icons.*` members this item's glyphs come from.
  public let iconKeys: [String]

  public func isVisible(in state: JSONValue) -> Bool {
    guard let toggle else { return true }
    return state[jsonPath(toggle)]?.boolValue ?? visibleByDefault
  }
}

/// The bar's items in their default zones (as modules/items_left.lua and
/// items_right.lua place them), and the panel's `bar_layout` arrangement.
public enum BarLayout {
  /// state.json member for the arrangement: `{"left": [ids], "center": [ids], "right": [ids]}`.
  /// The bar's Lua does not read it yet; items keep their positions in Lua.
  public static let stateKey = "bar_layout"

  public static let items: [BarItem] = [
    BarItem(id: "apple", title: "Apple menu", symbol: "apple.logo", glyph: "\u{F179}", zone: .left,
            toggle: "menus.apple.enabled", visibleByDefault: true, iconKeys: ["icons.apple"]),
    BarItem(id: "spaces", title: "Spaces", symbol: "square.split.2x1", glyph: "", zone: .left, toggle: nil,
            visibleByDefault: true, iconKeys: []),
    BarItem(id: "front_app", title: "Front app", symbol: "macwindow", glyph: "\u{F0626}", zone: .left, toggle: nil,
            visibleByDefault: true, iconKeys: []),
    BarItem(id: "agents", title: "Agents", symbol: "sparkles", glyph: "\u{F06A9}", zone: .left,
            toggle: "widgets.agents", visibleByDefault: false, iconKeys: []),
    BarItem(id: "afs_approvals", title: "AFS approvals", symbol: "checkmark.seal", glyph: "\u{F0133}", zone: .right,
            toggle: "widgets.afs_approvals", visibleByDefault: false, iconKeys: []),
    BarItem(id: "control_center", title: "Control center", symbol: "switch.2", glyph: "\u{F0493}", zone: .right,
            toggle: "integrations.control_center.enabled", visibleByDefault: false, iconKeys: ["icons.settings"]),
    BarItem(id: "system_info", title: "System info", symbol: "cpu", glyph: "\u{F4BC}", zone: .right,
            toggle: "widgets.system_info", visibleByDefault: true,
            iconKeys: ["icons.cpu", "icons.memory", "icons.disk", "icons.swap", "icons.uptime"]),
    BarItem(id: "network", title: "Network", symbol: "wifi", glyph: "\u{F05A9}", zone: .right,
            toggle: "widgets.network", visibleByDefault: true, iconKeys: ["icons.wifi", "icons.wifi_off"]),
    BarItem(id: "volume", title: "Volume", symbol: "speaker.wave.2", glyph: "\u{F028}", zone: .right,
            toggle: "widgets.volume", visibleByDefault: true, iconKeys: ["icons.volume"]),
    BarItem(id: "battery", title: "Battery", symbol: "battery.75percent", glyph: "\u{F240}", zone: .right,
            toggle: "widgets.battery", visibleByDefault: true, iconKeys: ["icons.battery"]),
    BarItem(id: "clock", title: "Clock", symbol: "clock", glyph: "\u{F017}", zone: .right,
            toggle: "widgets.clock", visibleByDefault: true, iconKeys: ["icons.clock", "icons.calendar"]),
  ]

  public static func item(_ id: String) -> BarItem? {
    items.first { $0.id == id }
  }

  /// Item ids per zone, left to right: the saved arrangement when there is
  /// one (unknown ids dropped), with any item it misses added to its default zone.
  public static func zones(from state: JSONValue) -> [BarZone: [String]] {
    var zones: [BarZone: [String]] = [:]
    var placed = Set<String>()
    let saved = state[[stateKey]]
    for zone in BarZone.allCases {
      let ids = saved?[[zone.rawValue]]?.arrayValue?.compactMap(\.stringValue) ?? []
      zones[zone] = ids.filter { item($0) != nil && placed.insert($0).inserted }
    }
    if saved?.objectValue == nil { zones = [:]; placed = [] }
    for item in items where !placed.contains(item.id) {
      zones[item.zone, default: []].append(item.id)
    }
    for zone in BarZone.allCases where zones[zone] == nil { zones[zone] = [] }
    return zones
  }

  /// Moves `id` into `zone` before `beforeID` (or to the end).
  public static func move(_ id: String, to zone: BarZone, before beforeID: String?,
                          in zones: [BarZone: [String]]) -> [BarZone: [String]] {
    var result = zones
    for key in BarZone.allCases { result[key]?.removeAll { $0 == id } }
    var target = result[zone] ?? []
    if let beforeID, beforeID != id, let index = target.firstIndex(of: beforeID) {
      target.insert(id, at: index)
    } else {
      target.append(id)
    }
    result[zone] = target
    return result
  }

  public static func json(_ zones: [BarZone: [String]]) -> JSONValue {
    var object = JSONObject()
    for zone in BarZone.allCases {
      object[zone.rawValue] = .array((zones[zone] ?? []).map(JSONValue.string))
    }
    return .object(object)
  }

  /// True when the arrangement matches where Lua puts items, so nothing needs saving.
  public static func isDefault(_ zones: [BarZone: [String]]) -> Bool {
    zones == self.zones(from: .emptyObject)
  }
}
