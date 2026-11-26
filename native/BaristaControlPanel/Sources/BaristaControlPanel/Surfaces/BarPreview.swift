import AppKit
import BaristaControlPanelCore
import ImageIO
import SwiftUI

/// The bar's look, read from state.json the way modules/bar_config.lua and
/// widgets.lua read it: state.json values first, then the theme, then the
/// modules/state.lua defaults.
struct BarLook {
  let state: JSONValue
  let theme: Theme?

  private func color(_ key: String, _ fallback: String) -> RGBA {
    RGBA(json: state[jsonPath("appearance." + key)]) ?? RGBA(hex: fallback)!
  }

  private func number(_ key: String, _ fallback: Double) -> CGFloat {
    CGFloat(state[jsonPath("appearance." + key)]?.doubleValue ?? fallback)
  }

  private func text(_ key: String, _ fallback: String) -> String {
    let value = state[jsonPath("appearance." + key)]?.stringValue ?? ""
    return value.isEmpty ? fallback : value
  }

  var bar: RGBA { RGBA(json: state[jsonPath("appearance.bar_color")]) ?? theme?.barBackground ?? RGBA(hex: "0xC021162F")! }
  var height: CGFloat { number("bar_height", 28) }
  var corner: CGFloat { number("corner_radius", 0) }
  var corners: String { text("bar_corners", "all").lowercased() }
  var margin: CGFloat { number("bar_margin", 0) }
  var yOffset: CGFloat { number("bar_y_offset", 0) }
  var borderWidth: CGFloat { number("bar_border_width", 0) }
  var borderColor: RGBA { color("bar_border_color", "0x00000000") }
  var blur: CGFloat { number("blur_radius", 30) }
  var paddingLeft: CGFloat { number("bar_padding_left", 14) }
  var paddingRight: CGFloat { number("bar_padding_right", 14) }
  var widgetCorner: CGFloat { number("widget_corner_radius", 6) }
  var scale: CGFloat { number("widget_scale", 1) }
  var groupBackground: RGBA { color("group_bg_color", "0x30313244") }
  var groupBorder: RGBA { color("group_border_color", "0x20585b70") }

  var fontText: String { text("font_text", "Source Code Pro") }
  var fontIcon: String { text("font_icon", "Hack Nerd Font") }
  var fontPopup: String { text("font_popup", "SF Pro") }
  var clockStyle: String { text("clock_font_style", "Semibold") }

  /// Bar labels use the theme's WHITE (as widgets.lua does).
  var label: RGBA { theme?.color("WHITE") ?? RGBA(hex: "0xFFE8EDF7")! }
  var accent: RGBA { StyleToken.accent.value(in: state).color ?? RGBA(hex: "0xFFCBA6F7")! }

  var popupBackground: RGBA { color("menu_popup_bg_color", "0xE021162F") }
  var popupBorder: RGBA { color("popup_border_color", "0x30cdd6f4") }
  var popupBorderWidth: CGFloat { number("popup_border_width", 1) }
  var popupCorner: CGFloat { number("popup_corner_radius", 10) }
  var popupPadding: CGFloat { number("menu_padding", 6) }
  var popupShadow: Bool { state[jsonPath("appearance.popup_shadow")]?.boolValue ?? true }
  var popupLabel: RGBA { color("menu_label_color", "0xffe8edf7") }
  var hover: RGBA { color("submenu_hover_color", "0x80cba6f7") }
  var itemHeight: CGFloat { number("menu_item_height", 23) }
  var headerHeight: CGFloat { number("menu_header_height", 25) }
  var itemCorner: CGFloat { number("menu_item_corner_radius", 6) }
  var popupFontSize: CGFloat { 13 + number("menu_font_size_offset", 0) }
  var menuStyle: String { text("menu_font_style", "Regular") }
  var headerStyle: String { text("menu_header_font_style", "Semibold") }

  /// widgets.lua: `widget_colors.<name>`, then the theme's widget color, then BG_SEC_COLR.
  func widgetColor(_ id: String) -> RGBA {
    if let custom = RGBA(json: state[["widget_colors", id]]) { return custom }
    if let themed = theme?.widgets[id] { return themed }
    return theme?.color("BG_SEC_COLR") ?? groupBackground
  }

  static let widgetColorIDs: Set<String> = ["clock", "battery", "volume", "system_info", "network"]

  func glyph(_ key: String) -> String {
    let value = state[jsonPath(key)]?.stringValue ?? ""
    return value.isEmpty ? (Glyphs.defaults[key] ?? "") : value
  }

  static func weight(_ style: String) -> Font.Weight {
    switch style.lowercased() {
    case "light": return .light
    case "medium": return .medium
    case "semibold": return .semibold
    case "bold": return .bold
    case "heavy", "black": return .heavy
    default: return .regular
    }
  }

