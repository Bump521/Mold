import AppKit
import PDFKit

enum Documents {
  /// Formats the system `textutil` reads and writes.
  private static let native: Set<String> = ["txt", "html", "rtf", "rtfd", "doc", "docx", "odt", "webarchive"]

  static func convert(_ s: Source, to target: String, job: Job) throws -> [Output] {
    if s.format == "pdf", ["jpg", "png", "tiff"].contains(target) { return try pages(s, target, job) }
    let out = job.temp(target)
    switch target {
    case "pdf":
      try writePDF(rich(s, job), to: out, job: job)
    case "txt":
      try plain(s, job).write(to: out, atomically: true, encoding: .utf8)
    case "md":
      let text: String
      if s.format == "txt" { text = try TextFile.read(s.url) }
      else if s.format == "pptx" { text = try slides(s, job) }
      else { text = try Markdown.fromHTML(html(s, job)) }
      try text.write(to: out, atomically: true, encoding: .utf8)
    case "html":
      try html(s, job).write(to: out, atomically: true, encoding: .utf8)
    case "epub":
      try epub(html(s, job), title: s.stem).write(to: out)
    default:
      try textutil(input(s, job), to: target, out, job, s)
    }
    return [Output(file: out, stem: s.stem, ext: target)]
  }

  // MARK: Reading

  /// A file and format textutil can read.
  private static func input(_ s: Source, _ job: Job) throws -> (URL, String) {
    switch s.format {
    case "txt":
      let copy = job.temp("txt")
      try TextFile.read(s.url).write(to: copy, atomically: true, encoding: .utf8)
      return (copy, "txt")
    case "html":
      let copy = job.temp("html")
      // Declare the encoding: the original may have used another one.
      let text = try TextFile.read(s.url).replacingOccurrences(of: "<meta[^>]*charset[^>]*>", with: "", options: [.regularExpression, .caseInsensitive])
      try forSystem(text).write(to: copy, atomically: true, encoding: .utf8)
      return (copy, "html")
    case "md", "epub", "docx":
      let copy = job.temp("html")
      try forSystem(html(s, job)).write(to: copy, atomically: true, encoding: .utf8)
      return (copy, "html")
    case "pdf":
      let text = try pdfText(s, job), copy = job.temp("rtf")
      try text.data(from: NSRange(location: 0, length: text.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]).write(to: copy)
      return (copy, "rtf")
    default: return (s.url, s.format)
    }
  }

  /// textutil drops list markers and uses a dated look, so spell lists out as
  /// indented paragraphs and give plain pages readable type.
  private static func forSystem(_ html: String) -> String {
    guard let doc = try? XMLDocument(data: Data(html.utf8), options: [.documentTidyHTML]), let head = XML.all(doc, "head").first else { return html }
    func list(_ e: XMLElement, _ depth: Int) -> [XMLNode] {
      var number = Int(e.attribute(forName: "start")?.stringValue ?? "") ?? 1, out: [XMLNode] = []
      for case let li as XMLElement in e.children ?? [] {
        let line = XMLElement(name: "p"), nodes = li.localName == "li" ? li.children ?? [] : [li]
        // Indent with wide spaces: textutil ignores left margins.
        let indent = String(repeating: "\u{2003}", count: depth * 2 - 1)
        line.addChild(XMLNode.text(withStringValue: indent + (e.localName == "ol" ? "\(number). " : "• ")) as! XMLNode)
        number += 1
        out.append(line)
        for node in nodes {
          node.detach()
          let tag = (node as? XMLElement)?.localName ?? ""
          if tag == "ul" || tag == "ol" { out += list(node as! XMLElement, depth + 1) }
          else if tag == "p", line.childCount == 1 { for c in node.children ?? [] { c.detach(); line.addChild(c) } }
          else if ["p", "pre", "table", "blockquote", "div"].contains(tag) { out.append(node) }
          else { line.addChild(node) }
        }
      }
      return out
    }
    while let e = XML.all(doc, "ul").first ?? XML.all(doc, "ol").first {
      // Start from the outermost list so nesting depth is right.
      var outer = e, walk: XMLNode? = e
      while let w = walk { if let x = w as? XMLElement, x.localName == "ul" || x.localName == "ol" { outer = x }; walk = w.parent }
      guard let parent = outer.parent as? XMLElement else { break }
      var at = outer.index
      outer.detach()
      for node in list(outer, 1) { parent.insertChild(node, at: at); at += 1 }
    }
    if XML.all(head, "style").isEmpty {
      let style = XMLElement(name: "style", stringValue: "body{font-family:Helvetica;font-size:12px}pre,code{font-family:Menlo;font-size:11px}p{margin:0 0 8px 0}h1,h2,h3,h4{margin:14px 0 6px 0}blockquote{margin:6px 24px;color:#555}table{border-collapse:collapse}td,th{padding:3px 6px}")
      head.addChild(style)
    }
    return doc.xmlString
  }

