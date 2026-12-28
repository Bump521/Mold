import AppKit
import MoldWheel

extension NSWindow {
  /// In the middle of the screen the pointer is on, because macOS may pick another display.
  func centerOnPointerScreen() {
    let cursor = NSEvent.mouseLocation
    guard let screen = NSScreen.screens.first(where: { NSMouseInRect(cursor, $0.frame, false) }) ?? NSScreen.main else { return }
    let visible = screen.visibleFrame
    setFrameOrigin(WheelGeometry.origin(of: frame.size, around: CGPoint(x: visible.midX, y: visible.midY), visible: visible))
  }
}
