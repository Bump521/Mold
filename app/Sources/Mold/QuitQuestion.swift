import AppKit
import MoldWheel

/// Asks before quitting stops a conversion.
@MainActor
final class QuitQuestion {
  enum Answer { case stop, keepConverting, finished }

  /// macOS gives up on logging out when an app doesn't answer for too long, so this stays well under that.
  static let logoutPatience = 30
  private static let finished = NSApplication.ModalResponse(rawValue: 4001)
  private static let outOfTime = NSApplication.ModalResponse(rawValue: 4002)
  private var alert: NSAlert?

  var isAsking: Bool { alert != nil }

  func ask(files: [URL], folder: URL, isLoggingOut: Bool, patience: Int = logoutPatience) -> Answer {
    let alert = Self.makeAlert(files: files, folder: folder, isLoggingOut: isLoggingOut, patience: patience)
    self.alert = alert
    defer { self.alert = nil }
    var deadline: Timer?
    if isLoggingOut {
      let timer = Timer(timeInterval: Double(patience), repeats: false) { _ in
        MainActor.assumeIsolated { Self.end(Self.outOfTime) }
      }
      RunLoop.main.add(timer, forMode: .common)
      deadline = timer
    }
    defer { deadline?.invalidate() }
    NSApp.activate()
    let placement = Self.place(alert)
    defer { placement?.end() }
    switch alert.runModal() {
    case .alertFirstButtonReturn, Self.outOfTime: return .stop
    case Self.finished: return .finished
    default: return .keepConverting
    }
  }

  /// The conversion is done, so there is nothing left to ask.
  func conversionFinished() { if isAsking { Self.end(Self.finished) } }

  func bringToFront() {
    NSApp.activate()
    alert?.window.orderFrontRegardless()
  }

  static func makeAlert(files: [URL], folder: URL, isLoggingOut: Bool, patience: Int) -> NSAlert {
    let alert = NSAlert()
    alert.messageText = "Stop converting and quit?"
    alert.informativeText = text(files: files, folder: folder, isLoggingOut: isLoggingOut, patience: patience)
    // AppKit then lets Escape choose Cancel, and Return nothing.
    alert.addButton(withTitle: "Stop and Quit").hasDestructiveAction = true
    alert.addButton(withTitle: "Cancel")
    return alert
  }

  static func text(files: [URL], folder: URL, isLoggingOut: Bool, patience: Int) -> String {
    let name = FileManager.default.displayName(atPath: folder.path)
    let loss = files.count == 1
      ? "\(files[0].lastPathComponent) hasn't been converted yet. The original stays as it is."
      : "Files that are already converted stay in \(name). The others won't be converted."
    return isLoggingOut ? "\(loss)\n\nIf you do nothing, Mold stops and quits in \(patience) seconds." : loss
  }

  /// Whether macOS is quitting Mold because the person logs out, restarts or shuts down.
  static func isLoggingOut(_ event: NSAppleEventDescriptor?) -> Bool {
    guard let event, event.eventClass == kCoreEventClass, event.eventID == kAEQuitApplication else { return false }
    let reason = event.attributeDescriptor(forKeyword: kAEQuitReason) ?? event.paramDescriptor(forKeyword: kAEQuitReason)
    guard let reason else { return false }
    let codes = [kAELogOut, kAEReallyLogOut, kAEShowRestartDialog, kAERestart, kAEShowShutdownDialog, kAEShutDown].map { OSType($0) }
    return codes.contains(reason.enumCodeValue) || codes.contains(reason.typeCodeValue)
  }

  /// On the screen the pointer is on. macOS would pick the one with the active window.
  private static func place(_ alert: NSAlert) -> PanelPlacement? {
    let cursor = NSEvent.mouseLocation
    let screen = NSScreen.screens.first { NSMouseInRect(cursor, $0.frame, false) } ?? NSScreen.main
    guard let panel = alert.window as? NSPanel, let visible = screen?.visibleFrame else { return nil }
    return PanelPlacement(panel, center: CGPoint(x: visible.midX, y: visible.midY), visible: visible)
  }

  private static func end(_ response: NSApplication.ModalResponse) {
    NSApp.stopModal(withCode: response)
    // The alert only looks at the answer after an event.
    let nudge = NSEvent.otherEvent(
      with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
      subtype: 0, data1: 0, data2: 0)
    if let nudge { NSApp.postEvent(nudge, atStart: true) }
  }
}
