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
  /// With target "pdf": every input into one PDF, in the order given.
  public var combine: Bool

  public init(quality: Double = 0.85, combine: Bool = false) {
    self.quality = quality.isFinite ? min(max(quality, 0), 1) : 0.85
    self.combine = combine
  }
}

/// What one file is, and what it can become.
public struct FileInfo: Hashable, Sendable {
  /// nil for a folder, and for a file the engine doesn't know.
  public let group: Group?
  public let isFolder: Bool
  /// The formats of the file's own kind come first.
  public let targets: [Target]
  /// It can go into one PDF with other files.
  public let canCombine: Bool
  /// nil when the file can't be brought to a size.
  public let measure: Measure?
}

/// Files that become the same format together.
public struct Request: Hashable, Sendable {
  public var files: [URL]
  public var target: String
  /// With target "pdf": merge these files into one PDF.
  public var combine: Bool
  /// Each file is brought to this size in its own format, and `target` is ignored.
  public var size: Size?

  public init(files: [URL], target: String, combine: Bool = false) {
    self.files = files
    self.target = target
    self.combine = combine
  }

  public init(files: [URL], size: Size) {
    self.init(files: files, target: "")
    self.size = size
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
  /// One answer for each file, in the same order.
  public static func inspect(_ files: [URL]) -> [FileInfo] {
    files.concurrentMap { file in
      let source = Source(file)
      let targets = Routes.targets(for: source)
      return FileInfo(
        group: source.group, isFolder: source.isFolder, targets: targets.compactMap(Formats.target),
        canCombine: Routes.canCombine(source, targets), measure: measure(source))
    }
  }

  /// Formats that every given file can become.
  public static func targets(for files: [URL]) -> [Target] {
    let each = files.concurrentMap { Routes.targets(for: Source($0)) }
    return each.dropFirst().reduce(each.first ?? []) { shared, next in shared.filter(Set(next).contains) }.compactMap(Formats.target)
  }

  /// One request, for when everything becomes the same format.
  public static func convert(
    _ files: [URL], to target: String, into folder: URL, options: Options = Options()
  ) -> AsyncStream<Event> {
    convert([Request(files: files, target: target, combine: options.combine)], into: folder, quality: options.quality)
  }

  /// Whether the files can become one PDF: two or more, each a PDF or able to become one.
  public static func canCombine(_ files: [URL]) -> Bool {
    files.count > 1 && files.concurrentMap { Routes.canCombine(Source($0)) }.allSatisfy(\.self)
  }

  /// Starts at once. Stop iterating (or cancel the task) to cancel the work.
  public static func convert(
    _ requests: [Request], into folder: URL, quality: Double = Options().quality
  ) -> AsyncStream<Event> {
    let (stream, continuation) = AsyncStream<Event>.makeStream()
    let work = Task.detached(priority: .userInitiated) {
      await run(requests, folder.standardizedFileURL, quality) {
        if case .terminated = continuation.yield($0) { false } else { true }
      }
      continuation.finish()
    }
    continuation.onTermination = { if case .cancelled = $0 { work.cancel() } }
    return stream
  }

  /// What gives one result: a file by itself, or all the files of one archive or merged PDF.
  private struct Piece {
    /// Exactly as the caller gave them, for events. The first one stands for the piece.
    let files: [URL]
    let inputs: [Source]
    let target: String
    let size: Size?
    let options: Options
  }

  private static func pieces(of request: Request, _ quality: Double) -> [Piece] {
    let options = Options(quality: quality, combine: request.combine)
    let files = request.files.concurrentMap { (url: $0, source: Source($0.standardizedFileURL)) }
    func piece(_ files: [(url: URL, source: Source)]) -> Piece {
      Piece(files: files.map(\.url), inputs: files.map(\.source), target: request.target, size: request.size, options: options)
    }
    if request.size != nil { return files.map { piece([$0]) } }
    if Formats.archiveOutputs.contains(request.target), request.target != "folder" {
      let loose = files.filter { !$0.source.isArchive }
      return (loose.isEmpty ? [] : [piece(loose)]) + files.filter(\.source.isArchive).map { piece([$0]) }
    }
    if request.target == "pdf", request.combine, files.count > 1 { return [piece(files)] }
    return files.map { piece([$0]) }
  }

  private static func run(
    _ requests: [Request], _ folder: URL, _ quality: Double, emit: @escaping @Sendable (Event) -> Bool
  ) async {
    // One queue for all requests, so many formats don't mean more work at the same time.
    let pieces = requests.flatMap { Self.pieces(of: $0, quality) }
    let heavy = pieces.contains { $0.inputs.contains { $0.group == .video } }
    // Bringing a file to a size holds all its pixels, some of them more than once.
    let width = heavy ? 2 : pieces.contains { $0.size != nil } ? 4 : max(2, ProcessInfo.processInfo.activeProcessorCount)
    var succeeded = 0, failed = 0, next = 0
    await withTaskGroup(of: Bool.self) { group in
      func launch() {
        guard next < pieces.count, !Task.isCancelled else { return }
        let piece = pieces[next]
        next += 1
        group.addTask { await runJob(piece, folder, emit) }
      }
      for _ in 0..<width { launch() }
      while let ok = await group.next() {
        if ok { succeeded += 1 } else { failed += 1 }
        launch()
      }
    }
    if !Task.isCancelled { _ = emit(.done(succeeded: succeeded, failed: failed)) }
  }

  private static func runJob(
    _ piece: Piece, _ folder: URL, _ emit: @escaping @Sendable (Event) -> Bool
  ) async -> Bool {
    let lead = piece.files[0]
    let job = Job(options: piece.options) { _ = emit(.progress(source: lead, fraction: $0)) }
    return await withTaskCancellationHandler {
      await withCheckedContinuation { reply in
        // Conversions block, so they stay off Swift's cooperative threads.
        DispatchQueue.global(qos: .userInitiated).async {
          autoreleasepool {
            _ = emit(.started(source: lead))
            do {
              let outputs = try piece.size.map { try job.resize(piece.inputs[0], to: $0, into: folder) }
                ?? job.perform(piece.inputs, to: piece.target, into: folder)
              // Stopped while the files were being put in place: nobody will hear of them, so they must not stay.
              if !emit(.finished(source: lead, outputs: outputs)) {
                for output in outputs { try? FileManager.default.removeItem(at: output) }
              }
              reply.resume(returning: true)
            } catch {
              if !job.isCancelled {
                // For one PDF the file to blame is known. The first one stands for the whole job otherwise.
                let at = piece.inputs.count > 1 ? piece.inputs.firstIndex { $0.url == job.blamed?.url } ?? 0 : 0
                let message = Failure.message(for: error, piece.inputs[at])
                // A full disk is no file's fault.
                _ = emit(.failed(source: message == Failure.noSpace.message ? lead : piece.files[at], message: message))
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

extension Array {
  /// `map`, with the elements side by side. Reading thousands of files one after another takes too long.
  func concurrentMap<T>(_ transform: (Element) -> T) -> [T] {
    [T](unsafeUninitializedCapacity: count) { buffer, filled in
      let start = buffer.baseAddress
      DispatchQueue.concurrentPerform(iterations: count) { (start! + $0).initialize(to: transform(self[$0])) }
      filled = count
    }
  }
}
