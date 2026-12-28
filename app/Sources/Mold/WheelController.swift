import AppKit
import MoldWheel
import ServiceManagement
import SwiftUI

/// Owns the panel and everything that touches the system.
@MainActor
final class WheelController: NSObject, WheelHost {
  let model: WheelModel
  private let panel: WheelPanel
  private let hotKey = HotKey()
  private let clickTap = ClickTap()
  private var permissionCheck: Timer?
  private var permissionPanel: PermissionPanel?
  private var outsideClicks: Any?
  private var openedAt = Date.distantPast
  private var closing: DispatchWorkItem?

  init(model: WheelModel) {
    self.model = model
    panel = WheelPanel(model: model)
    super.init()
    model.host = self
  }

  var isVisible: Bool { model.isOpen }

  func start() {
    WheelView.prepare(for: model)
    hotKey.onPress = { [weak self] in self?.shortcutPressed() }
    hotKey.onRelease = { [weak self] in self?.shortcutReleased() }
    clickTap.wheel = { [weak self] in
      guard let self else { return (false, false) }
      return (isVisible, panel.frame.contains(NSEvent.mouseLocation))
    }
    clickTap.onOpen = { [weak self] in self?.openFromShortcut(movesCursor: true) }
    clickTap.onClose = { [weak self] in self?.dismiss() }
    clickTap.onTrack = { [weak self] in self?.highlightUnderCursor() }
    clickTap.onRelease = { [weak self] in
      guard let self, isVisible, let index = model.highlighted else { return }
      model.press(index)
    }
    useShortcut()
    NotificationCenter.default.addObserver(
      forName: NSWindow.didResignKeyNotification, object: panel, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.dismiss() } }
  }

  // MARK: Opening

  func toggle() { isVisible ? dismiss() : open() }

  func open(with files: [URL] = [], movesCursor: Bool = NSEvent.pressedMouseButtons == 0) {
    closing?.cancel()
    closing = nil
    closePermissionPanel()
    let cursor = NSEvent.mouseLocation
    let screen = NSScreen.screens.first { NSMouseInRect(cursor, $0.frame, false) } ?? NSScreen.main
    let center = screen.map { WheelGeometry.center(cursor: cursor, visible: $0.visibleFrame) } ?? cursor

    if !isVisible { model.prepareToOpen() }
    let side = WheelView.side
    panel.setFrame(NSRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side), display: false)
    // At a screen edge the wheel has to move, so bring the cursor to its centre.
    if hypot(center.x - cursor.x, center.y - cursor.y) > 1, movesCursor, let primary = NSScreen.screens.first {
      CGWarpMouseCursorPosition(CGPoint(x: center.x, y: primary.frame.height - center.y))
    }
    panel.makeKeyAndOrderFront(nil)
    openedAt = .now
    model.isOpen = true
    // Login items can also be changed in System Settings.
    Task.detached(priority: .utility) { [weak self] in
      let status = SMAppService.mainApp.status == .enabled
      await MainActor.run { self?.loginStatus = status }
    }
    if outsideClicks == nil {
      outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
        MainActor.assumeIsolated { self?.dismiss() }
      }
    }
    if !files.isEmpty { model.load(files) }
  }

  func dismiss() {
    guard model.isOpen else { return }
    model.isOpen = false
    model.isDropTarget = false
    if let outsideClicks { NSEvent.removeMonitor(outsideClicks) }
    outsideClicks = nil
    let work = DispatchWorkItem { [weak self] in self?.panel.orderOut(nil) }
    closing = work
    DispatchQueue.main.asyncAfter(deadline: .now() + WheelMotion.closeDuration + 0.02, execute: work)
  }

  private func shortcutPressed() { isVisible ? dismiss() : openFromShortcut(movesCursor: NSEvent.pressedMouseButtons == 0) }

  private func openFromShortcut(movesCursor: Bool) {
    let finderIsActive = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder"
    open(movesCursor: movesCursor)
    guard finderIsActive, model.page == .home else { return }
    Task {
      let files = await FinderSelection.read()
      if isVisible, model.page == .home, !files.isEmpty { model.load(files) }
    }
  }

  private func highlightUnderCursor() {
    guard isVisible else { return }
    let cursor = NSEvent.mouseLocation
    model.highlight(at: CGPoint(x: cursor.x - panel.frame.midX, y: panel.frame.midY - cursor.y))
  }

  /// Hold the shortcut, point, let go.
  private func shortcutReleased() {
    guard isVisible, Date.now.timeIntervalSince(openedAt) > 0.3, let index = model.highlighted else { return }
    model.press(index)
  }

  // MARK: WheelHost

  func showErrors(_ failures: [Failure]) { ErrorReport.show(failures) }
  func showSettings() {}

  private let shortcuts = Shortcut.all
  /// The one that opens the wheel right now, or the stand-in while the click has no permission.
  var shortcut: Shortcut { shortcuts[shortcutIndex] }
  /// Another app already uses the shortcut, so it does nothing.
  private(set) var isShortcutTaken = false
  var shortcutIndex: Int {
    get { min(max(UserDefaults.standard.integer(forKey: "shortcut"), 0), shortcuts.count - 1) }
    set {
      UserDefaults.standard.set(newValue, forKey: "shortcut")
      UserDefaults.standard.removeObject(forKey: "permissionLater")
      useShortcut()
    }
  }

  private func useShortcut() {
    permissionCheck?.invalidate()
    permissionCheck = nil
    let shortcut = shortcuts[shortcutIndex]
    guard shortcut.key == nil else {
      clickTap.stop()
      if !hotKey.register(shortcut) { NSLog("Mold: the shortcut %@ is taken by another app", shortcut.name) }
      return
    }
    if ClickTap.isAllowed, clickTap.start() {
      hotKey.unregister()
      return
    }
    // Until the permission is given, a key combination opens the wheel instead.
    _ = hotKey.register(.standIn)
    askForPermission()
    permissionCheck = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, ClickTap.isAllowed, self.clickTap.start() else { return }
        self.hotKey.unregister()
        self.closePermissionPanel()
        self.permissionCheck?.invalidate()
        self.permissionCheck = nil
      }
    }
  }

  var isAskingForPermission: Bool { permissionPanel != nil }

  /// Asks once. After "Not now", picking the click in Settings asks again.
  private func askForPermission() {
    guard permissionPanel == nil, !UserDefaults.standard.bool(forKey: "permissionLater") else { return }
    let request = PermissionPanel(
      onOpenSettings: { [weak self] in
        self?.closePermissionPanel()
        let page = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        if let url = URL(string: page) { NSWorkspace.shared.open(url) }
      },
      onLater: { [weak self] in
        UserDefaults.standard.set(true, forKey: "permissionLater")
        self?.open()
      })
    permissionPanel = request
    request.show()
  }

  private func closePermissionPanel() {
    permissionPanel?.close()
    permissionPanel = nil
  }

  /// Remembered, because asking the system takes over a millisecond and the wheel reads this on every mouse move.
  private lazy var loginStatus = SMAppService.mainApp.status == .enabled
  var opensAtLogin: Bool {
    get { loginStatus }
    set {
      defer { loginStatus = SMAppService.mainApp.status == .enabled }
      do {
        if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
      } catch { NSLog("Mold: could not change open at login: %@", error.localizedDescription) }
    }
  }

  func chooseFiles() {
    let picker = NSOpenPanel()
    picker.allowsMultipleSelection = true
    picker.canChooseDirectories = true
    picker.prompt = "Choose"
    if run(picker) { open(with: picker.urls) }
  }

  func chooseFolder() {
    let picker = NSOpenPanel()
    picker.canChooseFiles = false
    picker.canChooseDirectories = true
    picker.canCreateDirectories = true
    picker.directoryURL = model.folder
    picker.prompt = "Save here"
    if run(picker), let url = picker.url { model.folder = url }
    open()
  }

  private func run(_ picker: NSOpenPanel) -> Bool {
    let wheel = CGPoint(x: panel.frame.midX, y: panel.frame.midY)
    let screen = NSScreen.screens.first { NSMouseInRect(wheel, $0.frame, false) } ?? panel.screen ?? NSScreen.main
    dismiss()
    NSApp.activate()
    let placement = screen.map { PanelPlacement(picker, center: wheel, visible: $0.visibleFrame) }
    defer { placement?.end() }
    return picker.runModal() == .OK
  }

  func filesOnClipboard() -> [URL] { NSPasteboard.general.fileURLs }
  func reveal(_ urls: [URL]) { NSWorkspace.shared.activateFileViewerSelecting(urls) }
  func copy(_ urls: [URL]) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.writeObjects(urls as [NSURL])
  }
  func quit() { NSApp.terminate(nil) }
}
