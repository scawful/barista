import AppKit

/// Barista Files' windows side by side in equal columns, the way yabai tiles
/// with `split_type vertical`. Spaces start unmanaged (float), so this sets
/// the frames itself there; a space yabai tiles (bsp) is only balanced.
enum ColumnTiler {
  /// `count` equal columns filling `area`, `gap` apart, left to right.
  static func columns(_ count: Int, in area: CGRect, gap: CGFloat) -> [CGRect] {
    guard count > 0 else { return [] }
    let width = ((area.width - gap * CGFloat(count - 1)) / CGFloat(count)).rounded(.down)
    return (0..<count).map { index in
      CGRect(x: area.minX + CGFloat(index) * (width + gap), y: area.minY, width: width, height: area.height)
    }
  }

  /// Where windows tile on a screen: its visible frame (no menu bar or
  /// Dock), less an external bar's strips and yabai's padding. Cocoa
  /// coordinates, so the top is `maxY`.
  static func area(frame: CGRect, visible: CGRect, bar: (top: CGFloat, bottom: CGFloat),
                   padding: NSEdgeInsets) -> CGRect {
    let top = max(frame.maxY - visible.maxY, bar.top) + padding.top
    let bottom = max(visible.minY - frame.minY, bar.bottom) + padding.bottom
    return CGRect(x: visible.minX + padding.left, y: frame.minY + bottom,
                  width: visible.width - padding.left - padding.right, height: frame.height - top - bottom)
  }

  /// yabai's `external_bar` (`all:28:0`, `main:28:0`, `off:0:0`) as the
  /// strips it keeps clear on one screen; `main` is the menu-bar screen.
  static func bar(_ value: String, isMain: Bool) -> (top: CGFloat, bottom: CGFloat) {
    let parts = value.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":")
    guard parts.count == 3, let top = Double(parts[1]), let bottom = Double(parts[2]) else { return (0, 0) }
    switch parts[0] {
    case "all": return (top, bottom)
    case "main" where isMain: return (top, bottom)
    default: return (0, 0)
    }
  }

  /// What yabai says about the focused space and its spacing, asked off the
  /// main thread; without yabai, a float space with 8-point spacing.
  struct Spacing {
    var tiled = false
    var bar = "off:0:0"
    var padding = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
    var gap: CGFloat = 8

    static func ask() -> Spacing {
      var spacing = Spacing()
      func number(_ key: String) -> CGFloat? {
        Yabai.run(["config", key]).flatMap { String(data: $0, encoding: .utf8) }
          .flatMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }.map { CGFloat($0) }
      }
      guard let gap = number("window_gap") else { return spacing }
      spacing.gap = gap
      spacing.padding = NSEdgeInsets(top: number("top_padding") ?? 0, left: number("left_padding") ?? 0,
                                     bottom: number("bottom_padding") ?? 0, right: number("right_padding") ?? 0)
      spacing.bar = Yabai.run(["config", "external_bar"]).flatMap { String(data: $0, encoding: .utf8) } ?? spacing.bar
      if let data = Yabai.run(["query", "--spaces", "--space"]),
         let space = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
        spacing.tiled = space["type"] as? String == "bsp"
      }
      return spacing
    }
  }
}

extension BrowserController {
  /// Tiles the browsers on the front browser's screen in equal columns, in
  /// the order they stand left to right. Window ▸ Tile Windows in Columns (⌥⌘T).
  func tileColumns() {
    let front = NSApp.keyWindow.flatMap { state(in: $0) != nil ? $0 : nil } ?? browserWindows.last
    guard let front, let screen = front.screen ?? NSScreen.main else { return NSSound.beep() }
    // AppKit objects stay on main; the background work gets numbers and rects.
    let tiles = browserWindows
      .filter { $0.isVisible && !$0.isMiniaturized && $0.isOnActiveSpace && ($0.screen ?? screen) == screen }
      .sorted { $0.frame.minX < $1.frame.minX }
      .map(\.windowNumber)
    let (frame, visible, isMain) = (screen.frame, screen.visibleFrame, screen == NSScreen.screens.first)
    let allowFullHeight = ViewerPreferences.shared.allowFullHeight
    DispatchQueue.global(qos: .userInitiated).async {
      let spacing = ColumnTiler.Spacing.ask()
      if spacing.tiled {
        // yabai already lays these out in columns; even them up.
        Yabai.run(["space", "--balance"])
        return
      }
      let area = ColumnTiler.area(
        frame: frame,
        visible: allowFullHeight ? frame : visible,
        bar: allowFullHeight ? (0, 0) : ColumnTiler.bar(spacing.bar, isMain: isMain),
        padding: spacing.padding
      )
      let frames = ColumnTiler.columns(tiles.count, in: area, gap: spacing.gap)
      DispatchQueue.main.async {
        for (number, frame) in zip(tiles, frames) {
          NSApp.window(withWindowNumber: number)?.setFrame(frame, display: true, animate: true)
        }
      }
    }
  }

  /// A new window at the front browser's folder, tiled beside it: two
  /// panes to move files between. Window ▸ New Window Beside (⌥⌘N).
  func openBeside() {
    let front = NSApp.keyWindow.flatMap { state(in: $0) } ?? browserWindows.last.flatMap { state(in: $0) }
    open(front?.tabs.selected.location ?? FileManager.default.homeDirectoryForCurrentUser, newWindow: true)
    // The new window is key after the next pass of the run loop.
    DispatchQueue.main.async { self.tileColumns() }
  }
}
