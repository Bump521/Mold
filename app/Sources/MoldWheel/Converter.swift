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

/// What a file is, and what it can become.
public struct FileInfo: Hashable, Sendable {
  /// "image", "audio" and so on as in `Format.group`, "folder" for a folder, "" for a file nobody knows.
  public var kind: String
  /// The formats of the file's own kind come first.
  public var formats: [Format]

  public init(kind: String, formats: [Format]) {
    self.kind = kind
    self.formats = formats
  }
}

/// Files that become the same format together.
public struct Pick: Hashable, Sendable {
  public var files: [URL]
  public var format: Format
  /// All of them go into one PDF.
  public var combine: Bool

  public init(files: [URL], format: Format, combine: Bool = false) {
    self.files = files
    self.format = format
    self.combine = combine
  }
}

/// What the wheel needs from an engine. See engine/CONTRACT.md.
public protocol Converter: Sendable {
  /// One answer for each file, in the same order. Called off the main thread.
  func inspect(_ files: [URL]) -> [FileInfo]
  /// All picks are one piece of work. An archive or one PDF reports with the first of its files as the source.
  func convert(_ picks: [Pick], into folder: URL, quality: Double) -> AsyncStream<ConvertEvent>
}
