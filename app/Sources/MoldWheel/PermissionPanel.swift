import AppKit
import SwiftUI

/// Mold's own request for the Accessibility permission. The one macOS shows can appear on
/// another display, and an app cannot move it. Also says when the shortcut does nothing.
public final class PermissionPanel: NSPanel {
  private let onLater: () -> Void

  /// `isStandInTaken` means that the shortcut to use until then does nothing either.
  public convenience init(isStandInTaken: Bool, onOpenSettings: @escaping () -> Void, onLater: @escaping () -> Void) {
    let click = Shortcut.click.spokenName, standIn = Shortcut.standIn.spokenName
    let until = isStandInTaken ? "click the ring in the menu bar" : "press \(standIn)"
    self.init(
      PermissionView(
        title: "Open Mold with a click",
        text: "Turn on Mold in Accessibility settings, and \(click) opens the wheel anywhere. Until then, \(until).",
        button: "Open System Settings…", action: onOpenSettings, onLater: onLater))
  }

  public convenience init(taken shortcut: Shortcut, onChoose: @escaping () -> Void, onLater: @escaping () -> Void) {
    self.init(
      PermissionView(
        title: "\(shortcut.spokenName) is already in use",
        text: "macOS or another app uses it, so it doesn't open the wheel. Until you choose another shortcut, click the ring in the menu bar.",
        button: "Open Settings…", action: onChoose, onLater: onLater))
  }

  init(_ content: PermissionView) {
    onLater = content.onLater
    super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    title = "Mold"
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false
    level = .floating
    hidesOnDeactivate = false
    isReleasedWhenClosed = false
    isMovableByWindowBackground = true
    collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    let view = NSHostingView(rootView: content)
    contentView = view
    setContentSize(view.fittingSize)
  }

  /// In the middle of the screen the pointer is on.
  public func show() {
    let cursor = NSEvent.mouseLocation
    if let screen = NSScreen.screens.first(where: { NSMouseInRect(cursor, $0.frame, false) }) ?? NSScreen.main {
      let visible = screen.visibleFrame
      let middle = CGPoint(x: visible.midX, y: visible.midY)
      setFrameOrigin(WheelGeometry.origin(of: frame.size, around: middle, visible: visible))
    }
    makeKeyAndOrderFront(nil)
  }

  public override var canBecomeKey: Bool { true }
  public override func cancelOperation(_ sender: Any?) { onLater() }
}

struct PermissionView: View {
  let title: String
  let text: String
  let button: String
  let action: () -> Void
  let onLater: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(title).font(.headline)
      Text(text)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 6)
      HStack(spacing: 8) {
        Spacer(minLength: 0)
        Button("Not Now", action: onLater).buttonStyle(.glass)
        Button(button, action: action)
          .buttonStyle(.glassProminent)
          // Grey instead of the accent colour, and dark enough for white text in either appearance.
          .tint(Color(white: 0.35))
          .keyboardShortcut(.defaultAction)
      }
      .controlSize(.large)
      .padding(.top, 18)
    }
    .padding(20)
    .frame(width: 340)
    .glassEffect(.regular, in: .rect(cornerRadius: 24))
    // Room for the shadow of the glass.
    .padding(24)
  }
}
