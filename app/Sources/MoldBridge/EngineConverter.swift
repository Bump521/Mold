import Foundation
import MoldEngine
import MoldWheel

/// Bridges the wheel to the engine described in engine/CONTRACT.md.
public struct EngineConverter: Converter {
  public init() {}

  public func formats(for files: [URL]) -> [Format] {
    Mold.targets(for: files).map { Format(id: $0.id, title: $0.title, group: $0.group.rawValue) }
  }

  public func canCombine(_ files: [URL]) -> Bool { Mold.canCombine(files) }

  public func convert(_ files: [URL], to format: String, into folder: URL, quality: Double, combine: Bool)
    -> AsyncStream<ConvertEvent>
  {
    var options = Options()
    options.quality = quality
    options.combine = combine
    let events = Mold.convert(files, to: format, into: folder, options: options)
    return AsyncStream { continuation in
      let task = Task {
        for await event in events {
          switch event {
          case .progress(let source, let fraction): continuation.yield(.progress(source: source, fraction: fraction))
          case .finished(let source, let outputs):
            // Stopped a moment ago, so nobody hears about these files any more: they must not stay either.
            if case .terminated = continuation.yield(.finished(source: source, outputs: outputs)) {
              for output in outputs { try? FileManager.default.removeItem(at: output) }
            }
          case .failed(let source, let message): continuation.yield(.failed(source: source, message: message))
          case .started, .done: break
          }
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }
}
