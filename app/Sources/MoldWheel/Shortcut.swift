import Carbon.HIToolbox
import Foundation

/// A way to open the wheel from anywhere. None uses Control-Option with a key, which belongs to
/// VoiceOver, or a combination that macOS uses itself.
public struct Shortcut: Identifiable, Equatable, Sendable {
  /// What is stored, so the list can change without mixing up what people chose.
  public let id: String
  /// With the symbols menus use.
  public let name: String
  /// For sentences and VoiceOver.
  public let spokenName: String
  /// nil means Control-Option-click.
  public let key: Int?
  public let modifiers: Int

  public static let click = Shortcut(
    id: "control-option-click", name: "⌃⌥ Click", spokenName: "Control\u{2011}Option\u{2011}click", key: nil, modifiers: 0)
  /// Works until Control-Option-click has its permission.
  public static let standIn = Shortcut(
    id: "control-command-m", name: "⌃⌘ M", spokenName: "Control\u{2011}Command\u{2011}M",
    key: kVK_ANSI_M, modifiers: controlKey | cmdKey)
  /// Not Shift-Command-Space: from macOS 27 that asks Siri about the active window.
  static let optionShiftSpace = Shortcut(
    id: "option-shift-space", name: "⌥⇧ Space", spokenName: "Option\u{2011}Shift\u{2011}Space",
    key: kVK_Space, modifiers: optionKey | shiftKey)
  static let optionSpace = Shortcut(
    id: "option-space", name: "⌥ Space", spokenName: "Option\u{2011}Space", key: kVK_Space, modifiers: optionKey)

  public static let all = [click, standIn, optionShiftSpace, optionSpace]

  // MARK: The choice

  private static let choiceKey = "shortcut"

  /// Mold 0.1 stored a position in its own list: Control-Option-click, Control-Option-M,
  /// Option-Space, Control-Option-Space. The two that are gone lead to the nearest one here.
  private static let firstList = [click, standIn, optionSpace, optionShiftSpace]

  public static func chosen(in defaults: UserDefaults = .standard) -> Shortcut {
    switch defaults.object(forKey: choiceKey) {
    case let id as String: all.first { $0.id == id } ?? click
    case let position as Int: firstList.indices.contains(position) ? firstList[position] : click
    default: click
    }
  }

  public func choose(in defaults: UserDefaults = .standard) { defaults.set(id, forKey: Self.choiceKey) }

  // MARK: Clashes

  /// Whether macOS uses the same keys. Registering them succeeds even so, but macOS gets them first.
  public var isUsedByMacOS: Bool {
    var list: Unmanaged<CFArray>?
    guard CopySymbolicHotKeys(&list) == noErr, let list else { return false }
    return isUsed(in: list.takeRetainedValue() as? [[String: Any]] ?? [])
  }

  /// `list` is in the form `CopySymbolicHotKeys` gives. It holds the shortcuts in System Settings.
  func isUsed(in list: [[String: Any]]) -> Bool {
    guard let key else { return false }
    return list.contains {
      $0[kHISymbolicHotKeyEnabled] as? Bool == true
        && $0[kHISymbolicHotKeyCode] as? Int == key
        && $0[kHISymbolicHotKeyModifiers] as? Int == modifiers
    }
  }
}
