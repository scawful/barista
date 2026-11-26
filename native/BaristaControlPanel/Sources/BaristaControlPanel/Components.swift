import AppKit
import BaristaControlPanelCore
import SwiftUI

// MARK: Layout blocks

/// A titled block on a surface: a rounded panel with a header row.
struct Card<Content: View, Accessory: View>: View {
  let title: String
  var symbol: String?
  var note: String?
  @ViewBuilder var accessory: Accessory
  @ViewBuilder var content: Content

  init(_ title: String, symbol: String? = nil, note: String? = nil, @ViewBuilder accessory: () -> Accessory,
       @ViewBuilder content: () -> Content) {
    self.title = title
    self.symbol = symbol
    self.note = note
    self.accessory = accessory()
    self.content = content()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        if let symbol {
          Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 18)
        }
        Text(title).font(.headline)
        Spacer(minLength: 8)
        accessory
      }
      VStack(alignment: .leading, spacing: 0) { content }
      if let note {
        Label(note, systemImage: "info.circle")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.background.secondary))
    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator.opacity(0.7), lineWidth: 0.5))
  }
}

extension Card where Accessory == EmptyView {
  init(_ title: String, symbol: String? = nil, note: String? = nil, @ViewBuilder content: () -> Content) {
    self.init(title, symbol: symbol, note: note, accessory: { EmptyView() }, content: content)
  }
}

/// A label on the left, a control on the right.
struct Row<Control: View>: View {
  let title: String
  var detail: String?
  @ViewBuilder var control: Control

  init(_ title: String, detail: String? = nil, @ViewBuilder control: () -> Control) {
    self.title = title
    self.detail = detail
    self.control = control()
  }

  /// Side by side when both fit; otherwise the control goes under the label.
  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(alignment: .center, spacing: 12) {
        label
        Spacer(minLength: 12)
        control
      }
      VStack(alignment: .leading, spacing: 6) {
        label
        control
      }
    }
    .padding(.vertical, 6)
  }

  private var label: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(title).fixedSize()
      if let detail {
        Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}

/// A row with a switch.
struct ToggleRow: View {
  let title: String
  var detail: String?
  @Binding var isOn: Bool

  var body: some View {
    Row(title, detail: detail) {
      Toggle("", isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
    }
  }
}

/// A row with a menu of string choices; an unknown current value stays visible.
struct ChoiceRow: View {
  let title: String
  var detail: String?
  @Binding var selection: String
  let options: [(value: String, label: String)]

  var body: some View {
    Row(title, detail: detail) {
      Picker("", selection: $selection) {
        ForEach(choices, id: \.value) { Text($0.label).tag($0.value) }
      }
      .labelsHidden()
      .fixedSize()
    }
  }

  private var choices: [(value: String, label: String)] {
    options.contains { $0.value == selection } || selection.isEmpty ? options : options + [(selection, "\(selection) (custom)")]
  }
}

// MARK: Controls

/// A slider with its value. No `step:` on the slider (macOS draws a tick per
/// step); the binding snaps instead.
struct ValueSlider: View {
  @Binding var value: Double
  let range: ClosedRange<Double>
  var step: Double = 1
  var width: CGFloat = 180
  var format: (Double) -> String = { String(format: "%.0f", $0) }

  var body: some View {
    HStack(spacing: 10) {
      Slider(value: snapped, in: range).labelsHidden().frame(width: width)
      Text(format(value))
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .frame(width: 54, alignment: .trailing)
    }
  }

  private var snapped: Binding<Double> {
    Binding(
      get: { min(max(value, range.lowerBound), range.upperBound) },
      set: { newValue in
        let stepped = range.lowerBound + ((newValue - range.lowerBound) / step).rounded() * step
        let rounded = (stepped * 1000).rounded() / 1000
        if rounded != value { value = min(max(rounded, range.lowerBound), range.upperBound) }
      })
  }

  static func points(_ value: Double) -> String { String(format: "%.0f pt", value) }
  static func seconds(_ value: Double) -> String { String(format: "%.2f s", value) }
  static func scale(_ value: Double) -> String { String(format: "%.2f×", value) }
}

/// A `0xAARRGGBB` color: hex field plus the system color well.
struct ColorWell: View {
  @Binding var color: RGBA
  var opacity = true
  @State private var text = ""
  @FocusState private var editing: Bool

  var body: some View {
    HStack(spacing: 8) {
      TextField("", text: $text, prompt: Text("0xAARRGGBB"))
        .labelsHidden()
        .font(.system(.callout, design: .monospaced))
        .textFieldStyle(.roundedBorder)
        .frame(width: 112)
        .focused($editing)
        .onSubmit(commit)
        .onChange(of: editing) { _, focused in if !focused { commit() } }
      ColorPicker("", selection: picker, supportsOpacity: opacity).labelsHidden().frame(width: 40)
    }
    .onAppear { text = color.hex }
    .onChange(of: color) { _, newValue in if !editing { text = newValue.hex } }
  }

