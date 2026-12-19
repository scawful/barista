import AppKit
import SwiftUI

/// Shared macOS HIG chrome & inspector primitives for Barista Suite.
/// Design principles:
/// - Reduced chrome: buttons recede at rest and illuminate gently on hover.
/// - Generous hit targets (`>= 34×34 pt` base, scaling linearly with `uiScale`).
/// - Flat inspector hierarchy: crisp section headers + subtle `Divider()` lines (no nested boxes).
struct ChromeButtonStyle: ButtonStyle {
  var size = CGSize(width: 34, height: 34)
  var symbol: CGFloat = 16
  var weight = Font.Weight.regular
  var active = false
  var flexibleWidth = false

  /// Secondary step/toggle buttons in Chrome bars: comfortable minimum 30pt hit target.
  static let small = ChromeButtonStyle(size: CGSize(width: 30, height: 28), symbol: 13, weight: .medium)

  static func small(uiScale: Double, active: Bool = false) -> ChromeButtonStyle {
    let scale = CGFloat(uiScale)
    return ChromeButtonStyle(
      size: CGSize(width: max(28, (30 * scale).rounded()), height: max(28, (30 * scale).rounded())),
      symbol: max(12, (13 * scale).rounded()),
      weight: .medium,
      active: active
    )
  }

  static func toolbar(uiScale: Double, active: Bool = false) -> ChromeButtonStyle {
    let scale = CGFloat(uiScale)
    return ChromeButtonStyle(
      size: CGSize(width: max(32, (34 * scale).rounded()),
                   height: max(32, (34 * scale).rounded())),
      symbol: max(14, (16 * scale).rounded()),
      active: active
    )
  }

  func makeBody(configuration: Configuration) -> some View {
    Chrome(configuration: configuration, size: size, symbol: symbol, weight: weight,
           active: active, flexibleWidth: flexibleWidth)
  }

  private struct Chrome: View {
    let configuration: ButtonStyleConfiguration
    let size: CGSize
    let symbol: CGFloat
    let weight: Font.Weight
    let active: Bool
    let flexibleWidth: Bool
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    var body: some View {
      let lit = configuration.isPressed ? 0.16 : active ? 0.14 : hovering && enabled ? 0.08 : 0
      let fill: Color = active ? Color.accentColor.opacity(0.16) : Color.primary.opacity(lit)
      let tint: AnyShapeStyle = active ? AnyShapeStyle(Color.accentColor)
        : (enabled ? AnyShapeStyle(.primary.opacity(hovering ? 0.95 : 0.78)) : AnyShapeStyle(.tertiary))
      configuration.label
        .font(.system(size: symbol, weight: weight))
        .foregroundStyle(tint)
        .frame(width: flexibleWidth ? nil : size.width, height: size.height)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(fill))
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .onHover { hovering = $0 }
    }
  }
}

/// Clean macOS filter/action pill: borderless at rest, subtle hover fill, accent when active.
struct ViewBarPillButton: View {
  let title: String
  var symbol: String? = nil
  let active: Bool
  let uiScale: Double
  var monospaced = false
  let help: String
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    let scale = CGFloat(uiScale)
    let fontSize = max(12, (12.5 * scale).rounded())
    let baseFont: Font = monospaced
      ? .system(size: fontSize, weight: active ? .semibold : .regular).monospacedDigit()
      : .system(size: fontSize, weight: active ? .semibold : .regular)
    Button(action: action) {
      HStack(spacing: max(4, (5 * scale).rounded())) {
        if let symbol {
          Image(systemName: symbol)
            .font(.system(size: max(11.5, (12 * scale).rounded()), weight: .regular))
        }
        if !title.isEmpty {
          Text(title)
            .font(baseFont)
            .lineLimit(1)
        }
      }
      .padding(.horizontal, max(10, (11 * scale).rounded()))
      .padding(.vertical, max(5, (6 * scale).rounded()))
      .frame(minHeight: max(28, (30 * scale).rounded()))
      .foregroundStyle(active ? Color.accentColor : .primary.opacity(hovering ? 0.95 : 0.76))
      .background(
        RoundedRectangle(cornerRadius: 7, style: .continuous)
          .fill(active ? Color.accentColor.opacity(0.16)
                : (hovering ? Color.primary.opacity(0.08) : Color.clear))
      )
      .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
    .buttonStyle(.plain)
    .onHover { hovering = $0 }
    .help(help)
  }
}

