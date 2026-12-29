import AppKit
import ImageIO
import PDFKit
import Testing
@testable import MoldEngine

struct CombineTests {
  let folder: URL
  init() throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("mold-tests-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  static let red = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), green = CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)
  static let blue = CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1), black = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)

  // MARK: Fixtures

  /// A PDF with one filled page for each colour.
  func pdf(_ name: String, _ colours: [CGColor], size: CGSize = CGSize(width: 612, height: 792), edit: (PDFDocument) -> Void = { _ in }, options: [AnyHashable: Any] = [:]) -> URL {
    let url = folder.appendingPathComponent(name)
    var box = CGRect(origin: .zero, size: size)
    let c = CGContext(url as CFURL, mediaBox: &box, nil)!
    for colour in colours { c.beginPDFPage(nil); c.setFillColor(colour); c.fill(box); c.endPDFPage() }
    c.closePDF()
    let drawn = PDFDocument(data: try! Data(contentsOf: url))!, made = PDFDocument()
    for i in 0..<drawn.pageCount { made.insert(drawn.page(at: i)!, at: i) }
    edit(made)
    // Not write(to:): over a file that exists it goes through a shared temporary one, which tests running side by side would mix up.
    try! made.dataRepresentation(options: options)!.write(to: url)
    return url
  }

  func bitmap(_ w: Int, _ h: Int, _ space: CFString = CGColorSpace.sRGB, alpha: Bool = false, _ draw: (CGContext) -> Void) -> CGImage {
    let space = CGColorSpace(name: space)!
    let info: CGImageAlphaInfo = space.model != .rgb ? .none : alpha ? .premultipliedLast : .noneSkipLast
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: info.rawValue)!
    draw(c)
    return c.makeImage()!
  }
  func filled(_ colour: CGColor, _ w: Int, _ h: Int) -> CGImage { bitmap(w, h) { $0.setFillColor(colour); $0.fill(CGRect(x: 0, y: 0, width: w, height: h)) } }

  func picture(_ name: String, _ images: [CGImage], _ properties: [CFString: Any] = [:]) -> URL {
    let url = folder.appendingPathComponent(name)
    let format = Formats.aliases[url.pathExtension] ?? url.pathExtension
    let d = CGImageDestinationCreateWithURL(url as CFURL, Images.types[format]! as CFString, images.count, nil)!
    for image in images { CGImageDestinationAddImage(d, image, properties as CFDictionary) }
    #expect(CGImageDestinationFinalize(d))
    return url
  }

  /// A form with a text field and two radio buttons.
  func form(_ name: String, _ value: String, on: Int?) -> URL {
    pdf(name, [CGColor(gray: 1, alpha: 1)], edit: { d in
      let text = PDFAnnotation(bounds: CGRect(x: 50, y: 700, width: 200, height: 20), forType: .widget, withProperties: nil)
      text.widgetFieldType = .text
      text.fieldName = "name"
      text.widgetStringValue = value
      d.page(at: 0)!.addAnnotation(text)
      for i in 0..<2 {
        let button = PDFAnnotation(bounds: CGRect(x: 50 + i * 40, y: 600, width: 20, height: 20), forType: .widget, withProperties: nil)
        button.widgetFieldType = .button
        button.widgetControlType = .radioButtonControl
        button.fieldName = "choice"
        button.buttonWidgetStateString = "option\(i)"
        d.page(at: 0)!.addAnnotation(button)
        if i == on { button.buttonWidgetState = .onState }
      }
    })
  }

  // MARK: Running and looking

  struct Result { var outputs: [URL] = [], failures: [(URL, String)] = [], progress: [Double] = [] }
  func combine(_ files: [URL]) async -> Result {
    var r = Result()
    for await event in Mold.convert(files, to: "pdf", into: folder.appendingPathComponent("out"), options: Options(combine: true)) {
      switch event {
      case .finished(_, let o): r.outputs += o
      case .failed(let s, let m): r.failures.append((s, m))
      case .progress(_, let f): r.progress.append(f)
      default: break
      }
    }
    return r
  }
  func open(_ r: Result) throws -> PDFDocument {
    #expect(r.failures.isEmpty && r.outputs.count == 1, "\(r.failures)")
    return try #require(r.outputs.first.flatMap(PDFDocument.init))
  }
  var saved: [String] { (try? FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("out").path)) ?? [] }

  func shown(_ page: PDFPage?) -> CGSize {
    guard let page else { return .zero }
    let size = page.bounds(for: .cropBox).size
    return page.rotation % 180 == 0 ? size : CGSize(width: size.height, height: size.width)
  }
  /// The colour at a place on the page as shown, from 0 to 1 with the origin at the top left.
  func colour(_ page: PDFPage?, _ x: Double = 0.5, _ y: Double = 0.5) -> String {
    guard let page else { return "no page" }
    let size = shown(page), scale = 100 / max(size.width, size.height)
    let w = Int(size.width * scale), h = Int(size.height * scale)
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    c.setFillColor(CGColor(gray: 1, alpha: 1))
    c.fill(CGRect(x: 0, y: 0, width: w, height: h))
    c.scaleBy(x: scale, y: scale)
    page.draw(with: .cropBox, to: c)
    let p = c.data!.assumingMemoryBound(to: UInt8.self) + Int(y * Double(h)) * c.bytesPerRow + Int(x * Double(w)) * 4
    let near = (0..<3).map { p[$0] > 170 ? "1" : p[$0] < 85 ? "0" : "-" }.joined()
    return ["100": "red", "010": "green", "001": "blue", "000": "black", "111": "white", "---": "grey"][near] ?? near
  }

  // MARK: Tests

  @Test func knowsWhatCanBeCombined() throws {
    let a = pdf("a.pdf", [Self.red]), b = picture("b.png", [filled(Self.red, 4, 4)])
    let text = folder.appendingPathComponent("c.md"), sound = folder.appendingPathComponent("d.mp3")
    try "# Hi".write(to: text, atomically: true, encoding: .utf8)
    try "ID3".write(to: sound, atomically: true, encoding: .utf8)
    #expect(Mold.canCombine([a, a]) && Mold.canCombine([a, b, text]) && Mold.canCombine([b, b]))
    #expect(!Mold.canCombine([]) && !Mold.canCombine([a]) && !Mold.canCombine([a, sound]))
    #expect(!Mold.targets(for: [a]).contains { $0.id == "pdf" } && !Mold.targets(for: [a, b]).contains { $0.id == "pdf" })
  }

  @Test func onePDFAloneIsStillRefused() async throws {
    let r = await combine([pdf("a.pdf", [Self.red])])
    #expect(r.failures.map(\.1) == ["a.pdf can't be converted to PDF."] && saved.isEmpty)
  }

  @Test func keepsTheGivenOrderInAnyMix() async throws {
    let text = folder.appendingPathComponent("t.txt")
    try "Hello there".write(to: text, atomically: true, encoding: .utf8)
    let two = pdf("two.pdf", [Self.red, Self.green]), one = pdf("one.pdf", [Self.black])
    let photo = picture("p.jpg", [filled(Self.blue, 60, 40)]), scan = picture("s.tif", [filled(Self.green, 30, 40), filled(Self.red, 30, 40)])
    let made = try open(await combine([photo, two, text, scan, one, two, photo]))
    #expect((0..<made.pageCount).map { colour(made.page(at: $0)) } == ["blue", "red", "green", "white", "green", "red", "black", "red", "green", "blue"])
    #expect(made.page(at: 3)?.string?.contains("Hello there") == true)
  }

  @Test func theSameFileTwiceGivesItsPagesTwice() async throws {
    let a = pdf("a.pdf", [Self.red, Self.green]), b = picture("b.png", [filled(Self.blue, 5, 5)])
    let made = try open(await combine([a, a, b, b]))
    #expect((0..<made.pageCount).map { colour(made.page(at: $0)) } == ["red", "green", "red", "green", "blue", "blue"])
  }

  @Test func pagesKeepTheirSizeTurnAndCrop() async throws {
    let odd = pdf("odd.pdf", [Self.red, Self.green], size: CGSize(width: 300, height: 500), edit: {
      $0.page(at: 0)!.rotation = 90
      $0.page(at: 1)!.setBounds(CGRect(x: 20, y: 30, width: 100, height: 200), for: .cropBox)
    })
    let made = try open(await combine([pdf("a.pdf", [Self.blue]), odd]))
    #expect(made.page(at: 0)?.bounds(for: .mediaBox) == CGRect(x: 0, y: 0, width: 612, height: 792))
    #expect(made.page(at: 1)?.rotation == 90 && made.page(at: 1)?.bounds(for: .cropBox).size == CGSize(width: 300, height: 500))
    #expect(made.page(at: 2)?.bounds(for: .cropBox) == CGRect(x: 20, y: 30, width: 100, height: 200))
    #expect(made.page(at: 2)?.bounds(for: .mediaBox).size == CGSize(width: 300, height: 500))
  }

  @Test func picturesFitThePaper() async throws {
    let wide = picture("wide.jpg", [filled(Self.red, 400, 100)]), tall = picture("tall.png", [filled(Self.green, 10, 40)], [kCGImagePropertyDPIWidth: 300, kCGImagePropertyDPIHeight: 300])
    let alone = try open(await combine([wide, tall])), paper = Documents.paper
    #expect(shown(alone.page(at: 0)) == CGSize(width: paper.height, height: paper.height / 4))
    #expect(shown(alone.page(at: 1)) == CGSize(width: paper.height / 4, height: paper.height))
    // The first PDF sets the size, as it is shown, wherever it is in the list.
    let turned = pdf("turned.pdf", [Self.blue], size: CGSize(width: 500, height: 200), edit: { $0.page(at: 0)!.rotation = 90 })
    let mixed = try open(await combine([wide, tall, turned, pdf("later.pdf", [Self.blue])]))
    #expect(shown(mixed.page(at: 0)) == CGSize(width: 500, height: 125) && shown(mixed.page(at: 1)) == CGSize(width: 125, height: 500))
    for page in [alone.page(at: 0), mixed.page(at: 0)] { #expect(colour(page, 0.01, 0.02) == "red" && colour(page, 0.99, 0.98) == "red") }
  }

  @Test(arguments: 1...8) func photosComeOutUpright(_ orientation: Int) async throws {
    // Red, green, blue and black, clockwise from the top left as stored.
    let stored = bitmap(80, 40) { c in
      for (colour, x, y) in [(Self.red, 0, 20), (Self.green, 40, 20), (Self.blue, 40, 0), (Self.black, 0, 0)] { c.setFillColor(colour); c.fill(CGRect(x: x, y: y, width: 40, height: 20)) }
    }
    let photo = picture("o.jpg", [stored], [kCGImagePropertyOrientation: orientation])
    let made = try open(await combine([pdf("a.pdf", [Self.red]), photo])), page = made.page(at: 1)
    let corners = [(0.2, 0.2), (0.8, 0.2), (0.8, 0.8), (0.2, 0.8)].map { colour(page, $0.0, $0.1) }
    #expect(corners == [
      ["red", "green", "blue", "black"], ["green", "red", "black", "blue"], ["blue", "black", "red", "green"], ["black", "blue", "green", "red"],
      ["red", "black", "blue", "green"], ["black", "red", "green", "blue"], ["blue", "green", "red", "black"], ["green", "blue", "black", "red"],
    ][orientation - 1])
    #expect(shown(page) == (orientation < 5 ? CGSize(width: 792, height: 396) : CGSize(width: 396, height: 792)))
  }

  @Test func anyKindOfPictureLooksRight() async throws {
    let all = CGRect(x: 0, y: 0, width: 40, height: 40)
    let wide = bitmap(40, 40, CGColorSpace.displayP3) { $0.setFillColor(CGColor(colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!, components: [1, 0, 0, 1])!); $0.fill(all) }
    let grey = bitmap(40, 40, CGColorSpace.genericGrayGamma2_2) { $0.setFillColor(gray: 0.5, alpha: 1); $0.fill(all) }
    let ink = bitmap(40, 40, CGColorSpace.genericCMYK) { $0.setFillColor(cyan: 0, magenta: 1, yellow: 1, black: 0, alpha: 1); $0.fill(all) }
    let clear = bitmap(40, 40, alpha: true) { $0.setFillColor(Self.blue); $0.fill(CGRect(x: 0, y: 0, width: 20, height: 40)) }
    let made = try open(await combine([
      picture("wide.jpg", [wide]), picture("wide.png", [wide]), picture("grey.jpg", [grey]), picture("grey.png", [grey]), picture("ink.jpg", [ink]), picture("ink.tiff", [ink]),
      picture("clear.png", [clear]), picture("moving.gif", [filled(Self.green, 40, 40), filled(Self.red, 40, 40)]),
    ]))
    #expect((0..<made.pageCount).map { colour(made.page(at: $0), 0.25) } == ["red", "red", "grey", "grey", "red", "red", "blue", "green"])
    #expect(colour(made.page(at: 6), 0.75) == "white")
  }

  @Test func aLockedPDFStopsTheJobAndIsNamed() async throws {
    let locked = pdf("locked.pdf", [Self.red], options: [PDFDocumentWriteOption.userPasswordOption: "u", PDFDocumentWriteOption.ownerPasswordOption: "o"])
    let r = await combine([picture("a.png", [filled(Self.red, 4, 4)]), pdf("b.pdf", [Self.red]), locked])
    #expect(r.failures.map(\.0.lastPathComponent) == ["locked.pdf"] && r.failures[0].1.hasPrefix("locked.pdf is locked with a password.") && saved.isEmpty)
  }

  @Test func theFailureNamesTheFileToBlame() async throws {
    let good = pdf("good.pdf", [Self.red]), photo = picture("a.png", [filled(Self.red, 4, 4)]), sound = folder.appendingPathComponent("d.mp3")
    try "ID3".write(to: sound, atomically: true, encoding: .utf8)
    let bad = ["bad.pdf", "bad.jpg", "bad.json", "bad.docx"].map(folder.appendingPathComponent)
    for url in bad { try "nonsense {".write(to: url, atomically: true, encoding: .utf8) }
    for url in bad + [sound, folder.appendingPathComponent("gone.pdf")] {
      let r = await combine([good, photo, url, good])
      #expect(r.failures.map(\.0.lastPathComponent) == [url.lastPathComponent] && r.failures[0].1.hasPrefix(url.lastPathComponent), "\(r.failures)")
    }
    #expect(await combine([photo, bad[1], photo]).failures.map(\.0.lastPathComponent) == ["bad.jpg"])
    #expect(saved.isEmpty)
  }

  @Test func pagesWithOnlyAnOwnerPasswordAreNotBlank() async throws {
    let mine = pdf("mine.pdf", [Self.green], options: [PDFDocumentWriteOption.ownerPasswordOption: "o"])
    #expect(PDFDocument(url: mine)?.isEncrypted == true)
    let made = try open(await combine([pdf("a.pdf", [Self.red]), mine]))
    #expect(!made.isEncrypted && colour(made.page(at: 1)) == "green")
  }

  @Test func linksStayInTheirOwnFile() async throws {
    func linked(_ name: String) -> URL {
      pdf(name, [Self.red, Self.green, Self.blue], edit: { d in
        let web = PDFAnnotation(bounds: CGRect(x: 0, y: 0, width: 50, height: 20), forType: .link, withProperties: nil)
        web.url = URL(string: "https://example.com/" + name)
        let inside = PDFAnnotation(bounds: CGRect(x: 0, y: 50, width: 50, height: 20), forType: .link, withProperties: nil)
        inside.destination = PDFDestination(page: d.page(at: 2)!, at: CGPoint(x: 0, y: 100))
        d.page(at: 0)!.addAnnotation(web)
        d.page(at: 0)!.addAnnotation(inside)
      })
    }
    let made = try open(await combine([linked("a.pdf"), linked("b.pdf")]))
    for (page, name, to) in [(0, "a.pdf", 2), (3, "b.pdf", 5)] {
      let links = made.page(at: page)!.annotations
      #expect(links.compactMap { $0.url?.absoluteString } == ["https://example.com/" + name])
      #expect(links.compactMap { $0.destination?.page }.map(made.index) == [to])
    }
  }

  @Test func formsWithTheSameFieldsKeepTheirOwnValues() async throws {
    let one = form("one.pdf", "Ann", on: 0), two = form("two.pdf", "Bob", on: 1), empty = form("empty.pdf", "", on: nil)
    let made = try open(await combine([one, two, one, empty]))
    let fields = (0..<3).map { made.page(at: $0)!.annotations }
    #expect(fields.map { $0.first?.widgetStringValue } == ["Ann", "Bob", "Ann"])
    #expect(fields.map { $0.dropFirst().map(\.buttonWidgetState) } == [[.onState, .offState], [.offState, .onState], [.onState, .offState]])
    #expect(fields.map { $0.map(\.fieldName) } == [["name", "choice", "choice"], ["name 2", "choice 2", "choice 2"], ["name 3", "choice 3", "choice 3"]])
    // Listed in the form itself, or they couldn't be filled in anymore.
    var list: CGPDFDictionaryRef?, all: CGPDFArrayRef?
    #expect(CGPDFDictionaryGetDictionary(try #require(made.documentRef?.catalog), "AcroForm", &list) && CGPDFDictionaryGetArray(list!, "Fields", &all))
    #expect(CGPDFArrayGetCount(try #require(all)) == 8)
  }

  @Test func bookmarksFollowTheFiles() async throws {
    let book = pdf("Book.pdf", [Self.red, Self.green], edit: { d in
      let root = PDFOutline(), chapter = PDFOutline(), part = PDFOutline()
      (chapter.label, part.label) = ("Chapter", "Part")
      chapter.destination = PDFDestination(page: d.page(at: 0)!, at: .zero)
      part.destination = PDFDestination(page: d.page(at: 1)!, at: .zero)
      chapter.insertChild(part, at: 0)
      root.insertChild(chapter, at: 0)
      d.outlineRoot = root
    })
    let made = try open(await combine([book, picture("Photo.png", [filled(Self.blue, 4, 4)]), book]))
    func list(_ o: PDFOutline?) -> [String] {
      guard let o else { return [] }
      return (0..<o.numberOfChildren).flatMap { n -> [String] in
        let child = o.child(at: n)!
        return ["\(child.label ?? "") \(child.destination?.page.map(made.index) ?? -1)"] + list(child).map { "- " + $0 }
      }
    }
    #expect(list(made.outlineRoot) == ["Book 0", "- Chapter 0", "- - Part 1", "Photo 2", "Book 3", "- Chapter 3", "- - Part 4"])
  }

  @Test func namesTheResultAfterTheFirstFile() async throws {
    let files = [pdf("Trip.pdf", [Self.red]), pdf("b.pdf", [Self.red])], before = try files.map { try Data(contentsOf: $0) }
    #expect(await combine(files).outputs.map(\.lastPathComponent) == ["Trip combined.pdf"])
    #expect(await combine(files).outputs.map(\.lastPathComponent) == ["Trip combined 2.pdf"])
    #expect(try files.map { try Data(contentsOf: $0) } == before)
  }

  @Test(arguments: ["photos", "pages", "both"]) func progressIsEven(_ kind: String) async throws {
    let photos = Array(repeating: picture("p.jpg", [filled(Self.blue, 60, 40)]), count: 40)
    let pages = Array(repeating: pdf("a.pdf", Array(repeating: Self.red, count: 20)), count: 2)
    let r = await combine(kind == "photos" ? photos : kind == "pages" ? pages : pages + photos)
    #expect(r.progress.count >= 30 && r.progress == r.progress.sorted() && r.progress.last == 1)
    #expect(zip(r.progress, r.progress.dropFirst()).allSatisfy { $1 - $0 < 0.1 })
  }

  @Test(arguments: [false, true]) func stoppingLeavesNothingBehind(_ mixed: Bool) async throws {
    let photo = picture("p.jpg", [filled(Self.blue, 3000, 2000)]), out = folder.appendingPathComponent("out")
    let first = mixed ? [pdf("a.pdf", [Self.red])] : []
    for await event in Mold.convert(first + Array(repeating: photo, count: 200), to: "pdf", into: out, options: Options(combine: true)) {
      if case .progress = event { break }
    }
    try await Task.sleep(for: .seconds(1))
    #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).isEmpty)
  }
}
