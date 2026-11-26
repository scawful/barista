import BaristaControlPanelCore
import SwiftUI

/// The Style inspector: overrides for the element clicked in the preview.
struct ElementInspector: View {
  @EnvironmentObject var model: AppModel

  var body: some View {
    Scrolling {
      VStack(alignment: .leading, spacing: 14) {
        switch model.inspected {
        case nil:
          ContentUnavailableView("Nothing selected", systemImage: "cursorarrow.click.2",
                                 description: Text("Click the bar, a widget, the popup, or the dock in the preview."))
            .padding(.top, 60)
        case .bar?: BarInspector()
        case let .item(id)?: ItemSettings(id: id)
        case .popup?: PopupInspector()
        case .dock?: DockInspector()
        }
      }
      .padding(16)
    }
  }
}

/// Header for an inspector: symbol, title, and where it lives.
private struct InspectorHeader: View {
  let title: String
  let symbol: String
  var detail: String?

  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: symbol)
        .font(.title3)
        .frame(width: 32, height: 32)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.quaternary))
      VStack(alignment: .leading, spacing: 2) {
        Text(title).font(.title3.weight(.semibold))
        if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
      }
    }
  }
}

private struct BarInspector: View {
  @EnvironmentObject var model: AppModel

  var body: some View {
    let state = model.state
    InspectorHeader(title: "Bar", symbol: "menubar.rectangle", detail: "Shape and edge. Height, color, and radius are tokens.")
    VStack(alignment: .leading, spacing: 0) {
      ChoiceRow(title: "Rounded corners", selection: state.text("appearance.bar_corners", default: "all"),
                options: [("all", "All"), ("top", "Top"), ("bottom", "Bottom"), ("none", "None")])
      Row("Margin", detail: "Inset from the screen edges") {
        ValueSlider(value: state.number("appearance.bar_margin", default: 0), range: 0...24, width: 120,
                    format: ValueSlider.points)
      }
      Row("Vertical offset") {
        ValueSlider(value: state.number("appearance.bar_y_offset", default: 0), range: -10...20, width: 120,
                    format: ValueSlider.points)
      }
      Row("Border width") {
        ValueSlider(value: state.number("appearance.bar_border_width", default: 0), range: 0...4, width: 120,
                    format: ValueSlider.points)
      }
      Row("Border color") {
        ColorWell(color: state.color("appearance.bar_border_color", default: "0x00000000"))
      }
    }
  }
}

private struct PopupInspector: View {
  @EnvironmentObject var model: AppModel

  private let styles = ["Light", "Regular", "Medium", "Semibold", "Bold", "Heavy"].map { ($0, $0) }

  var body: some View {
    let state = model.state
    InspectorHeader(title: "Popup menu", symbol: "filemenu.and.selection",
                    detail: "Every bar popup. Background, text, and radius are tokens.")
    VStack(alignment: .leading, spacing: 0) {
      Row("Row height") {
        ValueSlider(value: state.number("appearance.menu_item_height", default: 23), range: 16...36, width: 120,
                    format: ValueSlider.points)
      }
      Row("Header height") {
        ValueSlider(value: state.number("appearance.menu_header_height", default: 25), range: 16...36, width: 120,
                    format: ValueSlider.points)
      }
      ChoiceRow(title: "Row weight", selection: state.text("appearance.menu_font_style", default: "Regular"),
                options: styles)
      ChoiceRow(title: "Header weight", selection: state.text("appearance.menu_header_font_style", default: "Semibold"),
                options: styles)
      Row("Border width") {
        ValueSlider(value: state.number("appearance.popup_border_width", default: 1), range: 0...4, width: 120,
                    format: ValueSlider.points)
      }
      Row("Border color") {
        ColorWell(color: state.color("appearance.popup_border_color", default: "0x30cdd6f4"))
      }
      ToggleRow(title: "Shadow", isOn: state.bool("appearance.popup_shadow", default: true))
      Row("Submenu close delay") {
        ValueSlider(value: state.number("appearance.submenu_close_delay", default: 0.25, integer: false),
                    range: 0...1, step: 0.05, width: 120, format: ValueSlider.seconds)
      }
    }
  }
}

private struct DockInspector: View {
  @EnvironmentObject var model: AppModel

  var body: some View {
    let dock = model.dock
    InspectorHeader(title: "Dock", symbol: "dock.rectangle", detail: "dock.json · applies on the dock's next reveal")
    VStack(alignment: .leading, spacing: 0) {
      Row("Icon size") {
        ValueSlider(value: dock.number("settings.icon_size", default: 44, reload: false), range: 24...96, width: 120,
                    format: ValueSlider.points)
      }
      Row("Magnification") {
        ValueSlider(value: dock.number("settings.magnification", default: 1.6, integer: false, reload: false),
                    range: 1...2.5, step: 0.05, width: 120, format: ValueSlider.scale)
      }
      Row("Spacing") {
        ValueSlider(value: dock.number("settings.spacing", default: 4, reload: false), range: 0...16, width: 120,
                    format: ValueSlider.points)
      }
      ChoiceRow(title: "Look", detail: "Barista follows the bar's colors",
                selection: dock.text("settings.theme", default: "barista", reload: false),
                options: [("barista", "Barista"), ("system", "System")])
    }
    Button("Reveal, pinned order, and Files in Layout") { model.surface = .layout }
      .buttonStyle(.link)
  }
}