/// Helper that creates a genuinely point-size-scaled SF Symbol `Image` via AppKit `NSImage`.
/// Needed inside macOS SwiftUI `Menu` labels (which ignore `.font(.system(size:))` on `Image(systemName:)`).
enum ScaledSymbol {
  static func image(_ name: String, pointSize: CGFloat, weight: NSFont.Weight = .regular) -> Image {
    if let base = NSImage(systemSymbolName: name, accessibilityDescription: nil) {
      let cfg = NSImage.SymbolConfiguration(pointSize: max(10, pointSize.rounded()), weight: weight)
      if let configured = base.withSymbolConfiguration(cfg) {
        configured.isTemplate = true
        return Image(nsImage: configured)
      }
    }
    return Image(systemName: name)
  }
}

/// Borderless macOS HIG toolbar icon button with generous hover-illuminated hitbox.
struct BaristaIconButton: View {
  let symbol: String
  var active: Bool = false
  var help: String = ""
  var darkChrome: Bool = false
  var tint: Color? = nil
  let uiScale: Double
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    let scale = CGFloat(uiScale)
    let hit = max(32, (34 * scale).rounded())
    let iconSize = max(14, (16 * scale).rounded())
    let fg: Color = {
      if let tint { return tint }
      if active { return darkChrome ? .white : .accentColor }
      return darkChrome ? Color.white.opacity(hovering ? 1.0 : 0.85) : Color.primary.opacity(hovering ? 0.95 : 0.76)
    }()
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: iconSize, weight: active ? .semibold : .regular))
        .foregroundStyle(fg)
        .frame(width: hit, height: hit)
        .background(
          RoundedRectangle(cornerRadius: 7, style: .continuous).fill(
            active
              ? (darkChrome ? Color.white.opacity(0.24) : Color.accentColor.opacity(0.16))
              : (hovering ? (darkChrome ? Color.white.opacity(0.14) : Color.primary.opacity(0.08)) : Color.clear)
          )
        )
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
    .buttonStyle(.plain)
    .onHover { hovering = $0 }
    .help(help)
  }
}

/// Flat macOS HIG Inspector section: clean header label + content + generous breathing room.
struct BaristaInspectorSection<Content: View>: View {
  let title: String?
  var subtitle: String? = nil
  var trailing: AnyView? = nil
  @ObservedObject private var prefs = SidebarPreferences.shared
  @ViewBuilder let content: () -> Content

  init(_ title: String? = nil, subtitle: String? = nil, @ViewBuilder content: @escaping () -> Content) {
    self.title = title
    self.subtitle = subtitle
    self.content = content
  }

  var body: some View {
    VStack(alignment: .leading, spacing: prefs.scaled(12)) {
      if let title, !title.isEmpty {
        VStack(alignment: .leading, spacing: 2) {
          HStack(alignment: .firstTextBaseline) {
            Text(title.uppercased())
              .font(prefs.font(11, weight: .semibold))
              .tracking(0.5)
              .foregroundStyle(.secondary)
            Spacer()
            if let trailing { trailing }
          }
          if let subtitle, !subtitle.isEmpty {
            Text(subtitle)
              .font(prefs.font(11.5))
              .foregroundStyle(.tertiary)
          }
        }
      }
      content()
    }
    .padding(.horizontal, prefs.scaled(18))
    .padding(.vertical, prefs.scaled(15))
  }
}

/// Flat collapsible inspector section matching Photomator / Pixelmator Pro progressive disclosure.
struct BaristaInspectorDisclosure<Content: View>: View {
  let title: String
  var detail: String? = nil
  @Binding var isExpanded: Bool
  @ObservedObject private var prefs = SidebarPreferences.shared
  @State private var hovering = false
  @ViewBuilder let content: () -> Content

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Button {
        withAnimation(.easeInOut(duration: 0.16)) { isExpanded.toggle() }
      } label: {
        HStack(spacing: 8) {
          Image(systemName: "chevron.right")
            .font(prefs.font(11, weight: .semibold))
            .foregroundStyle(.secondary)
            .rotationEffect(.degrees(isExpanded ? 90 : 0))
            .frame(width: 16)
          Text(title)
            .font(prefs.font(13, weight: .semibold))
            .foregroundStyle(.primary)
          Spacer(minLength: 8)
          if let detail, !detail.isEmpty {
            Text(detail)
              .font(prefs.font(11.5))
              .foregroundStyle(.secondary)
              .lineLimit(1)
              .truncationMode(.tail)
          }
        }
        .padding(.horizontal, prefs.scaled(18))
        .padding(.vertical, prefs.scaled(12))
        .frame(minHeight: max(40, prefs.scaled(42)))
        .background(hovering ? Color.primary.opacity(0.04) : Color.clear)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .onHover { hovering = $0 }

      if isExpanded {
        VStack(alignment: .leading, spacing: prefs.scaled(12)) {
          content()
        }
        .padding(.horizontal, prefs.scaled(18))
        .padding(.top, prefs.scaled(4))
        .padding(.bottom, prefs.scaled(16))
      }
    }
  }
}

