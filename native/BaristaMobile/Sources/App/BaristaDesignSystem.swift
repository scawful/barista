import SwiftUI
import UIKit

enum BaristaMobileAppearance: String, CaseIterable, Identifiable {
  case system
  case dark
  case light

  var id: String { rawValue }

  var title: String {
    switch self {
    case .system: return "System"
    case .dark: return "Dark"
    case .light: return "Light"
    }
  }

  var colorScheme: ColorScheme? {
    switch self {
    case .system: return nil
    case .dark: return .dark
    case .light: return .light
    }
  }
}

enum BaristaMobileAccent: String, CaseIterable, Identifiable {
  case system
  case lavender
  case sapphire
  case teal
  case matcha
  case peach
  case rose
  case amber
  case mauve

  var id: String { rawValue }

  var title: String {
    switch self {
    case .system: return "System"
    case .lavender: return "Lavender"
    case .sapphire: return "Sapphire"
    case .teal: return "Teal"
    case .matcha: return "Matcha"
    case .peach: return "Peach"
    case .rose: return "Rose"
    case .amber: return "Amber"
    case .mauve: return "Mauve"
    }
  }

  var color: Color {
    switch self {
    case .system:
      return Color(uiColor: .systemBlue)
    case .lavender:
      return Color.adaptiveHex(light: "5B63D3", dark: "757EF2")
    case .sapphire:
      return Color.adaptiveHex(light: "1E6CE0", dark: "4F95F7")
    case .teal:
      return Color.adaptiveHex(light: "0E827D", dark: "26ACA2")
    case .matcha:
      return Color.adaptiveHex(light: "3D7A4C", dark: "59A86C")
    case .peach:
      return Color.adaptiveHex(light: "C45832", dark: "E07A55")
    case .rose:
      return Color.adaptiveHex(light: "C5385D", dark: "E65D80")
    case .amber:
      return Color.adaptiveHex(light: "B0640C", dark: "DB8E2E")
    case .mauve:
      return Color.adaptiveHex(light: "8048B6", dark: "A872E0")
    }
  }
}

enum BaristaMobileThemePreset: String, CaseIterable, Identifiable {
  case system
  case mocha
  case tokyoNight
  case rosePine
  case nord
  case espresso
  case strawberryMatcha
  case whiteCoffee

  var id: String { rawValue }

  var title: String {
    switch self {
    case .system: return "System"
    case .mocha: return "Catppuccin Mocha"
    case .tokyoNight: return "Tokyo Night"
    case .rosePine: return "Rosé Pine"
    case .nord: return "Nord"
    case .espresso: return "Espresso"
    case .strawberryMatcha: return "Strawberry Matcha"
    case .whiteCoffee: return "White Coffee"
    }
  }

  var defaultAccent: BaristaMobileAccent {
    switch self {
    case .system: return .system
    case .mocha: return .mauve
    case .tokyoNight: return .sapphire
    case .rosePine: return .rose
    case .nord: return .teal
    case .espresso: return .amber
    case .strawberryMatcha: return .matcha
    case .whiteCoffee: return .peach
    }
  }

  var preferredScheme: ColorScheme? {
    switch self {
    case .system: return nil
    case .mocha, .tokyoNight, .rosePine, .nord, .espresso: return .dark
    case .strawberryMatcha, .whiteCoffee: return .light
    }
  }

  var surfaceHex: String? {
    switch self {
    case .system: return nil
    case .mocha: return "1E1E2E"
    case .tokyoNight: return "1A1B26"
    case .rosePine: return "191724"
    case .nord: return "2E3440"
    case .espresso: return "1C130E"
    case .strawberryMatcha: return "E8F5E8"
    case .whiteCoffee: return "F5F2ED"
    }
  }

  var swatchColors: [Color] {
    switch self {
    case .system:
      return [Color(uiColor: .systemGray4), Color(uiColor: .systemBlue), Color(uiColor: .systemTeal)]
    case .mocha:
      return [Color(baristaHex: "1E1E2E"), Color(baristaHex: "CBA6F7"), Color(baristaHex: "B4BEFE")]
    case .tokyoNight:
      return [Color(baristaHex: "1A1B26"), Color(baristaHex: "7AA2F7"), Color(baristaHex: "BB9AF7")]
    case .rosePine:
      return [Color(baristaHex: "191724"), Color(baristaHex: "EB6F92"), Color(baristaHex: "C4A7E7")]
    case .nord:
      return [Color(baristaHex: "2E3440"), Color(baristaHex: "88C0D0"), Color(baristaHex: "8FBCBB")]
    case .espresso:
      return [Color(baristaHex: "1C130E"), Color(baristaHex: "FFB86C"), Color(baristaHex: "B87333")]
    case .strawberryMatcha:
      return [Color(baristaHex: "E8F5E8"), Color(baristaHex: "4A7C59"), Color(baristaHex: "FF6B7A")]
    case .whiteCoffee:
      return [Color(baristaHex: "F5F2ED"), Color(baristaHex: "B88A5F"), Color(baristaHex: "6B5950")]
    }
  }
}

