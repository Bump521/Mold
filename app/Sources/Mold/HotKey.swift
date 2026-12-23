import Carbon.HIToolbox
import Foundation

struct Shortcut {
  var name: String
  /// nil means Control-Option-click.
  var key: Int?
  var modifiers = 0

  /// Works until Control-Option-click has its permission.
  static let standIn = Shortcut(name: "⌃⌥ M", key: kVK_ANSI_M, modifiers: controlKey | optionKey)

  static let all = [
    Shortcut(name: "⌃⌥ Click", key: nil),
    Shortcut(name: "⌃⌥ M", key: kVK_ANSI_M, modifiers: controlKey | optionKey),
    Shortcut(name: "⌥ Space", key: kVK_Space, modifiers: optionKey),
    Shortcut(name: "⌃⌥ Space", key: kVK_Space, modifiers: controlKey | optionKey),
  ]
}

/// A system-wide shortcut. Carbon hot keys need no Accessibility permission.
@MainActor
final class HotKey {
  var onPress: () -> Void = {}
  var onRelease: () -> Void = {}
  private var reference: EventHotKeyRef?
  private var handler: EventHandlerRef?

  func unregister() {
    if let reference { UnregisterEventHotKey(reference) }
    reference = nil
  }

  func register(_ shortcut: Shortcut) -> Bool {
    unregister()
    guard let key = shortcut.key else { return false }
    installHandler()
    let id = EventHotKeyID(signature: OSType(0x4D4F_4C44), id: 1)
    return RegisterEventHotKey(
      UInt32(key), UInt32(shortcut.modifiers), id, GetApplicationEventTarget(), 0, &reference) == noErr
  }

  private func installHandler() {
    guard handler == nil else { return }
    let types = [kEventHotKeyPressed, kEventHotKeyReleased].map {
      EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
    }
    InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
      guard let event, let context else { return OSStatus(eventNotHandledErr) }
      let kind = GetEventKind(event)
      let address = UInt(bitPattern: context)
      MainActor.assumeIsolated {
        let hotKey = Unmanaged<HotKey>.fromOpaque(UnsafeRawPointer(bitPattern: address)!).takeUnretainedValue()
        kind == UInt32(kEventHotKeyPressed) ? hotKey.onPress() : hotKey.onRelease()
      }
      return noErr
    }, types.count, types, Unmanaged.passUnretained(self).toOpaque(), &handler)
  }
}
