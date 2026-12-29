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

/// What the wheel needs from an engine. See engine/CONTRACT.md.
public protocol Converter: Sendable {
  /// Called off the main thread.
  func formats(for files: [URL]) -> [Format]
  /// Whether these files can become one PDF. Called off the main thread.
  func canCombine(_ files: [URL]) -> Bool
  func convert(_ files: [URL], to format: String, into folder: URL, quality: Double, combine: Bool)
    -> AsyncStream<ConvertEvent>
}

extension Converter {
  public func canCombine(_ files: [URL]) -> Bool {
    files.count > 1 && formats(for: files).contains { $0.id == "pdf" }
  }
}