@MainActor
final class BaristaThemeSettings: ObservableObject {
  static let shared = BaristaThemeSettings()

  private enum Keys {
    static let preset = "barista.theme.preset"
    static let accent = "barista.theme.accent"
    static let appearance = "barista.theme.appearance"
  }

  private let defaults: UserDefaults

  @Published var preset: BaristaMobileThemePreset {
    didSet {
      defaults.set(preset.rawValue, forKey: Keys.preset)
    }
  }

  @Published var accent: BaristaMobileAccent {
    didSet {
      defaults.set(accent.rawValue, forKey: Keys.accent)
    }
  }

  @Published var appearance: BaristaMobileAppearance {
    didSet {
      defaults.set(appearance.rawValue, forKey: Keys.appearance)
    }
  }

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    let loadedPreset = defaults.string(forKey: Keys.preset)
      .flatMap(BaristaMobileThemePreset.init(rawValue:)) ?? .system
    let loadedAccent = defaults.string(forKey: Keys.accent)
      .flatMap(BaristaMobileAccent.init(rawValue:)) ?? loadedPreset.defaultAccent
    let loadedAppearance = defaults.string(forKey: Keys.appearance)
      .flatMap(BaristaMobileAppearance.init(rawValue:)) ?? .system
    self.preset = loadedPreset
    self.accent = loadedAccent
    self.appearance = loadedAppearance
  }

  var accentColor: Color {
    accent.color
  }

  var preferredColorScheme: ColorScheme? {
    appearance.colorScheme ?? preset.preferredScheme
  }

  var isDefaultAccentForPreset: Bool {
    accent == preset.defaultAccent
  }

  func applyPreset(_ next: BaristaMobileThemePreset) {
    preset = next
    accent = next.defaultAccent
    appearance = .system
  }

  func resetAccentToPresetDefault() {
    accent = preset.defaultAccent
  }

  func backdropTint(for scheme: ColorScheme) -> Color? {
    guard preset != .system, let hex = preset.surfaceHex else { return nil }
    if let preferred = preset.preferredScheme, preferred != scheme {
      return accent.color.opacity(scheme == .dark ? 0.08 : 0.05)
    }
    return Color(baristaHex: hex).opacity(scheme == .dark ? 0.55 : 0.52)
  }
}

extension Color {
  init(baristaHex hex: String) {
    let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
    var int: UInt64 = 0
    Scanner(string: cleaned).scanHexInt64(&int)
    let r = Double((int >> 16) & 0xFF) / 255.0
    let g = Double((int >> 8) & 0xFF) / 255.0
    let b = Double(int & 0xFF) / 255.0
    self.init(.sRGB, red: r, green: g, blue: b, opacity: 1.0)
  }

  static func adaptiveHex(light: String, dark: String) -> Color {
    Color(uiColor: UIColor { traits in
      let hex = traits.userInterfaceStyle == .dark ? dark : light
      let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
      var int: UInt64 = 0
      Scanner(string: cleaned).scanHexInt64(&int)
      let r = CGFloat((int >> 16) & 0xFF) / 255.0
      let g = CGFloat((int >> 8) & 0xFF) / 255.0
      let b = CGFloat(int & 0xFF) / 255.0
      return UIColor(red: r, green: g, blue: b, alpha: 1.0)
    })
  }
}

struct BaristaGroupedBackground: View {
  @EnvironmentObject private var theme: BaristaThemeSettings
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    ZStack {
      Color(.systemGroupedBackground)
      if let tint = theme.backdropTint(for: colorScheme) {
        tint
      }
    }
    .ignoresSafeArea()
  }
}

enum BaristaTheme {
  enum Spacing {
    static let xs: CGFloat = 4
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let lg: CGFloat = 16
    static let xl: CGFloat = 20
  }

  enum Radius {
    static let chip: CGFloat = 10
    static let card: CGFloat = 14
    static let bubble: CGFloat = 18
    static let composer: CGFloat = 22
  }

