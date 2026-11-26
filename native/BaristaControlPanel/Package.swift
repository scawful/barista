// swift-tools-version:5.10
import PackageDescription

// Build and test with an out-of-repo scratch path so no .build/ lands here:
//   swift build -c release --scratch-path ~/.cache/barista-control-panel
//   swift test --scratch-path ~/.cache/barista-control-panel-tests
// scripts/barista_control_panel.sh wraps both and assembles Barista.app.
let package = Package(
  name: "BaristaControlPanel",
  platforms: [.macOS(.v14)],
  targets: [
    .target(name: "BaristaControlPanelCore", path: "Sources/BaristaControlPanelCore"),
    .executableTarget(
      name: "barista-control-panel",
      dependencies: ["BaristaControlPanelCore"],
      path: "Sources/BaristaControlPanel"
    ),
    // The tests also import the app target, to render its surfaces offscreen.
    .testTarget(
      name: "BaristaControlPanelTests",
      dependencies: ["BaristaControlPanelCore", "barista-control-panel"],
      path: "Tests/BaristaControlPanelTests"
    ),
  ]
)