  /// The bar's corners as bar_config.lua passes them (`all`, `top`, `bottom`, `none`).
  var shape: UnevenRoundedRectangle {
    let top: CGFloat = corners == "bottom" || corners == "none" ? 0 : corner
    let bottom: CGFloat = corners == "top" || corners == "none" ? 0 : corner
    return UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottom, bottomTrailingRadius: bottom,
                                  topTrailingRadius: top, style: .continuous)
  }
}

/// Default Nerd Font glyphs for `icons.*` members the bar leaves empty.
enum Glyphs {
  static let defaults: [String: String] = [
    "icons.apple": "\u{F179}", "icons.settings": "\u{F013}", "icons.clock": "\u{F017}",
    "icons.calendar": "\u{F073}", "icons.battery": "\u{F240}", "icons.wifi": "\u{F05A9}",
    "icons.wifi_off": "\u{F05AA}", "icons.volume": "\u{F028}", "icons.cpu": "\u{F4BC}",
    "icons.memory": "\u{F035B}", "icons.disk": "\u{F02CA}", "icons.swap": "\u{F04E1}",
    "icons.uptime": "\u{F0150}",
  ]

  /// A pick list for the inspector (Font Awesome and Material Design ranges of Nerd Fonts).
  static let suggestions: [String] = [
    "\u{F179}", "\u{F013}", "\u{F085}", "\u{F017}", "\u{F073}", "\u{F240}", "\u{F241}", "\u{F242}", "\u{F243}",
    "\u{F0E7}", "\u{F1EB}", "\u{F05A9}", "\u{F028}", "\u{F027}", "\u{F026}", "\u{F012}", "\u{F108}", "\u{F109}",
    "\u{F120}", "\u{F121}", "\u{F0E4}", "\u{F0A0}", "\u{F1C0}", "\u{F080}", "\u{F201}", "\u{F011}", "\u{F0F3}",
    "\u{F0F4}", "\u{F135}", "\u{F2DB}", "\u{F186}", "\u{F185}", "\u{F004}", "\u{F005}", "\u{F015}", "\u{F0BD9}",
  ]
}

/// Draws the selection and hover outline and opens the inspector on click.
struct Selectable: ViewModifier {
  let element: Element
  @Binding var selection: Element?
  var corner: CGFloat = 6
  @State private var hovering = false

  func body(content: Content) -> some View {
    content
      .contentShape(Rectangle())
      .overlay {
        RoundedRectangle(cornerRadius: corner + 3, style: .continuous)
          .strokeBorder(outline, style: StrokeStyle(lineWidth: selection == element ? 2 : 1,
                                                    dash: selection == element ? [] : [4, 3]))
          .padding(-3)
          .opacity(selection == element || hovering ? 1 : 0)
          .allowsHitTesting(false)
      }
      .onHover { hovering = $0 }
      .onTapGesture { selection = element }
      .help("Edit \(element.title)")
  }

  private var outline: Color {
    selection == element ? .accentColor : .white.opacity(0.75)
  }
}

extension View {
  func selectable(_ element: Element, _ selection: Binding<Element?>, corner: CGFloat = 6) -> some View {
    modifier(Selectable(element: element, selection: selection, corner: corner))
  }
}

/// The live preview: the desktop picture, the bar with its items in their
/// zones, the Apple popup, and a dock tile, all drawn from current values.
struct BarPreview: View {
  @EnvironmentObject var model: AppModel
  @Binding var selection: Element?

  var body: some View {
    let look = BarLook(state: model.state.root, theme: model.currentTheme)
    ZStack(alignment: .top) {
      Wallpaper()
        .contentShape(Rectangle())
        .onTapGesture { selection = nil }
      VStack(alignment: .leading, spacing: 6) {
        BarStrip(look: look, selection: $selection)
          .padding(.horizontal, 14 + look.margin)
          .padding(.top, max(0, 10 + look.yOffset))
        PopupPreview(look: look)
          .selectable(.popup, $selection, corner: look.popupCorner)
          .padding(.leading, 14 + look.margin + look.paddingLeft)
        Spacer(minLength: 0)
        HStack {
          Spacer()
          DockPreview(look: look)
            .selectable(.dock, $selection, corner: 16)
          Spacer()
        }
        .padding(.bottom, 12)
      }
    }
    .frame(height: 360)
    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator, lineWidth: 0.5))
    .environment(\.colorScheme, .dark)
  }
}

private struct BarStrip: View {
  @EnvironmentObject var model: AppModel
  let look: BarLook
  @Binding var selection: Element?

