import Foundation
import PDFKit
import Quartz

/// Makes a PDF smaller. Text and drawings stay as they are, and nothing that a reader can see changes until the
/// pictures have to be saved again.
enum PDFSize {
  /// Up to here it takes a moment to find out how small a PDF can get. Larger ones are only tried when asked.
  private static let quickBytes = 5_000_000

  static func measure(_ s: Source, _ bytes: Int) -> Measure? {
    // A locked PDF is offered, like when converting, so that the message can explain it.
    guard let pdf = CGPDFDocument(s.url as CFURL), !pdf.isUnlocked || pdf.numberOfPages > 0 else { return nil }
    var least = 0
    if bytes <= quickBytes, !pdf.isEncrypted {
      let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Mold-" + UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: folder) }
      if (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil {
        let shrinker = Shrinker(s, pdf.numberOfPages, Job(options: Options(), onProgress: { _ in }), folder)
        _ = try? shrinker.pack(.bare, gentle: 0)
        _ = try? shrinker.redraw(0)
        least = shrinker.smallest
      }
    }
    return Measure(bytes: bytes, canLimitBytes: true, canScale: false, smallestBytes: least)
  }

  static func resize(_ s: Source, _ size: Size, _ job: Job) throws -> URL? {
    guard case .bytes(let limit) = size else { throw Failure("A PDF has no size in pixels. Choose a file size for \(s.name) instead.") }
    guard let pdf = CGPDFDocument(s.url as CFURL) else { throw Failure("\(s.name) is damaged or isn't a PDF.") }
    if pdf.isEncrypted { throw Failure("\(s.name) is protected with a password. Save a copy without the password, then resize that.") }
    guard pdf.numberOfPages > 0 else { throw Failure("\(s.name) has no pages.") }

    let shrinker = Shrinker(s, pdf.numberOfPages, job, job.staging)
    var tries = 0.0
    func attempt(_ make: () throws -> (URL, Int)?) throws -> (URL, Int) {
      let made = try make()
      tries += 1
      job.progress(1 - pow(0.8, tries))
      return made ?? (s.url, .max)
    }
    // From no loss at all to the most. Each step only runs when the one before wasn't enough.
    for (keeps, best) in [(Keeps.all, false), (.all, true), (.shown, true)] {
      let made = try attempt { try shrinker.pack(keeps, best: best) }
      if made.1 <= limit { return made.0 }
    }
    let pictures = try job.largest(0...1, within: limit, start: 0.6, slope: 3, tries: 6) { gentle in
      try attempt { try shrinker.pack(.shown, gentle: gentle) }
    }
    if let best = pictures.best { return best.made }
    let bare = try attempt { try shrinker.pack(.bare, gentle: 0, best: true) }
    if bare.1 <= limit { return bare.0 }
    // macOS can also save the rare kinds of picture again, and leave unused letters out of a font.
    let drawn = try job.largest(0...1, within: limit, start: 0.6, slope: 3, tries: 6) { gentle in
      try attempt { try shrinker.redraw(gentle) }
    }
    if let best = drawn.best { return best.made }
    throw Failure.tooSmall(s, limit, smallest: shrinker.smallest)
  }

  enum Keeps: String {
    /// Everything in the file.
    case all = "0"
    /// Not what only the program that made it reads.
    case shown = "1"
    /// Not the tags for screen readers either.
    case bare = "2"
  }

  private final class Shrinker {
    private let s: Source, pages: Int, job: Job, folder: URL
    private var count = 0
    /// The fewest bytes so far. The file as it is counts too: nothing makes it larger.
    private(set) var smallest: Int

    init(_ s: Source, _ pages: Int, _ job: Job, _ folder: URL) {
      (self.s, self.pages, self.job, self.folder) = (s, pages, job, folder)
      smallest = s.bytes ?? .max
    }

    /// Packs the same objects tighter. With `gentle`, pictures are saved again: 1 keeps them sharp in print, 0 is just
    /// clear enough to read on a screen. nil when this PDF has something the helper doesn't know.
    func pack(_ keeps: Keeps, gentle: Double? = nil, best: Bool = false) throws -> (URL, Int)? {
      try pack(s.url, keeps, gentle, best)
    }

    private func pack(_ file: URL, _ keeps: Keeps, _ gentle: Double?, _ best: Bool) throws -> (URL, Int)? {
      guard let helper = Rust.path else { return nil }
      let out = next()
      do {
        try job.run(helper, ["pdf", file.path, out.path, keeps.rawValue, gentle.map { String($0) } ?? "keep", best ? "best" : "quick"])
      } catch let error as Job.ToolError {
        if error.text.contains("No space left") { throw Failure.noSpace }
        return nil
      }
      return checked(out)
    }

    /// Lets macOS draw the PDF into a new one. That can make a small PDF larger, because fonts are written again.
    func redraw(_ gentle: Double) throws -> (URL, Int)? {
      try job.check()
      // Opened again each time: PDFKit changes a document when it saves it.
      guard let pdf = PDFDocument(url: s.url) else { return nil }
      let images: [String: Any] = [
        "Compression Quality": 0.25 + 0.6 * gentle, "ImageCompression": "ImageJPEGCompress",
        "ImageScaleSettings": ["ImageResolution": Int(72 * pow(300.0 / 72, gentle)), "ImageScaleInterpolate": true, "ImageSizeMax": 0, "ImageSizeMin": 0] as [String: Any],
      ]
      let filter = QuartzFilter(properties: ["Domains": ["Applications": true], "FilterType": 1, "Name": "Mold", "FilterData": ["ColorSettings": ["ImageSettings": images]]])
      let out = next()
      guard let filter, pdf.write(to: out, withOptions: [PDFDocumentWriteOption(rawValue: "QuartzFilter"): filter]), let drawn = checked(out) else { return nil }
      guard let packed = try pack(out, .shown, nil, false), packed.1 < drawn.1 else { return drawn }
      return packed
    }

    private func next() -> URL {
      count += 1
      return folder.appendingPathComponent("pdf\(count).pdf")
    }

    /// Only a file that opens with all its pages counts.
    private func checked(_ out: URL) -> (URL, Int)? {
      guard let size = Source(out).bytes, let made = CGPDFDocument(out as CFURL), made.numberOfPages == pages else { return nil }
      smallest = min(smallest, size)
      return (out, size)
    }
  }
}
