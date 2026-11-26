import Foundation

/// A design token's value.
public enum StyleValue: Equatable {
  case color(RGBA)
  case number(Double)
  case text(String)

  public var color: RGBA? { if case let .color(value) = self { return value } else { return nil } }
  public var number: Double? { if case let .number(value) = self { return value } else { return nil } }
  public var text: String? { if case let .text(value) = self { return value } else { return nil } }
}

/// One member write: a dotted state.json path and its new value (`nil` removes it).
public struct StylePatch: Equatable {
  public let path: String
  public let value: JSONValue?

  public init(_ path: String, _ value: JSONValue?) {
    self.path = path
    self.value = value
  }
}

/// The Style surface's small set of design tokens. Each token owns a fixed
/// list of `appearance.*` members and derives all of them from one value,
/// so a single control restyles the bar, its popups, and its widgets together.
///
/// Values the bar does not have in state.json fall back to the defaults in
/// modules/state.lua (which the bar merges into every load).
public enum StyleToken: String, CaseIterable, Identifiable {
  case accent, surface, opacity, blur, text, radius, height, density, font, size

  public var id: String { rawValue }

  public enum Kind: Equatable {
    case color
    case number(range: ClosedRange<Double>, step: Double, unit: String)
    case font
  }

  public var title: String {
    switch self {
    case .accent: return "Accent"
    case .surface: return "Bar surface"
    case .opacity: return "Opacity"
    case .blur: return "Blur"
    case .text: return "Text color"
    case .radius: return "Corner radius"
    case .height: return "Bar height"
    case .density: return "Density"
    case .font: return "Font"
    case .size: return "Text size"
    }
  }

  public var detail: String {
    switch self {
    case .accent: return "Hover, selection, and submenu highlights"
    case .surface: return "Bar and popup background"
    case .opacity: return "Bar background; popups stay a step more opaque"
    case .blur: return "Behind the bar; popups get two thirds"
    case .text: return "Popup and menu labels"
    case .radius: return "Bar and popups; widgets and rows scale down from it"
    case .height: return "Bar thickness"
    case .density: return "Padding at the bar's ends and inside popups"
    case .font: return "Bar text and popup text"
    case .size: return "Widget scale and popup font size"
    }
  }

  public var kind: Kind {
    switch self {
    case .accent, .surface, .text: return .color
    case .opacity: return .number(range: 0.3...1, step: 0.01, unit: "%")
    case .blur: return .number(range: 0...80, step: 1, unit: "")
    case .radius: return .number(range: 0...16, step: 1, unit: "pt")
    case .height: return .number(range: 20...50, step: 1, unit: "pt")
    case .density: return .number(range: 4...24, step: 1, unit: "pt")
    case .size: return .number(range: 0.85...1.25, step: 0.01, unit: "×")
    case .font: return .font
    }
  }

  /// Every member this token writes.
  public var keys: [String] {
    switch self {
    case .accent: return ["appearance.submenu_hover_color", "appearance.hover_color", "appearance.hover_border_color"]
    case .surface, .opacity:
      return ["appearance.bar_color", "appearance.menu_popup_bg_color", "appearance.popup_bg_color"]
    case .blur: return ["appearance.blur_radius", "appearance.popup_blur_radius"]
    case .text: return ["appearance.menu_label_color"]
    case .radius:
      return ["appearance.corner_radius", "appearance.popup_corner_radius", "appearance.widget_corner_radius",
              "appearance.group_corner_radius", "appearance.menu_item_corner_radius",
              "appearance.submenu_hover_corner_radius", "appearance.popup_item_corner_radius"]
    case .height: return ["appearance.bar_height"]
    case .density:
      return ["appearance.bar_padding_left", "appearance.bar_padding_right", "appearance.menu_padding",
              "appearance.popup_padding"]
    case .font: return ["appearance.font_text", "appearance.font_popup"]
    case .size: return ["appearance.widget_scale", "appearance.menu_font_size_offset"]
    }
  }

