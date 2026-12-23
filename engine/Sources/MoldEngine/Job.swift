import Foundation

struct Failure: Error {
  let message: String
  init(_ message: String) { self.message = message }
}

/// A finished file waiting in the staging folder.
struct Output {
  var file: URL
  var stem: String
  var ext: String  // "" for folders
}

/// One conversion: owns its staging folder, child process and cancellation.
final class Job: @unchecked Sendable {
  let options: Options
  private let onProgress: (Double) -> Void
  private let lock = NSLock()
  private var cancelled = false
  private var child: Process?
  private var onCancel: (() -> Void)?
  private(set) var staging = URL(fileURLWithPath: "/")
  private var counter = 0
  private var lastProgress = 0.0

  init(options: Options, onProgress: @escaping (Double) -> Void) {
    self.options = options
    self.onProgress = onProgress
  }

  var isCancelled: Bool { lock.withLock { cancelled } }

  func cancel() {
    let (process, hook) = lock.withLock { () -> (Process?, (() -> Void)?) in
      cancelled = true
      return (child, onCancel)
    }
    if let process, process.isRunning { process.terminate() }
    hook?()
  }

  func check() throws { if isCancelled { throw CancellationError() } }

  func whileCancellable<T>(_ hook: @escaping () -> Void, _ body: () throws -> T) throws -> T {
    lock.withLock { onCancel = hook }
    defer { lock.withLock { onCancel = nil } }
    try check()
    return try body()
  }

  func progress(_ fraction: Double) {
    let value = min(max(fraction, 0), 1)
    if value - lastProgress >= 0.01 {
      lastProgress = value
      onProgress(value)
    }
  }

  /// A new, unused path in the staging folder.
  func temp(_ ext: String = "") -> URL {
    counter += 1
    return staging.appendingPathComponent(ext.isEmpty ? "t\(counter)" : "t\(counter).\(ext)")
  }

  func tempFolder() throws -> URL {
    let url = temp()
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    return url
  }

  // MARK: Running a conversion

  func perform(_ inputs: [Source], to target: String, into folder: URL) throws -> [URL] {
    let fm = FileManager.default
    guard Formats.target(target) != nil else { throw Failure("Mold doesn't know the format “\(target)”.") }
    for input in inputs {
      guard fm.isReadableFile(atPath: input.url.path) else {
        throw Failure("Can't open \(input.url.lastPathComponent).")
      }
      guard Routes.targets(for: input).contains(target) else {
        throw Failure("\(input.url.lastPathComponent) can't be converted to \(Formats.target(target)!.title).")
      }
    }
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    // Same volume as the destination, so the final move is instant.
    staging = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true)
    defer { try? fm.removeItem(at: staging) }

    let made = try Routes.convert(inputs, to: target, job: self)
    try check()
    guard !made.isEmpty else { throw Failure("The conversion produced nothing.") }
    var placed: [URL] = []
    do {
      for output in made { placed.append(try place(output, in: folder)) }
    } catch {
      placed.forEach { try? fm.removeItem(at: $0) }
      throw error
    }
    return placed
  }

  private func place(_ output: Output, in folder: URL) throws -> URL {
    let suffix = output.ext.isEmpty ? "" : "." + output.ext
    let stem = output.stem.replacingOccurrences(of: "/", with: "-")
    for n in 1...9999 {
      let to = folder.appendingPathComponent((n == 1 ? stem : "\(stem) \(n)") + suffix)
      // Fails, rather than overwrites, when the name is taken.
      if renamex_np(output.file.path, to.path, UInt32(RENAME_EXCL)) == 0 { return to }
      if errno == EEXIST { continue }
      if errno == ENOTSUP || errno == EINVAL || errno == EXDEV {
        if FileManager.default.fileExists(atPath: to.path) { continue }
        try FileManager.default.moveItem(at: output.file, to: to)
        return to
      }
      throw Failure("Can't save to \(folder.lastPathComponent): \(String(cString: strerror(errno))).")
    }
    throw Failure("Too many files named \(stem) in \(folder.lastPathComponent).")
  }

  // MARK: Child processes

  struct ToolError: Error { let text: String }

  @discardableResult
  func run(_ tool: String, _ arguments: [String], onLine: ((String) -> Void)? = nil) throws -> Data {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    process.currentDirectoryURL = staging
    let out = Pipe(), errors = temp("log")
    FileManager.default.createFile(atPath: errors.path, contents: nil)
    let errorHandle = try FileHandle(forWritingTo: errors)
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = out
    process.standardError = errorHandle
    try lock.withLock {
      if cancelled { throw CancellationError() }
      try process.run()
      child = process
    }
    var data = Data()
    while true {
      let chunk = out.fileHandleForReading.availableData
      if chunk.isEmpty { break }
      data.append(chunk)
      if let onLine {
        while let end = data.firstIndex(of: 10) {
          onLine(String(decoding: data[data.startIndex..<end], as: UTF8.self))
          data.removeSubrange(data.startIndex...end)
        }
      }
    }
    process.waitUntilExit()
    lock.withLock { child = nil }
    try? errorHandle.close()
    try check()
    guard process.terminationStatus == 0 else {
      let text = (try? String(decoding: Data(contentsOf: errors), as: UTF8.self)) ?? ""
      throw ToolError(text: text)
    }
    return data
  }

  /// Runs an async call from a conversion thread.
  func wait<T>(_ body: @escaping () async throws -> T) throws -> T {
    let done = DispatchSemaphore(value: 0)
    var result: Result<T, Error>!
    let task = Task.detached {
      do { result = .success(try await body()) } catch { result = .failure(error) }
      done.signal()
    }
    return try whileCancellable({ task.cancel() }) {
      done.wait()
      try check()
      return try result.get()
    }
  }
}