  var body: some View {
    let zones = model.zones
    ZStack {
      HStack(spacing: 6) {
        items(zones[.left] ?? [])
        Spacer(minLength: 16)
        items(zones[.right] ?? [])
      }
      HStack(spacing: 6) { items(zones[.center] ?? []) }
    }
    .padding(.leading, look.paddingLeft)
    .padding(.trailing, look.paddingRight)
    .frame(height: look.height)
    .frame(maxWidth: .infinity)
    .clipShape(look.shape)
    .background {
      ZStack {
        if look.blur > 0 { look.shape.fill(.ultraThinMaterial) }
        look.shape.fill(look.bar.color)
      }
    }
    .overlay { look.shape.strokeBorder(look.borderColor.color, lineWidth: look.borderWidth) }
    .contentShape(look.shape)
    .selectable(.bar, $selection, corner: look.corner)
  }

  @ViewBuilder
  private func items(_ ids: [String]) -> some View {
    ForEach(ids, id: \.self) { id in
      if let item = BarLayout.item(id), item.isVisible(in: model.state.root) {
        BarItemPreview(item: item, look: look)
          .lineLimit(1)
          .fixedSize()
          .selectable(.item(id), $selection, corner: look.widgetCorner)
      }
    }
  }
}

private struct BarItemPreview: View {
  @EnvironmentObject var model: AppModel
  let item: BarItem
  let look: BarLook

  private var size: CGFloat { 12.5 * look.scale }
  private var textFont: Font { .custom(look.fontText, size: size).weight(.medium) }

  var body: some View {
    switch item.id {
    case "apple":
      GlyphView(glyph: look.glyph("icons.apple"), family: model.glyphFontName, size: size + 3)
        .foregroundStyle(look.label.color)
        .padding(.horizontal, 4)
    case "spaces":
      HStack(spacing: 4) {
        ForEach(1...5, id: \.self) { index in
          Text("\(index)")
            .font(textFont)
            .foregroundStyle(look.label.color.opacity(index == 2 ? 1 : 0.75))
            .frame(minWidth: 18 * look.scale)
            .padding(.horizontal, 4)
            .frame(height: max(16, look.height - 8))
            .background(RoundedRectangle(cornerRadius: look.widgetCorner, style: .continuous)
              .fill(index == 2 ? look.accent.withOpacity(0.55).color : look.groupBackground.color))
            .overlay(RoundedRectangle(cornerRadius: look.widgetCorner, style: .continuous)
              .strokeBorder(look.groupBorder.color, lineWidth: 1))
        }
      }
    case "front_app":
      HStack(spacing: 6) {
        Image(nsImage: NSWorkspace.shared.icon(forFile: "/System/Library/CoreServices/Finder.app"))
          .resizable()
          .frame(width: size + 4, height: size + 4)
        Text("Finder").font(textFont.weight(.semibold)).foregroundStyle(look.label.color)
      }
    case "agents": widget(glyph: item.glyph, label: "2")
    case "afs_approvals": widget(glyph: item.glyph, label: "0")
    case "control_center": widget(glyph: look.glyph("icons.settings"), label: nil)
    case "system_info": widget(glyph: look.glyph("icons.cpu"), label: "12%  9/32G")
    case "network": widget(glyph: look.glyph("icons.wifi"), label: nil)
    case "volume": widget(glyph: look.glyph("icons.volume"), label: "60%")
    case "battery": widget(glyph: look.glyph("icons.battery"), label: "87%")
    case "clock":
      widget(glyph: look.glyph("icons.clock"), label: Self.clock.string(from: Date()),
             weight: BarLook.weight(look.clockStyle))
    default: widget(glyph: item.glyph, label: item.title)
    }
  }

  private static let clock: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "EEE d  HH:mm"
    return formatter
  }()

  private func widget(glyph: String, label: String?, weight: Font.Weight = .medium) -> some View {
    HStack(spacing: 6) {
      GlyphView(glyph: glyph, family: model.glyphFontName, size: size)
      if let label { Text(label).font(.custom(look.fontText, size: size).weight(weight)).monospacedDigit() }
    }
    .foregroundStyle(look.label.color)
    .padding(.horizontal, 8 * look.scale)
    .frame(height: max(16, look.height - 6))
    .background(RoundedRectangle(cornerRadius: look.widgetCorner, style: .continuous)
      .fill(LookColor.widget(look, item.id).color))
  }
}

private enum LookColor {
  static func widget(_ look: BarLook, _ id: String) -> RGBA {
    BarLook.widgetColorIDs.contains(id) ? look.widgetColor(id) : look.groupBackground
  }
}

/// The Apple menu popup, drawn with the popup and menu values.
private struct PopupPreview: View {
  @EnvironmentObject var model: AppModel
  let look: BarLook

