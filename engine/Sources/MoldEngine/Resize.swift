import Foundation

/// A size to bring files to. Width and height always keep their proportion.
public enum Size: Codable, Hashable, Sendable {
  /// The finished file has at most this many bytes. 1 MB is 1,000,000, as Finder counts.
  case bytes(Int)
  /// In pixels, as the file is seen, so after a photo's rotation.
  case width(Int), height(Int)
  /// Of the width and the height. 50 makes a quarter of the area.
  case percent(Double)
}

/// How big a file is now, and what can be done about it.
public struct Measure: Codable, Hashable, Sendable {
  public var bytes: Int
  /// In pixels, as the file is seen. nil for files without pixels, such as audio and PDF.
  public var width: Int?
  public var height: Int?
  /// `Size.bytes` works for this file.
  public var canLimitBytes: Bool
  /// `Size.width`, `.height` and `.percent` work for this file.
  public var canScale: Bool
  /// About the fewest bytes this file can become. 0 when only trying can tell.
  public var smallestBytes: Int
  /// The longest side, in pixels, that this kind of file can be enlarged to.
  public var longestSide: Int

  public init(bytes: Int, width: Int? = nil, height: Int? = nil, canLimitBytes: Bool, canScale: Bool, smallestBytes: Int = 0, longestSide: Int = 0) {
    self.bytes = bytes
    self.width = width
    self.height = height
    self.canLimitBytes = canLimitBytes
    self.canScale = canScale
    self.smallestBytes = smallestBytes
    self.longestSide = longestSide
  }
}

extension Mold {
  /// nil when this file can't be brought to a size. Fast, but may do disk work: call it off the main thread.
  public static func measure(_ file: URL) -> Measure? {
    let s = Source(file.standardizedFileURL)
    guard !s.isFolder, let bytes = s.bytes, bytes > 0 else { return nil }
    if s.format == "pdf" { return PDFSize.measure(s, bytes) }
    switch s.group {
    case .image: return try? Picture(s).measure(bytes)
    case .audio, .video: return MediaSize.measure(s, bytes)
    default: return nil
    }
  }

  /// The same for many files, several at a time, because each video takes a moment to look at.
  public static func measure(_ files: [URL]) -> [Measure?] {
    var found = [Measure?](repeating: nil, count: files.count)
    found.withUnsafeMutableBufferPointer { found in
      nonisolated(unsafe) let found = found
      DispatchQueue.concurrentPerform(iterations: files.count) { found[$0] = measure(files[$0]) }
    }
    return found
  }

  /// Saves a copy of each file in its own format, brought to `size`. Same events and guarantees as `convert`.
  public static func resize(_ files: [URL], to size: Size, into folder: URL, options: Options = Options()) -> AsyncStream<Event> {
    let (stream, continuation) = AsyncStream<Event>.makeStream()
    let work = Task.detached(priority: .userInitiated) {
      await run(files.map(\.standardizedFileURL), "", folder.standardizedFileURL, options, size: size) {
        if case .terminated = continuation.yield($0) { false } else { true }
      }
      continuation.finish()
    }
    continuation.onTermination = { if case .cancelled = $0 { work.cancel() } }
    return stream
  }
}

extension Source {
  var bytes: Int? { (try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path))?[.size] as? Int }

  /// The extension to save a copy with: the file's own, such as JPG or jpeg, unless it doesn't say what the file is.
  var ownExtension: String {
    let own = url.pathExtension, plain = own.lowercased()
    // These name a bare stream, or another container than the one Mold writes.
    return (Formats.aliases[plain] ?? plain) == format && !["j2k", "m2v"].contains(plain) ? own : Formats.ext(format)
  }
}

extension Size {
  /// What a file brought to this size gets behind its name.
  var suffix: String {
    switch self {
    case .bytes(let n): "under " + Size.words(n)
    case .width(let n): "\(n)px wide"
    case .height(let n): "\(n)px tall"
    case .percent(let p): Size.trimmed(p, 2) + "%"
    }
  }

  /// "1.5 MB", in the units Finder uses.
  static func words(_ bytes: Int) -> String {
    let (unit, name) = unit(bytes)
    return unit == 1 ? "\(bytes) bytes" : trimmed(Double(bytes) / unit, 2) + " " + name
  }

  /// Rounded up, so that asking for this size works.
  static func atLeast(_ bytes: Int) -> String {
    let (unit, _) = unit(bytes), value = Double(bytes) / unit, step = unit == 1 || value >= 100 ? 1.0 : value >= 10 ? 10 : 100
    return words(Int(((value * step).rounded(.up) / step * unit).rounded()))
  }

  static func pixels(_ n: Int) -> String { n.formatted(.number.locale(Locale(identifier: "en_US"))) }

  private static func unit(_ bytes: Int) -> (Double, String) {
    bytes >= 1_000_000_000 ? (1e9, "GB") : bytes >= 1_000_000 ? (1e6, "MB") : bytes >= 1000 ? (1e3, "KB") : (1, "bytes")
  }
  private static func trimmed(_ value: Double, _ places: Int) -> String {
    var text = String(format: "%.\(places)f", value)
    while text.hasSuffix("0") { text.removeLast() }
    if text.hasSuffix(".") { text.removeLast() }
    return text
  }

