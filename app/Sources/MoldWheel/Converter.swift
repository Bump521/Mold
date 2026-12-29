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

/// What a file is, and what it can become.
public struct FileInfo: Hashable, Sendable {
  /// "image", "audio" and so on as in `Format.group`, "folder" for a folder, "" for a file nobody knows.
  public var kind: String
  /// The formats of the file's own kind come first.
  public var formats: [Format]
  /// Its pages can go into one PDF with those of other files. A PDF can do that too.
  public var canCombine: Bool
  /// nil when the file can't be brought to a size.
  public var measure: FileMeasure?

  public init(kind: String, formats: [Format], canCombine: Bool? = nil, measure: FileMeasure? = nil) {
    self.kind = kind
    self.formats = formats
    self.canCombine = canCombine ?? formats.contains { $0.id == "pdf" }
    self.measure = measure
  }
}

/// Files that become the same format, or the same size, together.
public struct Pick: Hashable, Sendable {
  public var files: [URL]
  public var format: Format
  /// All of them go into one PDF, in this order.
  public var combine: Bool
  /// The files are brought to this size and keep their own format. `format` only has a title then.
  public var size: FileSize?

  public init(files: [URL], format: Format, combine: Bool = false) {
    self.files = files
    self.format = format
    self.combine = combine
  }

  /// `title` says the size, such as "under 25 MB".
  public init(files: [URL], size: FileSize, title: String) {
    self.init(files: files, format: Format(id: "size", title: title, group: ""))
    self.size = size
  }
}

/// What the wheel needs from an engine. See engine/CONTRACT.md.
public protocol Converter: Sendable {
  /// One answer for each file, in the same order. Called off the main thread.
  func inspect(_ files: [URL]) -> [FileInfo]
  /// All picks are one piece of work. An archive or one PDF reports once, with one of its files as the source.
  func convert(_ picks: [Pick], into folder: URL, quality: Double) -> AsyncStream<ConvertEvent>
}
