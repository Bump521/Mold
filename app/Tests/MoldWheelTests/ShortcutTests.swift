import Carbon.HIToolbox
import Foundation
import Testing
@testable import MoldWheel

@Suite struct ShortcutTests {
  private func withDefaults(_ body: (UserDefaults) -> Void) {
    let name = "mold.test.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    body(defaults)
    defaults.removePersistentDomain(forName: name)
  }

  @Test func controlOptionClickIsTheDefault() {
    withDefaults { #expect(Shortcut.chosen(in: $0) == .click) }
    #expect(Shortcut.all.first == .click)
  }

  /// Positions in the list of Mold 0.1.
  @Test(arguments: [
    (0, "⌃⌥ Click"), (1, "⌃⌘ M"), (2, "⌥ Space"), (3, "⌥⇧ Space"), (-1, "⌃⌥ Click"), (9, "⌃⌥ Click"),
  ])
  func keepsWhatPeopleChoseBefore(position: Int, name: String) {
    withDefaults {
      $0.set(position, forKey: "shortcut")
      #expect(Shortcut.chosen(in: $0).name == name)
    }
  }

  @Test func remembersEveryChoice() {
    #expect(Set(Shortcut.all.map(\.id)).count == Shortcut.all.count)
    for shortcut in Shortcut.all {
      withDefaults {
        $0.set(2, forKey: "shortcut")
        shortcut.choose(in: $0)
        #expect(Shortcut.chosen(in: $0) == shortcut)
      }
    }
  }

  @Test func anUnknownChoiceFallsBackToTheClick() {
    withDefaults {
      $0.set("gone", forKey: "shortcut")
      #expect(Shortcut.chosen(in: $0) == .click)
    }
  }

  /// VoiceOver's own commands are Control-Option with a key.
  @Test func leavesVoiceOverItsKeys() {
    for shortcut in Shortcut.all where shortcut.key != nil {
      #expect(shortcut.modifiers & (controlKey | optionKey) != controlKey | optionKey)
    }
  }

  /// What macOS 27 has switched on by default for Space and M, plus the input source switch.
  @Test func clashesWithNothingMacOSUses() {
    let taken = [
      (kVK_Space, cmdKey), (kVK_Space, cmdKey | optionKey), (kVK_Space, cmdKey | controlKey), (kVK_Space, cmdKey | shiftKey),
      (kVK_Space, controlKey), (kVK_Space, controlKey | optionKey), (kVK_ANSI_M, cmdKey), (kVK_ANSI_M, cmdKey | optionKey),
    ]
    let list = taken.map { entry($0.0, $0.1) }
    for shortcut in Shortcut.all { #expect(!shortcut.isUsed(in: list), "\(shortcut.name)") }
  }

  @Test func noticesAClashThatIsSwitchedOn() {
    #expect(Shortcut.standIn.isUsed(in: [entry(kVK_ANSI_M, controlKey | cmdKey)]))
    #expect(!Shortcut.standIn.isUsed(in: [entry(kVK_ANSI_M, controlKey | cmdKey, isOn: false)]))
    #expect(!Shortcut.click.isUsed(in: [entry(kVK_ANSI_M, 0)]))
  }

  private func entry(_ key: Int, _ modifiers: Int, isOn: Bool = true) -> [String: Any] {
    [kHISymbolicHotKeyCode: key, kHISymbolicHotKeyModifiers: modifiers, kHISymbolicHotKeyEnabled: isOn]
  }
}
