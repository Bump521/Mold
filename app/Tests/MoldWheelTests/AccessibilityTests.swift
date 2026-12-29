import AppKit
import Testing
@testable import MoldWheel

/// What VoiceOver gets, read the way AppKit hands it over, without leaving the process.
@MainActor
struct Element {
  let object: NSObject

  init?(_ any: Any?) {
    guard let object = any as? NSObject else { return nil }
    self.object = object
  }

  private func read<T>(_ key: String) -> T? { object.value(forKey: key) as? T }
  var role: String? { read("accessibilityRole") }
  var label: String? { read("accessibilityLabel") }
  var value: String? { read("accessibilityValue") }
  /// The value as it is read out.
  var spoken: String? { read("accessibilityValueDescription") }
  var frame: CGRect { read("accessibilityFrame") ?? .zero }
  var target: CGPoint { read("accessibilityActivationPoint") ?? .zero }
  /// A checkbox's value, checked or not.
  var isOn: Bool? { (read("accessibilityValue") as NSNumber?)?.boolValue }
  var isEnabled: Bool { read("isAccessibilityEnabled") ?? false }
  var isSelected: Bool { read("isAccessibilitySelected") ?? false }
  var children: [Element] { (read("accessibilityChildren") ?? [Any]()).compactMap { Element($0) } }
  @discardableResult func press() -> Bool { (object as AnyObject).accessibilityPerformPress?() ?? false }
  @discardableResult func cancel() -> Bool { (object as AnyObject).accessibilityPerformCancel?() ?? false }
}

extension Bench {
  /// SwiftUI describes its views only once somebody listens. VoiceOver sets this on an app; here
  /// the test sets it on its own process.
  func listen() {
    _ = NSApplication.shared.perform(
      Selector(("accessibilitySetValue:forAttribute:")), with: true, with: "AXEnhancedUserInterface")
  }

  var wheel: Element? { Element(view.subviews[0])?.children.first }
  var names: [String] { wheel?.children.compactMap(\.label) ?? [] }

  func hit(_ offset: CGPoint) -> Element? {
    let middle = WheelView.side / 2
    return Element(panel.accessibilityHitTest(panel.convertPoint(toScreen: NSPoint(x: middle + offset.x, y: middle - offset.y))))
  }
}

@MainActor
@Suite(.serialized) struct VoiceOver {
  @Test func everySliceIsAButtonAtItsPlace() async throws {
    for count in 1...8 {
      let bench = Bench(FakeConverter(list: formats(count)))
      bench.listen()
      await bench.showFormats()
      let titles = bench.model.slices.map(\.title)
      await settle { bench.names == titles + ["Close"] }
      let wheel = try #require(bench.wheel)
      #expect(wheel.label == bench.model.pageTitle)
      #expect(bench.names == titles + ["Close"])
      for (index, slice) in wheel.children.dropLast().enumerated() {
        #expect(slice.role == "AXButton" && slice.isEnabled)
        let geometry = WheelGeometry(count: count), middle = WheelView.side / 2
        let box = WheelGeometry.piece(from: geometry.start + Double(index) * geometry.width, sweep: geometry.width).boundingRect
        let expected = bench.panel.convertToScreen(
          CGRect(x: middle + box.minX, y: middle - box.maxY, width: box.width, height: box.height))
        #expect(abs(slice.frame.midX - expected.midX) < 1 && abs(slice.frame.midY - expected.midY) < 1)
        #expect(abs(slice.frame.width - expected.width) < 1 && abs(slice.frame.height - expected.height) < 1)
        // Where VoiceOver clicks, and what it finds under the pointer.
        let target = bench.panel.convertPoint(fromScreen: slice.target)
        #expect(geometry.slice(at: CGPoint(x: target.x - middle, y: middle - target.y)) == index, "\(index) of \(count)")
        #expect(bench.hit(bench.place(index))?.label == titles[index])
      }
      #expect(bench.hit(.zero)?.label == "Close")
    }
  }