  private let rows: [(kind: String, glyph: String, title: String)] = [
    ("header", "\u{F003B}", "Apps"),
    ("row", "\u{F120}", "Ghostty"),
    ("hover", "\u{F121}", "Emacs"),
    ("row", "\u{F0BD9}", "Yaze"),
    ("header", "\u{F0626}", "Workflows"),
    ("row", "\u{F013}", "Barista Settings…"),
  ]

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
        HStack(spacing: 8) {
          GlyphView(glyph: row.glyph, family: model.glyphFontName, size: look.popupFontSize - 1)
            .frame(width: 16)
          Text(row.title)
            .font(.custom(look.fontPopup, size: look.popupFontSize)
              .weight(BarLook.weight(row.kind == "header" ? look.headerStyle : look.menuStyle)))
          Spacer(minLength: 24)
          if row.kind == "hover" {
            GlyphView(glyph: "\u{F054}", family: model.glyphFontName, size: look.popupFontSize - 4).opacity(0.7)
          }
        }
        .foregroundStyle(look.popupLabel.color.opacity(row.kind == "header" ? 0.7 : 1))
        .padding(.horizontal, 8)
        .frame(height: row.kind == "header" ? look.headerHeight : look.itemHeight)
        .background(RoundedRectangle(cornerRadius: look.itemCorner, style: .continuous)
          .fill(row.kind == "hover" ? look.hover.color : .clear))
      }
    }
    .padding(look.popupPadding)
    .frame(width: 230)
    .background {
      ZStack {
        RoundedRectangle(cornerRadius: look.popupCorner, style: .continuous).fill(.ultraThinMaterial)
        RoundedRectangle(cornerRadius: look.popupCorner, style: .continuous).fill(look.popupBackground.color)
      }
    }
    .overlay(RoundedRectangle(cornerRadius: look.popupCorner, style: .continuous)
      .strokeBorder(look.popupBorder.color, lineWidth: look.popupBorderWidth))
    .shadow(color: .black.opacity(look.popupShadow ? 0.35 : 0), radius: 12, y: 6)
  }
}

/// A dock tile from dock.json: pinned app icons at the dock's size and theme.
private struct DockPreview: View {
  @EnvironmentObject var model: AppModel
  let look: BarLook

  var body: some View {
    let settings = model.dock
    let size = CGFloat(min(max(settings.double("settings.icon_size", default: 44), 24), 96)) * 0.8
    let spacing = CGFloat(settings.double("settings.spacing", default: 4))
    let barista = settings.string("settings.theme", default: "barista") != "system"
    HStack(spacing: spacing) {
      ForEach(Array(icons.enumerated()), id: \.offset) { _, icon in
        Image(nsImage: icon).resizable().interpolation(.high).frame(width: size, height: size)
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 6)
    .background {
      ZStack {
        RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.regularMaterial)
        if barista { RoundedRectangle(cornerRadius: 16, style: .continuous).fill(look.bar.color) }
      }
    }
    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.15), lineWidth: 0.5))
  }

  /// The first pinned apps' icons; a group shows a folder.
  private var icons: [NSImage] {
    let pinned = model.dock.value("pinned")?.arrayValue ?? []
    let images = pinned.prefix(8).map { entry -> NSImage in
      if let path = entry[["path"]]?.stringValue {
        return NSWorkspace.shared.icon(forFile: BaristaPaths.expand(path))
      }
      return NSWorkspace.shared.icon(for: .folder)
    }
    return images.isEmpty
      ? [NSWorkspace.shared.icon(forFile: "/System/Library/CoreServices/Finder.app")] : Array(images)
  }
}

/// The main display's desktop picture, downsampled once; a gradient when unreadable.
private struct Wallpaper: View {
  private static let image: NSImage? = {
    guard let screen = NSScreen.main, let url = NSWorkspace.shared.desktopImageURL(for: screen),
          let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceThumbnailMaxPixelSize: 1800,
      kCGImageSourceCreateThumbnailWithTransform: true,
    ]
    guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
    return NSImage(cgImage: thumbnail, size: NSSize(width: thumbnail.width, height: thumbnail.height))
  }()

  var body: some View {
    if let image = Self.image {
      GeometryReader { proxy in
        Image(nsImage: image)
          .resizable()
          .aspectRatio(contentMode: .fill)
          .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
          .clipped()
      }
    } else {
      LinearGradient(colors: [Color(red: 0.16, green: 0.12, blue: 0.27), Color(red: 0.36, green: 0.22, blue: 0.38)],
                     startPoint: .topLeading, endPoint: .bottomTrailing)
    }
  }
}
