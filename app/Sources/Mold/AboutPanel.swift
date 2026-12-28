import AppKit

/// The standard About panel, on the screen the pointer is on and in front of other apps.
@MainActor
enum AboutPanel {
  private static weak var panel: NSWindow?

  static func show() {
    let before = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
    NSApp.activate()
    NSApp.orderFrontStandardAboutPanel(nil)
    // AppKit doesn't hand the panel over, so it is the window that has just appeared.
    if let new = NSApp.windows.first(where: { $0.isVisible && !before.contains(ObjectIdentifier($0)) }) {
      panel = new
      new.centerOnPointerScreen()
    }
    panel?.makeKeyAndOrderFront(nil)
    panel?.orderFrontRegardless()
  }
}
