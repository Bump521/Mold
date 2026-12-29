import AppKit
import ImageIO
import UniformTypeIdentifiers
import Vision

enum Images {
  static let types: [String: String] = [
    "jpg": "public.jpeg", "png": "public.png", "heic": "public.heic", "avif": "public.avif", "tiff": "public.tiff",
    "gif": "com.compuserve.gif", "bmp": "com.microsoft.bmp", "jp2": "public.jpeg-2000", "ico": "com.microsoft.ico",
    "icns": "com.apple.icns", "psd": "com.adobe.photoshop-image", "tga": "com.truevision.tga-image", "exr": "com.ilm.openexr-image",
  ]
  private static let lossy: Set<String> = ["jpg", "heic", "avif", "jp2"]
  private static let opaque: Set<String> = ["jpg", "bmp"]
  /// Containers whose extra images are frames or pages, not sizes or thumbnails.
  private static let sequences: Set<String> = ["gif", "png", "webp", "tiff", "heics"]

  struct Frame { var image: CGImage; var properties: [CFString: Any]; var delay: Double }

  static func frameCount(_ url: URL) -> Int {
    CGImageSourceCreateWithURL(url as CFURL, nil).map(CGImageSourceGetCount) ?? 0
  }

  static func convert(_ s: Source, to target: String, job: Job) throws -> [Output] {
    let out = job.temp(target)
    switch target {
    case "txt":
      let text = try recognise(load(s, all: false)[0].image)
      guard !text.isEmpty else { throw Failure("No text was found in \(s.name).") }
      try text.write(to: out, atomically: true, encoding: .utf8)
    case "pdf": try writePDF([s], to: out, job: job)
    case "jxl": try jpegXL(load(s, all: false)[0].image, to: out, s, job)
    case "webp": try WebP.encode(load(s, all: false)[0].image).write(to: out)
    default:
      let all = target == "gif" || target == "tiff"
      try write(load(s, all: all), as: target, to: out, quality: job.options.quality)
    }
    return [Output(file: out, stem: s.stem, ext: target)]
  }

  private static func jpegXL(_ image: CGImage, to out: URL, _ s: Source, _ job: Job) throws {
    let w = image.width, h = image.height, alpha = hasAlpha(image), n = alpha ? 4 : 3
    let c = try canvas(w, h)
    c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    let p = c.data!.bindMemory(to: UInt8.self, capacity: c.bytesPerRow * h)
    var raw = [UInt8](repeating: 0, count: w * h * n), at = 0
    for y in 0..<h {
      for x in 0..<w {
        let q = p + y * c.bytesPerRow + x * 4, a = Int(q[3])
        for k in 0..<3 { raw[at + k] = a == 255 ? q[k] : a == 0 ? 0 : UInt8(min(255, (Int(q[k]) * 255 + a / 2) / a)) }
        if alpha { raw[at + 3] = q[3] }
        at += n
      }
    }
    let pixels = job.temp("raw")
    try Data(raw).write(to: pixels)
    try Rust.run("jxl", pixels, out, [String(w), String(h), String(n)], name: s.name, job)
  }

  // MARK: Reading

  static func load(_ s: Source, all: Bool) throws -> [Frame] {
    var frames: [Frame] = []
    try each(s, all: all) { frames.append($0) }
    return frames
  }

