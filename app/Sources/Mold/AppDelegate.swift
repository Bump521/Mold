import AppKit
import MoldBridge
import MoldWheel

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
  private let wheel = WheelController(model: WheelModel(converter: EngineConverter()))
  private var statusItem: NSStatusItem?

  func applicationDidFinishLaunching(_ notification: Notification) {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    item.button?.image = Self.ringIcon
    item.button?.setAccessibilityLabel("Open Mold")
    item.button?.target = self
    item.button?.action = #selector(openFromMenuBar)
    statusItem = item

    NSApp.servicesProvider = self
    wheel.start()
    if !wheel.isVisible, !wheel.isAskingForPermission { wheel.open() }
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
    wheel.open()
    return false
  }

  func application(_ application: NSApplication, open urls: [URL]) { wheel.open(with: urls) }

  @objc private func openFromMenuBar() { wheel.toggle() }

  /// Finder's right-click menu: Services > Convert with Mold.
  @objc func convertFiles(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
    wheel.open(with: pasteboard.fileURLs)
  }

  private static let ringIcon: NSImage = {
    let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
      let ring = NSBezierPath(ovalIn: NSRect(x: 3.75, y: 3.75, width: 10.5, height: 10.5))
      ring.lineWidth = 4
      NSColor.black.setStroke()
      ring.stroke()
      return true
    }
    image.isTemplate = true
    return image
  }()
}
