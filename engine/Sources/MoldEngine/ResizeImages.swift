import CoreGraphics
import Foundation
import ImageIO

/// An image file that can be saved again in its own format at another size.
final class Picture {
  /// Formats Mold both reads and writes. ICO and ICNS have fixed sizes, and a PSD would lose its layers.
  private static let formats: Set<String> = ["jpg", "png", "heic", "webp", "avif", "tiff", "gif", "bmp", "jp2", "tga", "exr", "jxl"]
  /// Formats that keep more than 8 bits, and colors beyond sRGB.
  private static let deep: Set<String> = ["heic", "avif", "png", "tiff"], colorful: Set<String> = ["jpg", "heic", "avif", "png", "tiff"]
  /// Files whose every image is a frame or a page.
  private static let sequences: Set<String> = ["gif", "png", "tiff"]
  /// Enough for a 48-megapixel photo at twice its width and height.
  private static let mostPixels = 200_000_000
  /// Nothing useful is left of an image smaller than this.
  private static let fewestPixels = 64
  /// Below this range photos look bad. Above it they only get bigger.
  private static let qualities = 0.5...0.95

  let s: Source
  private let source: CGImageSource
  private let indexes: [Int], properties: [[CFString: Any]]
  let width: Int, height: Int  // of the first image, as seen
  private var full: CGImage?
  /// The most bytes a color profile may take. One for print can be larger than the whole photo.
  private var profileRoom = Int.max

  init(_ s: Source) throws {
    self.s = s
    guard Picture.formats.contains(s.format), s.format != "jxl" || Rust.available else {
      throw Failure("Mold can't change the size of \(s.name). Convert it to PNG or JPEG first.")
    }
    let broken = Failure("\(s.name) is damaged or isn't an image Mold can read.")
    guard let source = CGImageSourceCreateWithURL(s.url as CFURL, nil) else { throw broken }
    let count = CGImageSourceGetCount(source)
    guard count > 0 else { throw broken }
    if count > 1, s.format == "webp" || s.format == "jxl" {
      throw Failure("\(s.name) is animated, and Mold can't save animated \(Formats.target(s.format)!.title). Convert it to GIF first.")
    }
    self.source = source
    indexes = Picture.sequences.contains(s.format) ? Array(0..<count) : [CGImageSourceGetPrimaryImageIndex(source)]
    properties = indexes.map { CGImageSourceCopyPropertiesAtIndex(source, $0, nil) as? [CFString: Any] ?? [:] }
    let (w, h) = Picture.seen(properties[0])
    guard w > 0, h > 0 else { throw broken }
    (width, height) = (w, h)
  }

  private static func seen(_ p: [CFString: Any]) -> (Int, Int) {
    let w = p[kCGImagePropertyPixelWidth] as? Int ?? 0, h = p[kCGImagePropertyPixelHeight] as? Int ?? 0
    return orientation(p) > 4 ? (h, w) : (w, h)
  }
  private static func orientation(_ p: [CFString: Any]) -> Int { p[kCGImagePropertyOrientation] as? Int ?? 1 }

  /// The longest side this format can store, less when that would take too much memory.
  private var longest: Int {
    let format = ["gif": 16384, "webp": 16383][s.format] ?? 65500
    let long = max(width, height), short = min(width, height)
    let room = (Double(Picture.mostPixels) / Double(indexes.count) * Double(long) / Double(short)).squareRoot()
    return max(long, min(format, Int(room)))
  }

  func measure(_ bytes: Int) -> Measure {
    Measure(bytes: bytes, width: width, height: height, canLimitBytes: true, canScale: true, longestSide: longest)
  }

  /// nil when the file already has this size.
  func resize(_ size: Size, _ job: Job) throws -> URL? {
    let data: Data
    if case .bytes(let limit) = size {
      if (s.bytes ?? 0) <= limit { return nil }
      profileRoom = limit / 4
      data = try isLossy ? shrinkLossy(limit, job) : shrinkLossless(limit, job)
    } else {
      let (w, h) = try size.fitted(width, height, longest: longest, s)
      if (w, h) == (width, height) { return nil }
      let made = try encode(w, h, quality: job.options.quality, job), now = s.bytes ?? .max
      data = w * h < width * height && made.count > now ? try lighter(w, h, than: now, job) ?? made : made
    }
    let out = job.temp(s.format)
    try data.write(to: out)
    return out
  }