/// A bar item's settings: visibility, background, glyphs, and item-specific
/// options. Used by the Style inspector and by a selected Layout chip.
struct ItemSettings: View {
  @EnvironmentObject var model: AppModel
  let id: String
  @State private var glyphTarget = ""

  var body: some View {
    if let item = BarLayout.item(id) {
      let state = model.state
      let look = BarLook(state: state.root, theme: model.currentTheme)
      InspectorHeader(title: item.title, symbol: item.symbol, detail: "\(item.zone.title) zone · item \(item.id)")
      VStack(alignment: .leading, spacing: 0) {
        if item.toggle != nil {
          ToggleRow(title: "Show on the bar", detail: item.toggle,
                    isOn: Binding(get: { item.isVisible(in: state.root) }, set: { model.setVisible(item, $0) }))
        } else {
          Row("Show on the bar", detail: "Always shown") { Image(systemName: "lock").foregroundStyle(.secondary) }
        }
        if BarLook.widgetColorIDs.contains(id) {
          Row("Background", detail: state.value(at: ["widget_colors", id]) == nil ? "From the theme" : "widget_colors.\(id)") {
            HStack(spacing: 6) {
              ColorWell(color: Binding(get: { look.widgetColor(id) }, set: { newValue in
                state.set(path: ["widget_colors", id], .string(newValue.hex), undo: "\(item.title) Background")
              }))
              Button {
                state.set(path: ["widget_colors", id], nil, undo: "Reset \(item.title) Background")
              } label: {
                Image(systemName: "arrow.uturn.backward")
              }
              .buttonStyle(.borderless)
              .help("Use the theme's color")
              .disabled(state.value(at: ["widget_colors", id]) == nil)
            }
          }
        }
        specific(item)
      }
      if !item.iconKeys.isEmpty {
        glyphs(item)
      }
    }
  }

  @ViewBuilder
  private func specific(_ item: BarItem) -> some View {
    let state = model.state
    switch item.id {
    case "clock":
      ChoiceRow(title: "Weight", selection: state.text("appearance.clock_font_style", default: "Semibold"),
                options: ["Regular", "Medium", "Semibold", "Bold", "Heavy"].map { ($0, $0) })
    case "system_info":
      VStack(alignment: .leading, spacing: 4) {
        Text("Popup rows").font(.subheadline.weight(.medium)).padding(.top, 8)
        FlowLayout(spacing: 6) {
          ForEach(Self.systemInfoRows, id: \.key) { row in
            Toggle(row.title, isOn: state.bool("system_info_items." + row.key, default: row.on))
              .toggleStyle(.button)
              .controlSize(.small)
          }
        }
      }
      .padding(.vertical, 4)
    case "apple":
      ToggleRow(title: "Show missing apps", detail: "menus.apple.show_missing",
                isOn: state.bool("menus.apple.show_missing", default: false))
      Button("Menu sections and order in Layout") { model.surface = .layout }
        .buttonStyle(.link)
        .padding(.vertical, 4)
    case "control_center":
      ToggleRow(title: "Show label", isOn: state.bool("integrations.control_center.show_label", default: false))
    case "spaces":
      Button("Spaces behavior in Layout") { model.surface = .layout }
        .buttonStyle(.link)
        .padding(.vertical, 4)
    default:
      EmptyView()
    }
  }

  private static let systemInfoRows: [(key: String, title: String, on: Bool)] = [
    ("cpu", "CPU", false), ("mem", "Memory", true), ("disk", "Disk", true), ("net", "Network", true),
    ("swap", "Swap", true), ("uptime", "Uptime", true), ("procs", "Processes", true), ("docs", "Docs", true),
    ("actions", "Actions", true),
  ]

  @ViewBuilder
  private func glyphs(_ item: BarItem) -> some View {
    let state = model.state
    let target = item.iconKeys.contains(glyphTarget) ? glyphTarget : item.iconKeys[0]
    VStack(alignment: .leading, spacing: 8) {
      Text("Glyphs").font(.subheadline.weight(.medium))
      ForEach(item.iconKeys, id: \.self) { key in
        HStack(spacing: 8) {
          GlyphView(glyph: BarLook(state: state.root, theme: nil).glyph(key), family: model.glyphFontName, size: 18)
            .frame(width: 30, height: 30)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
              .fill(key == target ? AnyShapeStyle(Color.accentColor.opacity(0.25)) : AnyShapeStyle(.quaternary)))
            .onTapGesture { glyphTarget = key }
          Text(key.replacingOccurrences(of: "icons.", with: "").replacingOccurrences(of: "_", with: " ").capitalized)
            .frame(width: 70, alignment: .leading)
          CommitText(text: state.text(key, default: ""), prompt: "Default", width: 90,
                     font: .custom(model.glyphFontName, size: 13))
        }
      }
      Text("Pick for \(target.replacingOccurrences(of: "icons.", with: ""))")
        .font(.caption)
        .foregroundStyle(.secondary)
      LazyVGrid(columns: Array(repeating: GridItem(.fixed(30), spacing: 4), count: 7), spacing: 4) {
        ForEach(Glyphs.suggestions, id: \.self) { glyph in
          Button {
            state.set(target, .string(glyph), undo: "\(item.title) Glyph")
          } label: {
            GlyphView(glyph: glyph, family: model.glyphFontName, size: 17)
              .frame(width: 30, height: 28)
              .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.quaternary.opacity(0.6)))
          }
          .buttonStyle(.plain)
        }
      }
      .fixedSize(horizontal: true, vertical: false)
    }
    .padding(.top, 6)
  }
}
