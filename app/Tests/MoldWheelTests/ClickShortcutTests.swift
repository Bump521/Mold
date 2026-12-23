import CoreGraphics
import Testing
@testable import MoldWheel

@Suite struct ClickShortcutTests {
  let keys: CGEventFlags = [.maskControl, .maskAlternate]

  @Test func opensAndKeepsTheWholeClick() {
    var s = ClickShortcut()
    #expect(s.handle(.down, flags: keys, isWheelOpen: false, isOnWheel: false) == .open)
    #expect(s.handle(.dragged, flags: keys, isWheelOpen: true, isOnWheel: true) == .track)
    // The keys may come up before the button does.
    #expect(s.handle(.up, flags: [], isWheelOpen: true, isOnWheel: true) == .release)
    #expect(s.handle(.up, flags: [], isWheelOpen: true, isOnWheel: true) == .pass)
  }

  @Test func leavesEveryOtherClickAlone() {
    let others: [CGEventFlags] = [[], .maskControl, .maskAlternate, .maskCommand, [.maskControl, .maskAlternate, .maskCommand], [.maskControl, .maskAlternate, .maskShift]]
    for flags in others {
      var s = ClickShortcut()
      for event in [ClickShortcut.Event.down, .dragged, .up] {
        #expect(s.handle(event, flags: flags, isWheelOpen: false, isOnWheel: false) == .pass)
      }
    }
  }

  @Test func clickingASliceWithTheKeysStillDownIsAPlainClick() {
    var s = ClickShortcut()
    #expect(s.handle(.down, flags: keys, isWheelOpen: true, isOnWheel: true) == .passPlain)
    #expect(s.handle(.up, flags: keys, isWheelOpen: true, isOnWheel: true) == .passPlain)
  }

  @Test func elsewhereItClosesTheOpenWheel() {
    var s = ClickShortcut()
    #expect(s.handle(.down, flags: keys, isWheelOpen: true, isOnWheel: false) == .close)
    #expect(s.handle(.up, flags: keys, isWheelOpen: false, isOnWheel: false) == .release)
  }
}
