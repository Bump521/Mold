import PDFKit

/// Several files in one PDF, in the order given.
enum Combine {
  static func pdf(_ inputs: [Source], job: Job) throws -> [Output] {
    let out = job.temp("pdf"), output = Output(file: out, stem: inputs[0].stem + " combined", ext: "pdf")
    // Pictures alone go straight into the file. PDFKit would keep all of them in memory until the end.
    if inputs.allSatisfy({ $0.group == .image }) {
      try Images.writePDF(inputs, to: out, box: Documents.paper, bookmarks: true, job: job)
      return [output]
    }
    // PDFs open first: a locked one should stop the job before the slow work. All stay open until
    // the result is written, because their pages read from them.
    var parts = try inputs.map { s in s.format == "pdf" ? try job.part(s, from: 0, size: 0) { try Documents.openPDF(s) } : nil }
    let paper = parts.lazy.compactMap { $0?.page(at: 0) }.first.map(shown) ?? Documents.paper
    let made = PDFDocument(), bookmarks = PDFOutline()
    // Making PDFs of the other files is the slow part. Writing the pages out takes the rest.
    let step = 0.6 / Double(inputs.count)
    var fields = Set<String>(), read = 0.0
    for (n, s) in inputs.enumerated() {
      let size = parts[n] == nil ? step : 0
      defer { read += size }
      try job.part(s, from: read, size: size) {
        try job.check()
        let part = try parts[n] ?? Documents.openPDF(Source(asPDF(s, paper, job), madeFrom: s))
        parts[n] = part
        add(part, named: s.stem, to: made, bookmarks, &fields)
        job.progress(1)
      }
    }
    made.outlineRoot = bookmarks
    let total = Double(made.pageCount)
    var written = 0.0
    let watch = NotificationCenter.default.addObserver(forName: .PDFDocumentDidEndPageWrite, object: made, queue: nil) { _ in
      written += 1
      job.progress(read + written / total * (1 - read))
    }
    defer { NotificationCenter.default.removeObserver(watch) }
    // PDFKit can't be stopped while it writes, but its file can go at once.
    try job.whileCancellable({ try? FileManager.default.removeItem(at: job.staging) }) {
      guard made.write(to: out) else { throw Failure("Mold couldn't create the PDF.") }
    }
    withExtendedLifetime(parts) {}
    return [output]
  }

  /// The size of a page as it is seen, with its turn counted.
  private static func shown(_ page: PDFPage) -> CGSize {
    let size = page.bounds(for: .cropBox).size
    return page.rotation % 180 == 0 ? size : CGSize(width: size.height, height: size.width)
  }

  private static func asPDF(_ s: Source, _ paper: CGSize, _ job: Job) throws -> URL {
    if s.isArchive { return try Archives.comicToPDF(s, box: paper, job: job)[0].file }
    guard s.group == .image else { return try Routes.convert([s], to: "pdf", job: job)[0].file }
    let out = job.temp("pdf")
    try Images.writePDF([s], to: out, box: paper, job: job)
    return out
  }

  private static func add(_ part: PDFDocument, named name: String, to made: PDFDocument, _ bookmarks: PDFOutline, _ taken: inout Set<String>) {
    let pages = (0..<part.pageCount).compactMap(part.page), notes = pages.flatMap(\.annotations)
    // PDFKit finds the page a link or bookmark goes to when first asked. After the move it would look in the wrong file.
    for note in notes { _ = note.destination?.page; _ = (note.action as? PDFActionGoTo)?.destination.page }
    let entry = PDFOutline()
    entry.label = name
    entry.destination = pages.first.map { PDFDestination(page: $0, at: CGPoint(x: kPDFDestinationUnspecifiedValue, y: kPDFDestinationUnspecifiedValue)) }
    if let root = part.outlineRoot { copy(root, into: entry) }

    // Fields with the same name share one value, so a name from an earlier file gets a number.
    let fields = notes.filter { $0.fieldName != nil }, own = Set(fields.map { $0.fieldName! })
    var names: [String: String] = [:]
    for name in own {
      var new = name, n = 2
      while taken.contains(new) || (new != name && own.contains(new)) { new = "\(name) \(n)"; n += 1 }
      names[name] = new
    }
    taken.formUnion(names.values)
    let values = fields.map { ($0, names[$0.fieldName!], $0.buttonWidgetState, $0.widgetStringValue) }
    for page in pages { made.insert(page, at: made.pageCount) }
    // Only now: a PDF with an owner password refuses changes while the page is still in it.
    for (field, name, _, _) in values { field.fieldName = name }
    // Setting the values again makes PDFKit list the fields in the new form, without which they are dead boxes.
    // Buttons that are on come last: turning one off clears its whole group.
    for (field, _, state, value) in values.sorted(by: { $0.2.rawValue < $1.2.rawValue }) {
      if field.widgetFieldType == .button { if field.widgetControlType != .pushButtonControl { field.buttonWidgetState = state } }
      else if field.widgetFieldType != .signature { field.widgetStringValue = value }
    }
    bookmarks.insertChild(entry, at: bookmarks.numberOfChildren)
  }

  private static func copy(_ from: PDFOutline, into to: PDFOutline) {
    for child in (0..<from.numberOfChildren).compactMap(from.child) {
      let new = PDFOutline()
      new.label = child.label
      if let place = child.destination { _ = place.page; new.destination = place } else { new.action = child.action }
      copy(child, into: new)
      to.insertChild(new, at: to.numberOfChildren)
    }
  }
}
