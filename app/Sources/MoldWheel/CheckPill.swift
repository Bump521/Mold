import SwiftUI

/// The checkbox under the filename when there are several files: "Apply to All".
struct CheckPill {
  /// `offset` is measured from the centre of the hole, y down.
  static func contains(_ offset: CGPoint, isAbove: Bool) -> Bool { false }
}
