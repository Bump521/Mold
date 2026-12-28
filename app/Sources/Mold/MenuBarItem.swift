import AppKit

/// The ring in the menu bar.
@MainActor
final class MenuBarItem {
  private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
  private var ring = RingImage.full

  init(menu: NSMenu) {
    item.menu = menu
    item.button?.setAccessibilityLabel("Mold")
    show(ring)
  }

  /// Redraws only when the ring would look different.
  func show(_ activity: Activity) {
    let next = RingImage(activity)
    if next != ring { show(next) }
  }

  private func show(_ next: RingImage) {
    ring = next
    item.button?.image = next.image
    item.button?.setAccessibilityValue(next.value)
  }
}
