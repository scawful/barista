import AppKit
import BaristaControlPanelCore
import SwiftUI

/// Layout: the bar's three zones with draggable chips, then Spaces, the
/// Apple menu, and the Dock.
struct LayoutSurface: View {
  @EnvironmentObject var model: AppModel

  var body: some View {
    Scrolling {
      VStack(alignment: .leading, spacing: 16) {
        ZonesCard()
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 440), spacing: 16, alignment: .top)], alignment: .leading,
                  spacing: 16) {
          SpacesCard()
          MenuCard()
        }
        DockCard()
      }
      .padding(20)
    }
  }
}

// MARK: Zones

private struct ZonesCard: View {
  @EnvironmentObject var model: AppModel

  var body: some View {
    let zones = model.zones
    Card("Bar", symbol: "menubar.rectangle",
         note: "Drag chips between zones; click one for its settings. The order saves to bar_layout and shows in the Style preview; the bar's Lua still places items itself.") {
      Button("Reset") { model.resetLayout() }
        .disabled(BarLayout.isDefault(zones))
    } content: {
      HStack(alignment: .top, spacing: 10) {
        ForEach(BarZone.allCases) { zone in
          ZoneColumn(zone: zone, ids: zones[zone] ?? [])
        }
      }
      if let selected = model.layoutSelection {
        Divider().padding(.vertical, 12)
        VStack(alignment: .leading, spacing: 10) {
          ItemSettings(id: selected)
        }
        .frame(maxWidth: 560, alignment: .leading)
      }
    }
  }
}

private struct ZoneColumn: View {
  @EnvironmentObject var model: AppModel
  @Environment(\.isSnapshot) private var isSnapshot
  let zone: BarZone
  let ids: [String]
  @State private var targeted = false

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(zone.title).font(.subheadline.weight(.semibold))
        Text("\(ids.count)").font(.caption).foregroundStyle(.secondary)
      }
      FlowLayout(spacing: 6) {
        ForEach(ids, id: \.self) { id in
          if let item = BarLayout.item(id) {
            Chip(item: item, zone: zone)
          }
        }
      }
      .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
    }
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .topLeading)
    .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
      .fill(targeted ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04)))
    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
      .strokeBorder(targeted ? Color.accentColor : Color.secondary.opacity(0.25),
                    style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
    .applying(!isSnapshot) { view in
      view.dropDestination(for: String.self) { dropped, _ in
        guard let id = dropped.first, BarLayout.item(id) != nil else { return false }
        withAnimation(.snappy) { model.move(id, to: zone, before: nil) }
        return true
      } isTargeted: { targeted = $0 }
    }
  }
}

private struct Chip: View {
  @EnvironmentObject var model: AppModel
  @Environment(\.isSnapshot) private var isSnapshot
  let item: BarItem
  let zone: BarZone
  @State private var targeted = false

  var body: some View {
    let visible = item.isVisible(in: model.state.root)
    let selected = model.layoutSelection == item.id
    HStack(spacing: 6) {
      Image(systemName: item.symbol).frame(width: 16)
      Text(item.title).lineLimit(1)
      Button {
        model.setVisible(item, !visible)
      } label: {
        Image(systemName: visible ? "eye" : "eye.slash")
          .foregroundStyle(item.toggle == nil ? .tertiary : .secondary)
      }
      .buttonStyle(.borderless)
      .disabled(item.toggle == nil)
      .help(item.toggle == nil ? "Always shown" : (visible ? "Hide" : "Show"))
    }
    .font(.callout)
    .padding(.leading, 9)
    .padding(.trailing, 6)
    .padding(.vertical, 5)
    .opacity(visible ? 1 : 0.5)
    .background(Capsule().fill(selected ? Color.accentColor.opacity(0.22) : Color(nsColor: .controlBackgroundColor)))
    .overlay(Capsule().strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: selected ? 1.5 : 0.5))
    .overlay(alignment: .leading) {
      if targeted {
        Capsule().fill(Color.accentColor).frame(width: 3).offset(x: -5)
      }
    }
    .contentShape(Capsule())
    .onTapGesture { model.layoutSelection = selected ? nil : item.id }
    .applying(!isSnapshot) { view in
      view
        .draggable(item.id) {
          Label(item.title, systemImage: item.symbol)
            .padding(6)
            .background(Capsule().fill(.regularMaterial))
        }
        .dropDestination(for: String.self) { dropped, _ in
          guard let id = dropped.first, id != item.id, BarLayout.item(id) != nil else { return false }
          withAnimation(.snappy) { model.move(id, to: zone, before: item.id) }
          return true
        } isTargeted: { targeted = $0 }
    }
  }
}

