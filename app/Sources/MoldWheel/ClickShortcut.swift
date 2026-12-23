import CoreGraphics

/// Decides what happens to each left-button event for Control-Option-click.
/// macOS turns Control-click into a right click, so the shortcut has to be swallowed
/// before the app underneath sees it.
public struct ClickShortcut {
  public enum Event: Sendable { case down, dragged, up }
  public enum Verdict: Equatable, Sendable {
    /// Not ours.
    case pass
    /// A click on the open wheel with the keys still held: deliver it as a plain click.
    case passPlain
    case open, close, track, release
  }

  private var isHolding = false

  public init() {}

  public mutating func handle(_ event: Event, flags: CGEventFlags, isWheelOpen: Bool, isOnWheel: Bool) -> Verdict {
    let keys = flags.intersection([.maskControl, .maskAlternate, .maskCommand, .maskShift])
    let isShortcut = keys == [.maskControl, .maskAlternate]
    switch event {
    case .down:
      guard isShortcut else { return .pass }
      if isWheelOpen, isOnWheel { return .passPlain }
      isHolding = true
      return isWheelOpen ? .close : .open
    case .dragged:
      if isHolding { return .track }
    case .up:
      if isHolding {
        isHolding = false
        return .release
      }
    }
    return isShortcut && isWheelOpen && isOnWheel ? .passPlain : .pass
  }
}
