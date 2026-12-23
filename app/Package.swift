// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "MoldApp",
  platforms: [.macOS(.v26)],
  products: [.executable(name: "Mold", targets: ["Mold"])],
  dependencies: [.package(path: "../engine")],
  targets: [
    // The wheel itself: geometry, motion, drawing, input and flow. Knows nothing about the engine.
    .target(name: "MoldWheel"),
    // Connects the wheel to the engine in ../engine (see engine/CONTRACT.md).
    .target(name: "MoldBridge", dependencies: ["MoldWheel", .product(name: "MoldEngine", package: "engine")]),
    // The app: hot key, menu bar, file pickers, Finder.
    .executableTarget(name: "Mold", dependencies: ["MoldWheel", "MoldBridge"]),
    .testTarget(name: "MoldWheelTests", dependencies: ["MoldWheel", "MoldBridge"]),
  ]
)