  static let hairlineOpacity: Double = 0.22
  static let tonalFillOpacity: Double = 0.12
  static let hairlineWidth: CGFloat = 0.75

  static func tonalOpacity(for scheme: ColorScheme) -> Double {
    scheme == .dark ? 0.18 : 0.12
  }

  static func hairlineOpacity(for scheme: ColorScheme) -> Double {
    scheme == .dark ? 0.30 : 0.22
  }

  static func prettyPath(_ path: String) -> String {
    let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }
    if trimmed.hasPrefix("/Users/") {
      let rest = trimmed.dropFirst("/Users/".count)
      if let slash = rest.firstIndex(of: "/") {
        let remainder = rest[slash...]
        return remainder == "/" ? "~" : "~\(remainder)"
      } else if !rest.isEmpty {
        return "~"
      }
    }
    return trimmed
  }
}

struct BaristaStatusDot: View {
  let color: Color
  var size: CGFloat = 7
  var borderColor: Color? = nil

  var body: some View {
    Circle()
      .fill(color)
      .frame(width: size, height: size)
      .overlay {
        if let borderColor {
          Circle().stroke(borderColor, lineWidth: 1.5)
        }
      }
      .accessibilityHidden(true)
  }
}

struct BaristaPill: View {
  @Environment(\.colorScheme) private var colorScheme
  let text: String
  var icon: String? = nil
  var tint: Color = .secondary

  private var fillColor: Color {
    tint == .secondary ? Color(.tertiarySystemFill) : tint.opacity(BaristaTheme.tonalOpacity(for: colorScheme))
  }

  var body: some View {
    HStack(spacing: BaristaTheme.Spacing.xs) {
      if let icon, !icon.isEmpty {
        Image(systemName: icon)
          .font(.caption2.weight(.semibold))
      }
      Text(text)
        .font(.caption2.weight(.medium))
        .lineLimit(1)
    }
    .padding(.horizontal, 7)
    .padding(.vertical, 3)
    .foregroundStyle(tint)
    .background(Capsule().fill(fillColor))
    .overlay(
      Capsule()
        .stroke(tint.opacity(BaristaTheme.hairlineOpacity(for: colorScheme) * 0.75), lineWidth: 0.5)
    )
  }
}

struct BaristaToolbarPill: View {
  @Environment(\.colorScheme) private var colorScheme
  var icon: String? = nil
  let text: String
  var tint: Color = .secondary

  private var fillColor: Color {
    tint == .secondary ? Color(.tertiarySystemFill) : tint.opacity(BaristaTheme.tonalOpacity(for: colorScheme))
  }

  var body: some View {
    HStack(spacing: BaristaTheme.Spacing.xs) {
      if let icon, !icon.isEmpty {
        Image(systemName: icon)
          .font(.caption2.weight(.semibold))
      }
      Text(text)
        .font(.caption.weight(.medium))
        .lineLimit(1)
    }
    .padding(.horizontal, 9)
    .padding(.vertical, 4)
    .foregroundStyle(tint)
    .background(Capsule().fill(fillColor))
    .overlay(
      Capsule()
        .stroke(tint.opacity(BaristaTheme.hairlineOpacity(for: colorScheme)), lineWidth: 0.5)
    )
  }
}

struct BaristaDisconnectedBanner: View {
  @Environment(\.colorScheme) private var colorScheme
  let message: String
  var isConnecting: Bool = false
  let onReconnect: () -> Void
  let onScanQR: () -> Void
  let onSettings: () -> Void

  private var accentTint: Color {
    isConnecting ? .accentColor : .orange
  }

