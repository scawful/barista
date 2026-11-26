import AppKit
import XCTest
@testable import BaristaControlPanelCore
@testable import barista_control_panel

/// The window is an ordinary app window: normal level, not on every Space,
/// not riding above full-screen apps. Checked on windows that are never
/// ordered in (deferred), so nothing appears on screen.
@MainActor
final class PanelWindowTests: XCTestCase {
  private func offscreenWindow() -> NSWindow {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 160), styleMask: [.borderless],
                          backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    return window
  }

  func testPolicyForbidsStickyAndFloating() {
    XCTAssertEqual(PanelWindow.level, .normal)
    for flag: NSWindow.CollectionBehavior in [.canJoinAllSpaces, .moveToActiveSpace, .stationary, .fullScreenAuxiliary] {
      XCTAssertTrue(PanelWindow.forbiddenBehavior.contains(flag))
      XCTAssertFalse(PanelWindow.requiredBehavior.contains(flag))
    }
    XCTAssertTrue(PanelWindow.requiredStyle.isSuperset(of: [.titled, .closable, .miniaturizable, .resizable]))
  }

  func testApplyUndoesAFloatingAllSpacesWindow() {
    let window = offscreenWindow()
    window.level = .floating
    window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    window.hidesOnDeactivate = true
    XCTAssertFalse(PanelWindow.isConfigured(window))

    PanelWindow.apply(to: window)

    XCTAssertTrue(PanelWindow.isConfigured(window))
    XCTAssertEqual(window.level, .normal)
    XCTAssertFalse(window.collectionBehavior.contains(.canJoinAllSpaces))
    XCTAssertFalse(window.collectionBehavior.contains(.fullScreenAuxiliary))
    XCTAssertTrue(window.styleMask.contains(.titled))
    XCTAssertFalse(window.isVisible)
  }

  /// The app's own hook: ContentView's background probe applies the policy
  /// when it joins a window.
  func testContentViewProbeAppliesThePolicy() {
    let window = offscreenWindow()
    window.level = .floating
    window.collectionBehavior = [.canJoinAllSpaces]
    window.contentView = WindowPolicyApplier.Probe(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
    XCTAssertTrue(PanelWindow.isConfigured(window))
    XCTAssertFalse(window.isVisible)
  }

  func testOldTabIdsReachTheAppThroughLaunchArguments() {
    XCTAssertEqual(AppModel.argument("--tab", in: ["Barista", "--tab", "home"]).flatMap(Surface.from(tab:)), .style)
    XCTAssertEqual(AppModel.argument("--tab", in: ["Barista", "--tab=launchAgents"]).flatMap(Surface.from(tab:)), .system)
    XCTAssertNil(AppModel.argument("--tab", in: ["Barista"]))
  }
}
