import AppKit
import SwiftUI

/// Appearance override for Barista Files windows.
enum BaristaAppearanceMode: String, CaseIterable, Identifiable, Codable {
  case auto
  case dark
  case light

  var id: String { rawValue }

  var title: String {
    switch self {
    case .auto: return "System"
    case .dark: return "Dark"
    case .light: return "Light"
    }
  }

  var colorScheme: ColorScheme? {
    switch self {
    case .auto: return nil
    case .dark: return .dark
    case .light: return .light
    }
  }
}

/// Curated color themes for Barista Files surfaces, sidebar, and default accent.
enum BaristaThemePreset: String, CaseIterable, Identifiable, Codable {
  case system
  case barista
  case mocha
  case tokyoNight
  case rosePine
  case kanagawa
  case nord
  case gruvbox
  case espresso
  case strawberryMatcha
  case whiteCoffee

  var id: String { rawValue }

  var title: String {
    switch self {
    case .system: return "System"
    case .barista: return "Follow Barista Bar"
    case .mocha: return "Catppuccin Mocha"
    case .tokyoNight: return "Tokyo Night"
    case .rosePine: return "Rosé Pine"
    case .kanagawa: return "Kanagawa"
    case .nord: return "Nord"
    case .gruvbox: return "Gruvbox"
    case .espresso: return "Espresso"
    case .strawberryMatcha: return "Strawberry Matcha"
    case .whiteCoffee: return "White Coffee"
    }
  }

  var surfaceColor: Color {
    switch self {
    case .system:
      return Color(nsColor: .controlBackgroundColor)
    case .barista:
      return Self.baristaColors().surface
    default:
      return Color(baristaHex: surfaceHex) ?? Color(nsColor: .controlBackgroundColor)
    }
  }

  var sidebarColor: Color {
    switch self {
    case .system:
      return Color(nsColor: .windowBackgroundColor)
    case .barista:
      return Self.baristaColors().sidebar
    default:
      return Color(baristaHex: sidebarHex) ?? Color(nsColor: .windowBackgroundColor)
    }
  }

  var elevatedColor: Color {
    switch self {
    case .system:
      return Color(nsColor: .underPageBackgroundColor)
    case .barista:
      return Self.baristaColors().elevated
    default:
      return Color(baristaHex: elevatedHex) ?? Color(nsColor: .underPageBackgroundColor)
    }
  }

  var defaultAccent: Color {
    switch self {
    case .system:
      return Color(nsColor: .controlAccentColor)
    case .barista:
      return Self.baristaColors().accent
    default:
      return Color(baristaHex: accentHex) ?? Color(nsColor: .controlAccentColor)
    }
  }

  var preferredScheme: ColorScheme? {
    switch self {
    case .system:
      return nil
    case .barista:
      return Self.baristaColors().scheme
    case .strawberryMatcha, .whiteCoffee:
      return .light
    case .mocha, .tokyoNight, .rosePine, .kanagawa, .nord, .gruvbox, .espresso:
      return .dark
    }
  }

  var swatchColors: [Color] {
    [sidebarColor, surfaceColor, elevatedColor, defaultAccent]
  }

  var surfaceNSColor: NSColor? {
    switch self {
    case .system:
      return nil
    case .barista:
      return Self.baristaColors().surfaceNS
    default:
      return NSColor(baristaHex: surfaceHex)
    }
  }

  private var surfaceHex: String {
    switch self {
    case .system, .barista: return "#1D202B"
    case .mocha: return "#1E1E2E"
    case .tokyoNight: return "#1A1B26"
    case .rosePine: return "#191724"
    case .kanagawa: return "#1F1F28"
    case .nord: return "#2E3440"
    case .gruvbox: return "#282828"
    case .espresso: return "#1A1412"
    case .strawberryMatcha: return "#FFF6F7"
    case .whiteCoffee: return "#F7F3EE"
    }
  }

  private var sidebarHex: String {
    switch self {
    case .system, .barista: return "#161922"
    case .mocha: return "#181825"
    case .tokyoNight: return "#16161E"
    case .rosePine: return "#1F1D2E"
    case .kanagawa: return "#16161D"
    case .nord: return "#242933"
    case .gruvbox: return "#1D2021"
    case .espresso: return "#130F0D"
    case .strawberryMatcha: return "#FDECEF"
    case .whiteCoffee: return "#EFE8DF"
    }
  }

