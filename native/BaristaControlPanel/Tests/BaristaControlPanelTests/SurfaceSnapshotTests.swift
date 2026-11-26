import AppKit
import SwiftUI
import XCTest
@testable import BaristaControlPanelCore
@testable import barista_control_panel

/// Renders each surface offscreen with `ImageRenderer` (no window, no app
/// launch) in light and dark, and writes PNGs to `BARISTA_PANEL_SNAPSHOT_DIR`
/// (default: a temporary folder). The views read the real state.json and
/// dock.json; autosave is off and the test asserts nothing was queued.
@MainActor
final class SurfaceSnapshotTests: XCTestCase {
  static let size = CGSize(width: 1100, height: 760)

  private var outputDirectory: URL {
    if let dir = ProcessInfo.processInfo.environment["BARISTA_PANEL_SNAPSHOT_DIR"], !dir.isEmpty {
      return URL(fileURLWithPath: dir)
    }
    return FileManager.default.temporaryDirectory.appendingPathComponent("barista-panel-snapshots")
  }

  func testRenderEverySurfaceOffscreen() async throws {
    let model = AppModel.shared
    model.state.autosaveEnabled = false
    model.dock.autosaveEnabled = false
    await model.refreshStatus()
    await TriggerCatalog.shared.reload(model)
    await AgentList.shared.refresh(model)
    await LoadMonitor.shared.prime()
    model.inspected = .item("clock")
    model.layoutSelection = "clock"

    try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
    for scheme in [ColorScheme.light, .dark] {
      for surface in Surface.allCases {
        let image = try XCTUnwrap(render(surface, scheme: scheme), "\(surface) \(scheme)")
        XCTAssertEqual(image.width, Int(Self.size.width * 2))
        XCTAssertEqual(image.height, Int(Self.size.height * 2))
        let rep = NSBitmapImageRep(cgImage: image)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let name = "\(surface.rawValue)-\(scheme == .dark ? "dark" : "light").png"
        try png.write(to: outputDirectory.appendingPathComponent(name))
      }
    }
    XCTAssertFalse(model.state.hasPendingChanges, "rendering must not edit state.json")
    XCTAssertFalse(model.dock.hasPendingChanges, "rendering must not edit dock.json")
  }

  private func render(_ surface: Surface, scheme: ColorScheme) -> CGImage? {
    let model = AppModel.shared
    let content = VStack(spacing: 0) {
      SnapshotToolbar(surface: surface)
      Divider()
      surfaceView(surface)
    }
    .frame(width: Self.size.width, height: Self.size.height, alignment: .top)
    .background(Color(nsColor: .windowBackgroundColor))
    .environmentObject(model)
    .environment(\.colorScheme, scheme)
    .environment(\.isSnapshot, true)
    .tint(model.tint(for: scheme))

    let renderer = ImageRenderer(content: content)
    renderer.proposedSize = ProposedViewSize(Self.size)
    renderer.scale = 2
    var image: CGImage?
    let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)!
    appearance.performAsCurrentDrawingAppearance { image = renderer.cgImage }
    return image
  }

  @ViewBuilder
  private func surfaceView(_ surface: Surface) -> some View {
    switch surface {
    case .style:
      HStack(alignment: .top, spacing: 0) {
        Scrolling { StyleContent() }
        Divider()
        ElementInspector().frame(width: 320)
      }
    case .layout: LayoutSurface()
    case .keys: KeysSurface()
    case .system: SystemSurface()
    }
  }
}

/// Stands in for the window toolbar (status line, surface switcher), which
/// only exists in a real window.
private struct SnapshotToolbar: View {
  let surface: Surface

  var body: some View {
    HStack(spacing: 12) {
      StatusLine()
      Text("Barista").font(.headline)
      Spacer()
      HStack(spacing: 2) {
        ForEach(Surface.allCases) { item in
          Text(item.title)
            .font(.callout.weight(item == surface ? .semibold : .regular))
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background(Capsule().fill(item == surface ? Color.primary.opacity(0.12) : .clear))
        }
      }
      .padding(3)
      .background(Capsule().fill(Color.primary.opacity(0.05)))
      Spacer()
      Image(systemName: "arrow.clockwise").foregroundStyle(.secondary)
    }
    .padding(.horizontal, 14)
    .frame(height: 48)
  }
}
