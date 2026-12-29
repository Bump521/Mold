import Foundation
import MoldEngine
import MoldWheel

/// Bridges the wheel to the engine described in engine/CONTRACT.md.
public struct EngineConverter: Converter {
  public init() {}

  // For now each pick is run by itself, and only the first one.
  public func inspect(_ files: [URL]) -> [FileInfo] {
    files.map { file in
      let formats = Mold.targets(for: [file]).map { Format(id: $0.id, title: $0.title, group: $0.group.rawValue) }
      return FileInfo(kind: formats.first?.group ?? "", formats: formats)
    }
  }

  public func convert(_ picks: [Pick], into folder: URL, quality: Double) -> AsyncStream<ConvertEvent> {
    let events = Mold.convert(
      picks[0].files, to: picks[0].format.id, into: folder, options: Options(quality: quality, combine: picks[0].combine))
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
