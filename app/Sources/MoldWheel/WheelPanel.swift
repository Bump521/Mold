import AppKit
import SwiftUI

/// A clear, borderless panel that takes keys without activating Mold,
/// so the app you were using stays in front.
public final class WheelPanel: NSPanel {
  public init(model: WheelModel) {
    let frame = NSRect(x: 0, y: 0, width: WheelView.side, height: WheelView.side)
    super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    title = "Mold"
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false
    level = .popUpMenu
    animationBehavior = .none
    hidesOnDeactivate = false
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    acceptsMouseMovedEvents = true
    // Without this, clicks in the clear hole would land on the window behind.
    ignoresMouseEvents = false
    contentView = WheelInputView(model: model, frame: frame)
    initialFirstResponder = contentView
  }

  public override var canBecomeKey: Bool { true }
}

/// Mouse, keyboard and drops, resolved with plain geometry.
final class WheelInputView: NSView {
  private let model: WheelModel
  private var pressed: Int?

  init(model: WheelModel, frame: NSRect) {
    self.model = model
    super.init(frame: frame)
    let hosting = NSHostingView(rootView: WheelView(model: model))
    hosting.frame = bounds
    hosting.autoresizingMask = [.width, .height]
    addSubview(hosting)
    registerForDraggedTypes([.fileURL])
  }

  required init?(coder: NSCoder) { fatalError("not used") }

  override var acceptsFirstResponder: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }

  override func updateTrackingAreas() {
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways], owner: self))
    super.updateTrackingAreas()
  }

  private func offset(_ event: NSEvent) -> CGPoint {
    let point = convert(event.locationInWindow, from: nil)
    return CGPoint(x: point.x - bounds.midX, y: bounds.midY - point.y)
  }

  override func mouseMoved(with event: NSEvent) { model.highlight(at: offset(event)) }
  override func mouseExited(with event: NSEvent) { model.highlighted = nil }
  override func mouseDragged(with event: NSEvent) { mouseMoved(with: event) }

  override func mouseDown(with event: NSEvent) {
    mouseMoved(with: event)
    pressed = model.highlighted
  }

  override func mouseUp(with event: NSEvent) {
    defer { pressed = nil }
    mouseMoved(with: event)
    if let index = model.highlighted {
      if index == pressed { model.press(index) }
    } else if pressed == nil {
      let point = offset(event)
      if WheelGeometry.isHole(point) {
        model.back()
      } else if hypot(point.x, point.y) > WheelGeometry.outerRadius {
        model.host?.dismiss()
      }
    }
  }

  override func keyDown(with event: NSEvent) {
    switch event.keyCode {
    case 53: model.back()
    case 123, 126: model.moveHighlight(by: -1)
    case 124, 125, 48: model.moveHighlight(by: 1)
    case 36, 49, 76: if let index = model.highlighted { model.press(index) }
    default:
      if let digit = event.charactersIgnoringModifiers.flatMap(Int.init), digit > 0 {
        model.press(digit - 1)
      } else {
        super.keyDown(with: event)
      }
    }
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
          event.charactersIgnoringModifiers == "v", let files = model.host?.filesOnClipboard(), !files.isEmpty
    else { return super.performKeyEquivalent(with: event) }
    model.load(files)
    return true
  }

  // MARK: Drops

  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
  override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
    let accepts = model.page != .converting
    if model.isDropTarget != accepts { model.isDropTarget = accepts }
    return accepts ? .copy : []
  }
  override func draggingExited(_ sender: (any NSDraggingInfo)?) { model.isDropTarget = false }
  override func draggingEnded(_ sender: any NSDraggingInfo) { model.isDropTarget = false }
  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    let files = sender.draggingPasteboard.fileURLs
    guard !files.isEmpty else { return false }
    model.load(files)
    return true
  }
}

extension NSPasteboard {
  public var fileURLs: [URL] {
    readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
  }
}