  private var elevatedHex: String {
    switch self {
    case .system, .barista: return "#292D3E"
    case .mocha: return "#313244"
    case .tokyoNight: return "#24283B"
    case .rosePine: return "#26233A"
    case .kanagawa: return "#2A2A37"
    case .nord: return "#3B4252"
    case .gruvbox: return "#3C3836"
    case .espresso: return "#2B211D"
    case .strawberryMatcha: return "#F7DFE4"
    case .whiteCoffee: return "#E6DDD1"
    }
  }

  private var accentHex: String {
    switch self {
    case .system, .barista: return "#89B4FA"
    case .mocha: return "#B4BEFE"
    case .tokyoNight: return "#7AA2F7"
    case .rosePine: return "#EBBCBA"
    case .kanagawa: return "#7E9CD8"
    case .nord: return "#88C0D0"
    case .gruvbox: return "#FABD2F"
    case .espresso: return "#D4A373"
    case .strawberryMatcha: return "#6B8E63"
    case .whiteCoffee: return "#A66A38"
    }
  }

  private struct BaristaPalette {
    let surface: Color
    let sidebar: Color
    let elevated: Color
    let accent: Color
    let surfaceNS: NSColor
    let scheme: ColorScheme
  }

  private static func baristaColors() -> BaristaPalette {
    let appearance = BaristaAppearance.load()
    let fallbackSurfaceNS = NSColor(baristaHex: "#1D202B")!
    let fallbackSidebarNS = NSColor(baristaHex: "#161922")!
    let fallbackElevatedNS = NSColor(baristaHex: "#292D3E")!
    let fallbackAccent = Color(baristaHex: "#89B4FA")!

    let barColor = nonTransparentOpaqueColor(appearance["bar_color"])
    let surface = barColor ?? Color(nsColor: fallbackSurfaceNS)
    let surfaceNS = opaqueNSColor(appearance["bar_color"]) ?? fallbackSurfaceNS

    let isLightSurface = relativeLuminance(of: surfaceNS) >= 0.58
    let derivedSidebarNS = surfaceNS.blended(withFraction: 0.18, of: isLightSurface ? .gray : .black) ?? fallbackSidebarNS
    let derivedElevatedNS = surfaceNS.blended(withFraction: 0.14, of: isLightSurface ? .black : .white) ?? fallbackElevatedNS

    let sidebar = nonTransparentOpaqueColor(appearance["popup_bg_color"]) ?? Color(nsColor: derivedSidebarNS)
    let elevated = nonTransparentOpaqueColor(appearance["hover_color"]) ?? Color(nsColor: derivedElevatedNS)
    let accent = nonTransparentOpaqueColor(appearance["submenu_hover_color"]) ?? fallbackAccent

    return BaristaPalette(
      surface: surface,
      sidebar: sidebar,
      elevated: elevated,
      accent: accent,
      surfaceNS: surfaceNS,
      scheme: isLightSurface ? .light : .dark
    )
  }

  private static func nonTransparentOpaqueColor(_ value: Any?) -> Color? {
    guard let hex = value as? String else { return nil }
    let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
    let stripped = trimmed.lowercased().hasPrefix("0x") ? String(trimmed.dropFirst(2)) : trimmed
    if stripped.count == 8, let argb = UInt32(stripped, radix: 16), (argb >> 24) == 0 {
      return nil
    }
    return DockTheme.color(value, opaque: true)
  }

  private static func opaqueNSColor(_ value: Any?) -> NSColor? {
    guard let hex = value as? String else { return nil }
    let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
    let stripped = trimmed.lowercased().hasPrefix("0x") ? String(trimmed.dropFirst(2)) : trimmed
    guard stripped.count == 8, let argb = UInt32(stripped, radix: 16), (argb >> 24) > 0 else { return nil }
    let r = CGFloat((argb >> 16) & 0xff) / 255.0
    let g = CGFloat((argb >> 8) & 0xff) / 255.0
    let b = CGFloat(argb & 0xff) / 255.0
    return NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
  }

  private static func relativeLuminance(of nsColor: NSColor) -> CGFloat {
    guard let rgb = nsColor.usingColorSpace(.sRGB) else { return 0 }
    return 0.299 * rgb.redComponent + 0.587 * rgb.greenComponent + 0.114 * rgb.blueComponent
  }
}