  /// modules/state.lua defaults for the members tokens read.
  static let defaults: [String: String] = [
    "appearance.submenu_hover_color": "0x80cba6f7",
    "appearance.hover_color": "0x40f5c2e7",
    "appearance.hover_border_color": "0x60cdd6f4",
    "appearance.bar_color": "0xC021162F",
    "appearance.menu_popup_bg_color": "0xE021162F",
    "appearance.popup_bg_color": "0xE021162F",
    "appearance.menu_label_color": "0xffe8edf7",
  ]

  static let numberDefaults: [String: Double] = [
    "appearance.blur_radius": 30, "appearance.corner_radius": 0, "appearance.popup_corner_radius": 10, "appearance.bar_height": 28,
    "appearance.bar_padding_left": 14, "appearance.widget_scale": 1,
  ]

  private static func color(_ key: String, in state: JSONValue) -> RGBA {
    RGBA(json: state[jsonPath(key)]) ?? RGBA(hex: defaults[key] ?? "0xFF000000")!
  }

  private static func number(_ key: String, in state: JSONValue) -> Double {
    state[jsonPath(key)]?.doubleValue ?? numberDefaults[key] ?? 0
  }

  /// The value the token shows for this state.
  public func value(in state: JSONValue) -> StyleValue {
    switch self {
    case .accent: return .color(Self.color("appearance.submenu_hover_color", in: state).opaque)
    case .surface: return .color(Self.color("appearance.bar_color", in: state).opaque)
    case .opacity: return .number(Self.color("appearance.bar_color", in: state).opacity)
    case .blur: return .number(Self.number("appearance.blur_radius", in: state))
    case .text: return .color(Self.color("appearance.menu_label_color", in: state).opaque)
    case .radius: return .number(Self.number("appearance.corner_radius", in: state))
    case .height: return .number(Self.number("appearance.bar_height", in: state))
    case .density: return .number(Self.number("appearance.bar_padding_left", in: state))
    case .font: return .text(state[jsonPath("appearance.font_text")]?.stringValue ?? "Source Code Pro")
    case .size: return .number(Self.number("appearance.widget_scale", in: state))
    }
  }

  /// The members a new value writes. `state` supplies what the token keeps
  /// (each background's own alpha, for example).
  public func patches(_ value: StyleValue, state: JSONValue) -> [StylePatch] {
    func int(_ number: Double) -> JSONValue { .double(number.rounded(), integer: true) }
    func clamp(_ number: Double, _ low: Double, _ high: Double) -> Double { min(max(number, low), high) }
    switch (self, value) {
    case let (.accent, .color(color)):
      return [
        StylePatch("appearance.submenu_hover_color", .string(color.withAlpha(0x80).hex)),
        StylePatch("appearance.hover_color", .string(color.withAlpha(0x40).hex)),
        StylePatch("appearance.hover_border_color", .string(color.withAlpha(0x60).hex)),
      ]
    case let (.surface, .color(color)):
      return keys.map { StylePatch($0, .string(Self.color($0, in: state).withRGB(of: color).hex)) }
    case let (.opacity, .number(opacity)):
      let bar = clamp(opacity, 0, 1)
      let popup = clamp(bar + 0.125, 0, 1)
      return [
        StylePatch("appearance.bar_color", .string(Self.color("appearance.bar_color", in: state).withOpacity(bar).hex)),
        StylePatch("appearance.menu_popup_bg_color",
                   .string(Self.color("appearance.menu_popup_bg_color", in: state).withOpacity(max(popup, bar)).hex)),
        StylePatch("appearance.popup_bg_color",
                   .string(Self.color("appearance.popup_bg_color", in: state).withOpacity(max(popup, bar)).hex)),
      ]
    case let (.blur, .number(blur)):
      return [StylePatch("appearance.blur_radius", int(blur)),
              StylePatch("appearance.popup_blur_radius", int(blur * 2 / 3))]
    case let (.text, .color(color)):
      return [StylePatch("appearance.menu_label_color", .string(color.opaque.hex))]
    case let (.radius, .number(radius)):
      let small = int(radius * 0.6)
      return [
        StylePatch("appearance.corner_radius", int(radius)),
        StylePatch("appearance.popup_corner_radius", int(radius)),
        StylePatch("appearance.widget_corner_radius", small),
        StylePatch("appearance.group_corner_radius", small),
        StylePatch("appearance.menu_item_corner_radius", small),
        StylePatch("appearance.submenu_hover_corner_radius", small),
        StylePatch("appearance.popup_item_corner_radius", int(radius * 0.4)),
      ]
    case let (.height, .number(height)):
      return [StylePatch("appearance.bar_height", int(clamp(height, 20, 50)))]
    case let (.density, .number(padding)):
      let inner = int(clamp((padding * 0.45).rounded(), 4, 16))
      return [
        StylePatch("appearance.bar_padding_left", int(padding)),
        StylePatch("appearance.bar_padding_right", int(padding)),
        StylePatch("appearance.menu_padding", inner),
        StylePatch("appearance.popup_padding", inner),
      ]
    case let (.font, .text(family)):
      let value: JSONValue? = family.isEmpty ? nil : .string(family)
      return [StylePatch("appearance.font_text", value), StylePatch("appearance.font_popup", value)]
    case let (.size, .number(scale)):
      let rounded = (clamp(scale, 0.85, 1.25) * 100).rounded() / 100
      return [StylePatch("appearance.widget_scale", .double(rounded)),
              StylePatch("appearance.menu_font_size_offset", int(clamp(((rounded - 1) * 10).rounded(), -1, 4)))]
    default:
      return []
    }
  }

