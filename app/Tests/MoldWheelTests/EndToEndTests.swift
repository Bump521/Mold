import AppKit
import Testing
@testable import MoldBridge
@testable import MoldWheel

@MainActor
final class FakeHost: WheelHost {
  var shortcutNames = ["A", "B"]
  var shortcutIndex = 0
  var opensAtLogin = false
  var dismissed = 0
  var revealed: [URL] = []
  func chooseFiles() {}
  func filesOnClipboard() -> [URL] { [] }
  func chooseFolder() {}
  func reveal(_ urls: [URL]) { revealed = urls }
  func copy(_ urls: [URL]) {}
  func dismiss() { dismissed += 1 }
  func quit() {}
}

/// Real mouse and key events through the real panel, off screen, with the real engine.
@MainActor
@Suite struct EndToEnd {
  let panel: WheelPanel
  let model: WheelModel
  let host = FakeHost()
  let folder = FileManager.default.temporaryDirectory.appending(path: "mold-e2e-\(UUID())", directoryHint: .isDirectory)

  init() throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    model = WheelModel(converter: EngineConverter(), defaults: UserDefaults(suiteName: "mold-tests-\(UUID())")!)
    model.folder = folder
    model.host = host
    panel = WheelPanel(model: model)
    model.isOpen = true
  }

  func click(_ offset: CGPoint) {
    let middle = WheelView.side / 2
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      let event = NSEvent.mouseEvent(
        with: type, location: NSPoint(x: middle + offset.x, y: middle - offset.y), modifierFlags: [], timestamp: 0,
        windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
      type == .leftMouseDown ? panel.contentView!.mouseDown(with: event) : panel.contentView!.mouseUp(with: event)
    }
  }

  func click(_ title: String) throws {
    let slices = model.slices
    let index = try #require(slices.firstIndex { $0.title == title }, "no \(title) in \(slices.map(\.title))")
    click(WheelGeometry.point(angle: WheelGeometry(count: slices.count).mid(index), radius: 105))
  }

  func picture(_ name: String) throws -> URL {
    let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 30, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let url = folder.appending(path: name)
    try rep.representation(using: .png, properties: [:])!.write(to: url)
    return url
  }

  @Test func clickingThroughTheWheelConvertsAFile() async throws {
    let source = try picture("Harbor.png")
    let before = try Data(contentsOf: source)
    model.load([source])
    await settle { !model.slices.isEmpty && model.page != .home }
    print("first page:", model.slices.map(\.title), "all:", model.formats.map(\.id))
    if model.slices.contains(where: { $0.title == "Image" }) { try click("Image") }
    let jpeg = try #require(model.formats.first { ["jpg", "jpeg"].contains($0.id) })
    try click(jpeg.title)
    await settle { model.page == .done }
    let output = try #require(model.outputs.first, "failed: \(model.failures)")
    let data = try Data(contentsOf: output)
    #expect(data.starts(with: [0xFF, 0xD8]))
    #expect(try Data(contentsOf: source) == before)
    try click("Show")
    #expect(host.revealed == [output] && host.dismissed == 1)
  }

  @Test func holeStepsBackThenCloses() throws {
    try click("Settings")
    #expect(model.page == .settings)
    click(.zero)
    #expect(model.page == .home && host.dismissed == 0)
    click(.zero)
    #expect(host.dismissed == 1)
  }

  @Test func clickOutsideTheCircleCloses() {
    click(CGPoint(x: 190, y: -190))
    #expect(host.dismissed == 1)
  }
}