// MARK: Spaces

private struct SpacesCard: View {
  @EnvironmentObject var model: AppModel

  var body: some View {
    let state = model.state
    Card("Spaces", symbol: "square.split.2x1") {
      ChoiceRow(title: "New Space goes to", selection: state.text("spaces.creator_mode", default: "per_display"),
                options: [("per_display", "Each display"), ("primary", "Primary display"), ("active", "Active display")])
      ChoiceRow(title: "Layout of a new Space", selection: state.text("spaces.new_space_layout", default: "default"),
                options: [("default", "yabai default"), ("bsp", "BSP"), ("stack", "Stack"), ("float", "Float"),
                          ("inherit", "Same as current")])
      ChoiceRow(title: "Right-click close", selection: state.text("spaces.right_click_close", default: "confirm"),
                options: [("confirm", "Ask first"), ("direct", "Close"), ("off", "Off")])
      ChoiceRow(title: "Closing a Space with windows",
                selection: state.text("spaces.destroy_non_empty_policy", default: "allow"),
                options: [("allow", "Allow"), ("evacuate", "Move windows out"), ("refuse", "Refuse")])
      ChoiceRow(title: "Reorder", selection: state.text("spaces.reorder_mode", default: "menu"),
                options: [("menu", "From the menu"), ("modifier_click", "Modifier-click"), ("off", "Off")])
      Row("Most Spaces per display", detail: "0 means no limit") {
        ValueSlider(value: state.number("spaces.max_spaces_per_display", default: 8), range: 0...16, width: 140)
      }
      ToggleRow(title: "Context menu on right-click",
                isOn: state.bool("spaces.context_menu_on_right_click", default: true))
      ToggleRow(title: "Swap indicator", isOn: state.bool("spaces.swap_indicator", default: true))
      ToggleRow(title: "Merge the front app into its Space", isOn: state.bool("spaces.merge_front_app", default: true))
    }
  }
}

// MARK: Apple menu

private struct MenuCard: View {
  @EnvironmentObject var model: AppModel

  /// modules/apple_menu_enhanced.lua's sections and their default order.
  static let sections: [(id: String, title: String, order: Double)] = [
    ("apps", "Apps", 0), ("workflows", "Workflows", 1), ("oracle", "Oracle", 3), ("controls", "Controls", 4),
    ("work", "Web Apps", 5), ("support", "Support", 6), ("afs", "AFS Tools", 7), ("audio", "Audio", 8),
    ("extensions", "Extensions", 9), ("custom", "Custom", 10),
  ]

  var body: some View {
    let state = model.state
    Card("Apple menu", symbol: "apple.logo") {
      ToggleRow(title: "Show the Apple menu", isOn: state.bool("menus.apple.enabled", default: true))
      ToggleRow(title: "List apps that are not installed", isOn: state.bool("menus.apple.show_missing", default: false))
      Text("Section order").font(.subheadline.weight(.medium)).padding(.top, 8).padding(.bottom, 4)
      VStack(spacing: 2) {
        let ordered = orderedSections
        ForEach(Array(ordered.enumerated()), id: \.element.id) { index, section in
          HStack(spacing: 8) {
            Text("\(index + 1)").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 18)
            Text(section.title)
            Spacer()
            Button { move(ordered, from: index, by: -1) } label: { Image(systemName: "chevron.up") }
              .disabled(index == 0)
            Button { move(ordered, from: index, by: 1) } label: { Image(systemName: "chevron.down") }
              .disabled(index == ordered.count - 1)
          }
          .buttonStyle(.borderless)
          .padding(.horizontal, 8)
          .padding(.vertical, 4)
          .background(RoundedRectangle(cornerRadius: 6).fill(index.isMultiple(of: 2) ? Color.primary.opacity(0.04) : .clear))
        }
      }
    }
  }

  /// Sections sorted by `menus.apple.sections.<id>.order` (or the default).
  private var orderedSections: [(id: String, title: String, order: Double)] {
    Self.sections.map { section in
      let order = model.state.value(at: ["menus", "apple", "sections", section.id, "order"])?.doubleValue
      return (section.id, section.title, order ?? section.order)
    }
    .sorted { $0.order == $1.order ? $0.id < $1.id : $0.order < $1.order }
  }

  /// Writes every section's order as its new position, as one undo step.
  private func move(_ ordered: [(id: String, title: String, order: Double)], from index: Int, by offset: Int) {
    var ids = ordered.map(\.id)
    ids.swapAt(index, index + offset)
    let patches = ids.enumerated().map { position, id in
      StylePatch("menus.apple.sections.\(id).order", .int(position))
    }
    model.state.apply(patches, undo: "Reorder Menu Sections", group: "menu.sections")
  }
}

