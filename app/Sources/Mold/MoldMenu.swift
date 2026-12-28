import AppKit
import Carbon.HIToolbox
import MoldWheel

/// The menu under the ring, and what its commands do. The main menu shares them.
@MainActor
final class MoldMenu: NSObject, NSMenuDelegate, NSMenuItemValidation {
  let menu = NSMenu()
  private let wheel: WheelController
  private let openItem = NSMenuItem(title: "Open Wheel", action: #selector(openWheel), keyEquivalent: "")

  init(wheel: WheelController) {
    self.wheel = wheel
    super.init()
    menu.delegate = self
    openItem.target = self
    menu.addItem(openItem)
    menu.addItem(withTitle: "Choose Files…", action: #selector(chooseFiles), keyEquivalent: "").target = self
    menu.addItem(.separator())
    menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
    menu.addItem(withTitle: "About Mold", action: #selector(showAbout), keyEquivalent: "").target = self
    menu.addItem(.separator())
    menu.addItem(withTitle: "Quit Mold", action: #selector(quit), keyEquivalent: "q").target = self
  }

  func menuWillOpen(_ menu: NSMenu) { wheel.dismiss() }

  func menuNeedsUpdate(_ menu: NSMenu) {
    let shortcut = wheel.shortcut
    let key = wheel.isShortcutTaken ? nil : shortcut.menuKey
    openItem.keyEquivalent = key ?? ""
    openItem.keyEquivalentModifierMask = key == nil ? [] : shortcut.menuModifiers
    openItem.subtitle = shortcut.key == nil ? shortcut.spokenName : nil
  }

  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    switch item.action {
    case #selector(quit): true
    case #selector(chooseFiles), #selector(showSettings), #selector(showAbout): NSApp.modalWindow == nil && wheel.model.page != .converting
    // A file dialog or a question has to be answered first.
    default: NSApp.modalWindow == nil
    }
  }

  /// Once the menu has closed, so that it doesn't take the keyboard from the wheel.
  private func afterMenu(_ action: @escaping @MainActor (WheelController) -> Void) {
    RunLoop.main.perform(inModes: [.default]) { [wheel] in MainActor.assumeIsolated { action(wheel) } }
  }

  @objc private func openWheel() { afterMenu { $0.open() } }

  @objc func chooseFiles() { wheel.chooseFiles() }
  @objc func showSettings() { afterMenu { $0.showSettings() } }
  @objc func showAbout() { afterMenu { $0.showAbout() } }
  @objc private func quit() { NSApp.terminate(nil) }
}

extension Shortcut {
  /// The key as a menu shows it. nil for a click, or a key that has no character.
  @MainActor var menuKey: String? {
    guard let key,
          let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
          let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
    else { return nil }
    let layout = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
    var dead: UInt32 = 0, length = 0
    var characters = [UniChar](repeating: 0, count: 4)
    let status = layout.withUnsafeBytes {
      UCKeyTranslate(
        $0.baseAddress!.assumingMemoryBound(to: UCKeyboardLayout.self), UInt16(key), UInt16(kUCKeyActionDisplay), 0,
        UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, characters.count, &length, &characters)
    }
    guard status == noErr, length > 0 else { return nil }
    return String(utf16CodeUnits: characters, count: length).lowercased()
  }

  var menuModifiers: NSEvent.ModifierFlags {
    var flags: NSEvent.ModifierFlags = []
    if modifiers & controlKey != 0 { flags.insert(.control) }
    if modifiers & optionKey != 0 { flags.insert(.option) }
    if modifiers & shiftKey != 0 { flags.insert(.shift) }
    if modifiers & cmdKey != 0 { flags.insert(.command) }
    return flags
  }
}
