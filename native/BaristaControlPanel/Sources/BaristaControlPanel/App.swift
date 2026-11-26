import AppKit
import BaristaControlPanelCore
import SwiftUI

/// One panel at a time: a second launch (`open -na Barista.app --args --tab x`)
/// hands its tab to the running panel and exits.
enum SingleInstance {
  static let selectTab = Notification.Name("dev.barista.panel.select-tab")

  static func forwardIfRunning() {
    guard let bundleID = Bundle.main.bundleIdentifier else { return }
    let me = ProcessInfo.processInfo.processIdentifier
    guard let other = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
      .first(where: { $0.processIdentifier != me && !$0.isTerminated }) else { return }
    let tab = AppModel.argument("--tab") ?? ProcessInfo.processInfo.environment["BARISTA_CONTROL_TAB"] ?? ""
    DistributedNotificationCenter.default().postNotificationName(
      selectTab, object: nil, userInfo: ["tab": tab], deliverImmediately: true)
    other.activate()
    exit(0)
  }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.setActivationPolicy(.regular)
    switch AppModel.argument("--appearance") {
    case "light": NSApp.appearance = NSAppearance(named: .aqua)
    case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
    default: break
    }
    NSApp.activate(ignoringOtherApps: true)
    DistributedNotificationCenter.default().addObserver(
      forName: SingleInstance.selectTab, object: nil, queue: .main
    ) { note in
      let tab = note.userInfo?["tab"] as? String ?? ""
      MainActor.assumeIsolated {
        AppModel.shared.handOff(tab: tab)
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first { $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
      }
    }
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    MainActor.assumeIsolated { AppModel.shared.flushForTermination() }
    return .terminateNow
  }
}

@main
struct BaristaPanelApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
  @StateObject private var model: AppModel

  init() {
    SingleInstance.forwardIfRunning()
    _model = StateObject(wrappedValue: AppModel.shared)
  }

  var body: some Scene {
    // A standard document-style window: normal level, ordinary Spaces
    // behavior, and SwiftUI restores its frame between launches.
    Window("Barista", id: "main") {
      ContentView()
        .environmentObject(model)
        .frame(minWidth: 880, minHeight: 600)
    }
    .defaultSize(width: 1180, height: 820)
    .windowToolbarStyle(.unified)
    .commands {
      CommandGroup(replacing: .newItem) {}
      CommandMenu("Go") {
        ForEach(Array(Surface.allCases.enumerated()), id: \.element) { index, surface in
          Button(surface.title) { model.surface = surface }
            .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
        }
      }
      CommandGroup(after: .saveItem) {
        Button("Save Now") { model.saveNow() }
          .keyboardShortcut("s", modifiers: .command)
        Button("Reload Bar") { model.reloadBar() }
          .keyboardShortcut("r", modifiers: .command)
      }
    }
  }
}
