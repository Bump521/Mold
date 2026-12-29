import Foundation

struct Failure: Error {
  let message: String
  init(_ message: String) { self.message = message }

  static let noSpace = Failure("There isn't enough free space. Free up some space and try again.")

  /// The words for any error, also one from the system that nobody would understand.
  static func message(for error: Error, _ s: Source) -> String {
    if let failure = error as? Failure { return failure.message }
    let system = error as NSError
    let cause = system.userInfo[NSUnderlyingErrorKey] as? NSError ?? system
    if system.domain == NSCocoaErrorDomain, system.code == NSFileWriteOutOfSpaceError { return noSpace.message }
    if cause.domain == NSPOSIXErrorDomain, cause.code == Int(ENOSPC) { return noSpace.message }
    // Apple's messages about files and folders are written for people.
    if system.domain == NSCocoaErrorDomain { return system.localizedDescription }
    return "\(s.name) couldn't be converted. It may be damaged."
  }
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
  private var part = (index: 0, count: 1)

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

  /// Work on one of several files that end up in one result, so that finishing it doesn't look like finishing them all.
  func part<T>(_ index: Int, of count: Int, _ body: () throws -> T) rethrows -> T {
    part = (index, count)
    defer { part = (0, 1) }
    let result = try body()
    progress(1)
    return result
  }

  func progress(_ fraction: Double) {
    let value = (Double(part.index) + min(max(fraction, 0), 1)) / Double(part.count)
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
    guard Formats.target(target) != nil else { throw Failure("Mold can't convert to “\(target)”.") }
    for input in inputs {
      try checkReadable(input)
      guard Routes.targets(for: input).contains(target) else {
        throw Failure(target == "folder" ? "\(input.name) isn't an archive, so there is nothing to extract." : "\(input.name) can't be converted to \(Formats.target(target)!.title).")
      }
    }
    return try deliver(into: folder) {
      let made = try Routes.convert(inputs, to: target, job: self)
      try check()
      guard !made.isEmpty else { throw Failure("\(inputs[0].name) has nothing in it to convert.") }
      return made
    }
  }

  func checkReadable(_ input: Source) throws {
    let fm = FileManager.default
    guard fm.isReadableFile(atPath: input.url.path) else {
      throw Failure(fm.fileExists(atPath: input.url.path)
        ? "Mold isn't allowed to open \(input.name). Check its permissions in Finder."
        : "\(input.name) can't be found. It may have been moved or deleted.")
    }
  }

  /// Runs `make` with a staging folder, then puts what it made in `folder`.
  func deliver(into folder: URL, _ make: () throws -> [Output]) throws -> [URL] {
    let fm = FileManager.default
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    // Same volume as the destination, so the final move is instant.
    staging = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true)
    defer { try? fm.removeItem(at: staging) }

    let made = try make()
    try check()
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
        if try Self.moveUnlessTaken(output.file, to) { return to }
        continue
      }
      if errno == ENOSPC { throw Failure.noSpace }
      throw Failure("Mold can't save to \(folder.lastPathComponent). Choose another folder.")
    }
    throw Failure("\(folder.lastPathComponent) has too many files with this name. Choose another folder.")
  }

  private static let placing = NSLock()

  /// For disks that can't refuse a taken name by themselves. One at a time, or two files that finish
  /// together could both find the same name free.
  static func moveUnlessTaken(_ file: URL, _ to: URL) throws -> Bool {
    try placing.withLock {
      if FileManager.default.fileExists(atPath: to.path) { return false }
      try FileManager.default.moveItem(at: file, to: to)
      return true
    }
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
    // Only looking at a file needs no staging folder, so there is nowhere to keep a log.
    let looking = staging.path == "/"
    if !looking { FileManager.default.createFile(atPath: errors.path, contents: nil) }
    let errorHandle = looking ? FileHandle.nullDevice : try FileHandle(forWritingTo: errors)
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
