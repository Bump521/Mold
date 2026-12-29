import Foundation

/// A size to bring files to. Width and height always keep their proportion.
public enum Size: Codable, Hashable, Sendable {
  /// The finished file has at most this many bytes. 1 MB is 1,000,000, as Finder counts.
  case bytes(Int)
  /// In pixels, as the file is seen, so after a photo's rotation.
  case width(Int), height(Int)
  /// Of the width and the height. 50 makes a quarter of the area.
  case percent(Double)
}

/// How big a file is now, and what can be done about it.
public struct Measure: Codable, Hashable, Sendable {
  public var bytes: Int
  /// In pixels, as the file is seen. nil for files without pixels, such as audio and PDF.
  public var width: Int?
  public var height: Int?
  /// `Size.bytes` works for this file.
  public var canLimitBytes: Bool
  /// `Size.width`, `.height` and `.percent` work for this file.
  public var canScale: Bool
  /// About the fewest bytes this file can become. 0 when only trying can tell.
  public var smallestBytes: Int
  /// The longest side, in pixels, that this kind of file can be enlarged to.
  public var longestSide: Int

  public init(bytes: Int, width: Int? = nil, height: Int? = nil, canLimitBytes: Bool, canScale: Bool, smallestBytes: Int = 0, longestSide: Int = 0) {
    self.bytes = bytes
    self.width = width
    self.height = height
    self.canLimitBytes = canLimitBytes
    self.canScale = canScale
    self.smallestBytes = smallestBytes
    self.longestSide = longestSide
  }
}

extension Mold {
  /// nil when this file can't be brought to a size. Fast, but may do disk work: call it off the main thread.
  public static func measure(_ file: URL) -> Measure? { nil }

  /// Saves a copy of each file in its own format, brought to `size`. Same events and guarantees as `convert`.
  public static func resize(_ files: [URL], to size: Size, into folder: URL, options: Options = Options()) -> AsyncStream<Event> {
    AsyncStream { $0.finish() }
  }
}
