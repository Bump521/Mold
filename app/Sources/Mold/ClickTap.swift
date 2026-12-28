import AppKit
import ApplicationServices
import MoldWheel

/// Catches Control-Option-click anywhere. It has to swallow the click, which macOS
/// allows only with the Accessibility permission. Every other event passes untouched.
@MainActor
final class ClickTap {
  var onOpen: @MainActor @Sendable () -> Void = {}
  var onClose: @MainActor @Sendable () -> Void = {}
  var onTrack: @MainActor @Sendable () -> Void = {}
  var onRelease: @MainActor @Sendable () -> Void = {}
  /// Whether the wheel is open, and whether the cursor is on it.
  var wheel: () -> (isOpen: Bool, isUnderCursor: Bool) = { (false, false) }

  private var shortcut = ClickShortcut()
  private var tap: CFMachPort?
  private var source: CFRunLoopSource?

  /// Asking also adds Mold to the list in System Settings, switched off, without showing anything.
  static var isAllowed: Bool { AXIsProcessTrusted() }

  var isRunning: Bool { tap != nil }

  func start() -> Bool {
    if tap != nil { return true }
    let types: [CGEventType] = [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
    let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
    guard let tap = CGEvent.tapCreate(
      tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
      callback: { _, type, event, context in
        guard let context else { return Unmanaged.passUnretained(event) }
        let address = UInt(bitPattern: context)
        nonisolated(unsafe) let event = event
        let keep = MainActor.assumeIsolated {
          Unmanaged<ClickTap>.fromOpaque(UnsafeRawPointer(bitPattern: address)!).takeUnretainedValue()
            .keeps(event, type: type)
        }
        return keep ? Unmanaged.passUnretained(event) : nil
      }, userInfo: Unmanaged.passUnretained(self).toOpaque())
    else { return false }
    self.tap = tap
    source = CFMachPortCreateRunLoopSource(nil, tap, 0)
    CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    return true
  }

  func stop() {
    if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
    if let tap { CFMachPortInvalidate(tap) }
    tap = nil
    source = nil
  }

  private func keeps(_ event: CGEvent, type: CGEventType) -> Bool {
    let kind: ClickShortcut.Event
    switch type {
    case .leftMouseDown: kind = .down
    case .leftMouseDragged: kind = .dragged
    case .leftMouseUp: kind = .up
    default:
      // macOS pauses a tap that was slow once; turn it back on.
      if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
      return true
    }
    let state = wheel()
    let action: @MainActor @Sendable () -> Void
    switch shortcut.handle(kind, flags: event.flags, isWheelOpen: state.isOpen, isOnWheel: state.isUnderCursor) {
    case .pass: return true
    case .passPlain:
      event.flags.subtract([.maskControl, .maskAlternate])
      return true
    case .open: action = onOpen
    case .close: action = onClose
    case .track: action = onTrack
    case .release: action = onRelease
    }
    // Answer the system first, then do the work. Not on the main queue: the work can open a dialog,
    // and the queue would stand still until it closes.
    RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated(action) }
    return false
  }
}
