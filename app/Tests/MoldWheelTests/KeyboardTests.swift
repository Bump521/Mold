import AppKit
import SwiftUI
import Testing
@testable import MoldWheel

/// Remembers what the wheel asked for.
@MainActor
final class RecordingHost: WheelHost {
  var asked: [String] = []
  var clipboard: [URL] = []
  func chooseFiles() { asked.append("choose") }
  func filesOnClipboard() -> [URL] { clipboard }
  func chooseFolder() { asked.append("folder") }
  func reveal(_ urls: [URL]) { asked.append("reveal") }
  func copy(_ urls: [URL]) { asked.append("copy") }
  func copy(_ text: String) {}
  func refreshSettings() { asked.append("settings") }
  func use(_ shortcut: Shortcut) {}
  func openAccessibilitySettings() {}
  func setOpensAtLogin(_ isOn: Bool) {}
  func openLoginSettings() {}
  func dismiss() { asked.append("dismiss") }
  func quit() { asked.append("quit") }
}

/// Runs until it is stopped, and hands over its events one at a time.
final class HeldConverter: Converter, @unchecked Sendable {
  private(set) var events: AsyncStream<ConvertEvent>.Continuation?
  let list: [Format]
  init(_ list: [Format]) { self.list = list }
  func inspect(_ files: [URL]) -> [FileInfo] { files.map { _ in FileInfo(kind: list.first?.group ?? "", formats: list) } }
  func convert(_ picks: [Pick], into folder: URL, quality: Double) -> AsyncStream<ConvertEvent> {
    AsyncStream { events = $0 }
  }
}

/// The real panel, never shown, with a host that only takes notes. Events go straight to its
/// view, because a window that is sent a click can bring itself forward.
@MainActor
final class Bench {
  let model: WheelModel
  let host = RecordingHost()
  let panel: WheelPanel
  var refused = 0
  var view: WheelInputView { panel.contentView as! WheelInputView }

  init(_ converter: any Converter = FakeConverter(list: formats(6))) {
    model = WheelModel(converter: converter, defaults: UserDefaults(suiteName: "mold-tests-\(UUID())")!)
    model.host = host
    panel = WheelPanel(model: model)
    model.isOpen = true
    view.refuse = { [weak self] in self?.refused += 1 }
  }

  /// With more than one file there is a checkbox.
  func showFormats(for files: Int = 1) async {
    model.load(files == 1 ? [photo] : (1...files).map { URL(filePath: "/tmp/drum take \($0).png") })
    await settle { if case .formats = model.page { true } else { false } }
  }

  /// `typed` is what the layout types with these modifiers, `plain` what it types without them.
  /// Returns whether a Command shortcut was taken.
  @discardableResult
  func key(_ code: UInt16, _ typed: String = "", plain: String? = nil, _ modifiers: NSEvent.ModifierFlags = [], isRepeat: Bool = false) -> Bool {
    let event = NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: panel.windowNumber, context: nil,
      characters: typed, charactersIgnoringModifiers: plain ?? typed, isARepeat: isRepeat, keyCode: code)!
    if modifiers.contains(.command) { return panel.performKeyEquivalent(with: event) }
    view.keyDown(with: event)
    return false
  }

  func mouse(_ type: NSEvent.EventType, _ offset: CGPoint) {
    let middle = WheelView.side / 2
    let event = NSEvent.mouseEvent(
      with: type, location: NSPoint(x: middle + offset.x, y: middle - offset.y), modifierFlags: [], timestamp: 0,
      windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    switch type {
    case .leftMouseDown: view.mouseDown(with: event)
    case .leftMouseDragged: view.mouseDragged(with: event)
    default: view.mouseUp(with: event)
    }
  }

  var check: CGPoint { CGPoint(x: 0, y: CheckPill.frame(isAbove: model.isCaptionAbove).midY) }
  func place(_ index: Int) -> CGPoint { WheelGeometry.point(angle: WheelGeometry(count: model.slices.count).mid(index), radius: 105) }
}

private let left: UInt16 = 123, right: UInt16 = 124, down: UInt16 = 125, up: UInt16 = 126, tab: UInt16 = 48, escape: UInt16 = 53

@MainActor
@Suite struct Keyboard {
  @Test func arrowsGoTheirOwnWayRoundTheRing() async {
    let bench = Bench()
    await bench.showFormats()
    func press(_ key: UInt16) -> Int? { bench.key(key); return bench.model.highlighted }
    // From nowhere, to the slice on that side.
    for (key, expected) in [(up, 0), (down, 3), (right, 1), (left, 5)] {
      bench.model.highlighted = nil
      #expect(press(key) == expected)
    }
    bench.model.highlighted = 0
    // Down the right side, across to the top, and down the left side.
    #expect(press(right) == 1)
    #expect(press(right) == 1)
    #expect(press(down) == 2)
    #expect(press(down) == 3)
    #expect(press(up) == 0)
    #expect(press(left) == 5)
    #expect(press(down) == 4)
    #expect(press(right) == 3)
  }