/// Accent tint choice layered over any `BaristaThemePreset`.
enum BaristaAccentChoice: String, CaseIterable, Identifiable, Codable {
  case themeDefault
  case system
  case lavender
  case sapphire
  case teal
  case matcha
  case peach
  case rose
  case amber
  case mauve
  case custom

  var id: String { rawValue }

  var title: String {
    switch self {
    case .themeDefault: return "Theme Default"
    case .system: return "System Blue"
    case .lavender: return "Lavender"
    case .sapphire: return "Sapphire"
    case .teal: return "Teal"
    case .matcha: return "Matcha"
    case .peach: return "Peach"
    case .rose: return "Rosé"
    case .amber: return "Amber"
    case .mauve: return "Mauve"
    case .custom: return "Custom Hex"
    }
  }

  var swatchColor: Color? {
    switch self {
    case .themeDefault, .custom:
      return nil
    case .system:
      return Color(nsColor: .controlAccentColor)
    default:
      return hex.flatMap { Color(baristaHex: $0) }
    }
  }

  func color(for preset: BaristaThemePreset, customHex: String) -> Color {
    switch self {
    case .themeDefault:
      return preset.defaultAccent
    case .system:
      return Color(nsColor: .controlAccentColor)
    case .custom:
      return Color(baristaHex: customHex) ?? preset.defaultAccent
    default:
      return swatchColor ?? preset.defaultAccent
    }
  }

  private var hex: String? {
    switch self {
    case .lavender: return "#B4BEFE"
    case .sapphire: return "#74C7EC"
    case .teal: return "#94E2D5"
    case .matcha: return "#81A96E"
    case .peach: return "#FAB387"
    case .rose: return "#F38BA8"
    case .amber: return "#F9E2AF"
    case .mauve: return "#CBA6F7"
    case .themeDefault, .system, .custom: return nil
    }
  }
}

/// Effective resolved colors and appearance scheme applied to Barista Files windows.
struct ResolvedAppTheme: Equatable {
  let preset: BaristaThemePreset
  let accent: Color
  let surface: Color
  let sidebarSurface: Color
  let elevatedSurface: Color
  let colorScheme: ColorScheme?
  let isCustomSurface: Bool

  var surfaceNSColor: NSColor? {
    isCustomSurface ? preset.surfaceNSColor : nil
  }
}

extension Color {
  init?(baristaHex: String) {
    guard let components = BaristaHexColor.parse(baristaHex) else { return nil }
    self.init(.sRGB, red: components.red, green: components.green, blue: components.blue, opacity: components.alpha)
  }
}

extension NSColor {
  convenience init?(baristaHex: String) {
    guard let components = BaristaHexColor.parse(baristaHex) else { return nil }
    self.init(srgbRed: components.red, green: components.green, blue: components.blue, alpha: components.alpha)
  }
}

private enum BaristaHexColor {
  static func parse(_ raw: String) -> (red: Double, green: Double, blue: Double, alpha: Double)? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let is0xPrefix = trimmed.lowercased().hasPrefix("0x")
    let hex: String
    if trimmed.hasPrefix("#") {
      hex = String(trimmed.dropFirst())
    } else if is0xPrefix {
      hex = String(trimmed.dropFirst(2))
    } else {
      hex = trimmed
    }

    guard hex.allSatisfy(\.isHexDigit) else { return nil }
    if hex.count == 6, let rgb = UInt32(hex, radix: 16) {
      return (
        red: Double((rgb >> 16) & 0xff) / 255.0,
        green: Double((rgb >> 8) & 0xff) / 255.0,
        blue: Double(rgb & 0xff) / 255.0,
        alpha: 1.0
      )
    }
    if hex.count == 8, let value = UInt32(hex, radix: 16) {
      if is0xPrefix {
        return (
          red: Double((value >> 16) & 0xff) / 255.0,
          green: Double((value >> 8) & 0xff) / 255.0,
          blue: Double(value & 0xff) / 255.0,
          alpha: Double((value >> 24) & 0xff) / 255.0
        )
      }
      return (
        red: Double((value >> 24) & 0xff) / 255.0,
        green: Double((value >> 16) & 0xff) / 255.0,
        blue: Double((value >> 8) & 0xff) / 255.0,
        alpha: Double(value & 0xff) / 255.0
      )
    }
    return nil
  }
}