  /// One frame at a time, so a long scan is never in memory whole.
  private static func each(_ s: Source, all: Bool, _ body: (Frame) throws -> Void) throws {
    if s.format == "svg" || s.format == "pict" || s.format == "pct" { return try body(Frame(image: rasterise(s), properties: [:], delay: 0)) }
    let broken = Failure("\(s.name) is damaged or isn't an image Mold can read.")
    guard let source = CGImageSourceCreateWithURL(s.url as CFURL, nil) else { throw broken }
    let count = CGImageSourceGetCount(source)
    guard count > 0 else { throw broken }
    var indexes = [CGImageSourceGetPrimaryImageIndex(source)]
    if sequences.contains(s.format) {
      indexes = all ? Array(0..<count) : [0]
    } else if s.format == "ico" || s.format == "icns" || s.format == "cur" {
      indexes = [(0..<count).max { width(source, $0) < width(source, $1) }!]
    }
    for index in indexes { try autoreleasepool {
      var properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
      let turned = (properties[kCGImagePropertyOrientation] as? Int ?? 1) != 1
      var image: CGImage?
      if turned {
        // Bake the rotation in: many output formats can't store it.
        let side = max(properties[kCGImagePropertyPixelWidth] as? Int ?? 0, properties[kCGImagePropertyPixelHeight] as? Int ?? 0)
        image = CGImageSourceCreateThumbnailAtIndex(source, index, [
          kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: side,
        ] as CFDictionary)
        properties[kCGImagePropertyOrientation] = 1
        if var tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
          tiff[kCGImagePropertyTIFFOrientation] = 1
          properties[kCGImagePropertyTIFFDictionary] = tiff
        }
      } else {
        image = CGImageSourceCreateImageAtIndex(source, index, nil)
      }
      guard let image else { throw broken }
      try body(Frame(image: image, properties: properties, delay: delay(properties)))
    } }
  }

  private static func width(_ source: CGImageSource, _ index: Int) -> Int {
    (CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any])?[kCGImagePropertyPixelWidth] as? Int ?? 0
  }

  private static func delay(_ p: [CFString: Any]) -> Double {
    for key in [kCGImagePropertyGIFDictionary, kCGImagePropertyPNGDictionary, kCGImagePropertyWebPDictionary, kCGImagePropertyHEICSDictionary] {
      guard let d = p[key] as? [String: Any] else { continue }
      if let v = (d["UnclampedDelayTime"] ?? d["DelayTime"]) as? Double, v > 0 { return v }
    }
    return 0.1
  }

  private static func rasterise(_ s: Source) throws -> CGImage {
    guard let image = NSImage(contentsOf: s.url), image.size.width > 0, image.size.height > 0 else {
      throw Failure("\(s.name) is damaged or isn't an image Mold can read.")
    }
    // Vector art has no pixels, so render it large enough to be useful.
    let long = max(image.size.width, image.size.height)
    let scale = min(max(1, 2048 / long), 8192 / long)
    let w = max(1, Int(image.size.width * scale)), h = max(1, Int(image.size.height * scale))
    let context = try canvas(w, h)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    image.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
    NSGraphicsContext.restoreGraphicsState()
    return context.makeImage()!
  }

  static func canvas(_ w: Int, _ h: Int) throws -> CGContext {
    guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw Failure("This image is too large to convert.") }
    c.interpolationQuality = .high
    return c
  }

  static func hasAlpha(_ image: CGImage) -> Bool {
    ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
  }

  /// Redraws as plain 8-bit sRGB, on white when the format has no transparency.
  private static func redraw(_ image: CGImage, onWhite: Bool, square side: Int? = nil) throws -> CGImage {
    let w = side ?? image.width, h = side ?? image.height
    let context: CGContext
    if onWhite {
      guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
      else { throw Failure("This image is too large to convert.") }
      context = c
      context.setFillColor(CGColor(gray: 1, alpha: 1))
      context.fill(CGRect(x: 0, y: 0, width: w, height: h))
    } else {
      context = try canvas(w, h)
    }
    let scale = min(Double(w) / Double(image.width), Double(h) / Double(image.height))
    let size = CGSize(width: Double(image.width) * scale, height: Double(image.height) * scale)
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: (Double(w) - size.width) / 2, y: (Double(h) - size.height) / 2, width: size.width, height: size.height))
    return context.makeImage()!
  }

  // MARK: Writing

  static func write(_ frames: [Frame], as target: String, to url: URL, quality: Double) throws {
    var frames = frames
    let type = types[target]! as CFString
    if target == "ico" || target == "icns" {
      let sizes = target == "ico" ? [256, 48, 32, 16] : [1024, 512, 256, 128, 32, 16]
      let source = frames[0].image
      let usable = sizes.filter { $0 <= max(source.width, source.height) }
      frames = try (usable.isEmpty ? [16] : usable).map { Frame(image: try redraw(source, onWhite: false, square: $0), properties: [:], delay: 0) }
    }
    if opaque.contains(target) {
      for i in frames.indices where hasAlpha(frames[i].image) { frames[i].image = try redraw(frames[i].image, onWhite: true) }
    }
    if finalize(frames, type, target, url, quality) { return }
    // Some encoders refuse unusual pixel layouts (16-bit, grey, CMYK).
    for i in frames.indices { frames[i].image = try redraw(frames[i].image, onWhite: opaque.contains(target)) }
    try? FileManager.default.removeItem(at: url)
    guard finalize(frames, type, target, url, quality) else { throw Failure("macOS couldn't save this image as \(Formats.target(target)!.title). Try another format.") }
  }

  private static func finalize(_ frames: [Frame], _ type: CFString, _ target: String, _ url: URL, _ quality: Double) -> Bool {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type, frames.count, nil) else { return false }
    let animated = target == "gif" && frames.count > 1
    if animated {
      CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
    }
    for frame in frames {
      var p: [CFString: Any] = [:]
      if ["jpg", "heic", "avif", "tiff", "png", "jp2"].contains(target) {
        for key in [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary, kCGImagePropertyTIFFDictionary, kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight] {
          if let value = frame.properties[key] { p[key] = value }
        }
      }
      if animated { p[kCGImagePropertyGIFDictionary] = [kCGImagePropertyGIFUnclampedDelayTime: frame.delay, kCGImagePropertyGIFDelayTime: frame.delay] }
      if lossy.contains(target) { p[kCGImageDestinationLossyCompressionQuality] = quality }
      CGImageDestinationAddImage(destination, frame.image, p as CFDictionary)
    }
    return CGImageDestinationFinalize(destination)
  }

  /// Pages have the size the picture says it has or, with `box`, the largest that fits in that paper.
  static func writePDF(_ sources: [Source], to url: URL, box: CGSize? = nil, bookmarks: Bool = false, job: Job) throws {
    guard let pdf = CGContext(url as CFURL, mediaBox: nil, nil) else { throw Failure("Mold couldn't create the PDF.") }
    var pages = 0, starts: [[CFString: Any]] = []
    for (n, s) in sources.enumerated() {
      try job.part(s, from: Double(n) / Double(sources.count), size: 1 / Double(sources.count)) {
        starts.append([kCGPDFOutlineTitle: s.stem, kCGPDFOutlineDestination: pages + 1])
        try each(s, all: s.format == "tiff") {
          try job.check()
          try addPage($0, photo: s.format != "png" && s.format != "gif", to: pdf, box: box, quality: job.options.quality)
          pages += 1
        }
        job.progress(1)
      }
    }
    if bookmarks { CGPDFContextSetOutline(pdf, [kCGPDFOutlineChildren: starts] as CFDictionary) }
    pdf.closePDF()
  }

  static func addPage(_ frame: Frame, photo: Bool, to pdf: CGContext, box paper: CGSize?, quality: Double) throws {
    var image = frame.image
    if photo, !hasAlpha(image) {
      // PDF stores JPEG data as is, which keeps photo PDFs small.
      let data = NSMutableData()
      if let d = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) {
        CGImageDestinationAddImage(d, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        if CGImageDestinationFinalize(d), let s = CGImageSourceCreateWithData(data, nil), let small = CGImageSourceCreateImageAtIndex(s, 0, nil) { image = small }
      }
    }
    let dpi = frame.properties[kCGImagePropertyDPIWidth] as? Double ?? 72
    let w = Double(image.width), h = Double(image.height)
    var scale = 72 / (dpi >= 36 && dpi <= 2400 ? dpi : 72)
    if let paper { scale = min(max(paper.width, paper.height) / max(w, h), min(paper.width, paper.height) / min(w, h)) }
    var box = CGRect(x: 0, y: 0, width: w * scale, height: h * scale)
    pdf.beginPage(mediaBox: &box)
    pdf.draw(image, in: box)
    pdf.endPage()
  }

  /// On-device text recognition.
  static func recognise(_ image: CGImage) throws -> String {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = true
    request.automaticallyDetectsLanguage = true
    try VNImageRequestHandler(cgImage: image).perform([request])
    return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
  }
}
