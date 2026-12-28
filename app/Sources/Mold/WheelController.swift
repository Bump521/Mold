import AppKit
import MoldWheel
import SwiftUI

/// Owns the panel and everything that touches the system.
@MainActor
final class WheelController: NSObject, WheelHost {
  let model: WheelModel
  private let panel: WheelPanel
  private let hotKey = HotKey()
  private let clickTap = ClickTap()
  private let settings = SettingsModel()
  private var permissionCheck: Timer?
  /// Asks for the permission, or says that the shortcut is taken.
  private var request: PermissionPanel?
  private var outsideClicks: Any?
  private var openedAt = Date.distantPast
  private var closing: Timer?
  private var filePicker: NSOpenPanel?
  /// Files another app sent while a file dialog was open.
  private var sentFiles: [URL] = []
  private var loginRead: Task<Void, Never>?

  init(model: WheelModel) {
    self.model = model
    panel = WheelPanel(model: model)
    super.init()
    model.host = self
  }

  var isVisible: Bool { model.isOpen }

  /// `isQuiet` shows no message, for when macOS opens Mold at login.
  func start(isQuiet: Bool) {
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
    settings.choose = { [weak self] in
      $0.choose()
      self?.useShortcut()
    }
    settings.setOpensAtLogin = { [weak self] in self?.setOpensAtLogin($0) }
    settings.refresh = { [weak self] in self?.refreshSettings() }
    settings.openAccessibilitySettings = { Self.openAccessibilitySettings() }
    settings.openLoginSettings = { LoginItem.openSystemSettings() }
    useShortcut()
    if !isQuiet { tellAboutShortcut() }
    NotificationCenter.default.addObserver(
      forName: NSWindow.didResignKeyNotification, object: panel, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.dismiss() } }
  }

  /// A file dialog or a question that has to be answered first.
  private var isInDialog: Bool { filePicker != nil || NSApp.modalWindow != nil }

  // MARK: Opening

  func toggle() { isVisible ? dismiss() : open() }

  /// Opens round the pointer, or round `place`: where the wheel was before it made way for a window.
  func open(with files: [URL] = [], at place: CGPoint? = nil, movesCursor: Bool = NSEvent.pressedMouseButtons == 0) {
    guard !isInDialog else {
      // Files sent from another app answer the dialog asking for files.
      if let filePicker, !files.isEmpty {
        sentFiles = files
        filePicker.cancel(nil)
      }
      NSApp.activate()
      return
    }
    closing?.invalidate()
    closing = nil
    closeRequest()
    // The wheel is open again, so closing the error list has nothing left to bring back.
    ErrorReport.onClose = nil
    let cursor = NSEvent.mouseLocation
    let screen = Self.screen(at: place ?? cursor)
    let center = screen.map { WheelGeometry.center(cursor: place ?? cursor, visible: $0.visibleFrame) } ?? cursor

    if !isVisible { model.prepareToOpen() }
    model.isCaptionAbove = screen.map { center.y - $0.visibleFrame.minY < WheelView.captionReach } ?? false
    let side = WheelView.side
    panel.setFrame(NSRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side), display: false)
    // At a screen edge the wheel has to move, so bring the cursor to its centre.
    if place == nil, movesCursor, hypot(center.x - cursor.x, center.y - cursor.y) > 1, let primary = NSScreen.screens.first {
      CGWarpMouseCursorPosition(CGPoint(x: center.x, y: primary.frame.height - center.y))
    }
    panel.makeKeyAndOrderFront(nil)
    openedAt = .now
    model.isOpen = true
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
    // A timer in the common modes also runs while a dialog is open. Otherwise the clear panel could
    // stay in front of the dialog and take its clicks.
    let timer = Timer(timeInterval: WheelMotion.closeDuration + 0.02, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated { self?.panel.orderOut(nil) }
    }
    closing = timer
    RunLoop.main.add(timer, forMode: .common)
  }

  private var center: CGPoint { CGPoint(x: panel.frame.midX, y: panel.frame.midY) }

  private static func screen(at point: CGPoint) -> NSScreen? {
    NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? .main
  }

  private func shortcutPressed() { isVisible ? dismiss() : openFromShortcut(movesCursor: NSEvent.pressedMouseButtons == 0) }

  private func openFromShortcut(movesCursor: Bool) {
    let finderIsActive = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder"
    open(movesCursor: movesCursor)
    guard isVisible, finderIsActive, model.page == .home else { return }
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

  // MARK: The shortcut

  /// The one that opens the wheel right now, or the stand-in while the click has no permission.
  var shortcut: Shortcut { settings.needsPermission ? .standIn : settings.shortcut }
  /// macOS or another app already uses the shortcut, so it does nothing.
  var isShortcutTaken: Bool { settings.isShortcutTaken }

  private func useShortcut() {
    settings.shortcut = .chosen()
    let isClick = settings.shortcut == .click
    if isClick, ClickTap.isAllowed, clickTap.start() {
      hotKey.unregister()
      settings.needsPermission = false
      settings.isShortcutTaken = false
    } else {
      clickTap.stop()
      // Until the permission is given, a key combination opens the wheel instead.
      settings.needsPermission = isClick
      settings.isShortcutTaken = !hotKey.register(shortcut)
    }
    waitForPermission()
  }

  private func waitForPermission() {
    guard settings.needsPermission else {
      permissionCheck?.invalidate()
      permissionCheck = nil
      return
    }
    guard permissionCheck == nil else { return }
    let timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, ClickTap.isAllowed, self.clickTap.start() else { return }
        self.useShortcut()
        self.closeRequest()
      }
    }
    timer.tolerance = 0.5
    permissionCheck = timer
  }

  // MARK: Messages at launch

  var isAskingForPermission: Bool { request != nil }

  /// Asks for the permission until the answer is "Not Now", and says once that a shortcut is taken.
  /// Settings always shows both.
  private func tellAboutShortcut() {
    let defaults = UserDefaults.standard
    if settings.needsPermission, !defaults.bool(forKey: "permissionLater") {
      show(PermissionPanel(
        isStandInTaken: isShortcutTaken,
        onOpenSettings: { [weak self] in
          self?.closeRequest()
          Self.openAccessibilitySettings()
        },
        onLater: { [weak self] in
          defaults.set(true, forKey: "permissionLater")
          self?.open()
        }))
    } else if isShortcutTaken, defaults.string(forKey: "toldTaken") != shortcut.id {
      defaults.set(shortcut.id, forKey: "toldTaken")
      show(PermissionPanel(
        taken: shortcut,
        onChoose: { [weak self] in self?.showSettings() },
        onLater: { [weak self] in self?.closeRequest() }))
    }
  }

  private func show(_ panel: PermissionPanel) {
    request = panel
    panel.show()
  }

  private func closeRequest() {
    request?.close()
    request = nil
  }

  private static func openAccessibilitySettings() {
    let page = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    if let url = URL(string: page) { NSWorkspace.shared.open(url) }
  }

  // MARK: Settings

  func showSettings() {
    guard !isInDialog else { return NSApp.activate() }
    dismiss()
    closeRequest()
    refreshSettings()
    SettingsWindow.show(settings)
  }

  private func refreshSettings() {
    // The keys may be free again, or the permission may have been taken away.
    if isShortcutTaken || (clickTap.isRunning && !ClickTap.isAllowed) { useShortcut() }
    loginRead?.cancel()
    loginRead = Task { [settings] in
      let state = await Task.detached(priority: .utility) { LoginItem.state }.value
      guard !Task.isCancelled, state != settings.login else { return }
      settings.login = state
      settings.loginProblem = nil
    }
  }

  private func setOpensAtLogin(_ isOn: Bool) {
    loginRead?.cancel()
    var problem: String?
    do { try LoginItem.set(isOn) } catch { problem = error.localizedDescription }
    settings.login = LoginItem.state
    settings.loginProblem = (settings.login == .on) == isOn ? nil : problem
  }

  // MARK: WheelHost

  /// The wheel comes back when the list closes, if the list was opened from the wheel.
  func showErrors(_ failures: [Failure]) {
    guard !failures.isEmpty else { return }
    let place = isVisible ? center : nil
    dismiss()
    ErrorReport.onClose = place.map { place in { [weak self] in self?.open(at: place) } }
    ErrorReport.show(failures)
  }

  /// Also called from the menu bar, with no wheel open. Then only picking files opens it.
  func chooseFiles() {
    guard !isInDialog else { return NSApp.activate() }
    // Files can't be added to a conversion, so show that instead.
    guard model.page != .converting else { return open() }
    let place = isVisible ? center : nil
    let picker = NSOpenPanel()
    picker.title = "Choose Files"
    picker.message = "Choose the files to convert."
    picker.prompt = "Choose"
    picker.allowsMultipleSelection = true
    picker.canChooseDirectories = true
    let isPicked = run(picker, around: place)
    let files = isPicked ? picker.urls : sentFiles
    sentFiles = []
    if place != nil || !files.isEmpty { open(with: files, at: place, movesCursor: false) }
  }

  func chooseFolder() {
    guard !isInDialog else { return NSApp.activate() }
    let place = isVisible ? center : nil
    let picker = NSOpenPanel()
    picker.title = "Save To"
    picker.message = "Choose where to save converted files."
    picker.prompt = "Save Here"
    picker.canChooseFiles = false
    picker.canChooseDirectories = true
    picker.canCreateDirectories = true
    picker.directoryURL = model.folder
    if run(picker, around: place), let url = picker.url { model.folder = url }
    let files = sentFiles
    sentFiles = []
    if place != nil || !files.isEmpty { open(with: files, at: place, movesCursor: false) }
  }

  /// Shows the dialog where the wheel is, or in the middle of the pointer's screen if there is none.
  private func run(_ picker: NSOpenPanel, around place: CGPoint?) -> Bool {
    let visible = Self.screen(at: place ?? NSEvent.mouseLocation)?.visibleFrame
    dismiss()
    closeRequest()
    NSApp.activate()
    let placement = visible.map {
      PanelPlacement(picker, center: place ?? CGPoint(x: $0.midX, y: $0.midY), visible: $0)
    }
    filePicker = picker
    defer {
      placement?.end()
      filePicker = nil
    }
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