  /// The width and height that keep the proportion of `w` by `h`.
  func fitted(_ w: Int, _ h: Int, longest: Int, _ s: Source) throws -> (width: Int, height: Int) {
    let scale: Double
    switch self {
    case .bytes: return (w, h)
    case .width(let n):
      guard n > 0 else { throw Failure("The width has to be at least 1 pixel. Choose a larger one.") }
      scale = Double(n) / Double(w)
    case .height(let n):
      guard n > 0 else { throw Failure("The height has to be at least 1 pixel. Choose a larger one.") }
      scale = Double(n) / Double(h)
    case .percent(let p):
      guard p.isFinite, p > 0 else { throw Failure("The percentage has to be above 0. Choose a larger one.") }
      scale = p / 100
    }
    let long = (Double(max(w, h)) * scale).rounded()
    guard long <= Double(max(longest, max(w, h))) else {
      throw Failure("\(s.name) can be at most \(Size.pixels(longest)) pixels on its longest side. Choose a smaller size.")
    }
    return (max(1, Int((Double(w) * scale).rounded())), max(1, Int((Double(h) * scale).rounded())))
  }
}

extension Failure {
  static func tooSmall(_ s: Source, _ limit: Int, smallest: Int, about: Bool = false) -> Failure {
    Failure("\(s.name) can't get under \(Size.words(limit)). The smallest it can be is \(about ? "about " : "")\(Size.atLeast(smallest)).")
  }
}

extension Job {
  func resize(_ s: Source, to size: Size, into folder: URL) throws -> [URL] {
    try checkReadable(s)
    if case .bytes(let n) = size, n <= 0 { throw Failure("The file size has to be above 0. Choose a larger one.") }
    return try deliver(into: folder) {
      // Already small enough: the copy is the file itself, untouched.
      var file: URL?
      if case .bytes(let limit) = size, !s.isFolder, let bytes = s.bytes, bytes <= limit, Mold.measure(s.url)?.canLimitBytes == true { file = nil }
      else if s.format == "pdf" { file = try PDFSize.resize(s, size, self) }
      else if s.group == .image { file = try Picture(s).resize(size, self) }
      else if s.group == .audio || s.group == .video { file = try MediaSize.resize(s, size, self) }
      else { throw Failure("Mold can't change the size of \(s.name). Choose an image, a video, audio or a PDF.") }
      try check()
      if case .bytes(let limit) = size, let file, let made = Source(file).bytes, made > limit { throw Failure.tooSmall(s, limit, smallest: made) }
      return [Output(file: try file ?? copy(s), stem: "\(s.stem) \(size.suffix)", ext: s.ownExtension)]
    }
  }

  private func copy(_ s: Source) throws -> URL {
    let out = temp(s.ownExtension)
    try FileManager.default.copyItem(at: s.url.resolvingSymlinksInPath(), to: out)
    // A locked file makes a locked copy, which could not be moved into place.
    chflags(out.path, 0)
    return out
  }

  /// Looks for the largest `x` that keeps a file within `limit`, in few tries.
  /// `slope` is how much the logarithm of the size grows with `x`; the tries correct it.
  func largest<T>(
    _ range: ClosedRange<Double>, within limit: Int, start: Double, slope: Double, tries: Int, _ make: (Double) throws -> (T, Int)
  ) throws -> (best: (x: Double, made: T, size: Int)?, sizes: [Double: Int]) {
    var best: (x: Double, made: T, size: Int)?, sizes: [Double: Int] = [:]
    var below: (x: Double, log: Double)?, above: (x: Double, log: Double)?
    var x = min(max(start, range.lowerBound), range.upperBound)
    let goal = log(Double(limit) * 0.95)
    var sides: [Bool] = []
    for n in 1...tries {
      try check()
      let (made, size) = try autoreleasepool { try make(x) }
      sizes[x] = size
      sides.append(size <= limit)
      let point = (x: x, log: log(Double(max(size, 1))))
      if size <= limit {
        if size > best?.size ?? -1 { best = (x, made, size) }
        below = point
        if Double(size) >= Double(limit) * 0.9 || x >= range.upperBound { break }
      } else {
        above = point
        if x <= range.lowerBound { break }
      }
      if let below, let above {
        guard above.x - below.x > 0.004 else { break }
        // Between the two by their sizes, or halfway when that keeps landing on the same side.
        let part = above.log > below.log && sides.suffix(2) != [size <= limit, size <= limit] ? (goal - below.log) / (above.log - below.log) : 0.5
        x = below.x + (above.x - below.x) * min(max(part, 0.1), 0.9)
      } else {
        x = min(max(x + (goal - point.log) / slope, range.lowerBound), range.upperBound)
        if sizes[x] != nil { break }
        // The last try has to tell whether anything fits at all.
        if n == tries - 1, best == nil { x = range.lowerBound }
      }
    }
    return (best, sizes)
  }
}
