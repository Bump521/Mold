import Foundation

/// The files selected in Finder. macOS asks the person once before allowing this.
enum FinderSelection {
  static func read() async -> [URL] {
    await Task.detached(priority: .userInitiated) {
      let source = """
        tell application "Finder"
          set out to ""
          repeat with f in (get selection)
            set out to out & (URL of f) & linefeed
          end repeat
          return out
        end tell
        """
      var error: NSDictionary?
      let text = NSAppleScript(source: source)?.executeAndReturnError(&error).stringValue ?? ""
      return text.split(separator: "\n").compactMap { URL(string: String($0)) }.filter(\.isFileURL)
    }.value
  }
}
