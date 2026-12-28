import AppKit

/// Tells an app that macOS opened at login from one a person opened.
enum LoginLaunch {
  /// `event` is the one being handled in `applicationDidFinishLaunching`. macOS marks it when the
  /// app is a login item. Without the mark, a person opened the app.
  static func isMarked(in event: NSAppleEventDescriptor?) -> Bool {
    guard let event, event.eventClass == kCoreEventClass, event.eventID == kAEOpenApplication else { return false }
    // It comes as the value of the event's data. The header also describes it as a parameter of its own.
    let data = event.paramDescriptor(forKeyword: keyAEPropData)
    return data?.enumCodeValue == keyAELaunchedAsLogInItem || data?.typeCodeValue == keyAELaunchedAsLogInItem
      || event.paramDescriptor(forKeyword: keyAELaunchedAsLogInItem) != nil
  }
}
