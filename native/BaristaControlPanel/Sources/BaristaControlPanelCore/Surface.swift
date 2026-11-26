import Foundation

/// The panel's four surfaces. The window opens on Style.
public enum Surface: String, CaseIterable, Identifiable {
  case style, layout, keys, system

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .style: return "Style"
    case .layout: return "Layout"
    case .keys: return "Keys"
    case .system: return "System"
    }
  }

  public var symbol: String {
    switch self {
    case .style: return "paintpalette"
    case .layout: return "rectangle.3.group"
    case .keys: return "command"
    case .system: return "stethoscope"
    }
  }

  /// `--tab NAME`: a surface name, or one of the Objective-C panel's tab ids
  /// (so `open_control_panel.sh --tab home` keeps working). Case-insensitive.
  public static func from(tab: String) -> Surface? {
    switch tab.lowercased().filter({ $0.isLetter }) {
    case "style", "home", "appearance", "themes", "icons": return .style
    case "layout", "widgets", "spaces", "menu", "dock", "files": return .layout
    case "keys", "shortcuts", "integrations": return .keys
    case "system", "launchagents", "performance", "debug", "advanced": return .system
    default: return nil
    }
  }
}
