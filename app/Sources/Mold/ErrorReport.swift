import AppKit
import MoldWheel

/// Lists the files that failed and why.
@MainActor
enum ErrorReport {
  static func show(_ failures: [Failure]) {}
}