  private var picker: Binding<Color> {
    Binding(get: { color.color }, set: { newValue in
      let picked = RGBA(color: newValue)
      color = opacity ? picked : picked.opaque
    })
  }

  private func commit() {
    if let parsed = RGBA(hex: text) {
      color = opacity ? parsed : parsed.opaque
      text = color.hex
    } else {
      text = color.hex
    }
  }
}

/// Installed font families; empty means the bar's default.
struct FontMenu: View {
  @Binding var family: String

  static let families = NSFontManager.shared.availableFontFamilies.sorted {
    $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
  }

  var body: some View {
    Picker("", selection: $family) {
      Text("Bar default").tag("")
      if !family.isEmpty && !Self.families.contains(family) {
        Text("\(family) (not installed)").tag(family)
      }
      Divider()
      ForEach(Self.families, id: \.self) { name in
        Text(name).tag(name)
      }
    }
    .labelsHidden()
    .frame(maxWidth: 220)
  }
}

/// A text field that writes when editing ends (Return or focus loss).
struct CommitText: View {
  @Binding var text: String
  var prompt = ""
  var width: CGFloat = 220
  var monospaced = false
  var font: Font?

  @State private var draft = ""
  @FocusState private var focused: Bool

  var body: some View {
    TextField("", text: $draft, prompt: Text(prompt))
      .labelsHidden()
      .textFieldStyle(.roundedBorder)
      .font(font ?? (monospaced ? .system(.callout, design: .monospaced) : .body))
      .frame(width: width)
      .focused($focused)
      .onSubmit { text = draft }
      .onChange(of: focused) { _, isFocused in if !isFocused, draft != text { text = draft } }
      .onAppear { draft = text }
      .onChange(of: text) { _, newValue in if !focused { draft = newValue } }
  }
}

/// A button with a spinner while `model.isBusy(id)`.
struct ActionButton: View {
  @EnvironmentObject var model: AppModel
  let title: String
  var symbol: String?
  var id: String?
  let action: () -> Void

  init(_ title: String, symbol: String? = nil, id: String? = nil, action: @escaping () -> Void) {
    self.title = title
    self.symbol = symbol
    self.id = id
    self.action = action
  }

  var body: some View {
    let running = id.map(model.isBusy) ?? false
    Button(action: action) {
      HStack(spacing: 6) {
        if running {
          ProgressView().controlSize(.small)
        } else if let symbol {
          Image(systemName: symbol)
        }
        Text(title)
      }
    }
    .disabled(running)
  }
}

/// Lays children out left to right, wrapping to new rows.
struct FlowLayout: Layout {
  var spacing: CGFloat = 8

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
    let height = rows.last.map { $0.y + $0.height } ?? 0
    let width = rows.map(\.width).max() ?? 0
    return CGSize(width: proposal.width ?? width, height: height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for row in arrange(width: bounds.width, subviews: subviews) {
      var x = bounds.minX
      for index in row.indices {
        let size = subviews[index].sizeThatFits(.unspecified)
        subviews[index].place(at: CGPoint(x: x, y: bounds.minY + row.y + (row.height - size.height) / 2),
                              proposal: ProposedViewSize(size))
        x += size.width + spacing
      }
    }
  }

  private struct Line { var indices: [Int] = []; var y: CGFloat = 0; var width: CGFloat = 0; var height: CGFloat = 0 }

  private func arrange(width: CGFloat, subviews: Subviews) -> [Line] {
    var lines: [Line] = []
    var current = Line()
    var y: CGFloat = 0
    for index in subviews.indices {
      let size = subviews[index].sizeThatFits(.unspecified)
      let needed = current.indices.isEmpty ? size.width : current.width + spacing + size.width
      if needed > width, !current.indices.isEmpty {
        lines.append(current)
        y += current.height + spacing
        current = Line(y: y)
      }
      current.width = current.indices.isEmpty ? size.width : current.width + spacing + size.width
      current.height = max(current.height, size.height)
      current.indices.append(index)
    }
    if !current.indices.isEmpty { lines.append(current) }
    return lines
  }
}

// MARK: Small pieces

struct StatusDot: View {
  var on: Bool?
  var body: some View {
    Circle()
      .fill(on == nil ? Color.gray : (on! ? Color.green : Color.red))
      .frame(width: 8, height: 8)
  }
}

/// A capsule label: key combos, badges.
struct TagLabel: View {
  let text: String
  var tint: Color = .secondary
  var monospaced = false

  var body: some View {
    Text(text)
      .font(monospaced ? .system(.caption, design: .monospaced).weight(.medium) : .caption.weight(.medium))
      .padding(.horizontal, 7)
      .padding(.vertical, 2)
      .foregroundStyle(tint)
      .background(Capsule().fill(tint.opacity(0.12)))
  }
}

/// Swatch chip with a checkerboard under translucent colors.
struct Swatch: View {
  let color: RGBA
  var size: CGFloat = 18
  var corner: CGFloat = 5

