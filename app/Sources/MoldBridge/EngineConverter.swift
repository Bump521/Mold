import Foundation
import MoldEngine
import MoldWheel

/// Bridges the wheel to the engine described in engine/CONTRACT.md.
public struct EngineConverter: Converter {
  public init() {}

  public func inspect(_ files: [URL]) -> [MoldWheel.FileInfo] {
    Mold.inspect(files).map { info in
      MoldWheel.FileInfo(
        kind: info.isFolder ? "folder" : info.group?.rawValue ?? "",
        formats: info.targets.map { Format(id: $0.id, title: $0.title, group: $0.group.rawValue) })
    }
  }

  public func convert(_ picks: [Pick], into folder: URL, quality: Double) -> AsyncStream<ConvertEvent> {
    let requests = picks.map { Request(files: $0.files, target: $0.format.id, combine: $0.combine) }
    let events = Mold.convert(requests, into: folder, quality: quality)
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
