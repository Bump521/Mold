import AppKit
import MoldBridge
import MoldWheel

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
  private let wheel = WheelController(model: WheelModel(converter: EngineConverter()))
  private lazy var watch = ConversionWatch(model: wheel.model)
  private let notifier = Notifier()
  private let quitQuestion = QuitQuestion()
  private lazy var menu = MoldMenu(wheel: wheel)
  private var menuBarItem: MenuBarItem?

  func applicationDidFinishLaunching(_ notification: Notification) {
    menuBarItem = MenuBarItem(menu: menu.menu)
    NSApp.mainMenu = MainMenu.make(target: menu)

    watch.onChange = { [weak self] activity in
      self?.menuBarItem?.show(activity)
      if activity == .idle || activity == .finishing { self?.quitQuestion.conversionFinished() }
    }
    watch.onEnd = { [weak self] in self?.conversionEnded() }
    watch.start()
    notifier.onClick = { [weak self] in self?.showResults($0) }
    notifier.start()

    NSApp.servicesProvider = self
    let isQuiet = LoginLaunch.isMarked(in: NSAppleEventManager.shared().currentAppleEvent)
      || notification.userInfo?[NSApplication.launchUserNotificationUserInfoKey] != nil
    wheel.start(isQuiet: isQuiet)
    if !isQuiet, !wheel.isVisible, !wheel.isAskingForPermission { wheel.open() }
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
    wheel.open()
    return false
  }

  func application(_ application: NSApplication, open urls: [URL]) { wheel.open(with: urls) }

  /// Finder's right-click menu: Services > Convert with Mold.
  @objc func convertFiles(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
    wheel.open(with: pasteboard.fileURLs)
  }

  // MARK: After a conversion

  private func conversionEnded() {
    let model = wheel.model
    // Someone who stopped it knows already.
    guard !wheel.isVisible, !model.wasStopped, let notice = ConversionNotice(outputs: model.outputs, failures: model.failures) else { return }
    notifier.post(notice, files: model.outputs)
  }

  private func showResults(_ files: [URL]) {
    // With nothing saved, the wheel shows what went wrong.
    if files.isEmpty { wheel.open() } else { wheel.reveal(files) }
  }

  // MARK: Quitting

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard !quitQuestion.isAsking else {
      quitQuestion.bringToFront()
      return .terminateCancel
    }
    let model = wheel.model
    guard case .converting = ConversionWatch.activity(of: model) else { return .terminateNow }
    let isLoggingOut = QuitQuestion.isLoggingOut(NSAppleEventManager.shared().currentAppleEvent)
    // Logging out waits for one answer, so only that needs an alert.
    let answer = isLoggingOut ? quitQuestion.ask(files: model.files, folder: model.folder)
      : wheel.isQuitConfirmed() ? .stop : .keepConverting
    switch answer {
    case .keepConverting: return .terminateCancel
    case .stop:
      // Stopped by the person, so there is nothing to tell them.
      watch.onEnd = {}
      // Quitting at once would leave the engine's helper running and its unfinished files behind.
      if case .converting = ConversionWatch.activity(of: model) { model.back() }
      quit(after: 0.5)
    case .finished:
      // Leaves time for the notification.
      quit(after: WheelMotion.fillDuration + WheelMotion.popPause + 0.45)
    }
    return .terminateLater
  }

  /// A timer, because it also runs while macOS waits for the answer.
  private func quit(after delay: TimeInterval) {
    notifier.isQuitting = true
    let timer = Timer(timeInterval: delay, repeats: false) { _ in
      MainActor.assumeIsolated { NSApp.reply(toApplicationShouldTerminate: true) }
    }
    RunLoop.main.add(timer, forMode: .common)
  }
}
