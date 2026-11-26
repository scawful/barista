// swift-tools-version:5.10
import PackageDescription

let package = Package(
  name: "BaristaAgent",
  platforms: [.macOS(.v14)],
  dependencies: [
    .package(path: "../BaristaCore"),
  ],
  targets: [
    .executableTarget(
      name: "barista-agent",
      dependencies: ["BaristaCore"],
      path: "Sources/BaristaAgent",
      linkerSettings: [.linkedLibrary("sqlite3")]
    ),
    .testTarget(
      name: "BaristaAgentTests",
      dependencies: ["barista-agent", "BaristaCore"],
      path: "Tests/BaristaAgentTests"
    ),
  ]
)
