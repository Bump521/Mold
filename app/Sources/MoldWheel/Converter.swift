import Foundation

public struct Format: Hashable, Identifiable, Sendable {
  public var id: String
  public var title: String
  public var group: String

  public init(id: String, title: String, group: String) {
    self.id = id
    self.title = title
    self.group = group
  }
}

public enum ConvertEvent: Sendable {
  case progress(source: URL, fraction: Double)
  case finished(source: URL, outputs: [URL])
  case failed(source: URL, message: String)
}

/// A size to bring files to. Proportions are always kept.
public enum FileSize: Hashable, Sendable {
  /// At most this many bytes for each file.
  case bytes(Int)
  /// In pixels.
  case width(Int), height(Int)
  case percent(Double)
}

/// How big a file is now, and which sizes it can be brought to. See `Measure` in the engine.
public struct FileMeasure: Hashable, Sendable {
  public var bytes: Int
  public var width: Int?
  public var height: Int?
  public var canLimitBytes: Bool
  public var canScale: Bool
  /// 0 when only trying can tell.
  public var smallestBytes: Int
  public var longestSide: Int

  public init(bytes: Int, width: Int? = nil, height: Int? = nil, canLimitBytes: Bool = true, canScale: Bool = false, smallestBytes: Int = 0, longestSide: Int = 16384) {
    self.bytes = bytes
    self.width = width
    self.height = height
    self.canLimitBytes = canLimitBytes
    self.canScale = canScale
    self.smallestBytes = smallestBytes
    self.longestSide = longestSide
  }
}

/// What the wheel needs from an engine. See engine/CONTRACT.md.
public protocol Converter: Sendable {
  /// Called off the main thread.
  func formats(for files: [URL]) -> [Format]
  func convert(_ files: [URL], to format: String, into folder: URL, quality: Double, combine: Bool)
    -> AsyncStream<ConvertEvent>
  /// nil when the file can't be brought to a size. Called off the main thread.
  func measure(_ file: URL) -> FileMeasure?
  func resize(_ files: [URL], to size: FileSize, into folder: URL, quality: Double) -> AsyncStream<ConvertEvent>
}

/// A converter that only changes formats needs neither.
extension Converter {
  public func measure(_ file: URL) -> FileMeasure? { nil }
  public func resize(_ files: [URL], to size: FileSize, into folder: URL, quality: Double) -> AsyncStream<ConvertEvent> {
    AsyncStream { $0.finish() }
  }
}
