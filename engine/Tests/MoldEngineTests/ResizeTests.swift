import AVFoundation
import ImageIO
import PDFKit
import Testing
@testable import MoldEngine

struct ResizeTests {
  let folder: URL
  init() throws {
    // A test runs outside this folder, where the engine wouldn't find its helper.
    let helper = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../rust/target/release/mold-rust").standardizedFileURL.path
    if FileManager.default.isExecutableFile(atPath: helper) { setenv("MOLD_RUST", helper, 0) }
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("mold-tests-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }
  var out: URL { folder.appendingPathComponent("out") }

  // MARK: Making files

  /// Looks enough like a photo to give realistic file sizes: soft shapes with grain.
  static func photo(_ w: Int, _ h: Int, bits: Int = 8, alpha: Bool = false, space: CFString = CGColorSpace.sRGB, shift: Int = 0) -> CGImage {
    let info = (alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue | (bits == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0)
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: bits, bytesPerRow: 0, space: CGColorSpace(name: space)!, bitmapInfo: info)!
    let row = c.bytesPerRow / (bits / 8), deep = bits == 16
    let p8 = c.data!.bindMemory(to: UInt8.self, capacity: c.bytesPerRow * h), p16 = UnsafeMutableRawPointer(p8).assumingMemoryBound(to: UInt16.self)
    var r: UInt64 = 0x9E37_79B9_7F4A_7C15
    for y in 0..<h {
      let across = cos(Double(y) / 53) * 60
      for x in 0..<w {
        r ^= r << 13; r ^= r >> 7; r ^= r << 17
        let grain = Int(r >> 60), wave = Int(sin(Double(x + shift) / 37) * across), i = y * row + x * 4
        let solid = !alpha || (x - w / 2) * (x - w / 2) + (y - h / 2) * (y - h / 2) < w * h / 5
        let color = solid ? [110 + wave + grain, 80 + x * 100 / w + grain, 50 + y * 150 / h + grain, 255] : [0, 0, 0, 0]
        for k in 0..<4 { if deep { p16[i + k] = UInt16(color[k] * 257) } else { p8[i + k] = UInt8(clamping: color[k]) } }
      }
    }
    return c.makeImage()!
  }

  func save(_ images: [CGImage], _ name: String, _ properties: [CFString: Any] = [:], container: [CFString: Any] = [:]) throws -> URL {
    let url = folder.appendingPathComponent(name), format = Source(url).format
    let d = try #require(CGImageDestinationCreateWithURL(url as CFURL, Images.types[format]! as CFString, images.count, nil))
    CGImageDestinationSetProperties(d, container as CFDictionary)
    for image in images { CGImageDestinationAddImage(d, image, properties.merging([kCGImageDestinationLossyCompressionQuality: 0.95]) { a, _ in a } as CFDictionary) }
    #expect(CGImageDestinationFinalize(d))
    return url
  }

  /// Makes a media file with FFmpeg.
  func media(_ name: String, _ arguments: [String]) throws -> URL {
    let url = folder.appendingPathComponent(name), p = Process()
    p.executableURL = URL(fileURLWithPath: Tools.ffmpeg!)
    p.arguments = ["-nostdin", "-loglevel", "error", "-y"] + arguments + [url.path]
    try p.run()
    p.waitUntilExit()
    #expect(p.terminationStatus == 0)
    return url
  }
  static func video(_ size: String = "1280x720", seconds: Int = 3, fps: Int = 30) -> [String] {
    ["-f", "lavfi", "-i", "testsrc2=s=\(size):r=\(fps):d=\(seconds),noise=alls=8:allf=t", "-f", "lavfi", "-i", "anoisesrc=d=\(seconds):c=pink:a=0.3"]
  }

  // MARK: Looking at files

  func resize(_ files: [URL], _ size: Size, _ options: Options = Options()) async -> (outputs: [URL], errors: [String], done: (Int, Int)?) {
    var outputs: [URL] = [], errors: [String] = [], done: (Int, Int)?
    for await event in Mold.resize(files, to: size, into: out, options: options) {
      #expect(done == nil)
      switch event {
      case .finished(_, let o): outputs += o
      case .failed(_, let m): errors.append(m)
      case .done(let a, let b): done = (a, b)
      default: break
      }
    }
    return (outputs, errors, done)
  }
  func image(_ url: URL, _ n: Int = 0) throws -> (image: CGImage, properties: [CFString: Any], count: Int) {
    let s = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
    return (try #require(CGImageSourceCreateImageAtIndex(s, n, nil)), CGImageSourceCopyPropertiesAtIndex(s, n, nil) as! [CFString: Any], CGImageSourceGetCount(s))
  }
  func pixel(_ image: CGImage, _ x: Double, _ y: Double) throws -> [Int] {
    let c = try Images.canvas(image.width, image.height)
    c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let p = c.data!.assumingMemoryBound(to: UInt8.self) + Int(y * Double(image.height)) * c.bytesPerRow + Int(x * Double(image.width)) * 4
    return (0..<4).map { Int(p[$0]) }
  }
  func size(_ url: URL) -> Int { Source(url).bytes ?? -1 }
  func check(_ r: (outputs: [URL], errors: [String], done: (Int, Int)?), _ limit: Int, atLeast part: Double, _ note: String = "") throws -> URL {
    let file = try #require(r.outputs.first, "\(note) \(r.errors)")
    #expect(size(file) <= limit && Double(size(file)) >= Double(limit) * part, "\(note): \(size(file)) of \(limit)")
    return file
  }

  // MARK: Images

  @Test(arguments: ["jpg", "heic", "avif", "jp2", "png", "tiff", "gif", "bmp", "tga", "exr"]) func imagesReachAnySize(_ format: String) async throws {
    let file = try save([Self.photo(900, 600)], "photo.\(format)"), before = try Data(contentsOf: file)
    let m = try #require(Mold.measure(file))
    #expect(m.width == 900 && m.height == 600 && m.canLimitBytes && m.canScale && m.bytes == before.count && m.longestSide >= 8192)
    for (size, name, w, h) in [(Size.width(300), "photo 300px wide", 300, 200), (.height(300), "photo 300px tall", 450, 300), (.percent(12.5), "photo 12.5%", 113, 75), (.width(1350), "photo 1350px wide", 1350, 900)] {
      let r = await resize([file], size)
      #expect(r.outputs.map(\.lastPathComponent) == ["\(name).\(format)"], "\(r.errors)")
      let made = try image(try #require(r.outputs.first))
      #expect(made.image.width == w && made.image.height == h)
      let a = try pixel(image(file).image, 0.3, 0.3), b = try pixel(made.image, 0.3, 0.3)
      #expect(zip(a, b).allSatisfy { abs($0 - $1) < 40 }, "\(a) \(b)")
    }
    for part in [0.7, 0.2, 0.05] {
      let limit = Int(Double(before.count) * part)
      // HEIC and AVIF only have a few steps of quality. TIFF fits at its full size once it is compressed.
      let made = try check(await resize([file], .bytes(limit)), limit, atLeast: ["heic", "avif", "tiff"].contains(format) ? 0.65 : 0.8, "\(format) \(part)"), i = try image(made).image
      #expect(abs(Double(i.width) / Double(i.height) - 1.5) < 0.03)
    }
    #expect(try Data(contentsOf: file) == before)
  }

  @Test func webPAndJPEGXL() async throws {
    let photo = Self.photo(500, 400, alpha: true), webp = folder.appendingPathComponent("a.webp")
    try WebP.encode(photo).write(to: webp)
    var files = [webp]
    if Rust.available {
      let made = await collect(Mold.convert([webp], to: "jxl", into: folder))
      files += made
    }
    for file in files {
      let half = await resize([file], .percent(50))
      let i = try image(try #require(half.outputs.first, "\(half.errors)")).image
      #expect(i.width == 250 && i.height == 200)
      let limit = size(file) / 3
      _ = try check(await resize([file], .bytes(limit)), limit, atLeast: 0.8)
    }
  }
  func collect(_ events: AsyncStream<Event>) async -> [URL] {
    var urls: [URL] = []
    for await e in events { if case .finished(_, let o) = e { urls += o } }
    return urls
  }

  @Test(arguments: 1...8) func widthMeansWidthAsSeen(_ orientation: Int) async throws {
    // Four differently colored corners.
    let c = try Images.canvas(80, 40)
    for (n, rgb) in [(1.0, 0.0, 0.0), (0, 1, 0), (0, 0, 1), (1, 1, 0)].enumerated() {
      c.setFillColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)
      c.fill(CGRect(x: n % 2 * 40, y: n / 2 * 20, width: 40, height: 20))
    }
    let file = try save([c.makeImage()!], "r.jpg", [
      kCGImagePropertyOrientation: orientation, kCGImagePropertyExifDictionary: [kCGImagePropertyExifLensModel: "Glass"],
      kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 52.5, kCGImagePropertyGPSLatitudeRef: "N"],
    ])
    let turned = orientation > 4, m = try #require(Mold.measure(file))
    #expect(m.width == (turned ? 40 : 80) && m.height == (turned ? 80 : 40))
    let made = try image(try #require(await resize([file], .width(20)).outputs.first))
    #expect(made.image.width == 20 && made.image.height == (turned ? 40 : 10))
    #expect(made.properties[kCGImagePropertyOrientation] as? Int ?? 1 == 1)
    #expect((made.properties[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifLensModel] as? String == "Glass")
    #expect((made.properties[kCGImagePropertyGPSDictionary] as? [CFString: Any])?[kCGImagePropertyGPSLatitude] as? Double == 52.5)
    let right = try Images.load(Source(file), all: false)[0].image
    for (x, y) in [(0.2, 0.2), (0.8, 0.2), (0.2, 0.8), (0.8, 0.8)] {
      let a = try pixel(right, x, y), b = try pixel(made.image, x, y)
      #expect(zip(a, b).allSatisfy { abs($0 - $1) < 60 }, "\(orientation): \(a) \(b)")
    }
  }

  @Test func framesDelaysAndLoopsStay() async throws {
    let frames = (0..<6).map { Self.photo(240, 160, shift: $0 * 20) }
    for (name, own, loop, key) in [
      ("a.gif", [kCGImagePropertyGIFDelayTime: 0.25] as [CFString: Any], [kCGImagePropertyGIFLoopCount: 3] as [CFString: Any], kCGImagePropertyGIFDictionary),
      ("a.png", [kCGImagePropertyAPNGDelayTime: 0.25], [kCGImagePropertyAPNGLoopCount: 3], kCGImagePropertyPNGDictionary),
    ] {
      let file = try save(frames, name, [key: own], container: [key: loop]), limit = size(file) / 3
      let small = try check(await resize([file], .bytes(limit)), limit, atLeast: 0.8)
      for url in [small, try #require(await resize([file], .width(120)).outputs.first)] {
        let last = try image(url, 5)
        #expect(last.count == 6 && Images.delay(last.properties) == 0.25)
        let all = CGImageSourceCopyProperties(CGImageSourceCreateWithURL(url as CFURL, nil)!, nil) as? [CFString: Any]
        #expect((all?[key] as? [CFString: Any])?["LoopCount" as CFString] as? Int == 3, "\(name)")
        if url != small { #expect(last.image.width == 120 && last.image.height == 80) }
      }
    }
    let pages = try save(frames, "p.tif")
    let half = try #require(await resize([pages], .percent(50)).outputs.first)
    #expect(try half.pathExtension == "tif" && image(half, 5).count == 6 && image(half, 5).image.width == 120)
  }

  /// Moving over nothing: what the last frame showed must not stay behind.
  @Test func seeThroughAnimationLeavesNoTrail() async throws {
    let frames = try (0..<4).map { n in
      let c = try Images.canvas(80, 40)
      c.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
      c.fill(CGRect(x: n * 20, y: 10, width: 20, height: 20))
      return c.makeImage()!
    }
    let key = kCGImagePropertyGIFDictionary
    let file = try save(frames, "t.gif", [key: [kCGImagePropertyGIFDelayTime: 0.1]], container: [key: [kCGImagePropertyGIFLoopCount: 0]])
    let made = try image(try #require(await resize([file], .percent(50)).outputs.first), 3).image
    #expect(try pixel(made, 0.1, 0.5)[3] == 0 && pixel(made, 0.875, 0.5)[3] == 255)
  }

  @Test func transparencyDepthAndColorStay() async throws {
    let clear = try save([Self.photo(400, 400, alpha: true)], "clear.png")
    for size in [Size.percent(50), .bytes(size(clear) / 2)] {
      let i = try image(try #require(await resize([clear], size).outputs.first)).image
      #expect(try pixel(i, 0.02, 0.02)[3] == 0 && pixel(i, 0.5, 0.5)[3] == 255)
    }
    let deep = Self.photo(400, 300, bits: 16, space: CGColorSpace.displayP3)
    for (format, bits) in [("png", 16), ("tiff", 16), ("heic", 10), ("avif", 10), ("jpg", 8)] {
      let i = try image(try #require(await resize([try save([deep], "deep.\(format)")], .percent(50)).outputs.first)).image
      #expect(i.bitsPerComponent == bits && i.colorSpace?.name == CGColorSpace.displayP3, "\(format) \(i.bitsPerComponent)")
    }
    // A print profile is far larger than this limit.
    if let icc = try? Data(contentsOf: URL(fileURLWithPath: "/System/Library/ColorSync/Profiles/Generic CMYK Profile.icc")) {
      let c = CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(iccData: icc as CFData)!, bitmapInfo: 0)!
      c.draw(Self.photo(400, 300), in: CGRect(x: 0, y: 0, width: 400, height: 300))
      let print = try save([c.makeImage()!], "print.jpg")
      #expect(try image(try #require(await resize([print], .percent(50)).outputs.first)).image.colorSpace?.model == .cmyk)
      _ = try check(await resize([print], .bytes(12_000)), 12_000, atLeast: 0.7)
    }
    let g = CGContext(data: nil, width: 300, height: 200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
    g.draw(Self.photo(300, 200), in: CGRect(x: 0, y: 0, width: 300, height: 200))
    #expect(try image(try #require(await resize([try save([g.makeImage()!], "grey.png")], .percent(50)).outputs.first)).image.colorSpace?.model == .monochrome)
  }

  @Test func whatFitsIsCopiedUntouched() async throws {
    let file = try save([Self.photo(300, 200)], "Small.JPEG"), data = try Data(contentsOf: file)
    // A locked file must not make a copy that can't be moved.
    chflags(file.path, UInt32(UF_IMMUTABLE))
    defer { chflags(file.path, 0) }
    for (size, name) in [(Size.bytes(25_000_000), "Small under 25 MB.JPEG"), (.bytes(data.count), "Small under \(Size.words(data.count)).JPEG"), (.width(300), "Small 300px wide.JPEG"), (.percent(100), "Small 100%.JPEG")] {
      let made = try #require(await resize([file], size).outputs.first)
      #expect(try made.lastPathComponent == name && Data(contentsOf: made) == data)
    }
    let again = await resize([file], .percent(100))
    #expect(again.outputs.map(\.lastPathComponent) == ["Small 100% 2.JPEG"])
  }

  @Test func impossibleSizesSayWhy() async throws {
    let file = try save([Self.photo(300, 200)], "photo.png")
    let small = await resize([file], .bytes(100))
    #expect(small.outputs.isEmpty && small.errors.first?.hasPrefix("photo.png can't get under 100 bytes. The smallest it can be is ") == true, "\(small.errors)")
    for size in [Size.bytes(0), .bytes(-5), .bytes(.min), .width(0), .height(-1), .width(.max), .height(.max), .percent(0), .percent(-3), .percent(.nan), .percent(.infinity), .percent(1e300), .width(100_000)] {
      let r = await resize([file], size)
      #expect(r.outputs.isEmpty && r.errors.count == 1 && r.done?.1 == 1, "\(size)")
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).isEmpty)
    let text = folder.appendingPathComponent("a.txt")
    try "hello".write(to: text, atomically: true, encoding: .utf8)
    #expect(Mold.measure(text) == nil && Mold.measure(folder) == nil && Mold.measure(folder.appendingPathComponent("gone.jpg")) == nil)
    #expect(await resize([text], .width(10)).errors == ["Mold can't change the size of a.txt. Choose an image, a video, audio or a PDF."])
    #expect(await resize([folder.appendingPathComponent("gone.jpg")], .width(10)).errors.first?.contains("can't be found") == true)
  }

  @Test func oneBadFileDoesNotStopTheOthers() async throws {
    let good = try (0..<3).map { try save([Self.photo(300, 200, shift: $0)], "g\($0).jpg") }, bad = folder.appendingPathComponent("bad.jpg")
    try Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3]).write(to: bad)
    let r = await resize(good + [bad], .bytes(5000))
    #expect(r.outputs.count == 3 && r.errors.count == 1 && r.done! == (3, 1) && r.outputs.allSatisfy { size($0) <= 5000 })
  }

  @Test func stoppingLeavesNothing() async throws {
    let files = try (0..<4).map { try save([Self.photo(2400, 1800, shift: $0)], "s\($0).png") }
    for await event in Mold.resize(files, to: .bytes(200_000), into: out) { if case .started = event { break } }
    try await Task.sleep(for: .seconds(2))
    let left = try FileManager.default.contentsOfDirectory(atPath: out.path)
    #expect(left.allSatisfy { $0.hasSuffix(".png") && !$0.hasPrefix(".") })
    #expect(left.isEmpty)
  }

  @Test func words() {
    #expect([1_500_000, 500_000, 25_000_000, 999, 1_234_567, 2_000_000_000].map(Size.words) == ["1.5 MB", "500 KB", "25 MB", "999 bytes", "1.23 MB", "2 GB"])
    #expect([37_001, 1_201_000, 999, 9_990].map(Size.atLeast) == ["37.1 KB", "1.21 MB", "999 bytes", "9.99 KB"])
    #expect([Size.percent(50), .percent(33.5), .width(1080), .height(720)].map(\.suffix) == ["50%", "33.5%", "1080px wide", "720px tall"])
  }

  // MARK: PDF

  /// Three pages with a photo each, a link to a website, a link to page 3 and a chapter on page 2.
  func pdf(password: String? = nil) throws -> URL {
    let url = folder.appendingPathComponent("doc.pdf"), text = { (s: String) in Data(s.utf8) }
    var objects = [
      text("<</Type/Catalog/Pages 2 0 R/Outlines 3 0 R>>"), text("<</Type/Pages/Count 3/Kids[10 0 R 20 0 R 30 0 R]>>"),
      text("<</Type/Outlines/First 4 0 R/Last 4 0 R/Count 1>>"), text("<</Title(Chapter)/Parent 3 0 R/Dest[20 0 R/XYZ 0 700 0]>>"),
      text("<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>"), text("<</Title(Report)>>"),
      text("<</Type/Annot/Subtype/Link/Rect[50 700 150 720]/A<</S/URI/URI(https://example.com)>>>>"),
      text("<</Type/Annot/Subtype/Link/Rect[50 735 250 755]/Dest[30 0 R/XYZ 0 700 0]>>"), text("null"),
    ]
    for n in 1...3 {
      let jpeg = try Data(contentsOf: save([Self.photo(1600, 1200, shift: n * 30)], "p\(n).jpg")), first = n * 10
      let draw = "BT /F 14 Tf 50 740 Td (Page \(n) keeps its words) Tj ET q 500 0 0 375 50 300 cm /P Do Q"
      objects.append(text("<</Type/Page/Parent 2 0 R/MediaBox[0 0 612 792]/Contents \(first + 1) 0 R/Resources<</Font<</F 5 0 R>>/XObject<</P \(first + 2) 0 R>>>>\(n == 1 ? "/Annots[7 0 R 8 0 R]" : "")>>"))
      objects.append(text("<</Length \(draw.utf8.count)>>stream\n\(draw)\nendstream"))
      objects.append(text("<</Type/XObject/Subtype/Image/Width 1600/Height 1200/ColorSpace/DeviceRGB/BitsPerComponent 8/Filter/DCTDecode/Length \(jpeg.count)>>stream\n") + jpeg + text("\nendstream"))
      if n < 3 { objects += Array(repeating: text("null"), count: 7) }
    }
    var file = text("%PDF-1.4\n"), table = "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
    for (n, object) in objects.enumerated() {
      table += String(format: "%010d 00000 n \n", file.count)
      file += text("\(n + 1) 0 obj\n") + object + text("\nendobj\n")
    }
    file += text(table + "trailer<</Size \(objects.count + 1)/Root 1 0 R/Info 6 0 R>>\nstartxref\n\(file.count)\n%%EOF\n")
    try file.write(to: url)
    if let password { #expect(PDFDocument(url: url)!.write(to: url, withOptions: [.userPasswordOption: password, .ownerPasswordOption: password])) }
    return url
  }

  @Test func pdfShrinksAndKeepsItsText() async throws {
    let file = try pdf(), before = try Data(contentsOf: file), m = try #require(Mold.measure(file))
    #expect(m.canLimitBytes && !m.canScale && m.width == nil)
    for part in [0.5, 0.2] {
      let limit = Int(Double(before.count) * part)
      let made = try check(await resize([file], .bytes(limit)), limit, atLeast: 0.6, "pdf \(part)"), doc = try #require(PDFDocument(url: made))
      #expect(doc.pageCount == 3 && doc.string?.contains("Page 3 keeps its words") == true)
      let links = doc.page(at: 0)!.annotations
      #expect(links.contains { $0.url?.host() == "example.com" })
      #expect(links.contains { $0.destination?.page.map(doc.index(for:)) == 2 })
      #expect(doc.outlineRoot?.child(at: 0)?.label == "Chapter" && doc.outlineRoot?.child(at: 0)?.destination?.page.map(doc.index(for:)) == 1)
      #expect(doc.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String == "Report")
    }
    let tiny = await resize([file], .bytes(3000))
    #expect(tiny.errors.first?.hasPrefix("doc.pdf can't get under 3 KB. The smallest it can be is ") == true, "\(tiny.errors)")
    #expect(await resize([file], .width(100)).errors.first?.contains("no size in pixels") == true)
    #expect(try Data(contentsOf: file) == before)
  }

  /// Two pages of words in several fonts, as a word processor writes them, with a link and a chapter.
  func letter(_ name: String = "letter.pdf") throws -> URL {
    let url = folder.appendingPathComponent(name), text = NSMutableAttributedString()
    for (n, font) in ["Times New Roman", "Arial", "Georgia", "Courier New", "Verdana"].enumerated() {
      let words = (0..<60).map { "\(["The", "quick", "brown", "fox", "jumps", "over", "lazy", "dogs"][($0 * 5 + n) % 8])\($0 * n)" }.joined(separator: " ")
      text.append(NSAttributedString(string: words + "\n", attributes: [.font: NSFont(name: font, size: 12) ?? .systemFont(ofSize: 12)]))
    }
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let c = try #require(CGContext(url as CFURL, mediaBox: &box, nil)), setter = CTFramesetterCreateWithAttributedString(text)
    for n in 0..<2 {
      c.beginPDFPage(nil)
      CTFrameDraw(CTFramesetterCreateFrame(setter, CFRange(location: n * 700, length: 700), CGPath(rect: box.insetBy(dx: 60, dy: 60), transform: nil), nil), c)
      c.setURL(URL(string: "https://example.com")! as CFURL, for: CGRect(x: 60, y: 700, width: 100, height: 20))
      c.endPDFPage()
    }
    c.closePDF()
    return url
  }

  func pixels(_ url: URL) throws -> [Data] {
    let pdf = try #require(CGPDFDocument(url as CFURL))
    return try (1...pdf.numberOfPages).map { n in
      let c = CGContext(data: nil, width: 612, height: 792, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
      c.drawPDFPage(try #require(pdf.page(at: n)))
      return Data(bytes: c.data!, count: c.bytesPerRow * 792)
    }
  }

  /// macOS writes the fonts of a small PDF again and makes it larger. That size was once given as the smallest.
  @Test func aSmallPDFNeverGrows() async throws {
    let file = try letter(), now = size(file), m = try #require(Mold.measure(file))
    #expect(m.smallestBytes > 0 && m.smallestBytes < now, "\(m)")
    // What was measured can be had, looks the same, and keeps its words and links.
    let made = try #require(await resize([file], .bytes(m.smallestBytes)).outputs.first)
    #expect(try size(made) <= m.smallestBytes && pixels(made) == pixels(file))
    let doc = try #require(PDFDocument(url: made))
    #expect(doc.string == PDFDocument(url: file)?.string && doc.page(at: 1)?.annotations.first?.url?.host() == "example.com")

    // Packed as tightly as can be, there is nothing left to win.
    let least = try #require(Mold.measure(made))
    #expect(least.smallestBytes <= least.bytes && least.smallestBytes > least.bytes * 9 / 10, "\(least)")
    let error = try #require(await resize([made], .bytes(least.bytes / 2)).errors.first)
    if let number = error.firstMatch(of: #/smallest it can be is ([0-9.]+) KB/#) { #expect(Double(number.1)! * 1000 <= Double(least.bytes) + 100, "\(error)") }
    else { #expect(error == "\(made.lastPathComponent) is already as small as it can be.") }
  }

  /// Tags, attached files and page labels stay while packing tighter is enough.
  @Test func packingAPDFLosesNothing() async throws {
    let url = folder.appendingPathComponent("full.pdf"), words = String(repeating: "0 0 m 100 100 l S ", count: 400)
    let objects = [
      "<</Type/Catalog/Pages 2 0 R/StructTreeRoot 5 0 R/MarkInfo<</Marked true>>/PageLabels<</Nums[0<</S/r>>]>>/Names<</EmbeddedFiles<</Names[(a.txt)6 0 R]>>>>/Metadata 8 0 R>>",
      "<</Type/Pages/Count 1/Kids[3 0 R]>>", "<</Type/Page/Parent 2 0 R/MediaBox[0 0 200 200]/Contents 4 0 R/StructParents 0>>",
      "<</Length \(words.utf8.count)>>stream\n\(words)\nendstream", "<</Type/StructTreeRoot>>",
      "<</Type/Filespec/F(a.txt)/EF<</F 7 0 R>>>>", "<</Type/EmbeddedFile/Length 5>>stream\nhello\nendstream",
      "<</Type/Metadata/Subtype/XML/Length 6>>stream\n<x></x\nendstream",
    ]
    var file = "%PDF-1.4\n", table = "xref\n0 9\n0000000000 65535 f \n"
    for (n, object) in objects.enumerated() {
      table += String(format: "%010d 00000 n \n", file.utf8.count)
      file += "\(n + 1) 0 obj\n\(object)\nendobj\n"
    }
    file += table + "trailer<</Size 9/Root 1 0 R>>\nstartxref\n\(file.utf8.count)\n%%EOF\n"
    try Data(file.utf8).write(to: url)
    let made = try #require(await resize([url], .bytes(size(url) / 2)).outputs.first), pdf = try #require(CGPDFDocument(made as CFURL)), catalog = try #require(pdf.catalog)
    for key in ["StructTreeRoot", "MarkInfo", "PageLabels", "Names"] {
      var d: CGPDFDictionaryRef?
      #expect(CGPDFDictionaryGetDictionary(catalog, key, &d), "\(key)")
    }
    var stream: CGPDFStreamRef?
    #expect(CGPDFDictionaryGetStream(catalog, "Metadata", &stream))
    #expect(PDFDocument(url: made)?.page(at: 0)?.label == PDFDocument(url: url)?.page(at: 0)?.label)
    #expect(try pixels(made) == pixels(url))
  }

  // MARK: Never larger

  /// A photo saved at a low quality, or a video with a low rate, grew when it lost pixels.
  @Test func fewerPixelsAreNeverMoreBytes() async throws {
    let photo = Self.photo(1200, 900)
    for format in ["jpg", "heic", "avif"] {
      let file = try save([photo], "low.\(format)", [kCGImageDestinationLossyCompressionQuality: 0.2])
      for percent in [95.0, 80] {
        let made = try #require(await resize([file], .percent(percent)).outputs.first)
        #expect(size(made) <= size(file), "\(format) \(percent): \(size(file)) to \(size(made))")
      }
    }
  }

  @Test(.enabled(if: Tools.has("ffmpeg"))) func fewerPixelsAreNeverMoreBytesInAVideo() async throws {
    let file = try media("low.mp4", Self.video() + ["-c:v", "h264_videotoolbox", "-b:v", "400k", "-allow_sw", "1", "-c:a", "aac", "-b:a", "48k", "-pix_fmt", "yuv420p"])
    let made = try #require(await resize([file], .percent(90)).outputs.first)
    #expect(size(made) <= size(file), "\(size(file)) to \(size(made))")
  }

  /// Whatever a file is, the smallest size given is never above the size it has.
  @Test func theSmallestSizeIsNeverAboveTheFile() async throws {
    var files = [try letter(), try pdf(), try save([Self.photo(64, 48)], "tiny.png"), try save([Self.photo(64, 48)], "tiny.jpg", [kCGImageDestinationLossyCompressionQuality: 0.05])]
    if Tools.has("ffmpeg") {
      files.append(try media("low.mp4", Self.video("320x240", seconds: 2, fps: 10) + ["-c:v", "h264_videotoolbox", "-b:v", "20k", "-allow_sw", "1", "-c:a", "aac", "-b:a", "16k", "-ac", "1", "-pix_fmt", "yuv420p"]))
      files.append(try media("low.m4a", ["-f", "lavfi", "-i", "anoisesrc=d=5:c=pink:a=0.3", "-ac", "1", "-ar", "22050", "-b:a", "12k"]))
    }
    for file in files {
      #expect(try #require(Mold.measure(file)).smallestBytes <= size(file), "\(file.lastPathComponent)")
      let r = await resize([file], .bytes(150))
      let error = try #require(r.errors.first, "\(file.lastPathComponent)")
      if let m = error.firstMatch(of: #/smallest it can be is (?:about )?([0-9.]+) (bytes|KB)/#) {
        #expect(Double(m.1)! * (m.2 == "KB" ? 1000 : 1) <= Double(size(file)) * 1.01 + 10, "\(error), now \(size(file))")
      } else { #expect(error.hasSuffix("is already as small as it can be."), "\(error)") }
    }
  }

  @Test func lockedPDFSaysSo() async throws {
    let r = await resize([try pdf(password: "x")], .bytes(50_000))
    #expect(r.errors == ["doc.pdf is protected with a password. Save a copy without the password, then resize that."])
  }

  // MARK: Audio and video

  @Test(.enabled(if: Tools.has("ffmpeg")), arguments: ["mp4", "mov", "mkv", "webm", "avi", "m4v", "wmv", "mpg", "flv", "ts"]) func videosReachAnySize(_ format: String) async throws {
    guard Media.canWrite(format) else { return }
    let codec = ["webm": "libvpx-vp9", "avi": "mpeg4", "wmv": "wmv2", "mpg": "mpeg2video"][format] ?? "h264_videotoolbox"
    let file = try media("clip.\(format)", Self.video("640x360") + ["-c:v", codec, "-b:v", "4M"] + (format == "webm" ? ["-deadline", "realtime", "-cpu-used", "8"] : []) + (format == "m4v" ? ["-f", "mp4"] : []))
    let m = try #require(Mold.measure(file))
    #expect(m.width == 640 && m.height == 360 && m.canLimitBytes && m.canScale && m.smallestBytes > 0 && m.smallestBytes < m.bytes && m.longestSide >= 4094)
    let half = await resize([file], .width(321)), made = try #require(half.outputs.first, "\(half.errors)"), after = try #require(Mold.measure(made))
    #expect(after.width == 320 && after.height == 180 && made.lastPathComponent == "clip 321px wide.\(format)")
    for part in [0.5, 0.2] {
      let limit = Int(Double(m.bytes) * part), small = try check(await resize([file], .bytes(limit)), limit, atLeast: 0.6, "\(format) \(part)")
      let info = try Media.probe(Source(small), Job(options: Options()) { _ in })
      #expect(info.audio != nil && abs(info.duration - 3) < 0.4 && abs(Double(info.width) / Double(info.height) - 16.0 / 9) < 0.05)
    }
    let none = await resize([file], .bytes(4000))
    #expect(none.outputs.isEmpty && none.errors.first?.contains("The smallest it can be is about ") == true, "\(none.errors)")
  }

  @Test(.enabled(if: Tools.has("ffmpeg"))) func turnedAndTenBitVideo() async throws {
    let flat = try media("flat.mp4", Self.video("640x360", seconds: 1) + ["-c:v", "h264_videotoolbox", "-b:v", "2M"])
    let turned = try media("turned.mp4", ["-display_rotation", "90", "-i", flat.path, "-c", "copy"]), m = try #require(Mold.measure(turned))
    #expect(m.width == 360 && m.height == 640)
    let after = Mold.measure(try #require(await resize([turned], .width(180)).outputs.first))
    #expect(after?.width == 180 && after?.height == 320)
    let edit = try media("edit.mov", Self.video("640x360", seconds: 1) + ["-c:v", "prores_ks", "-c:a", "pcm_s16le"])
    #expect(try Media.probe(Source(try #require(await resize([edit], .percent(50)).outputs.first)), Job(options: Options()) { _ in }).video == "prores")
    let deep = try media("deep.mov", Self.video("640x360", seconds: 1) + ["-c:v", "hevc_videotoolbox", "-profile:v", "main10", "-pix_fmt", "p010le", "-b:v", "4M", "-tag:v", "hvc1"])
    for (file, size) in [(deep, Size.percent(50)), (deep, .bytes(size(deep) / 3)), (edit, .bytes(300_000))] {
      let info = try Media.probe(Source(try #require(await resize([file], size).outputs.first)), Job(options: Options()) { _ in })
      #expect(info.video == "hevc" && info.pixels.contains("10") && info.tag == "hvc1")
    }
  }

  @Test(.enabled(if: Tools.has("ffmpeg")), arguments: ["mp3", "m4a", "aac", "opus", "ogg", "wma", "ac3"]) func soundsReachAnySize(_ format: String) async throws {
    let codec = ["mp3": "libmp3lame", "opus": "libopus", "ogg": "libopus", "wma": "wmav2", "ac3": "ac3"][format] ?? "aac"
    guard Tools.has(codec) else { return }
    let file = try media("song.\(format)", ["-f", "lavfi", "-i", "anoisesrc=d=20:c=pink:a=0.3:r=48000", "-ac", "2", "-c:a", codec, "-b:a", "256k"])
    let m = try #require(Mold.measure(file))
    #expect(m.canLimitBytes && !m.canScale && m.smallestBytes > 0 && m.smallestBytes < m.bytes)
    for limit in [m.bytes * 6 / 10, m.bytes / 4, m.smallestBytes] {
      let small = try check(await resize([file], .bytes(limit)), limit, atLeast: 0.7, format)
      #expect(abs(try Media.probe(Source(small), Job(options: Options()) { _ in }).duration - 20) < 0.5)
    }
    #expect(await resize([file], .bytes(2000)).errors.first?.contains("The smallest it can be is about ") == true)
  }

  @Test(.enabled(if: Tools.has("ffmpeg"))) func losslessSoundIsRefused() async throws {
    let wav = try media("song.wav", ["-f", "lavfi", "-i", "sine=d=2"]), alac = try media("song.m4a", ["-i", wav.path, "-c:a", "alac"])
    for file in [wav, alac] {
      #expect(Mold.measure(file).map { !$0.canLimitBytes && !$0.canScale } == true)
      #expect(await resize([file], .bytes(2000)).errors.first?.contains("is lossless, so its size can't be limited") == true)
    }
  }

  @Test(.enabled(if: Tools.has("ffmpeg"))) func stoppingAVideoLeavesNothing() async throws {
    let file = try media("clip.mp4", Self.video(seconds: 4) + ["-c:v", "h264_videotoolbox", "-b:v", "8M"])
    for await event in Mold.resize([file], to: .bytes(size(file) / 3), into: out) { if case .progress = event { break } }
    try await Task.sleep(for: .seconds(1))
    #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).isEmpty)
  }
}
