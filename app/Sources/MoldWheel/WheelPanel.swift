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
  /// What a click can land on.
  private enum Target: Equatable { case slice(Int), check, hole, outside, nothing }

  private let model: WheelModel
  /// Where the mouse button went down, and on which page. A click counts only if it ends there too.
  private var down: (target: Target, turn: Int, point: CGPoint)?
  private let checkPress = CheckPress()
  let speaker: WheelSpeaker
  /// Answers a shortcut that can't be used now.
  lazy var refuse: () -> Void = { [weak self] in if self?.isShown == true { NSSound.beep() } }

  init(model: WheelModel, frame: NSRect) {
    self.model = model
    speaker = WheelSpeaker(model)
    super.init(frame: frame)
    let hosting = NSHostingView(rootView: WheelView(model: model, checkPress: checkPress))
    hosting.frame = bounds
    hosting.autoresizingMask = [.width, .height]
    addSubview(hosting)
    registerForDraggedTypes([.fileURL])
    speaker.say = { [weak self] text, priority in
      guard self?.isShown == true else { return }
      NSAccessibility.post(
        element: NSApplication.shared, notification: .announcementRequested,
        userInfo: [.announcement: text, .priority: priority.rawValue])
    }
  }

  required init?(coder: NSCoder) { fatalError("not used") }

  override var acceptsFirstResponder: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }

  /// Nothing is heard from a wheel that isn't on screen, as in the tests.
  private var isShown: Bool { window?.isVisible == true }

  // MARK: VoiceOver

  /// `hitTest` keeps the mouse here, so VoiceOver has to be sent on to the slices.
  override func accessibilityHitTest(_ point: NSPoint) -> Any? {
    onMain { subviews.first?.accessibilityHitTest(point) }
  }

  /// The slice or the checkbox the keyboard is on, or the whole wheel.
  override var accessibilityFocusedUIElement: Any? { onMain { focused } }

  private var focused: Any? {
    let place: CGPoint
    if model.isCheckHighlighted, model.showsCheck {
      place = CGPoint(x: 0, y: CheckPill.frame(isAbove: model.isCaptionAbove).midY)
    } else if let index = model.highlighted {
      let geometry = model.geometry
      place = WheelGeometry.point(angle: geometry.mid(index), radius: geometry.labelRadius)
    } else {
      return subviews.first?.accessibilityChildren()?.first
    }
    guard let window else { return nil }
    let point = convert(NSPoint(x: bounds.midX + place.x, y: bounds.midY - place.y), to: nil)
    return subviews.first?.accessibilityHitTest(window.convertPoint(toScreen: point))
  }

  /// AppKit asks on the main thread, but doesn't declare it.
  private nonisolated func onMain(_ find: @MainActor () -> Any?) -> Any? {
    nonisolated(unsafe) var found: Any?
    MainActor.assumeIsolated { found = find() }
    return found
  }

  /// Moves the highlight and takes VoiceOver along.
  private func move(_ highlight: () -> Void) {
    let before = (model.highlighted, model.isCheckHighlighted)
    highlight()
    guard isShown, (model.highlighted, model.isCheckHighlighted) != before, let focused else { return }
    NSAccessibility.post(element: focused, notification: .focusedUIElementChanged)
  }

  override func updateTrackingAreas() {
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways], owner: self))
    super.updateTrackingAreas()
  }

  private func offset(_ event: NSEvent) -> CGPoint {
    let point = convert(event.locationInWindow, from: nil)
    return CGPoint(x: point.x - bounds.midX, y: bounds.midY - point.y)
  }

  override func mouseMoved(with event: NSEvent) {
    model.highlight(at: offset(event))
    showPressed()
  }
  override func mouseExited(with event: NSEvent) {
    if !model.isCarrying { model.highlighted = nil }
    model.isCheckHighlighted = false
    showPressed()
  }
  override func mouseDragged(with event: NSEvent) {
    let point = offset(event)
    if let began = down, began.turn == model.turn, case .slice(let index) = began.target,
      hypot(point.x - began.point.x, point.y - began.point.y) > 4, model.lift(index, toward: point)
    {
      // No longer a click, also if Esc puts the file back.
      down = (.nothing, began.turn, began.point)
    }
    mouseMoved(with: event)
  }

  private func target(_ event: NSEvent) -> Target {
    let point = offset(event)
    // Wherever this click is, it puts the file down.
    if model.isCarrying { return .nothing }
    if let index = model.highlighted { return .slice(index) }
    if model.isCheckHighlighted, model.showsCheck { return .check }
    if WheelGeometry.isHole(point) { return .hole }
    return hypot(point.x, point.y) > WheelGeometry.outerRadius && !isBesideCheck(point) ? .outside : .nothing
  }

  /// A click that just misses the checkbox does nothing, where any other click outside the ring closes the wheel.
  private func isBesideCheck(_ point: CGPoint) -> Bool {
    guard model.showsCheck else { return false }
    let caption = model.caption.map { CaptionPill.width($0, position: model.position) } ?? 0
    return CheckPill.surrounds(point, caption: caption, isAbove: model.isCaptionAbove)
  }

  /// A slice or the checkbox looks pressed while the button is down on it, and not while dragged off it.
  /// The model lets go of it when the page changes.
  private func showPressed() {
    var index: Int?
    if let down, down.turn == model.turn, case .slice(let slice) = down.target, slice == model.highlighted { index = slice }
    if model.pressed != index { model.pressed = index }
    let isOnCheck = down?.target == .check && down?.turn == model.turn && model.isCheckHighlighted
    if checkPress.isDown != isOnCheck { checkPress.isDown = isOnCheck }
  }

  override func mouseDown(with event: NSEvent) {
    model.highlight(at: offset(event))
    down = (target(event), model.turn, offset(event))
    showPressed()
  }

  override func mouseUp(with event: NSEvent) {
    model.highlight(at: offset(event))
    let began = down
    down = nil
    if model.isCarrying {
      model.putDown()
      return model.highlight(at: offset(event))
    }
    showPressed()
    let target = target(event)
    guard let began, began.target == target, began.turn == model.turn else { return }
    switch target {
    case .slice(let index):
      model.press(index)
      model.follow(to: offset(event))
    case .check: model.toggleCheck()
    case .hole: model.back()
    case .outside: model.host?.dismiss()
    case .nothing: break
    }
  }

  // MARK: Keys

  override func keyDown(with event: NSEvent) {
    // The panel keeps the keyboard for a moment while the wheel closes.
    guard model.isOpen else { return }
    let keys = event.modifierFlags
    guard !keys.contains(.command) else { return super.keyDown(with: event) }
    guard !model.takeSizeKey(event), !model.arrange(event) else { return }
    switch event.keyCode {
    case 123: move { model.moveHighlight(toward: .left) }
    case 124: move { model.moveHighlight(toward: .right) }
    case 125: move { model.moveHighlight(toward: .down) }
    case 126: move { model.moveHighlight(toward: .up) }
    case 48: move { model.moveHighlight(by: keys.contains(.shift) ? -1 : 1) }
    // A key held down must not run on into the next page.
    case _ where event.isARepeat: break
    case 53: model.back()
    case 36, 49, 76: model.pressHighlighted()
    case _ where event.isApplyToAll && model.showsCheck: model.toggleCheck()
    default:
      if let digit = event.digit, digit > 0 { model.press(digit - 1) } else { super.keyDown(with: event) }
    }
  }

  /// Reaches the key window before any menu, also while another app is in front.
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard event.type == .keyDown, let command = WheelCommand(event) else { return super.performKeyEquivalent(with: event) }
    guard model.isOpen, !event.isARepeat else { return true }
    switch command {
    case .settings: if !model.showSettings() { refuse() }
    case .close: model.host?.dismiss()
    case .quit: model.host?.quit()
    case .stop: model.back()
    // New files would take the place of the ones being converted.
    case .choose where model.page == .converting, .paste where model.page == .converting: refuse()
    case .choose: if !model.press(.choose) { model.host?.chooseFiles() }
    case .paste:
      // On the first page this also says so when there is nothing to paste.
      guard !model.press(.paste) else { break }
      let files = model.host?.filesOnClipboard() ?? []
      if files.isEmpty { refuse() } else { model.load(files) }
    }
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