  /// The theme's accent: the first of these palette names the theme defines.
  public static let accentNames = ["LAVENDER", "MAUVE", "ACCENT", "SKY", "TEAL", "BLUE", "AMBER", "COPPER",
                                   "CARAMEL_DRIZZLE", "PINK"]

  /// "Reset to theme": the theme's own value where it has one (bar.bg,
  /// WHITE, an accent color), otherwise the members are removed so the
  /// bar's defaults apply.
  public func resetPatches(theme: Theme?, state: JSONValue) -> [StylePatch] {
    switch self {
    case .accent:
      if let accent = Self.accentNames.lazy.compactMap({ theme?.color($0) }).first {
        return patches(.color(accent.opaque), state: state)
      }
    case .surface:
      if let bar = theme?.barBackground {
        return patches(.color(bar.opaque), state: state)
      }
    case .opacity:
      if let bar = theme?.barBackground {
        return patches(.number(bar.opacity), state: state)
      }
    case .text:
      if let white = theme?.color("WHITE") {
        return patches(.color(white), state: state)
      }
    default:
      break
    }
    return keys.map { StylePatch($0, nil) }
  }

  /// True when the token already shows what "Reset to theme" would give,
  /// compared by value (a member set to its default still counts).
  public func isThemeValue(theme: Theme?, state: JSONValue) -> Bool {
    var reset = state
    for patch in resetPatches(theme: theme, state: state) { try? reset.set(patch.value, at: jsonPath(patch.path)) }
    switch (value(in: reset), value(in: state)) {
    case let (.number(a), .number(b)): return abs(a - b) < 0.005
    case let (a, b): return a == b
    }
  }

  /// Formats a number token for display.
  public func format(_ number: Double) -> String {
    switch self {
    case .opacity: return String(format: "%.0f%%", number * 100)
    case .size: return String(format: "%.2f×", number)
    case .blur: return String(format: "%.0f", number)
    default: return String(format: "%.0f pt", number)
    }
  }
}

extension StyleToken {
  /// Choosing a theme card: `appearance.theme`, then the color tokens take
  /// the theme's values (the bar prefers state.json colors over the theme's,
  /// so without these the new theme's bar and accent would not show).
  public static func applyTheme(_ theme: Theme, state: JSONValue) -> [StylePatch] {
    var patches = [StylePatch("appearance.theme", .string(theme.name))]
    var working = state
    for token in [StyleToken.surface, .opacity, .accent, .text] {
      let reset = token.resetPatches(theme: theme, state: working)
      for patch in reset { try? working.set(patch.value, at: jsonPath(patch.path)) }
      patches += reset
    }
    return patches
  }
}
