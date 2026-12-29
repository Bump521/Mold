import AppKit
import Testing
@testable import MoldBridge
@testable import MoldWheel

@MainActor
final class FakeHost: WheelHost {
  var dismissed = 0
  var revealed: [URL] = []
  func chooseFiles() {}
  func filesOnClipboard() -> [URL] { [] }
  func chooseFolder() {}
  func reveal(_ urls: [URL]) { revealed = urls }
  func copy(_ urls: [URL]) {}
  func copy(_ text: String) {}
  func refreshSettings() {}
  func use(_ shortcut: Shortcut) {}
  func openAccessibilitySettings() {}
  func setOpensAtLogin(_ isOn: Bool) {}
  func openLoginSettings() {}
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
    // Tests make no sound, whatever goes wrong in them.
    let input = panel.contentView as! WheelInputView
    input.refuse = {}
    input.speaker.say = { _, _ in }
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
    try click("JPEG")
    await settle { model.page == .done }
    let output = try #require(model.outputs.first, "failed: \(model.failures)")
    let data = try Data(contentsOf: output)
    #expect(data.starts(with: [0xFF, 0xD8]))
    #expect(try Data(contentsOf: source) == before)
    try click("Show in Finder")
    #expect(host.revealed == [output] && host.dismissed == 1)
  }

  /// The unit, then a number typed on the keyboard, with the real engine.
  @Test func clickingThroughTheWheelResizesAFile() async throws {
    let source = try picture("Harbor.png")
    let before = try Data(contentsOf: source)
    model.load([source])
    await settle { !model.slices.isEmpty && model.page != .home }
    try click("Resize")
    try click("px wide")
    try click("Other…")
    try click("2")
    try click("0")
    #expect(model.caption == "Shrink to 20 pixels wide")
    let enter = NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber, context: nil,
      characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
    panel.contentView!.keyDown(with: enter)
    await settle { model.page == .done }
    let output = try #require(model.outputs.first, "failed: \(model.failures)")
    #expect(output.lastPathComponent == "Harbor 20px wide.png")
    let image = try #require(NSBitmapImageRep(data: Data(contentsOf: output)))
    #expect(image.pixelsWide == 20 && image.pixelsHigh == 15)
    #expect(try Data(contentsOf: source) == before)
  }

  @Test func holeStepsBackThenCloses() throws {
    try click("Quality")
    #expect(model.page == .quality)
    click(.zero)
    #expect(model.page == .home && host.dismissed == 0)
    click(.zero)
    #expect(host.dismissed == 1)
  }

  /// Whenever the stop comes, the folder holds exactly the files the wheel tells of.
  @Test func stoppingLosesNoFile() async throws {
    let sources = try (0..<24).map { try picture("photo \($0).png") }
    let saved = folder.appending(path: "Saved", directoryHint: .isDirectory)
    model.folder = saved
    var partly = 0
    for round in 0..<40 {
      try? FileManager.default.removeItem(at: saved)
      model.load(sources)
      await settle { if case .formats = model.page { true } else { false } }
      try click("JPEG")
      try await Task.sleep(for: .microseconds(round * 400))
      click(.zero)
      await settle { model.page != .converting }
      // The conversions that were cut off need a moment to clear up.
      try await Task.sleep(for: .milliseconds(60))
      let found = (try? FileManager.default.contentsOfDirectory(atPath: saved.path)) ?? []
      let told = model.page == .done ? model.outputs.map(\.lastPathComponent) : []
      #expect(Set(found) == Set(told), "round \(round)")
      if model.page == .done, told.count < sources.count {
        partly += 1
        #expect(model.caption == "\(told.count) of \(sources.count) saved")
      }
    }
    print("stopped part of the way:", partly, "of 40")
  }

  @Test func clickOutsideTheCircleCloses() {
    click(CGPoint(x: 200, y: -200))
    #expect(host.dismissed == 1)
  }
}
