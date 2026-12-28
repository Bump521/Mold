import AppKit
import MoldWheel
import UserNotifications

/// The words of the notification for a finished conversion.
struct ConversionNotice: Equatable {
  var title: String
  var body = ""

  /// nil when there is nothing to tell.
  init?(outputs: [URL], failures: [Failure]) {
    let failed = failures.count == 1
      ? "\(failures[0].file.lastPathComponent) couldn't be converted" : "\(failures.count) files couldn't be converted"
    if let first = outputs.first {
      // Where they really went: the folder may have been changed since.
      let folder = FileManager.default.displayName(atPath: first.deletingLastPathComponent().path)
      title = "\(outputs.count == 1 ? first.lastPathComponent : "\(outputs.count) files") saved to \(folder)"
      if !failures.isEmpty { body = failed + "." }
    } else if let first = failures.first {
      title = failed
      if failures.allSatisfy({ $0.message == first.message }) { body = first.message }
    } else {
      return nil
    }
  }
}

/// Tells the person how a conversion ended when the wheel is closed.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
  /// The person clicked the notification. These files are still where they were saved.
  var onClick: ([URL]) -> Void = { _ in }
  /// Nothing may ask for permission while Mold is quitting.
  var isQuitting = false
  /// nil when Mold runs without its app bundle, where asking for the center would crash.
  private let center: UNUserNotificationCenter? =
    Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app" ? .current() : nil

  /// Has to happen before the app has finished launching, or a click that opens Mold is lost.
  func start() { center?.delegate = self }

  func post(_ notice: ConversionNotice, files: [URL]) {
    guard let center else { return }
    Task {
      if isQuitting {
        guard await center.notificationSettings().authorizationStatus == .authorized else { return }
      } else {
        // macOS asks the person only the first time.
        guard (try? await center.requestAuthorization(options: [.alert])) == true else { return }
      }
      let content = UNMutableNotificationContent()
      content.title = notice.title
      content.body = notice.body
      content.userInfo = ["files": files.map(\.path)]
      // One name for all of them, so a new one takes the place of the last.
      try? await center.add(UNNotificationRequest(identifier: "conversion", content: content, trigger: nil))
    }
  }

  /// Also show it when one of Mold's own windows is in front.
  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
    -> UNNotificationPresentationOptions
  { [.banner, .list] }

  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
    guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
    let paths = response.notification.request.content.userInfo["files"] as? [String] ?? []
    let files = paths.filter(FileManager.default.fileExists(atPath:)).map { URL(filePath: $0) }
    await MainActor.run { onClick(files) }
  }
}
