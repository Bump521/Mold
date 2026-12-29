import AppKit

/// An arrow key, as the way it points on the ring.
enum Arrow: CaseIterable {
  case up, right, down, left

  /// Clockwise from 12 o'clock, like every angle of the wheel.
  var angle: Double {
    switch self {
    case .up: 0
    case .right: .pi / 2
    case .down: .pi
    case .left: .pi * 1.5
    }
  }
}

/// Moving the highlight from the keyboard. Dimmed slices are passed over.
extension WheelModel {
  /// Tab and Shift-Tab: round the ring, one slice at a time.
  public func moveHighlight(by step: Int) {
    let slices = slices, count = slices.count
    var index = highlighted ?? (step > 0 ? -1 : count)
    for _ in 0..<count {
      index = (index + step + count) % count
      guard slices[index].isEnabled else { continue }
      if highlighted != index { highlighted = index }
      return
    }
  }

  func moveHighlight(toward arrow: Arrow) {
    let enabled = slices.map(\.isEnabled)
    let index = WheelGeometry(count: enabled.count).slice(from: highlighted, toward: arrow.angle, enabled: enabled)
    if highlighted != index { highlighted = index }
  }

  /// Presses the slice that does this, so the way back leads to it, if the page has one.
  func press(_ action: Slice.Action) -> Bool {
    guard let index = slices.firstIndex(where: { $0.action == action && $0.isEnabled }) else { return false }
    press(index)
    return true
  }
}

/// The standard shortcuts that work while the wheel is open.
enum WheelCommand: String {
  case settings = ",", choose = "o", paste = "v", close = "w", quit = "q", stop = "."

  init?(_ event: NSEvent) {
    let keys = event.modifierFlags.intersection([.command, .shift, .option, .control])
    guard keys.contains(.command), keys.isDisjoint(with: [.option, .control]) else { return nil }
    // Unlike `charactersIgnoringModifiers`, this is what the layout types with Command down:
    // Latin letters on a Russian keyboard, QWERTY ones on "Dvorak - QWERTY ⌘".
    var typed = event.characters?.lowercased() ?? ""
    // A few layouts have no Latin letters at all. There the key's place decides.
    if !typed.allSatisfy(\.isASCII) || typed.isEmpty { typed = Self.places[event.keyCode] ?? "" }
    self.init(rawValue: typed)
    // Some keyboards need Shift for the full stop, but Shift-Command-V is another shortcut.
    if keys.contains(.shift), self != .stop, self != .settings { return nil }
  }

  private static let places: [UInt16: String] = [43: ",", 31: "o", 9: "v", 13: "w", 12: "q", 47: "."]
}

extension NSEvent {
  /// The number on this key, also where the top row types symbols first, as on a French keyboard.
  var digit: Int? {
    if let digit = charactersIgnoringModifiers.flatMap({ Int($0) }) { return digit }
    return [18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9, 29: 0][keyCode]
  }
}
