import Observation

/// What the settings pages show. The host fills it in, because only it can ask macOS.
@MainActor
@Observable
public final class WheelSettings {
  public enum Login: Equatable, Sendable { case off, on, needsApproval }

  /// The shortcut the person picked.
  public var shortcut = Shortcut.click
  /// Control-Option-click is picked but doesn't have its permission, so the stand-in is used.
  public var needsPermission = false
  /// macOS or another app already uses the picked shortcut, or the stand-in.
  public var isShortcutTaken = false
  public var login = Login.off
  /// Why macOS did not change Open at Login.
  public var loginProblem: String?
  public var version = ""

  var shortcutNotice: String? {
    let click = Shortcut.click.spokenName
    if needsPermission {
      let until = isShortcutTaken ? "use the ring in the menu bar" : "press \(Shortcut.standIn.spokenName)"
      return "\(click) needs permission. Click it again to allow it. Until then, \(until)."
    }
    return isShortcutTaken ? "macOS or another app already uses \(shortcut.spokenName). Choose another shortcut." : nil
  }

  var loginNotice: String? {
    if login == .needsApproval { return "Mold is turned off in Login Items settings. Click Open at Login again to open them." }
    return loginProblem.map { "macOS didn't change this. \($0)" }
  }
}