  // MARK: Limiting the file size

  private lazy var isLossy: Bool = {
    guard s.format == "webp" else { return Images.lossy.contains(s.format) }
    // Mold's own WebP encoder is lossless. FFmpeg may bring a lossy one.
    guard Tools.has("libwebp"), let head = try? FileHandle(forReadingFrom: s.url).read(upToCount: 65536) else { return false }
    return head.range(of: Data("VP8 ".utf8)) != nil
  }()

  /// Lowers the quality first, and the width and height only when that isn't enough.
  private func shrinkLossy(_ limit: Int, _ job: Job) throws -> Data {
    func save(_ image: CGImage, _ quality: Double) throws -> (Data, Int) {
      let data = try encode([image], [properties[0]], quality: quality, job)
      return (data, data.count)
    }
    let range = Picture.qualities, photo = try render(0, width, height)
    let first = try job.largest(range, within: limit, start: 0.8, slope: 5, tries: 6) { try save(photo, $0) }
    if let best = first.best { return best.made }
    job.progress(0.4)

    // A middling quality with fewer pixels looks better than a bad one with more.
    let middle = 0.65, sizes = first.sizes, low = Double(sizes.values.min()!), high = Double(sizes[0.8] ?? Int(low))
    let floor = min(0, log(Double(Picture.fewestPixels) / Double(max(width, height)))), guess = low * pow(max(high / low, 1), 0.5)
    let second = try job.largest(floor...0, within: limit, start: log(Double(limit) * 0.95 / guess) / 2, slope: 2, tries: 7) { x in
      let (w, h) = scaled(exp(x))
      return try save(render(0, w, h), middle)
    }
    if let best = second.best { return best.made }
    job.progress(0.8)
    let (w, h) = scaled(exp(floor)), tiny = try render(0, w, h)
    let last = try job.largest(0.2...middle, within: limit, start: 0.4, slope: 3, tries: 4) { try save(tiny, $0) }
    guard let best = last.best else { throw Failure.tooSmall(s, limit, smallest: last.sizes.values.min()!) }
    return best.made
  }

  /// A photo saved at a low quality would grow at a higher one, even with fewer pixels.
  private func lighter(_ w: Int, _ h: Int, than now: Int, _ job: Job) throws -> Data? {
    guard isLossy, indexes.count == 1 else { return nil }
    let image = try render(0, w, h)
    var least: Data?
    let r = try job.largest(0.05...max(0.05, job.options.quality), within: now, start: 0.4, slope: 5, tries: 6) { quality in
      let data = try encode([image], [properties[0]], quality: quality, job)
      if data.count < least?.count ?? .max { least = data }
      return (data, data.count)
    }
    return r.best?.made ?? least
  }

  /// Only fewer pixels make these files smaller.
  private func shrinkLossless(_ limit: Int, _ job: Job) throws -> Data {
    let long = Double(max(width, height)), floor = min(0, log(Double(Picture.fewestPixels) / long))
    // A lossy WebP grows when saved without loss, so don't judge by its size.
    let now = s.format == "webp" ? max(Double(s.bytes!), Double(width * height) * 1.2) : Double(s.bytes!)
    let part = Double(limit) / now, start = part > 0.75 ? 0 : log(part * 0.95) / 2
    var tries = 0.0
    let r = try job.largest(floor...0, within: limit, start: start, slope: 2, tries: 6) { x in
      let (w, h) = scaled(exp(x)), data = try encode(w, h, quality: 1, compact: true, job)
      tries += 1
      job.progress(1 - pow(0.6, tries))
      return (data, data.count)
    }
    guard let best = r.best else { throw Failure.tooSmall(s, limit, smallest: r.sizes.values.min()!) }
    return best.made
  }

