// swift-tools-version: 6.0
import PackageDescription

let mode: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
  name: "engine",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "MoldEngine", targets: ["MoldEngine"]),
    .executable(name: "mold-cli", targets: ["MoldCLI"]),
  ],
  targets: [
    .target(name: "MoldEngine", swiftSettings: mode, linkerSettings: [.linkedLibrary("sqlite3")]),
    .executableTarget(name: "MoldCLI", dependencies: ["MoldEngine"], swiftSettings: mode),
    .testTarget(name: "MoldEngineTests", dependencies: ["MoldEngine"], swiftSettings: mode),
  ]
)
