import Foundation
import PDFKit
import Quartz

/// Makes a PDF smaller by saving the pictures in it again. Text and drawings stay as they are.
enum PDFSize {
  static func measure(_ s: Source, _ bytes: Int) -> Measure? {
    // A locked PDF is offered, like when converting, so that the message can explain it.
    guard let pdf = CGPDFDocument(s.url as CFURL), !pdf.isUnlocked || pdf.numberOfPages > 0 else { return nil }
    return Measure(bytes: bytes, canLimitBytes: true, canScale: false)
  }

  static func resize(_ s: Source, _ size: Size, _ job: Job) throws -> URL? {
    guard case .bytes(let limit) = size else { throw Failure("A PDF has no size in pixels. Choose a file size for \(s.name) instead.") }
    // Saving also drops the unused parts of a file, so even the lightest touch can be enough.
    var tries = 0.0
    let r = try job.largest(0...1, within: limit, start: 0.6, slope: 3, tries: 6) { gentle in
      let out = job.temp("pdf")
      try write(s, gentle, to: out)
      tries += 1
      job.progress(1 - pow(0.6, tries))
      return (out, Source(out).bytes ?? .max)
    }
    guard let best = r.best else { throw Failure.tooSmall(s, limit, smallest: r.sizes.values.min()!) }
    return best.made
  }

  /// 1 keeps pictures sharp in print. 0 is just clear enough to read on a screen.
  private static func write(_ s: Source, _ gentle: Double, to out: URL) throws {
    // Opened again each time: PDFKit changes a document when it saves it.
    guard let pdf = PDFDocument(url: s.url) else { throw Failure("\(s.name) is damaged or isn't a PDF.") }
    if pdf.isLocked || pdf.isEncrypted { throw Failure("\(s.name) is protected with a password. Save a copy without the password, then resize that.") }
    guard pdf.pageCount > 0 else { throw Failure("\(s.name) has no pages.") }
    let images: [String: Any] = [
      "Compression Quality": 0.25 + 0.6 * gentle, "ImageCompression": "ImageJPEGCompress",
      "ImageScaleSettings": ["ImageResolution": Int(72 * pow(300.0 / 72, gentle)), "ImageScaleInterpolate": true, "ImageSizeMax": 0, "ImageSizeMin": 0] as [String: Any],
    ]
    let filter = QuartzFilter(properties: ["Domains": ["Applications": true], "FilterType": 1, "Name": "Mold", "FilterData": ["ColorSettings": ["ImageSettings": images]]])
    guard let filter, pdf.write(to: out, withOptions: [PDFDocumentWriteOption(rawValue: "QuartzFilter"): filter]) else {
      throw Failure("macOS couldn't make \(s.name) smaller. The PDF may be damaged.")
    }
  }
}