  private var trimmedMessage: String {
    message.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: BaristaTheme.Spacing.sm) {
      HStack(alignment: .top, spacing: BaristaTheme.Spacing.sm) {
        Group {
          if isConnecting {
            ProgressView()
              .controlSize(.small)
          } else {
            Image(systemName: "wifi.exclamationmark")
              .font(.subheadline.weight(.semibold))
              .foregroundStyle(.orange)
          }
        }
        .frame(width: 20, height: 20)

        VStack(alignment: .leading, spacing: 2) {
          Text(isConnecting ? "Connecting to Mac…" : "Mac Offline")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
          if !trimmedMessage.isEmpty {
            Text(trimmedMessage)
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(2)
          }
        }

        Spacer(minLength: 0)
      }

      HStack(spacing: BaristaTheme.Spacing.sm) {
        Button(action: onReconnect) {
          BaristaToolbarPill(icon: "arrow.clockwise", text: "Retry", tint: .accentColor)
        }
        .buttonStyle(.plain)
        .disabled(isConnecting)
        .opacity(isConnecting ? 0.55 : 1)

        Button(action: onScanQR) {
          BaristaToolbarPill(icon: "qrcode.viewfinder", text: "Scan QR", tint: .teal)
        }
        .buttonStyle(.plain)

        Button(action: onSettings) {
          BaristaToolbarPill(icon: "gearshape", text: "Settings", tint: .secondary)
        }
        .buttonStyle(.plain)

        Spacer(minLength: 0)
      }
    }
    .padding(BaristaTheme.Spacing.md)
    .background(
      RoundedRectangle(cornerRadius: BaristaTheme.Radius.card)
        .fill(Color(.secondarySystemGroupedBackground))
    )
    .overlay(
      RoundedRectangle(cornerRadius: BaristaTheme.Radius.card)
        .fill(accentTint.opacity(BaristaTheme.tonalOpacity(for: colorScheme) * 0.35))
        .allowsHitTesting(false)
    )
    .overlay(
      RoundedRectangle(cornerRadius: BaristaTheme.Radius.card)
        .stroke(accentTint.opacity(BaristaTheme.hairlineOpacity(for: colorScheme)), lineWidth: BaristaTheme.hairlineWidth)
        .allowsHitTesting(false)
    )
  }
}

struct BaristaUnpairedView: View {
  @Environment(\.colorScheme) private var colorScheme
  var title: String = "Pair with Your Mac"
  var subtitle: String = "Scan the QR code in Barista Hub or paste your Pocket Hub link in Settings."
  let onScanQR: () -> Void
  let onSettings: () -> Void

  var body: some View {
    VStack {
      Spacer(minLength: 0)

      VStack(spacing: BaristaTheme.Spacing.lg) {
        Circle()
          .fill(Color.accentColor.opacity(BaristaTheme.tonalOpacity(for: colorScheme)))
          .frame(width: 56, height: 56)
          .overlay(
            Image(systemName: "qrcode.viewfinder")
              .font(.system(size: 24, weight: .semibold))
              .foregroundStyle(Color.accentColor)
          )
          .overlay(
            Circle()
              .stroke(Color.accentColor.opacity(BaristaTheme.hairlineOpacity(for: colorScheme)), lineWidth: BaristaTheme.hairlineWidth)
          )

        VStack(spacing: BaristaTheme.Spacing.xs) {
          Text(title)
            .font(.headline)
            .foregroundStyle(.primary)
            .multilineTextAlignment(.center)

          Text(subtitle)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
        }

        VStack(spacing: BaristaTheme.Spacing.sm) {
          Button(action: onScanQR) {
            Label("Scan QR Code", systemImage: "qrcode.viewfinder")
              .font(.subheadline.weight(.semibold))
              .frame(maxWidth: .infinity)
              .padding(.vertical, 11)
              .foregroundStyle(.white)
              .background(
                RoundedRectangle(cornerRadius: BaristaTheme.Radius.chip)
                  .fill(Color.accentColor)
              )
          }
          .buttonStyle(.plain)

          Button(action: onSettings) {
            Label("Open Settings", systemImage: "gearshape")
              .font(.subheadline.weight(.medium))
              .frame(maxWidth: .infinity)
              .padding(.vertical, 10)
              .foregroundStyle(Color.accentColor)
              .background(
                RoundedRectangle(cornerRadius: BaristaTheme.Radius.chip)
                  .fill(Color.accentColor.opacity(BaristaTheme.tonalOpacity(for: colorScheme)))
              )
              .overlay(
                RoundedRectangle(cornerRadius: BaristaTheme.Radius.chip)
                  .stroke(Color.accentColor.opacity(BaristaTheme.hairlineOpacity(for: colorScheme)), lineWidth: BaristaTheme.hairlineWidth)
              )
          }
          .buttonStyle(.plain)
        }
      }
      .padding(BaristaTheme.Spacing.xl)
      .frame(maxWidth: 360)
      .background(
        RoundedRectangle(cornerRadius: BaristaTheme.Radius.card)
          .fill(Color(.secondarySystemGroupedBackground))
      )
      .overlay(
        RoundedRectangle(cornerRadius: BaristaTheme.Radius.card)
          .stroke(Color(.separator).opacity(BaristaTheme.hairlineOpacity(for: colorScheme)), lineWidth: BaristaTheme.hairlineWidth)
      )
      .padding(.horizontal, BaristaTheme.Spacing.lg)

      Spacer(minLength: 0)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}
