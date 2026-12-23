import AppKit

/// Puts a file panel where the wheel is. Left alone, macOS shows it on another display and
/// moves and resizes it on its way to the screen, so each of those steps is corrected
/// until the person touches the panel.
@MainActor
public final class PanelPlacement: NSObject {
  private let panel: NSPanel
  private let center: CGPoint
  private let visible: CGRect
  private var isTouched = false
  private var clicks: Any?

  public init(_ panel: NSPanel, center: CGPoint, visible: CGRect) {
    self.panel = panel
    self.center = center
    self.visible = visible
    super.init()
    for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
      NotificationCenter.default.addObserver(self, selector: #selector(place), name: name, object: panel)
    }
    clicks = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown]) { [weak self] event in
      self?.isTouched = true
      return event
    }
    place()
  }

  public func end() {
    NotificationCenter.default.removeObserver(self)
    if let clicks { NSEvent.removeMonitor(clicks) }
    clicks = nil
  }

  @objc private func place() {
    guard !isTouched else { return }
    let origin = WheelGeometry.origin(of: panel.frame.size, around: center, visible: visible)
    if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
  }
}