  private static func textutil(_ from: (URL, String), to target: String, _ out: URL, _ job: Job, _ s: Source) throws {
    do {
      // -noload: never fetch images or styles a web page links to.
      try job.run("/usr/bin/textutil", ["-convert", target, "-format", from.1, "-inputencoding", "UTF-8", "-encoding", "UTF-8", "-noload", "-output", out.path, from.0.path])
    } catch is Job.ToolError { throw Failure("\(s.name) couldn't be read. It may be damaged.") }
    guard FileManager.default.fileExists(atPath: out.path) else { throw Failure("\(s.name) is damaged or isn't a document Mold can read.") }
  }

  static func html(_ s: Source, _ job: Job) throws -> String {
    switch s.format {
    case "html": return try TextFile.read(s.url)
    case "md": return page(Markdown.toHTML(try TextFile.read(s.url)), title: s.stem)
    case "txt":
      let paragraphs = try TextFile.read(s.url).components(separatedBy: "\n\n").filter { !$0.isEmpty }
      return page(paragraphs.map { "<p>" + escape($0).replacingOccurrences(of: "\n", with: "<br/>\n") + "</p>" }.joined(separator: "\n"), title: s.stem)
    case "epub": return try readEPUB(s, job)
    case "docx": return try Docx.html(unzip(s, job), title: s.stem, name: s.name)
    default:
      let out = job.temp("html")
      try textutil(input(s, job), to: "html", out, job, s)
      return try TextFile.read(out)
    }
  }

  private static func plain(_ s: Source, _ job: Job) throws -> String {
    switch s.format {
    case "txt": return try TextFile.read(s.url)
    case "pdf": return try pdfText(s, job).string
    case "pptx": return try slides(s, job)
    default:
      let out = job.temp("txt")
      try textutil(input(s, job), to: "txt", out, job, s)
      return try TextFile.read(out)
    }
  }

  private static func rich(_ s: Source, _ job: Job) throws -> NSAttributedString {
    if s.format == "rtfd", let text = try? NSAttributedString(url: s.url, options: [.documentType: NSAttributedString.DocumentType.rtfd], documentAttributes: nil) { return text }
    return try rich(input(s, job), s, job)
  }

  private static func rich(_ from: (URL, String), _ s: Source, _ job: Job) throws -> NSAttributedString {
    let rtf = job.temp("rtf")
    try textutil(from, to: "rtf", rtf, job, s)
    return try NSAttributedString(url: rtf, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil)
  }

  private static func openPDF(_ s: Source) throws -> PDFDocument {
    guard let pdf = PDFDocument(url: s.url) else { throw Failure("\(s.name) is damaged or isn't a PDF.") }
    if pdf.isLocked { throw Failure("\(s.name) is locked with a password. Save a copy without the password, then convert that.") }
    guard pdf.pageCount > 0 else { throw Failure("\(s.name) has no pages.") }
    return pdf
  }

