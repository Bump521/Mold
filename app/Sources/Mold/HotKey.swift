import Carbon.HIToolbox
import Foundation
import MoldWheel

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

  /// False if macOS or another app already uses the shortcut.
  func register(_ shortcut: Shortcut) -> Bool {
    unregister()
    guard let key = shortcut.key, !shortcut.isUsedByMacOS else { return false }
    installHandler()
    let id = EventHotKeyID(signature: OSType(0x4D4F_4C44), id: 1)
    // Without the exclusive option macOS lets any number of apps share a shortcut and never says so.
    return RegisterEventHotKey(
      UInt32(key), UInt32(shortcut.modifiers), id, GetApplicationEventTarget(),
      OptionBits(kEventHotKeyExclusive), &reference) == noErr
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