/// Stacked clean macOS HIG form row: clear label + optional right detail above a full-width control.
struct BaristaLabeledControl<Content: View>: View {
  let title: String
  var detail: String? = nil
  var helpText: String? = nil
  @ObservedObject private var prefs = SidebarPreferences.shared
  @ViewBuilder let content: () -> Content

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(alignment: .firstTextBaseline) {
        Text(title)
          .font(prefs.font(12.5, weight: .medium))
          .foregroundStyle(.primary.opacity(0.88))
        Spacer(minLength: 6)
        if let detail, !detail.isEmpty {
          Text(detail)
            .font(prefs.monoFont(11.5))
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      }
      content()
      if let helpText, !helpText.isEmpty {
        Text(helpText)
          .font(prefs.font(11))
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}

/// Clean workflow progress pill for multi-step studios (Subjects, Batch Pipelines).
struct BaristaPipelineStepPill: View {
  let step: Int
  let title: String
  let detail: String
  let completed: Bool
  let active: Bool
  var action: (() -> Void)? = nil
  @ObservedObject private var prefs = SidebarPreferences.shared

  var body: some View {
    let pill = HStack(spacing: 7) {
      ZStack {
        Circle()
          .fill(completed ? Color.mint : (active ? Color.accentColor : Color.primary.opacity(0.12)))
          .frame(width: max(20, prefs.scaled(22)), height: max(20, prefs.scaled(22)))
        if completed {
          Image(systemName: "checkmark")
            .font(.system(size: max(10, prefs.scaled(10.5)), weight: .bold))
            .foregroundStyle(.black.opacity(0.85))
        } else {
          Text("\(step)")
            .font(prefs.monoFont(11, weight: .bold))
            .foregroundStyle(active ? .white : .secondary)
        }
      }
      VStack(alignment: .leading, spacing: 1) {
        Text(title)
          .font(prefs.font(12, weight: active ? .semibold : .medium))
          .foregroundStyle(active || completed ? .primary : .secondary)
        Text(detail)
          .font(prefs.font(10.5))
          .foregroundStyle(completed ? .mint : .secondary)
          .lineLimit(1)
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 6)
    .background(
      RoundedRectangle(cornerRadius: 8, style: .continuous)
        .fill(active ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.03))
    )
    .overlay(
      RoundedRectangle(cornerRadius: 8, style: .continuous)
        .strokeBorder(active ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.07), lineWidth: 1)
    )
    .contentShape(Rectangle())

    if let action {
      Button(action: action) { pill }.buttonStyle(.plain)
    } else {
      pill
    }
  }
}

/// Unified percentage slider row shared across AI Media Lab and Viewer Inspector.
struct BaristaSliderRow: View {
  let title: String
  @Binding var value: Double
  var range: ClosedRange<Double> = 0...1
  var signed: Bool = false
  var defaultValue: Double? = nil
  var subtitle: String? = nil
  @ObservedObject private var prefs = SidebarPreferences.shared

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(alignment: .firstTextBaseline) {
        Text(title)
          .font(prefs.font(12.5, weight: .medium))
          .foregroundStyle(.primary.opacity(0.9))
        Spacer()
        let pct = Int((value * 100).rounded())
        Text(signed && pct > 0 ? "+\(pct)%" : "\(pct)%")
          .font(prefs.monoFont(12, weight: .medium))
          .foregroundStyle(.secondary)
          .onTapGesture(count: 2) {
            if let def = defaultValue { value = def }
          }
          .help(defaultValue != nil ? "Double-click to reset to default" : "")
      }
      Slider(value: $value, in: range)
        .controlSize(prefs.controlSize)
      if let subtitle, !subtitle.isEmpty {
        Text(subtitle)
          .font(prefs.font(11))
          .foregroundStyle(.secondary)
      }
    }
  }
}
