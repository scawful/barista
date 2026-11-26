// swift-tools-version:5.10
import PackageDescription

let package = Package(
  name: "BaristaCore",
  platforms: [.macOS(.v14), .iOS(.v17)],
  products: [
    .library(name: "BaristaCore", targets: ["BaristaCore"]),
  ],
  targets: [
    .target(name: "BaristaCore", path: "Sources/BaristaCore"),
    .testTarget(name: "BaristaCoreTests", dependencies: ["BaristaCore"], path: "Tests/BaristaCoreTests"),
  ]
)
