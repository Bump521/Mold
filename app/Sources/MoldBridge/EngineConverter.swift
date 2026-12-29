import Foundation
import MoldEngine
import MoldWheel

/// Bridges the wheel to the engine described in engine/CONTRACT.md.
public struct EngineConverter: Converter {
  public init() {}

  // For now each pick is run by itself, and only the first one.
  public func inspect(_ files: [URL]) -> [FileInfo] {
    let measures = Mold.measure(files)
    return zip(files, measures).map { file, measure in
      let formats = Mold.targets(for: [file]).map { Format(id: $0.id, title: $0.title, group: $0.group.rawValue) }
      return FileInfo(kind: formats.first?.group ?? "", formats: formats, measure: measure.map(Self.measure))
    }
  }

  public func convert(_ picks: [Pick], into folder: URL, quality: Double) -> AsyncStream<ConvertEvent> {
    let pick = picks[0], options = Options(quality: quality, combine: pick.combine)
    let events = if let size = pick.size {
      Mold.resize(pick.files, to: Self.size(size), into: folder, options: options)
    } else {
      Mold.convert(pick.files, to: pick.format.id, into: folder, options: options)
    }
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

  private static func measure(_ measure: Measure) -> FileMeasure {
    FileMeasure(
      bytes: measure.bytes, width: measure.width, height: measure.height, canLimitBytes: measure.canLimitBytes, canScale: measure.canScale,
      smallestBytes: measure.smallestBytes, longestSide: measure.longestSide)
  }

  private static func size(_ size: FileSize) -> Size {
    switch size {
    case .bytes(let count): .bytes(count)
    case .width(let pixels): .width(pixels)
    case .height(let pixels): .height(pixels)
    case .percent(let percent): .percent(percent)
    }
  }
}