  @Test func arrowsReachEverySliceAndNeverADimmedOne() {
    for count in 1...8 {
      let geometry = WheelGeometry(count: count)
      for mask in 1..<(1 << count) {
        let enabled = (0..<count).map { mask & (1 << $0) != 0 }
        let all = Set(enabled.indices.filter { enabled[$0] })
        for start in all {
          var seen: Set = [start], queue = [start]
          while let current = queue.popLast() {
            for arrow in Arrow.allCases {
              guard let next = geometry.slice(from: current, toward: arrow.angle, enabled: enabled) else {
                Issue.record("lost at \(current) of \(enabled)")
                continue
              }
              if seen.insert(next).inserted { queue.append(next) }
            }
          }
          #expect(seen == all, "from \(start) of \(enabled)")
        }
        for arrow in Arrow.allCases {
          let first = geometry.slice(from: nil, toward: arrow.angle, enabled: enabled)
          #expect(first.map { enabled[$0] } == true)
        }
      }
    }
  }

  @Test func twoSlicesSwapWithEveryArrowThatCan() {
    let geometry = WheelGeometry(count: 2)
    func go(_ from: Int, _ arrow: Arrow) -> Int? { geometry.slice(from: from, toward: arrow.angle, enabled: [true, true]) }
    #expect(go(0, .down) == 1 && go(1, .up) == 0)
    #expect(go(0, .up) == 0 && go(1, .down) == 1)
    #expect(go(0, .left) == 1 && go(0, .right) == 1 && go(1, .left) == 0 && go(1, .right) == 0)
  }

  @Test func tabGoesClockwiseAndSkipsDimmedSlices() {
    let bench = Bench()
    // Last File is dimmed until something was converted.
    #expect(bench.model.slices.last?.isEnabled == false)
    var seen: [Int?] = []
    for _ in 0..<6 { bench.key(tab, "\t"); seen.append(bench.model.highlighted) }
    #expect(seen == [0, 1, 2, 3, 4, 0])
    bench.key(tab, "\u{19}", .shift)
    #expect(bench.model.highlighted == 4)
    bench.model.highlighted = nil
    bench.key(tab, "\u{19}", .shift)
    #expect(bench.model.highlighted == 4)
    bench.model.highlighted = nil
    bench.key(left)
    #expect(bench.model.highlighted == 4)
  }

  @Test(arguments: [(UInt16(36), "\r"), (76, "\u{3}"), (49, " ")])
  func returnEnterAndSpacePress(code: UInt16, typed: String) {
    let bench = Bench()
    bench.key(code, typed)
    #expect(bench.model.page == .home && bench.host.asked.isEmpty)
    bench.model.highlighted = 2
    bench.key(code, typed)
    #expect(bench.model.page == .quality)
  }

  @Test func digitsPickOnEveryKeyboard() {
    // A plain 3, the keypad's, and the same key on a French keyboard.
    for (code, typed) in [(UInt16(20), "3"), (85, "3"), (20, "\"")] {
      let bench = Bench()
      bench.key(code, typed)
      #expect(bench.model.page == .quality)
    }
    // Last File is dimmed, and there are only six slices.
    let bench = Bench()
    bench.key(22, "6")
    bench.key(28, "8")
    #expect(bench.model.page == .home && bench.host.asked.isEmpty)
  }

  @Test func aKeyHeldDownDoesNotRunOnIntoTheNextPage() {
    let bench = Bench()
    bench.key(20, "3")
    bench.key(20, "3", isRepeat: true)
    #expect(bench.model.quality == 0.85)
    bench.key(escape, "\u{1b}")
    bench.key(escape, "\u{1b}", isRepeat: true)
    #expect(bench.model.page == .home && bench.host.asked.isEmpty)
    // Moving may repeat.
    bench.key(tab, "\t")
    bench.key(tab, "\t", isRepeat: true)
    #expect(bench.model.highlighted == 1)
  }

