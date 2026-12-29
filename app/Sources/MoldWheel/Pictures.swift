import AppKit
import Observation
import QuickLookThumbnailing

/// One file's first page, once it is there.
@MainActor
@Observable
final class Picture {
  struct Drawn: Sendable {
    /// For the hole and for the ring, both at twice their size on screen.
    let large: CGImage, small: CGImage
    var isIcon = false
  }

  fileprivate(set) var drawn: Drawn?

  /// Until it is known, the shape of a page.
  var aspect: Double { drawn.map { Double($0.large.width) / Double($0.large.height) } ?? 0.75 }

  /// Every picture fits the same circle, so it has room in every slice, upright or on its side, and none looks bigger than another.
  func size(in diameter: CGFloat) -> CGSize { Self.size(aspect, in: diameter) }

  nonisolated static func size(_ aspect: Double, in diameter: CGFloat) -> CGSize {
    let high = diameter / (1 + aspect * aspect).squareRoot()
    // Whole pixels, or the edges blur.
    func whole(_ side: CGFloat) -> CGFloat { max((side * 2).rounded(.down), 2) / 2 }
    return CGSize(width: whole(high * aspect), height: whole(high))
  }
}

/// Thumbnails of the files in the wheel, made by Quick Look away from the main thread.
@MainActor
final class Pictures {
  /// How large a preview in the hole is.
  nonisolated static let large: CGFloat = 98

  private var known: [URL: Picture] = [:]
  private var work: [Task<Void, Never>] = []

  subscript(file: URL) -> Picture {
    if let picture = known[file] { return picture }
    let picture = Picture()
    known[file] = picture
    return picture
  }

  /// Makes the ones that are missing. `small` is their size on the ring.
  func fetch(_ files: [URL], small: CGFloat) {
    for file in files where known[file] == nil {
      let picture = self[file]
      work.append(Task {
        let drawn = await Self.draw(file, small: small)
        if !Task.isCancelled { picture.drawn = drawn }
      })
    }
  }

  func forget() {
    work.forEach { $0.cancel() }
    work = []
    known = [:]
  }

  private nonisolated static func draw(_ file: URL, small: CGFloat) async -> Picture.Drawn? {
    let request = QLThumbnailGenerator.Request(fileAt: file, size: CGSize(width: large, height: large), scale: 2, representationTypes: .thumbnail)
    let page = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).cgImage
    guard !Task.isCancelled else { return nil }
    guard let whole = page ?? icon(of: file) else { return nil }
    let size = Picture.size(Double(whole.width) / Double(whole.height), in: small)
    return Picture.Drawn(large: whole, small: scaled(whole, to: size) ?? whole, isIcon: page == nil)
  }

  private nonisolated static func icon(of file: URL) -> CGImage? {
    var box = CGRect(x: 0, y: 0, width: large * 2, height: large * 2)
    return NSWorkspace.shared.icon(forFile: file.path).cgImage(forProposedRect: &box, context: nil, hints: nil)
  }

  /// Made once at its exact size. Shrinking the large one on screen would leave jagged edges.
  private nonisolated static func scaled(_ image: CGImage, to size: CGSize) -> CGImage? {
    let wide = Int(size.width * 2), high = Int(size.height * 2)
    let space = image.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
    let context = CGContext(
      data: nil, width: wide, height: high, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    context?.interpolationQuality = .high
    context?.draw(image, in: CGRect(x: 0, y: 0, width: wide, height: high))
    return context?.makeImage()
  }
}