  @Test(arguments: [false, true])
  func applyToAllIsACheckbox(isAbove: Bool) async throws {
    let bench = Bench(), model = bench.model
    model.isCaptionAbove = isAbove
    bench.listen()
    await bench.showFormats(for: 3)
    await settle { bench.names.contains("Apply to All") }
    func find() throws -> Element { try #require(bench.wheel?.children.first { $0.label == "Apply to All" }) }
    let check = try find()
    #expect(check.role == "AXCheckBox" && check.isOn == true && check.isEnabled)
    // After the slices and before the hole, as with Tab.
    #expect(bench.names.firstIndex(of: "Apply to All") == model.slices.count)
    let place = CheckPill.frame(isAbove: isAbove), middle = WheelView.side / 2
    let expected = bench.panel.convertToScreen(CGRect(x: middle + place.minX, y: middle - place.maxY, width: place.width, height: place.height))
    #expect(abs(check.frame.midX - expected.midX) < 1 && abs(check.frame.midY - expected.midY) < 1)
    #expect(abs(check.frame.width - expected.width) < 1 && abs(check.frame.height - expected.height) < 1)
    #expect(expected.contains(check.target) && bench.hit(bench.check)?.label == "Apply to All")
    // The keyboard takes VoiceOver along.
    bench.key(48, "\u{19}", .shift)
    #expect(Element(bench.view.accessibilityFocusedUIElement)?.label == "Apply to All")
    check.press()
    await settle { (try? find().isOn) == false }
    #expect(model.appliesToAll == false)
    #expect(try find().isOn == false)
    let position = try #require(model.position)
    await settle { bench.wheel?.spoken?.contains(position) == true }
    #expect(bench.wheel?.spoken?.contains(position) == true)
  }

  @Test func aChoiceIsReadWithItsFormat() async throws {
    let bench = Bench(MixedConverter()), model = bench.model
    bench.listen()
    model.load(["drum take 1.mp3", "drum take 2.mp3", "poster.png"].map { URL(filePath: "/tmp/\($0)") })
    await settle { model.appliesToAll != nil }
    model.toggleAppliesToAll()
    for title in ["WAV", "Skip", "JPG"] { model.press(try #require(model.slices.firstIndex { $0.title == title })) }
    #expect(model.page == .review(offset: 0))
    await settle { bench.names.first == "Convert" }
    let choices = try #require(bench.wheel).children
    #expect(choices.map(\.label) == ["Convert", "drum take 1.mp3", "drum take 2.mp3", "poster.png", "Back"])
    #expect(choices.map(\.value) == [nil, "WAV", "Skipped", "JPG", nil])
  }

  @Test func statesAreDescribed() async throws {
    let bench = Bench()
    bench.listen()
    await settle { bench.names.count == 6 }
    let home = try #require(bench.wheel)
    // Nothing is in the hole of the first page.
    #expect(bench.names == bench.model.slices.map(\.title))
    #expect(home.children.map(\.isEnabled) == bench.model.slices.map(\.isEnabled))
    #expect(home.children[2].value == "Balanced")
    #expect(home.children[2].press())
    await settle { bench.names.last == "Back" }
    let quality = try #require(bench.wheel)
    #expect(quality.label == "Quality")
    #expect(quality.children.map(\.isSelected) == [false, true, false, false])
    #expect(quality.children[3].press())
    await settle { bench.model.page == .home }
    #expect(bench.model.page == .home)
    bench.model.press(2)
    await settle { bench.names.last == "Back" }
    #expect(bench.wheel?.cancel() == true)
    #expect(bench.model.page == .home)
  }

  @Test func convertingHasAPercentage() async throws {
    let converter = HeldConverter(formats(3))
    let bench = Bench(converter)
    bench.listen()
    await bench.showFormats()
    bench.model.press(0)
    converter.events?.yield(.progress(source: photo, fraction: 0.43))
    await settle { bench.wheel?.children.first?.spoken?.hasPrefix("40") == true }
    let wheel = try #require(bench.wheel)
    #expect(wheel.label == bench.model.pageTitle)
    #expect(wheel.children.map(\.role) == ["AXProgressIndicator", "AXButton"])
    #expect(wheel.children.map(\.label) == ["Progress", "Stop"])
    #expect(wheel.children.first?.spoken == 0.4.formatted(.percent))
    converter.events?.yield(.progress(source: photo, fraction: 0.8))
    await settle { bench.wheel?.children.first?.spoken?.hasPrefix("80") == true }
    #expect(bench.wheel?.children.first?.spoken == 0.8.formatted(.percent))
  }

  @Test func theArrowKeysTakeVoiceOverAlong() async {
    let bench = Bench()
    bench.listen()
    await settle { bench.names.count == 6 }
    #expect(Element(bench.view.accessibilityFocusedUIElement)?.label == "Mold")
    bench.key(124)
    #expect(Element(bench.view.accessibilityFocusedUIElement)?.label == bench.model.slices[1].title)
  }

  /// Reading these must not tie VoiceOver's part of the wheel to the pointer.
  @Test func pointingChangesNothingForVoiceOver() {
    let model = model(formats(3)), changes = Counter()
    withObservationTracking {
      _ = (model.pageTitle, model.caption, model.hole, model.slices, model.page)
    } onChange: { changes.count += 1 }
    model.highlighted = 1
    model.pressed = 1
    #expect(changes.count == 0)
    model.press(2)
    #expect(changes.count == 1)
  }
}

private final class Counter: @unchecked Sendable { var count = 0 }

@MainActor
@Suite struct Announcements {
  @MainActor final class Heard { var texts: [String] = [] }

  /// Writes announcements down instead of speaking them, once the speaker has had its first look.
  func listen(_ bench: Bench) async -> Heard {
    let heard = Heard()
    bench.view.speaker.say = { text, _ in heard.texts.append(text) }
    try? await Task.sleep(for: .milliseconds(50))
    return heard
  }

  @Test func pagesAndMessages() async {
    let bench = Bench(), heard = await listen(bench)
    bench.model.press(2)
    await settle { heard.texts.count == 1 }
    bench.model.back()
    await settle { heard.texts.count == 2 }
    // The same message twice is said twice.
    bench.model.press(1)
    await settle { heard.texts.count == 3 }
    bench.model.press(1)
    await settle { heard.texts.count == 4 }
    #expect(heard.texts == ["Quality", "Mold", "Copy a file first", "Copy a file first"])
    // Pointing and opening say nothing.
    bench.model.highlighted = 1
    bench.model.isOpen = false
    try? await Task.sleep(for: .milliseconds(50))
    bench.model.prepareToOpen()
    bench.model.isOpen = true
    try? await Task.sleep(for: .milliseconds(50))
    #expect(heard.texts.count == 4)
  }

  @Test func whichFileIsNext() async throws {
    let bench = Bench(), model = bench.model, heard = await listen(bench)
    await bench.showFormats(for: 3)
    await settle { heard.texts.last == model.pageTitle }
    heard.texts = []
    let all = try #require(model.caption)
    bench.key(0, "a")
    await settle { heard.texts.count == 1 }
    let name = try #require(model.caption), position = try #require(model.position)
    #expect(heard.texts.first?.hasPrefix("\(name), \(position)") == true)
    bench.key(0, "a")
    await settle { heard.texts.count == 2 }
    #expect(heard.texts.last?.contains(all) == true && heard.texts.last?.contains(position) == false)
  }

  @Test func theFlowFromFileToFile() async throws {
    let bench = Bench(MixedConverter()), model = bench.model, heard = await listen(bench)
    model.load(["drum take 1.mp3", "drum take 2.mp3", "poster.png"].map { URL(filePath: "/tmp/\($0)") })
    await settle { heard.texts.last == "Formats for 3 files" }
    heard.texts = []
    model.toggleAppliesToAll()
    await settle { heard.texts.count == 1 }
    for (index, title) in ["WAV", "FLAC", "JPG"].enumerated() {
      model.press(try #require(model.slices.firstIndex { $0.title == title }))
      await settle { heard.texts.count == index + 2 }
    }
    #expect(
      heard.texts == [
        "drum take 1.mp3, 1 of 3. Formats", "drum take 2.mp3, 2 of 3. Formats", "poster.png, 3 of 3. Formats",
        "Review. 3 files to 3 formats",
      ])
  }

  /// Another page about the same file: the file, its place, and then the page, each once.
  @Test func aPageAboutOneOfSeveralFiles() async throws {
    let bench = Bench(FakeConverter(list: formats(10))), model = bench.model
    let heard = await listen(bench)
    await bench.showFormats(for: 3)
    model.toggleAppliesToAll()
    await settle { model.position.map { heard.texts.last?.contains($0) == true } == true }
    heard.texts = []
    let more = try #require(model.slices.firstIndex { $0.title == "More" })
    model.press(more)
    await settle { heard.texts.count == 1 }
    let name = try #require(model.caption), position = try #require(model.position)
    #expect(heard.texts == ["\(name), \(position). More formats"])
  }

  @Test func filesNobodyCanConvert() async {
    let bench = Bench(FakeConverter(list: [])), heard = await listen(bench)
    bench.model.load([photo])
    await settle { bench.model.note != nil && heard.texts.last == bench.model.note }
    #expect(bench.model.note != nil && heard.texts.last == bench.model.note)
  }

  @Test(arguments: [false, true])
  func theEndOfAConversion(fails: Bool) async throws {
    let bench = Bench(FakeConverter(list: formats(3), fails: fails)), heard = await listen(bench)
    await bench.showFormats()
    bench.model.press(0)
    await settle { bench.model.page == .done && heard.texts.last?.hasPrefix("Conversion ") == true }
    let caption = try #require(bench.model.caption)
    #expect(heard.texts.last == "Conversion \(fails ? "failed" : "finished"). \(caption)")
    #expect(heard.texts.filter { $0.hasPrefix("Conversion ") }.count == 1)
  }
}
