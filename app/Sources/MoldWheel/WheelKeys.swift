import Foundation

/// Moving the highlight from the keyboard.
extension WheelModel {
  public func moveHighlight(by step: Int) {
    let count = slices.count
    guard count > 0 else { return }
    highlighted = ((highlighted ?? (step > 0 ? -1 : 0)) + step + count) % count
  }
}