  /// The text of a PDF. Scanned pages go through text recognition.
  private static func pdfText(_ s: Source, _ job: Job) throws -> NSAttributedString {
    let pdf = try openPDF(s), all = NSMutableAttributedString()
    for i in 0..<pdf.pageCount {
      try autoreleasepool {
        try job.check()
        guard let page = pdf.page(at: i) else { return }
        if all.length > 0 { all.append(NSAttributedString(string: "\n\n")) }
        if let text = page.attributedString, !text.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { all.append(text) }
        else { all.append(NSAttributedString(string: try Images.recognise(render(page, dpi: 200)))) }
        job.progress(Double(i + 1) / Double(pdf.pageCount))
      }
    }
    guard !all.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure("No text was found in \(s.name).") }
    return all
  }

  private static func render(_ page: PDFPage, dpi: Double) throws -> CGImage {
    let box = page.bounds(for: .cropBox), turned = page.rotation % 180 != 0
    let size = turned ? CGSize(width: box.height, height: box.width) : box.size
    let scale = min(dpi / 72, 12000 / max(size.width, size.height, 1))
    let w = max(1, Int(size.width * scale)), h = max(1, Int(size.height * scale))
    guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { throw Failure("A page in this PDF is too large to convert.") }
    c.setFillColor(CGColor(gray: 1, alpha: 1))
    c.fill(CGRect(x: 0, y: 0, width: w, height: h))
    c.scaleBy(x: scale, y: scale)
    page.draw(with: .cropBox, to: c)
    return c.makeImage()!
  }

  private static func pages(_ s: Source, _ target: String, _ job: Job) throws -> [Output] {
    let pdf = try openPDF(s), count = pdf.pageCount
    let folder = try job.tempFolder(), digits = String(count).count
    for i in 0..<count {
      try autoreleasepool {
        try job.check()
        guard let page = pdf.page(at: i) else { return }
        let number = String(format: "%0\(digits)d", i + 1)
        let frame = Images.Frame(image: try render(page, dpi: 200), properties: [kCGImagePropertyDPIWidth: 200, kCGImagePropertyDPIHeight: 200], delay: 0)
        try Images.write([frame], as: target, to: folder.appendingPathComponent("\(s.stem) \(number).\(target)"), quality: job.options.quality)
        job.progress(Double(i + 1) / Double(count))
      }
    }
    if count == 1 { return [Output(file: folder.appendingPathComponent("\(s.stem) 1.\(target)"), stem: s.stem, ext: target)] }
    return [Output(file: folder, stem: "\(s.stem) pages", ext: "")]
  }

  // MARK: Writing PDF

  static func writePDF(_ text: NSAttributedString, to url: URL, job: Job) throws {
    var paper = CGRect(x: 0, y: 0, width: 612, height: 792)
    if Locale.current.measurementSystem != .us { paper.size = CGSize(width: 595, height: 842) }
    let area = paper.insetBy(dx: 60, dy: 60)
    let storage = NSTextStorage(attributedString: text), layout = NSLayoutManager()
    storage.addLayoutManager(layout)
    guard let pdf = CGContext(url as CFURL, mediaBox: &paper, nil) else { throw Failure("Mold couldn't create the PDF.") }
    var laidOut = 0
    repeat {
      try job.check()
      let container = NSTextContainer(size: area.size)
      container.lineFragmentPadding = 0
      layout.addTextContainer(container)
      let glyphs = layout.glyphRange(for: container)
      if glyphs.length == 0, layout.numberOfGlyphs > 0 { throw Failure("Part of this document is too large to fit on a page.") }
      pdf.beginPDFPage(nil)
      pdf.translateBy(x: 0, y: paper.height)
      pdf.scaleBy(x: 1, y: -1)
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: pdf, flipped: true)
      layout.drawBackground(forGlyphRange: glyphs, at: area.origin)
      layout.drawGlyphs(forGlyphRange: glyphs, at: area.origin)
      NSGraphicsContext.restoreGraphicsState()
      pdf.endPDFPage()
      laidOut = NSMaxRange(glyphs)
    } while laidOut < layout.numberOfGlyphs
    pdf.closePDF()
  }

  static func writePDF(html: String, _ s: Source, to url: URL, job: Job) throws {
    let file = job.temp("html")
    try forSystem(html).write(to: file, atomically: true, encoding: .utf8)
    try writePDF(rich((file, "html"), s, job), to: url, job: job)
  }

  static func mergePDF(_ inputs: [Source], job: Job) throws -> [Output] {
    let merged = PDFDocument()
    for (n, s) in inputs.enumerated() {
      try job.part(n, of: inputs.count) {
        try job.check()
        var part = s.url
        if s.format != "pdf" { part = try Routes.convert([s], to: "pdf", job: job)[0].file }
        let pdf = try openPDF(Source(part, madeFrom: s))
        for i in 0..<pdf.pageCount { if let page = pdf.page(at: i) { merged.insert(page, at: merged.pageCount) } }
      }
    }
    let out = job.temp("pdf")
    guard merged.write(to: out) else { throw Failure("Mold couldn't create the PDF.") }
    return [Output(file: out, stem: inputs[0].stem + " merged", ext: "pdf")]
  }

  // MARK: EPUB and PowerPoint

  static func page(_ body: String, title: String) -> String {
    "<!DOCTYPE html>\n<html>\n<head>\n<meta charset=\"utf-8\"/>\n<title>\(escape(title))</title>\n</head>\n<body>\n\(body)\n</body>\n</html>\n"
  }
  static func escape(_ s: String) -> String {
    s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
  }

  private static func readEPUB(_ s: Source, _ job: Job) throws -> String {
    let damaged = Failure("\(s.name) is damaged or isn't an EPUB book.")
    let folder = try unzip(s, job)
    if FileManager.default.fileExists(atPath: folder.appendingPathComponent("META-INF/rights.xml").path) { throw Failure("\(s.name) is copy protected, so Mold can't convert it.") }
    guard let container = try? XML.read(folder.appendingPathComponent("META-INF/container.xml")),
      let path = XML.all(container, "rootfile").first?.attribute(forName: "full-path")?.stringValue,
      let package = inside(folder, path), let opf = try? XML.read(package) else { throw damaged }
    var files: [String: String] = [:]
    for item in XML.all(opf, "item") {
      if let id = item.attribute(forName: "id")?.stringValue { files[id] = item.attribute(forName: "href")?.stringValue }
    }
    var bodies: [String] = []
    for ref in XML.all(opf, "itemref") {
      guard let id = ref.attribute(forName: "idref")?.stringValue, let href = files[id]?.removingPercentEncoding,
        let file = inside(folder, (path as NSString).deletingLastPathComponent + "/" + href),
        let doc = try? XMLDocument(data: Data(TextFile.read(file).utf8), options: [.documentTidyHTML]),
        let body = XML.all(doc, "body").first else { continue }
      bodies.append((body.children ?? []).map { $0.xmlString }.joined())
    }
    guard !bodies.isEmpty else { throw damaged }
    return page(bodies.joined(separator: "\n<hr/>\n"), title: s.stem)
  }

  /// Resolves a path named inside a document, refusing to leave its folder.
  static func inside(_ folder: URL, _ path: String) -> URL? {
    let root = folder.resolvingSymlinksInPath().path
    let url = folder.appendingPathComponent(path).standardizedFileURL.resolvingSymlinksInPath()
    return url.path.hasPrefix(root + "/") ? url : nil
  }

  static func unzip(_ s: Source, _ job: Job) throws -> URL {
    let folder = try job.tempFolder()
    do { try job.run("/usr/bin/bsdtar", ["-x", "-f", s.url.path, "-C", folder.path]) } catch is Job.ToolError {
      throw Failure("\(s.name) is damaged or locked with a password.")
    }
    return folder
  }

  private static func epub(_ html: String, title: String) throws -> Data {
    let doc = try XMLDocument(data: Data(html.utf8), options: [.documentTidyHTML])
    for tag in ["script", "style", "link", "iframe", "img"] { XML.all(doc, tag).forEach { $0.detach() } }
    guard let body = XML.all(doc, "body").first else { throw Failure("This document is empty.") }
    let content = (body.children ?? []).map { $0.xmlString(options: [.nodeCompactEmptyElement]) }.joined()
    let head = "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n", t = escape(title)
    let xhtml = "xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\""
    var zip = ZipWriter()
    try zip.add("mimetype", "application/epub+zip", store: true)
    try zip.add("META-INF/container.xml", head + "<container version=\"1.0\" xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\"><rootfiles><rootfile full-path=\"OEBPS/book.opf\" media-type=\"application/oebps-package+xml\"/></rootfiles></container>")
    let now = ISO8601DateFormatter().string(from: Date())
    try zip.add("OEBPS/book.opf", head + "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"id\"><metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\"><dc:identifier id=\"id\">urn:uuid:\(UUID().uuidString.lowercased())</dc:identifier><dc:title>\(t)</dc:title><dc:language>\(Locale.current.language.languageCode?.identifier ?? "en")</dc:language><meta property=\"dcterms:modified\">\(now)</meta></metadata><manifest><item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/><item id=\"text\" href=\"text.xhtml\" media-type=\"application/xhtml+xml\"/></manifest><spine><itemref idref=\"text\"/></spine></package>")
    try zip.add("OEBPS/nav.xhtml", head + "<html \(xhtml)><head><title>\(t)</title></head><body><nav epub:type=\"toc\"><ol><li><a href=\"text.xhtml\">\(t)</a></li></ol></nav></body></html>")
    try zip.add("OEBPS/text.xhtml", head + "<html \(xhtml)><head><title>\(t)</title></head><body>\(content)</body></html>")
    return zip.finish()
  }

  private static func slides(_ s: Source, _ job: Job) throws -> String {
    let folder = try unzip(s, job).appendingPathComponent("ppt/slides")
    let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
      .filter { $0.pathExtension == "xml" }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    guard !files.isEmpty else { throw Failure("\(s.name) has no slides Mold can read.") }
    return try files.enumerated().map { n, file in
      let lines = XML.all(try XML.read(file), "p").map { p in XML.all(p, "t").map { $0.stringValue ?? "" }.joined() }.filter { !$0.isEmpty }
      return "## Slide \(n + 1)\n\n" + lines.joined(separator: "\n\n")
    }.joined(separator: "\n\n") + "\n"
  }
}

enum XML {
  static func read(_ url: URL) throws -> XMLDocument { try read(Data(contentsOf: url)) }
  static func read(_ data: Data) throws -> XMLDocument { try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever, .nodePreserveCDATA]) }
  /// Every descendant element with this name, whatever its namespace prefix.
  static func all(_ node: XMLNode, _ name: String) -> [XMLElement] {
    var found: [XMLElement] = []
    func walk(_ n: XMLNode) {
      if let e = n as? XMLElement, e.localName == name || e.name == name { found.append(e) }
      n.children?.forEach(walk)
    }
    walk(node)
    return found
  }
}
