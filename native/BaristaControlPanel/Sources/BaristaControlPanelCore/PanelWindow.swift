import AppKit

/// How the panel's window behaves: an ordinary app window. Normal level (not
/// floating or on top), only on the Space it was opened on, titled and
/// resizable. SwiftUI's `Window` scene saves its frame ("NSWindow Frame main").
public enum PanelWindow {
  public static let level: NSWindow.Level = .normal

  /// Behaviors the window must never have: on every Space, following the
  /// active Space, pinned in place, or riding above full-screen apps.
  public static let forbiddenBehavior: NSWindow.CollectionBehavior = [
    .canJoinAllSpaces, .moveToActiveSpace, .stationary, .fullScreenAuxiliary, .transient, .ignoresCycle,
  ]

  /// A standard document window: managed by Mission Control, in the ⌘` cycle, able to go full screen.
  public static let requiredBehavior: NSWindow.CollectionBehavior = [.managed, .participatesInCycle, .fullScreenPrimary]

  public static let requiredStyle: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]

  /// Puts a window into the panel's configuration.
  @MainActor
  public static func apply(to window: NSWindow) {
    window.level = level
    var behavior = window.collectionBehavior
    behavior.subtract(forbiddenBehavior)
    behavior.formUnion(requiredBehavior)
    window.collectionBehavior = behavior
    window.styleMask.formUnion(requiredStyle)
    window.hidesOnDeactivate = false
  }

  /// True when the window is configured as `apply(to:)` leaves it.
  @MainActor
  public static func isConfigured(_ window: NSWindow) -> Bool {
    window.level == level
      && window.collectionBehavior.isDisjoint(with: forbiddenBehavior)
      && window.collectionBehavior.isSuperset(of: requiredBehavior)
      && window.styleMask.isSuperset(of: requiredStyle)
      && !window.hidesOnDeactivate
  }
}
