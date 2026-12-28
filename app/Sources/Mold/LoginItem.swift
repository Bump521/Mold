import MoldWheel
import ServiceManagement

/// Whether macOS opens Mold at login. It can also be changed in System Settings, so ask each time.
/// Asking takes over a millisecond; do it away from the main thread.
enum LoginItem {
  static var state: WheelSettings.Login {
    switch SMAppService.mainApp.status {
    case .enabled: .on
    case .requiresApproval: .needsApproval
    default: .off
    }
  }

  static func set(_ isOn: Bool) throws {
    if isOn { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
  }

  static func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }
}
