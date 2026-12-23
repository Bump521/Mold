import AppKit
import SwiftUI

/// Mold's own request for the Accessibility permission. The one macOS shows can appear on
/// another display, and an app cannot move it.
public final class PermissionPanel: NSPanel {
  private let onLater: () -> Void

  public init(onOpenSettings: @escaping () -> Void, onLater: @escaping () -> Void) {
    self.onLater = onLater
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
    let view = NSHostingView(rootView: PermissionView(onOpenSettings: onOpenSettings, onLater: onLater))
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
  var onOpenSettings: () -> Void
  var onLater: () -> Void
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let tone = Tone(scheme)
    VStack(alignment: .leading, spacing: 0) {
      Text("Open Mold with a click")
        .font(.system(size: 15, weight: .semibold, design: .rounded))
      Text("Turn on Mold in Accessibility settings, and Control\u{2011}Option\u{2011}click opens the wheel anywhere. Until then, press Control\u{2011}Option\u{2011}M.")
        .font(.system(size: 13, design: .rounded))
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 6)
      HStack(spacing: 8) {
        Spacer(minLength: 0)
        button("Not now", fill: tone.quiet, text: .primary, action: onLater)
        button("Open settings", fill: tone.strong, text: tone.onStrong, action: onOpenSettings)
          .keyboardShortcut(.defaultAction)
      }
      .padding(.top, 18)
    }
    .padding(20)
    .frame(width: 340)
    .glassEffect(.regular, in: .rect(cornerRadius: 24))
    // Room for the shadow of the glass.
    .padding(24)
  }

  private func button(_ title: String, fill: Color, text: Color, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(title)
        .font(.system(size: 13, weight: .medium, design: .rounded))
        .foregroundStyle(text)
        .padding(.horizontal, 14)
        .frame(height: 32)
        .background(fill, in: .capsule)
        .contentShape(.capsule)
    }
    .buttonStyle(.plain)
  }
}