  @Test func standardShortcutsWork() {
    let bench = Bench()
    bench.key(43, ",", .command)
    #expect(bench.model.page == .settings)
    bench.key(31, "o", .command)
    bench.key(12, "q", .command)
    bench.key(13, "w", .command)
    #expect(bench.host.asked == ["settings", "choose", "quit", "dismiss"])
    bench.model.back()
    bench.model.press(2)
    bench.key(47, ".", .command)
    #expect(bench.model.page == .home)
    bench.key(47, ".", .command)
    #expect(bench.host.asked.count == 5 && bench.host.asked.last == "dismiss")
  }

  @Test func shortcutsFollowTheKeyboardLayout() {
    let bench = Bench()
    // Russian types Latin letters with Command down.
    bench.key(13, "w", plain: "ц", .command)
    // A layout that doesn't: the key's place decides.
    bench.key(13, "ς", .command)
    // Dvorak - QWERTY ⌘ types something else without Command.
    bench.key(43, ",", plain: "w", .command)
    #expect(bench.model.page == .settings)
    // French needs Shift for the full stop. Caps Lock changes nothing.
    bench.key(41, ".", .command.union(.shift))
    #expect(bench.model.page == .home)
    bench.key(13, "W", .command.union(.capsLock))
    #expect(bench.host.asked == ["dismiss", "dismiss", "settings", "dismiss"])
    // Shift-Command-W and Option-Command-W are other shortcuts.
    #expect(!bench.key(13, "w", .command.union(.shift)))
    #expect(!bench.key(13, "∑", plain: "w", .command.union(.option)))
    #expect(bench.host.asked.count == 4)
  }

  @Test func pasteLoadsFilesOrSaysThereAreNone() async {
    let bench = Bench()
    bench.key(9, "v", .command)
    #expect(bench.model.caption == "Copy a file first")
    bench.host.clipboard = [photo]
    bench.key(9, "v", .command)
    await settle { bench.model.page == .formats(group: nil, offset: 0) }
    #expect(bench.model.files == [photo])
    // From another page too, where an empty clipboard is refused.
    let other = URL(filePath: "/tmp/Other.png")
    bench.host.clipboard = []
    bench.key(9, "v", .command)
    #expect(bench.refused == 1 && bench.model.files == [photo])
    bench.host.clipboard = [other]
    bench.key(9, "v", .command)
    #expect(bench.model.files == [other])
  }

  @Test func aConversionIsNeverReplaced() async {
    let bench = Bench(HeldConverter(formats(3)))
    await bench.showFormats()
    bench.key(18, "1")
    #expect(bench.model.page == .converting)
    bench.host.clipboard = [URL(filePath: "/tmp/Other.png")]
    bench.key(9, "v", .command)
    bench.key(31, "o", .command)
    #expect(bench.refused == 2 && bench.host.asked.isEmpty)
    #expect(bench.model.page == .converting && bench.model.files == [photo])
    bench.key(12, "q", .command)
    bench.key(13, "w", .command)
    #expect(bench.host.asked == ["quit", "dismiss"] && bench.model.page == .converting)
    bench.key(47, ".", .command)
    await settle { bench.model.page != .converting }
    #expect(bench.model.page == .formats(group: nil, offset: 0))
  }

  @Test func aClosingWheelIgnoresKeys() {
    let bench = Bench()
    bench.model.isOpen = false
    bench.key(12, "q", .command)
    bench.key(20, "3")
    bench.key(escape, "\u{1b}")
    #expect(bench.host.asked.isEmpty && bench.model.page == .home)
  }
}

@MainActor
@Suite struct Pressing {
  @Test func aSliceIsPressedWhileTheButtonIsDownOnIt() {
    let bench = Bench(), model = bench.model
    bench.mouse(.leftMouseDown, bench.place(2))
    #expect(model.pressed == 2)
    bench.mouse(.leftMouseDragged, bench.place(3))
    #expect(model.pressed == nil && model.highlighted == 3)
    bench.mouse(.leftMouseDragged, bench.place(2))
    #expect(model.pressed == 2)
    bench.mouse(.leftMouseUp, bench.place(2))
    #expect(model.pressed == nil && model.page == .quality)
  }

  @Test func lettingGoElsewhereDoesNothing() {
    let bench = Bench(), model = bench.model
    for end in [bench.place(3), .zero, CGPoint(x: 200, y: 200)] {
      bench.mouse(.leftMouseDown, bench.place(2))
      bench.mouse(.leftMouseUp, end)
      #expect(model.pressed == nil && model.page == .home && bench.host.asked.isEmpty)
    }
    // A dimmed slice does not look pressed.
    bench.mouse(.leftMouseDown, bench.place(5))
    #expect(model.pressed == nil)
    bench.mouse(.leftMouseUp, bench.place(5))
    #expect(bench.host.asked.isEmpty)
  }

