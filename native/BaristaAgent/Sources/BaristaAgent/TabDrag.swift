import AppKit

/// Pulling a tab out of Barista Files' tab strip. Within the strip a tab
/// slides to reorder; once the pointer leaves the strip the tab becomes a
/// real drag whose picture follows the pointer anywhere on screen. Let go
/// over another Files window and the tab joins that window's tabs; let go
/// anywhere else and it opens as its own window there.
final class TabTearOut: NSObject, NSDraggingSource {
  /// The drag in flight; at most one.
  private(set) static var active: TabTearOut?
  /// How far past the strip's edge a drag goes before the tab comes loose.
  static let threshold: CGFloat = 14
  private static let pasteboardType = NSPasteboard.PasteboardType("dev.barista.files.tab")

  private weak var state: BrowserState?
  private let tabID: UUID
  private let destination: TabDestination
  private let location: URL
  private let customTitle: String?
  private let onEnd: () -> Void

  private init(state: BrowserState, tab: BrowserTab, onEnd: @escaping () -> Void) {
    self.state = state
    self.tabID = tab.id
    self.destination = tab.destination
    self.location = tab.location
    self.customTitle = tab.customTitle
    self.onEnd = onEnd
  }

  /// Starts the drag from the mouse-dragged event being handled; false when
  /// there is no such event or a drag is already running.
  @discardableResult
  static func begin(state: BrowserState, tab: BrowserTab, title: String, symbol: String,
                    onEnd: @escaping () -> Void) -> Bool {
    guard active == nil, let event = NSApp.currentEvent, event.type == .leftMouseDragged,
          let view = event.window?.contentView else { return false }
    let source = TabTearOut(state: state, tab: tab, onEnd: onEnd)
    let item = NSPasteboardItem()
    item.setString(tab.location.path, forType: pasteboardType)
    let dragItem = NSDraggingItem(pasteboardWriter: item)
    let image = picture(title: title, symbol: symbol)
    let point = view.convert(event.locationInWindow, from: nil)
    dragItem.setDraggingFrame(NSRect(x: point.x - image.size.width / 2, y: point.y - image.size.height / 2,
                                     width: image.size.width, height: image.size.height), contents: image)
    let session = view.beginDraggingSession(with: [dragItem], event: event, source: source)
    session.animatesToStartingPositionsOnCancelOrFail = false
    active = source
    return true
  }

  func draggingSession(_ session: NSDraggingSession,
                       sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
    // Only Barista reads the tab's private type, so other apps refuse it.
    .move
  }

  func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
    defer {
      Self.active = nil
      onEnd()
    }
    guard let state, state.tabs.tabs.contains(where: { $0.id == tabID }) else { return }
    let browsers = BrowserController.shared
    if let target = browsers.browser(at: screenPoint) {
      if target.state === state {
        // Back over its own window: it stays a tab unless dropped well below the strip.
        if !browsers.isBelowTabStrip(screenPoint, in: target.window) { return }
      } else {
        target.state.acceptTornTab(destination: destination, fallbackFolder: location, customTitle: customTitle)
        if state.tabs.tabs.count > 1 { state.removeTransferredTab(tabID) }
        browsers.focus(target.window)
        return
      }
    }
    guard state.tabs.tabs.count > 1 else { return }
    state.detachTab(tabID, at: screenPoint)
  }

  /// The tab as a small capsule: its folder's symbol and name on the accent color.
  private static func picture(title: String, symbol: String) -> NSImage {
    let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
    let text = NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: NSColor.white])
    let textSize = text.size()
    let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold).applying(.init(paletteColors: [.white])))
    let width = min(240, ceil(textSize.width) + 44)
    let size = NSSize(width: width, height: 26)
    let accentNS = NSColor(SidebarPreferences.shared.resolvedTheme.accent)
    return NSImage(size: size, flipped: false) { rect in
      let capsule = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
      accentNS.withAlphaComponent(0.92).setFill()
      capsule.fill()
      NSColor.white.withAlphaComponent(0.35).setStroke()
      capsule.stroke()
      glyph?.draw(in: NSRect(x: 10, y: (rect.height - 13) / 2, width: 14, height: 13))
      text.draw(with: NSRect(x: 30, y: (rect.height - textSize.height) / 2, width: width - 38, height: textSize.height),
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
      return true
    }
  }
}