// MARK: Dock

private struct DockCard: View {
  @EnvironmentObject var model: AppModel

  var body: some View {
    let dock = model.dock
    Card("Dock", symbol: "dock.rectangle", note: "dock.json · the dock applies changes on its next reveal") {
      HStack(alignment: .top, spacing: 24) {
        VStack(alignment: .leading, spacing: 0) {
          Text("Pinned").font(.subheadline.weight(.medium)).padding(.bottom, 4)
          PinnedList()
        }
        .frame(maxWidth: 360, alignment: .leading)
        VStack(alignment: .leading, spacing: 0) {
          Row("Reveal push", detail: "How far past the bottom edge to push; 0 reveals on touch") {
            ValueSlider(value: dock.number("settings.reveal_push", default: 10, reload: false), range: 0...100,
                        width: 130, format: { String(format: "%.0f px", $0) })
          }
          Row("Reveal after resting") {
            ValueSlider(value: dock.number("settings.reveal_delay", default: 0.5, integer: false, reload: false),
                        range: 0...2, step: 0.05, width: 130, format: ValueSlider.seconds)
          }
          Row("Hide after") {
            ValueSlider(value: dock.number("settings.hide_delay", default: 0.3, integer: false, reload: false),
                        range: 0...3, step: 0.05, width: 130, format: ValueSlider.seconds)
          }
          ToggleRow(title: "Running apps", isOn: dock.bool("settings.show_running", default: true, reload: false))
          ToggleRow(title: "Minimized windows", isOn: dock.bool("settings.show_minimized", default: true, reload: false))
          ToggleRow(title: "Trash", isOn: dock.bool("settings.show_trash", default: true, reload: false))
          ToggleRow(title: "Open the active app's group",
                    isOn: dock.bool("settings.expand_active_group", default: true, reload: false))
          ChoiceRow(title: "Folders open in", selection: dock.text("settings.files_browser", default: "barista", reload: false),
                    options: [("barista", "Barista Files"), ("finder", "Finder")])
        }
      }
    }
  }
}

/// dock.json `pinned`, reorderable with arrows; groups show their app count.
private struct PinnedList: View {
  @EnvironmentObject var model: AppModel

  var body: some View {
    let pinned = model.dock.value("pinned")?.arrayValue ?? []
    VStack(spacing: 2) {
      ForEach(Array(pinned.enumerated()), id: \.offset) { index, entry in
        HStack(spacing: 8) {
          Image(nsImage: icon(entry)).resizable().frame(width: 20, height: 20)
          Text(title(entry)).lineLimit(1)
          Spacer()
          Button { move(pinned, index, -1) } label: { Image(systemName: "chevron.up") }
            .disabled(index == 0)
          Button { move(pinned, index, 1) } label: { Image(systemName: "chevron.down") }
            .disabled(index == pinned.count - 1)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 6).fill(index.isMultiple(of: 2) ? Color.primary.opacity(0.04) : .clear))
      }
      if pinned.isEmpty {
        Text("Nothing pinned").foregroundStyle(.secondary)
      }
    }
  }

  private func title(_ entry: JSONValue) -> String {
    if let items = entry[["items"]]?.arrayValue {
      let name = entry[["name"]]?.stringValue ?? entry[["title"]]?.stringValue ?? "Group"
      return "\(name) · \(items.count) apps"
    }
    let path = entry[["path"]]?.stringValue ?? entry[["bundle_id"]]?.stringValue ?? "?"
    return ((path as NSString).lastPathComponent as NSString).deletingPathExtension
  }

  private func icon(_ entry: JSONValue) -> NSImage {
    if let path = entry[["path"]]?.stringValue { return NSWorkspace.shared.icon(forFile: BaristaPaths.expand(path)) }
    return NSWorkspace.shared.icon(for: .folder)
  }

  private func move(_ pinned: [JSONValue], _ index: Int, _ offset: Int) {
    var reordered = pinned
    reordered.swapAt(index, index + offset)
    model.dock.set("pinned", .array(reordered), reload: false, undo: "Reorder Dock")
  }
}