  @Test func aNewPageLetsGo() {
    let bench = Bench(), model = bench.model
    bench.mouse(.leftMouseDown, bench.place(1))
    model.press(2)
    #expect(model.page == .quality && model.pressed == nil)
    bench.mouse(.leftMouseDragged, bench.place(1))
    #expect(model.pressed == nil)
    bench.mouse(.leftMouseUp, bench.place(1))
    #expect(model.page == .quality && bench.host.asked.isEmpty)
  }
}

/// "Apply to All", the checkbox under the wheel.
@MainActor
@Suite struct Checkbox {
  @Test(arguments: [false, true])
  func itStandsPastTheFilename(isAbove: Bool) {
    let frame = CheckPill.frame(isAbove: isAbove)
    let near = min(abs(frame.minY), abs(frame.maxY)), far = max(abs(frame.minY), abs(frame.maxY))
    #expect(near == Caption.near + CaptionPill.height + 4 && far == WheelView.captionReach && (frame.minY < 0) == isAbove)
    #expect(frame.midX == 0 && frame.height == 32)
    func contains(_ x: CGFloat, _ away: CGFloat) -> Bool { CheckPill.contains(CGPoint(x: x, y: isAbove ? -away : away), isAbove: isAbove) }
    #expect(contains(0, 214) && contains(frame.maxX + 3, 214) && contains(frame.minX - 3, 214) && contains(0, 232))
    // Not between the pills, on the filename, further off, or on the other side of the wheel.
    #expect(!contains(0, 196) && !contains(0, 180) && !contains(frame.maxX + 6, 214) && !contains(0, 236) && !contains(0, -214))
  }

  /// Clicks trust the measured size, so it has to be the size that is drawn.
  @Test func theMeasuredSizeIsTheDrawnOne() {
    for isOn in [true, false] {
      #expect(NSHostingView(rootView: CheckPill(isOn: isOn, isHot: false, isPressed: false)).fittingSize == CheckPill.size)
    }
    for (text, position) in [("5 files", nil), ("drum take 3 90 bpm.mp3", "2 of 5"), (String(repeating: "long ", count: 30), "12 of 128")] {
      let drawn = NSHostingView(rootView: CaptionPill(text: text, position: position, isSentence: false).frame(maxWidth: 300)).fittingSize
      #expect(abs(drawn.width - CaptionPill.width(text, position: position)) < 1.5 && drawn.height == 32, "\(text)")
    }
  }

  @Test(arguments: [false, true])
  func aClickHasToBeginAndEndOnIt(isAbove: Bool) async {
    let bench = Bench(), model = bench.model
    model.isCaptionAbove = isAbove
    await bench.showFormats(for: 3)
    #expect(model.appliesToAll == true)
    bench.mouse(.leftMouseDown, bench.check)
    #expect(model.isCheckHighlighted && model.highlighted == nil && model.pressed == nil && model.appliesToAll == true)
    bench.mouse(.leftMouseUp, bench.check)
    #expect(model.appliesToAll == false && model.isCheckHighlighted)
    for (from, to) in [(bench.check, bench.place(1)), (bench.place(1), bench.check), (bench.check, .zero), (bench.check, CGPoint(x: 220, y: 0))] {
      bench.mouse(.leftMouseDown, from)
      bench.mouse(.leftMouseUp, to)
    }
    #expect(model.appliesToAll == false && bench.host.asked.isEmpty)
    if case .formats = model.page {} else { Issue.record("left the page") }
  }

  @Test func aNearMissDoesNotCloseTheWheel() async {
    let bench = Bench()
    await bench.showFormats(for: 3)
    func click(_ x: CGFloat, _ y: CGFloat) {
      bench.mouse(.leftMouseDown, CGPoint(x: x, y: y))
      bench.mouse(.leftMouseUp, CGPoint(x: x, y: y))
    }
    for y in [152, 170, 180, 194, 196, 197.5] as [CGFloat] { click(0, y) }
    #expect(bench.host.asked.isEmpty && bench.model.appliesToAll == true)
    click(140, 214)
    click(0, -180)
    #expect(bench.host.asked == ["dismiss", "dismiss"])
    // One file has no checkbox. There every click outside the ring closes the wheel.
    let other = Bench()
    await other.showFormats()
    for y in [180, 214] as [CGFloat] {
      other.mouse(.leftMouseDown, CGPoint(x: 0, y: y))
      other.mouse(.leftMouseUp, CGPoint(x: 0, y: y))
    }
    #expect(other.host.asked == ["dismiss", "dismiss"] && !other.model.isCheckHighlighted)
  }