  var body: some View {
    ZStack {
      Checkerboard().clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
      RoundedRectangle(cornerRadius: corner, style: .continuous).fill(color.color)
    }
    .frame(width: size, height: size)
    .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous).strokeBorder(.separator, lineWidth: 0.5))
  }
}

struct Checkerboard: View {
  var square: CGFloat = 5
  var body: some View {
    Canvas { context, size in
      context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
      let columns = Int(ceil(size.width / square))
      let rows = Int(ceil(size.height / square))
      for row in 0..<rows {
        for column in 0..<columns where (row + column).isMultiple(of: 2) {
          let rect = CGRect(x: CGFloat(column) * square, y: CGFloat(row) * square, width: square, height: square)
          context.fill(Path(rect), with: .color(Color(white: 0.82)))
        }
      }
    }
  }
}

/// A Nerd Font glyph drawn from its ink bounds. Nerd Font icons draw wider
/// than their advance width, so a plain `Text` can be clipped or off center;
/// this renders the glyph to a template image sized to the ink instead.
struct GlyphView: View {
  let glyph: String
  let family: String
  var size: CGFloat = 14

  var body: some View {
    if let image = GlyphImages.image(glyph, family: family, size: size) {
      Image(nsImage: image).renderingMode(.template)
    } else {
      Text(glyph.isEmpty ? " " : glyph).font(.custom(family, size: size))
    }
  }
}

@MainActor
enum GlyphImages {
  private static var cache: [String: NSImage] = [:]

  static func image(_ glyph: String, family: String, size: CGFloat) -> NSImage? {
    guard !glyph.isEmpty else { return nil }
    let key = "\(glyph)|\(family)|\(size)"
    if let cached = cache[key] { return cached }
    guard let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size) else { return nil }
    let text = NSAttributedString(string: glyph, attributes: [.font: font, .foregroundColor: NSColor.black])
    let ink = text.boundingRect(with: .zero, options: [.usesDeviceMetrics, .usesLineFragmentOrigin])
    guard ink.width > 0, ink.height > 0 else { return nil }
    let image = NSImage(size: NSSize(width: ceil(ink.width), height: ceil(ink.height)), flipped: false) { _ in
      text.draw(with: NSRect(x: -ink.minX, y: -ink.minY, width: ink.width, height: ink.height),
                options: [.usesDeviceMetrics, .usesLineFragmentOrigin])
      return true
    }
    image.isTemplate = true
    cache[key] = image
    return image
  }
}

// MARK: Offscreen rendering

private struct SnapshotKey: EnvironmentKey {
  static let defaultValue = false
}

extension EnvironmentValues {
  /// True while `ImageRenderer` draws a surface offscreen. Scroll views are
  /// AppKit views it cannot draw, so surfaces lay their content out flat.
  var isSnapshot: Bool {
    get { self[SnapshotKey.self] }
    set { self[SnapshotKey.self] = newValue }
  }
}

/// A scroll view, or (in a snapshot) its content clipped to the frame.
struct Scrolling<Content: View>: View {
  @Environment(\.isSnapshot) private var isSnapshot
  var axis: Axis.Set = .vertical
  @ViewBuilder var content: Content

  var body: some View {
    if isSnapshot {
      ClipLayout(horizontal: axis == .horizontal) { content }.clipped()
    } else {
      ScrollView(axis, showsIndicators: axis == .vertical) { content }
    }
  }
}

/// The snapshot stand-in for a scroll view: it takes the size it is offered
/// (never its content's full length) and pins the content, at its natural
/// size along the scroll axis, to the top leading corner.
struct ClipLayout: Layout {
  var horizontal: Bool

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let child = subviews.first else { return .zero }
    if horizontal {
      let natural = child.sizeThatFits(.unspecified)
      let width = proposal.width.map { $0.isFinite ? $0 : natural.width } ?? 0
      return CGSize(width: width, height: natural.height)
    }
    let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? child.sizeThatFits(.unspecified).width
    let natural = child.sizeThatFits(ProposedViewSize(width: width, height: nil))
    let height = proposal.height.flatMap { $0.isFinite ? $0 : nil } ?? natural.height
    return CGSize(width: width, height: height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    guard let child = subviews.first else { return }
    let size = horizontal
      ? child.sizeThatFits(.unspecified)
      : child.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
    child.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(size))
  }
}

extension View {
  /// Applies `transform` only when `condition` holds (drag and drop, which
  /// snapshots cannot draw, for example).
  @ViewBuilder
  func applying<Modified: View>(_ condition: Bool, _ transform: (Self) -> Modified) -> some View {
    if condition { transform(self) } else { self }
  }
}
