import Foundation

public enum Group: String, Codable, CaseIterable, Sendable {
  case image, document, data, audio, video, archive, font, model, subtitle
}

public struct Target: Codable, Hashable, Identifiable, Sendable {
  public let id: String
  public let title: String
  public let group: Group
}

public struct Options: Codable, Sendable {
  /// 0...1. Used by lossy images, audio and video.
  public var quality: Double
  /// With target "pdf": merge every input into one PDF.
  public var combine: Bool

  public init(quality: Double = 0.85, combine: Bool = false) {
    self.quality = quality.isFinite ? min(max(quality, 0), 1) : 0.85
    self.combine = combine
  }
}

public enum Event: Sendable {
  case started(source: URL)
  case progress(source: URL, fraction: Double)
  case finished(source: URL, outputs: [URL])
  case failed(source: URL, message: String)
  case done(succeeded: Int, failed: Int)
}

public enum Mold {
  /// Formats that every given file can become.
  public static func targets(for files: [URL]) -> [Target] {
    guard let first = files.first else { return [] }
    var ids = Routes.targets(for: Source(first))
    for file in files.dropFirst() where !ids.isEmpty {
      let other = Set(Routes.targets(for: Source(file)))
      ids.removeAll { !other.contains($0) }
    }
    return ids.compactMap { Formats.target($0) }
  }

  /// Starts at once. Stop iterating (or cancel the task) to cancel the work.
  public static func convert(
    _ files: [URL], to target: String, into folder: URL, options: Options = Options()
  ) -> AsyncStream<Event> {
    let (stream, continuation) = AsyncStream<Event>.makeStream()
    let work = Task.detached(priority: .userInitiated) {
      await run(files.map(\.standardizedFileURL), target, folder.standardizedFileURL, options) {
        continuation.yield($0)
      }
      continuation.finish()
    }
    continuation.onTermination = { if case .cancelled = $0 { work.cancel() } }
    return stream
  }

  private static func run(
    _ files: [URL], _ target: String, _ folder: URL, _ options: Options,
    emit: @escaping @Sendable (Event) -> Void
  ) async {
    let sources = files.map(Source.init)
    // Loose files going into an archive, or a merged PDF, are one job.
    var jobs: [[Source]] = []
    if Formats.archiveOutputs.contains(target), target != "folder" {
      let loose = sources.filter { !$0.isArchive }
      if !loose.isEmpty { jobs.append(loose) }
      jobs += sources.filter(\.isArchive).map { [$0] }
    } else if target == "pdf", options.combine, sources.count > 1 {
      jobs = [sources]
    } else {
      jobs = sources.map { [$0] }
    }

    let heavy = sources.contains { $0.group == .video }
    let width = heavy ? 2 : max(2, ProcessInfo.processInfo.activeProcessorCount)
    var succeeded = 0, failed = 0, next = 0
    await withTaskGroup(of: Bool.self) { group in
      func launch() {
        guard next < jobs.count, !Task.isCancelled else { return }
        let inputs = jobs[next]
        next += 1
        group.addTask { await runJob(inputs, target, folder, options, emit) }
      }
      for _ in 0..<width { launch() }
      while let ok = await group.next() {
        if ok { succeeded += 1 } else { failed += 1 }
        launch()
      }
    }
    if !Task.isCancelled { emit(.done(succeeded: succeeded, failed: failed)) }
  }

  private static func runJob(
    _ inputs: [Source], _ target: String, _ folder: URL, _ options: Options,
    _ emit: @escaping @Sendable (Event) -> Void
  ) async -> Bool {
    let lead = inputs[0].url
    let job = Job(options: options) { emit(.progress(source: lead, fraction: $0)) }
    return await withTaskCancellationHandler {
      await withCheckedContinuation { reply in
        // Conversions block, so they stay off Swift's cooperative threads.
        DispatchQueue.global(qos: .userInitiated).async {
          autoreleasepool {
            emit(.started(source: lead))
            do {
              let outputs = try job.perform(inputs, to: target, into: folder)
              emit(.finished(source: lead, outputs: outputs))
              reply.resume(returning: true)
            } catch {
              if !job.isCancelled {
                let text = (error as? Failure)?.message ?? error.localizedDescription
                emit(.failed(source: lead, message: text))
              }
              reply.resume(returning: false)
            }
          }
        }
      }
    } onCancel: {
      job.cancel()
    }
  }
}
