import AppKit
import PDFKit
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
    click(WheelGeometry.point(angle: model.geometry.mid(index), radius: 105))
  }

  /// Drags with real mouse events from the middle of one slice to another.
  func drag(_ from: Int, to: Int) {
    let geometry = model.geometry, middle = WheelView.side / 2
    func send(_ type: NSEvent.EventType, _ angle: Double) -> NSEvent {
      let at = WheelGeometry.point(angle: angle, radius: 105)
      return NSEvent.mouseEvent(
        with: type, location: NSPoint(x: middle + at.x, y: middle - at.y), modifierFlags: [], timestamp: 0,
        windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    let view = panel.contentView!, start = geometry.mid(from), end = geometry.mid(to)
    view.mouseDown(with: send(.leftMouseDown, start))
    for step in 1...20 { view.mouseDragged(with: send(.leftMouseDragged, start + (end - start) * Double(step) / 20)) }
    view.mouseUp(with: send(.leftMouseUp, end))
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

  /// A one-page PDF of this width.
  func document(_ name: String, width: Double, password: String? = nil) throws -> URL {
    let url = folder.appending(path: name), page = PDFPage()
    page.setBounds(CGRect(x: 0, y: 0, width: width, height: 400), for: .mediaBox)
    let pdf = PDFDocument()
    pdf.insert(page, at: 0)
    let options = password.map { [PDFDocumentWriteOption.userPasswordOption: $0, .ownerPasswordOption: $0] } ?? [:]
    #expect(pdf.write(to: url, withOptions: options))
    return url
  }

  /// Two PDFs and a picture, which share no way to "PDF", dragged into another order and combined.
  @Test func draggingFilesSetsTheOrderOfThePages() async throws {
    let sources = [try document("c.pdf", width: 300), try picture("b.png"), try document("a.pdf", width: 200)]
    let before = try sources.map { try Data(contentsOf: $0) }
    model.load(sources)
    await settle { if case .formats = model.page { true } else { false } }
    try click("One PDF")
    #expect(model.page == .order && model.orderPage.order.files.map(\.lastPathComponent) == ["a.pdf", "b.png", "c.pdf"])
    drag(3, to: 1)
    #expect(model.orderPage.order.files.map(\.lastPathComponent) == ["c.pdf", "a.pdf", "b.png"])
    try click("Combine")
    await settle { model.page == .done }
    let output = try #require(model.outputs.first, "failed: \(model.failures)"), pdf = try #require(PDFDocument(url: output))
    #expect(output.lastPathComponent == "c combined.pdf" && model.outputs.count == 1)
    // The picture is 4 by 3 and fits the first page, which is 300 by 400, or 400 by 300 on its side.
    #expect((0..<pdf.pageCount).map { pdf.page(at: $0)!.bounds(for: .cropBox).width.rounded() } == [300, 200, 400])
    #expect(try sources.map { try Data(contentsOf: $0) } == before)
  }

  @Test func aLockedPDFStopsItAndKeepsTheOrder() async throws {
    let sources = [try document("a.pdf", width: 200), try document("locked.pdf", width: 200, password: "harbor"), try picture("c.png")]
    model.load(sources)
    await settle { if case .formats = model.page { true } else { false } }
    try click("One PDF")
    drag(2, to: 1)
    try click("Combine")
    await settle { model.page == .done }
    #expect(model.outputs.isEmpty && model.failures.map(\.file.lastPathComponent) == ["locked.pdf"])
    #expect(model.caption?.contains("locked.pdf") == true && model.caption?.contains("password") == true)
    try click("Convert Again")
    await settle { if case .formats = model.page { true } else { false } }
    try click("One PDF")
    #expect(model.orderPage.order.files.map(\.lastPathComponent) == ["c.png", "a.pdf", "locked.pdf"])
  }

  /// One selection, three ways: a size, one PDF in another order, and another format, with the real engine.
  @Test func allThreeInOneConversion() async throws {
    let table = folder.appending(path: "t.csv")
    try Data("a,b\n1,2\n".utf8).write(to: table)
    let sources = [try picture("photo.png"), try document("a.pdf", width: 200), try document("b.pdf", width: 300), table]
    model.load(sources)
    await settle { if case .formats = model.page { true } else { false } }
    try click("By Kind")
    for step in ["Resize", "%", "50%"] { try click(step) }
    try click("One PDF")
    drag(2, to: 1)
    try click("Combine")
    try click("JSON")
    #expect(model.page == .review(offset: 0) && model.caption == "4 files to 3 formats and sizes")
    try click("Convert")
    await settle { model.page == .done }
    #expect(model.failures.isEmpty && Set(model.outputs.map(\.lastPathComponent)) == ["photo 50%.png", "b combined.pdf", "t.json"])
    let pdf = try #require(model.outputs.first { $0.pathExtension == "pdf" }.flatMap(PDFDocument.init(url:)))
    #expect((0..<pdf.pageCount).map { pdf.page(at: $0)!.bounds(for: .cropBox).width } == [300, 200])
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
