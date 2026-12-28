import AppKit
import MoldWheel
import SwiftUI

/// What the Settings window shows. The controller fills it in and does the work.
@MainActor
@Observable
final class SettingsModel {
  /// The shortcut the person picked.
  var shortcut = Shortcut.click
  /// Control-Option-click is picked but doesn't have its permission, so the stand-in is used.
  var needsPermission = false
  /// macOS or another app already uses the picked shortcut, or the stand-in.
  var isShortcutTaken = false
  var login = LoginItem.State.off
  /// Why macOS did not change Open at Login.
  var loginProblem: String?

  @ObservationIgnored var choose: (Shortcut) -> Void = { _ in }
  @ObservationIgnored var setOpensAtLogin: (Bool) -> Void = { _ in }
  /// Called while the window is open, because all of this can change in System Settings.
  @ObservationIgnored var refresh: () -> Void = {}
  @ObservationIgnored var openAccessibilitySettings: () -> Void = {}
  @ObservationIgnored var openLoginSettings: () -> Void = {}

  var shortcutProblem: String? {
    let standIn = Shortcut.standIn.spokenName
    switch (needsPermission, isShortcutTaken) {
    case (true, false):
      return "\(Shortcut.click.spokenName) works after you turn on Mold in Accessibility settings. Until then, press \(standIn)."
    case (true, true):
      return "\(Shortcut.click.spokenName) works after you turn on Mold in Accessibility settings. Until then, use the ring in the menu bar, because macOS or another app already uses \(standIn)."
    case (false, true):
      return "macOS or another app already uses \(shortcut.spokenName), so it doesn't open the wheel. Choose another shortcut."
    case (false, false): return nil
    }
  }

  var loginNotice: String? {
    if login == .needsApproval { return "Mold is turned off in Login Items settings. Turn it on there to open it at login." }
    return loginProblem.map { "macOS didn't change this. \($0)" }
  }
}

/// A standard Settings window. There is only ever one.
///
/// It closes with Escape and Command-W, whether or not the app has a menu bar.
final class SettingsWindow: NSWindow {
  private static var current: SettingsWindow?

  static func show(_ model: SettingsModel) {
    if let current, current.isVisible {
      // Leave it where the person dragged it, unless that is on the other display.
      if current.screen?.frame.contains(NSEvent.mouseLocation) != true { current.centerOnPointerScreen() }
      current.comeForward()
      return
    }
    let window = SettingsWindow(model)
    current = window
    window.centerOnPointerScreen()
    window.comeForward()
  }

  private init(_ model: SettingsModel) {
    super.init(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: true)
    title = "Mold Settings"
    isReleasedWhenClosed = false
    isRestorable = false
    tabbingMode = .disallowed
    // Opens where the person is, also over an app in full screen.
    collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    let host = NSHostingController(rootView: SettingsView(model: model))
    // The window grows when there is something to say.
    host.sizingOptions = .preferredContentSize
    contentViewController = host
    setContentSize(host.sizeThatFits(in: CGSize(width: SettingsView.width, height: .greatestFiniteMagnitude)))
  }

  /// Mold has no Dock icon, so its windows open behind the active app unless Mold comes forward.
  private func comeForward() {
    NSApp.activate()
    makeKeyAndOrderFront(nil)
    orderFrontRegardless()
  }

  override func close() {
    super.close()
    // Ends the view, and with it the refreshing.
    contentViewController = nil
    if Self.current === self { Self.current = nil }
  }

  override func cancelOperation(_ sender: Any?) { close() }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if super.performKeyEquivalent(with: event) { return true }
    guard event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
          event.charactersIgnoringModifiers == "w"
    else { return false }
    close()
    return true
  }
}

struct SettingsView: View {
  static let width: CGFloat = 440

  let model: SettingsModel

  var body: some View {
    Form {
      Section {
        Picker("Open the wheel with", selection: Binding(get: { model.shortcut.id }, set: choose)) {
          ForEach(Shortcut.all) { Text($0.name).accessibilityLabel($0.spokenName) }
        }
        if let problem = model.shortcutProblem {
          SettingsNotice(text: problem, action: model.needsPermission ? model.openAccessibilitySettings : nil)
        }
      }
      Section {
        Toggle("Open at Login", isOn: Binding(get: { model.login == .on }, set: { model.setOpensAtLogin($0) }))
        if let notice = model.loginNotice { SettingsNotice(text: notice, action: model.openLoginSettings) }
      }
    }
    .formStyle(.grouped)
    .scrollDisabled(true)
    .frame(width: Self.width)
    .fixedSize(horizontal: false, vertical: true)
    .task {
      while !Task.isCancelled {
        model.refresh()
        try? await Task.sleep(for: .seconds(2))
      }
    }
  }

  private func choose(_ id: String) {
    if let shortcut = Shortcut.all.first(where: { $0.id == id }) { model.choose(shortcut) }
  }
}

/// Says what is wrong and, if System Settings can fix it, opens it there.
private struct SettingsNotice: View {
  let text: String
  let action: (() -> Void)?

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 8) {
        Text(text).fixedSize(horizontal: false, vertical: true)
        if let action { Button("Open System Settings…", action: action) }
      }
    }
    .font(.callout)
    .foregroundStyle(.secondary)
  }
}