  private func scaled(_ scale: Double) -> (Int, Int) {
    (max(1, Int((Double(width) * scale).rounded())), max(1, Int((Double(height) * scale).rounded())))
  }

  // MARK: Drawing

  /// One image as it is seen, at another size. `w` and `h` are for the first image; others keep their relation to it.
  private func render(_ n: Int, _ w: Int, _ h: Int) throws -> CGImage {
    let own = Picture.seen(properties[n])
    let size = own == (width, height) ? (w, h) : (
      max(1, Int((Double(own.0) * Double(w) / Double(width)).rounded())), max(1, Int((Double(own.1) * Double(h) / Double(height)).rounded())))
    if indexes.count == 1, let full { return try draw(full, 1, size.0, size.1) }
    guard let image = CGImageSourceCreateImageAtIndex(source, indexes[n], nil) else { throw Failure("\(s.name) is damaged or isn't an image Mold can read.") }
    let drawn = try draw(image, Picture.orientation(properties[n]), size.0, size.1)
    // Later tries start from the decoded photo.
    if indexes.count == 1, (w, h) == (width, height) { full = drawn }
    return drawn
  }

  /// Keeps the depth, color space and transparency that the format can store.
  private func canvas(like image: CGImage, _ w: Int, _ h: Int) throws -> CGContext {
    let alpha = Images.hasAlpha(image), wide = Picture.colorful.contains(s.format), little16 = CGBitmapInfo.byteOrder16Little.rawValue
    func context(_ bits: Int, _ space: CGColorSpace?, _ info: UInt32) -> CGContext? {
      guard let space else { return nil }
      return CGContext(data: nil, width: w, height: h, bitsPerComponent: bits, bytesPerRow: 0, space: space, bitmapInfo: info)
    }
    let rgb = (alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue
    var made: CGContext?
    if s.format == "exr" {
      made = context(16, CGColorSpace(name: CGColorSpace.extendedLinearSRGB), CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | little16)
    } else if wide, let space = image.colorSpace, space.copyICCData().map(CFDataGetLength) ?? 0 <= max(profileRoom, 4096) {
      let more = image.bitsPerComponent > 8 && Picture.deep.contains(s.format)
      let (bits, order) = more ? (16, little16) : (8, 0)
      switch space.model {
      case .monochrome where !alpha: made = context(bits, space, CGImageAlphaInfo.none.rawValue | order)
      case .cmyk where !alpha: made = context(8, space, CGImageAlphaInfo.none.rawValue)
      case .rgb: made = context(bits, space, rgb | order) ?? (more ? context(16, CGColorSpace(name: CGColorSpace.displayP3), rgb | order) : nil)
      default: break
      }
    }
    guard let c = made ?? context(8, CGColorSpace(name: CGColorSpace.sRGB), rgb) else { throw Failure("\(s.name) is too large to resize.") }
    return c
  }

  private func draw(_ image: CGImage, _ orientation: Int, _ w: Int, _ h: Int) throws -> CGImage {
    let c = try canvas(like: image, w, h), width = Double(w), height = Double(h)
    c.interpolationQuality = .high
    c.setBlendMode(.copy)
    switch orientation {
    case 3, 4: c.translateBy(x: width, y: height); c.rotate(by: .pi)
    case 5, 8: c.translateBy(x: width, y: 0); c.rotate(by: .pi / 2)
    case 6, 7: c.translateBy(x: 0, y: height); c.rotate(by: -.pi / 2)
    default: break
    }
    let turned = orientation > 4, size = turned ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    if [2, 4, 5, 7].contains(orientation) { c.translateBy(x: size.width, y: 0); c.scaleBy(x: -1, y: 1) }
    c.draw(image, in: CGRect(origin: .zero, size: size))
    guard let drawn = c.makeImage() else { throw Failure("\(s.name) is too large to resize.") }
    return drawn
  }

  // MARK: Saving

  private func encode(_ w: Int, _ h: Int, quality: Double, compact: Bool = false, _ job: Job) throws -> Data {
    let images = try indexes.indices.map { n in
      try job.check()
      return try autoreleasepool { try render(n, w, h) }
    }
    return try encode(images, properties, quality: quality, compact: compact, job)
  }

  private func encode(_ images: [CGImage], _ properties: [[CFString: Any]], quality: Double, compact: Bool = false, _ job: Job) throws -> Data {
    let title = Formats.target(s.format)!.title, refused = Failure("macOS couldn't save \(s.name) as \(title). Convert it to another format first.")
    if s.format == "jxl" {
      let out = job.temp("jxl")
      try Images.jpegXL(images[0], to: out, s, job)
      return try Data(contentsOf: out)
    }
    if s.format == "webp" { return try isLossy ? lossyWebP(images[0], quality, job) : WebP.encode(images[0]) }

    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, Images.types[s.format]! as CFString, images.count, nil) else { throw refused }
    let animated = images.count > 1 && s.format != "tiff"
    if animated {
      // How often it plays.
      let file = CGImageSourceCopyProperties(source, nil) as? [CFString: Any] ?? [:]
      let key = s.format == "gif" ? kCGImagePropertyGIFDictionary : kCGImagePropertyPNGDictionary
      let loop = s.format == "gif" ? kCGImagePropertyGIFLoopCount : kCGImagePropertyAPNGLoopCount
      if let count = (file[key] as? [CFString: Any])?[loop] { CGImageDestinationSetProperties(destination, [key: [loop: count]] as CFDictionary) }
    }
    for (image, own) in zip(images, properties) {
      var p: [CFString: Any] = [:]
      if ["jpg", "heic", "avif", "tiff", "png", "jp2"].contains(s.format) {
        for key in [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary, kCGImagePropertyTIFFDictionary, kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight] {
          if let value = own[key] { p[key] = value }
        }
        // The rotation is in the pixels now.
        if var tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
          tiff[kCGImagePropertyTIFFOrientation] = 1
          if compact { tiff[kCGImagePropertyTIFFCompression] = 5 }  // LZW
          p[kCGImagePropertyTIFFDictionary] = tiff
        } else if compact, s.format == "tiff" { p[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFCompression: 5] }
        if var exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any] {
          exif[kCGImagePropertyExifPixelXDimension] = image.width
          exif[kCGImagePropertyExifPixelYDimension] = image.height
          p[kCGImagePropertyExifDictionary] = exif
        }
      }
      if animated {
        let delay = Images.delay(own)
        p[s.format == "gif" ? kCGImagePropertyGIFDictionary : kCGImagePropertyPNGDictionary] = s.format == "gif"
          ? [kCGImagePropertyGIFUnclampedDelayTime: delay, kCGImagePropertyGIFDelayTime: delay]
          : [kCGImagePropertyAPNGUnclampedDelayTime: delay, kCGImagePropertyAPNGDelayTime: delay]
      }
      if Images.lossy.contains(s.format) { p[kCGImageDestinationLossyCompressionQuality] = min(quality, 0.99) }
      CGImageDestinationAddImage(destination, image, p as CFDictionary)
    }
    guard CGImageDestinationFinalize(destination), data.length > 0 else { throw refused }
    return data as Data
  }

  private func lossyWebP(_ image: CGImage, _ quality: Double, _ job: Job) throws -> Data {
    let png = job.temp("png"), out = job.temp("webp")
    try Images.write([Images.Frame(image: image, properties: [:], delay: 0)], as: "png", to: png, quality: 1)
    do {
      try job.run(Tools.ffmpeg!, ["-hide_banner", "-nostdin", "-y", "-loglevel", "error", "-i", "file:" + png.path, "-c:v", "libwebp", "-quality", String(Int(quality * 100)), "file:" + out.path])
    } catch is Job.ToolError { throw Failure("\(s.name) couldn't be saved as WebP. Convert it to JPEG first.") }
    return try Data(contentsOf: out)
  }
}