  @Test func tabReachesItAfterTheSlices() async {
    let bench = Bench(), model = bench.model
    await bench.showFormats(for: 3)
    let last = model.slices.count - 1
    model.highlighted = last
    bench.key(tab, "\t")
    #expect(model.isCheckHighlighted && model.highlighted == nil)
    bench.key(tab, "\t")
    #expect(!model.isCheckHighlighted && model.highlighted == 0)
    bench.key(tab, "\u{19}", .shift)
    #expect(model.isCheckHighlighted)
    bench.key(tab, "\u{19}", .shift)
    #expect(model.highlighted == last && !model.isCheckHighlighted)
  }

  @Test(arguments: [(UInt16(36), "\r"), (76, "\u{3}"), (49, " ")])
  func returnAndSpaceToggleItAndStayThere(code: UInt16, typed: String) async {
    let bench = Bench(), model = bench.model
    await bench.showFormats(for: 3)
    bench.key(tab, "\u{19}", .shift)
    for expected in [false, true] {
      bench.key(code, typed)
      #expect(model.appliesToAll == expected && model.isCheckHighlighted)
      bench.key(code, typed, isRepeat: true)
      #expect(model.appliesToAll == expected)
    }
  }

  @Test func theAKeyTogglesItFromAnywhere() async {
    let bench = Bench(), model = bench.model
    await bench.showFormats(for: 3)
    bench.key(0, "a")
    #expect(model.appliesToAll == false && !model.isCheckHighlighted)
    // Caps Lock, a French keyboard, and layouts without Latin letters, where the key's place decides.
    for (code, typed, keys) in [(UInt16(0), "A", NSEvent.ModifierFlags.capsLock), (12, "a", []), (0, "ф", []), (0, "ش", [])] {
      let before = model.appliesToAll
      bench.key(code, typed, keys)
      #expect(model.appliesToAll != before, "\(typed)")
    }
    // Held down, with modifiers, and the letter that a French keyboard has in that place.
    let before = model.appliesToAll
    bench.key(0, "a", isRepeat: true)
    for keys in [NSEvent.ModifierFlags.shift, .option, .control, .command] { bench.key(0, "a", keys) }
    bench.key(0, "q")
    #expect(model.appliesToAll == before)
  }

  @Test func anArrowLeadsBackToTheRing() async {
    let bench = Bench(), model = bench.model
    await bench.showFormats(for: 3)
    let count = model.slices.count
    for (isAbove, toWheel) in [(false, up), (true, down)] {
      model.isCaptionAbove = isAbove
      for key in [left, right, up, down] {
        model.isCheckHighlighted = true
        bench.key(key)
        #expect(model.highlighted != nil && !model.isCheckHighlighted)
      }
      model.isCheckHighlighted = true
      bench.key(toWheel)
      let place = WheelGeometry.point(angle: WheelGeometry(count: count).mid(model.highlighted ?? 0), radius: 105)
      #expect(isAbove ? place.y < 0 : place.y > 0, "the slice beside the checkbox")
    }
    // The arrows never lead to it.
    for key in [down, down, down, left, up, up, right] {
      bench.key(key)
      #expect(!model.isCheckHighlighted)
    }
  }

  /// Letting go of the shortcut, or of a Control-Option-drag.
  @Test func lettingGoOfTheShortcutTogglesIt() async {
    let bench = Bench(), model = bench.model
    await bench.showFormats(for: 3)
    model.highlight(at: bench.check)
    model.pressHighlighted()
    #expect(model.appliesToAll == false)
    model.highlight(at: .zero)
    model.pressHighlighted()
    #expect(model.appliesToAll == false)
  }

  @Test func aLongMessageTakesItsPlace() async {
    let bench = Bench(), model = bench.model
    await bench.showFormats(for: 3)
    model.tell("Copied")
    #expect(model.showsCheck)
    model.tell("This message is far too long for a single line under the wheel")
    #expect(!model.showsCheck && model.appliesToAll == true)
    // What can't be seen can't be pressed.
    bench.mouse(.leftMouseDown, bench.check)
    bench.key(0, "a")
    bench.key(36, "\r")
    #expect(model.appliesToAll == true)
    // A message counts as one line exactly when it is drawn on one.
    for length in 25...60 {
      let text = String("Mold can't convert this file, because nobody knows what it could be.".prefix(length))
      let drawn = NSHostingView(rootView: CaptionPill(text: text, isSentence: true).frame(width: 300)).fittingSize.height
      if CaptionPill.isOneLine(text) { #expect(drawn == 32, "\(text)") }
      if drawn == 32, CaptionPill.width(of: text) < 268 { #expect(CaptionPill.isOneLine(text), "\(text)") }
    }
  }
}
