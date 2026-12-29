import AppKit
import CoreText

/// Chooses the text size and line breaks for a page, from the real shape of each slice.
/// Every label on a page gets the same size: the largest at which they all fit.
@MainActor
struct LabelFit: Equatable {
  static let sizes: [CGFloat] = [14, 13, 12, 11, 10]
  /// The least space between the text and any edge of its slice.
  static let margin: CGFloat = 6
  /// The second line may come a little closer. macOS 26 draws icons taller, which cut "Downloads" short.
  static let detailMargin: CGFloat = 5
  /// Between the bottom of what is visible of an icon and the top of the letters.
  static let symbolGap: CGFloat = 7

  let size: CGFloat
  /// One entry per slice, with "\n" where the label wraps.
  let texts: [String]
  let layouts: [LabelLayout]
  /// Where each label is centred, from the middle of the hole.
  let centers: [CGPoint]

  private static var known: [[String]: LabelFit] = [:]

  static func page(_ slices: [Slice]) -> LabelFit {
    if slices.first?.action == .size(.go) { return pad }
    if slices.first?.action == .join { return OrderLayout.labels(slices) }
    let key = slices.map { "\($0.isOn ? "✓" : $0.isName ? "n" : $0.isChoice ? "c" : $0.symbol == nil ? "-" : "+")\($0.title)\n\($0.detail ?? "")" }
    if let fit = known[key] { return fit }
    // Any option on this page can be chosen next, so each leaves room for the checkmark.
    let isChoice = slices.contains(where: \.isOn)
    var size = sizes.last!, labels = slices.map { ($0.title, $0.detail) }
    // Files' names are cut to fit, so they don't decide the size. A smaller one shows more of them.
    let names = slices.filter(\.isName).map(\.title)
    for candidate in sizes where names.isEmpty || candidate <= 12 {
      let fitting = slices.enumerated().map { index, slice -> (String, String?)? in
        if slice.isName || slice.isChoice { return choice(slice, among: names, size: candidate, index: index, count: slices.count) }
        let title = breaks(slice.title).first {
          // The second line is cut to fit, so it never makes the titles smaller.
          fits(
            $0, size: candidate, symbol: isChoice ? LabelLayout.checkmark : slice.symbol, detail: slice.detail.map { _ in "…" },
            index: index, count: slices.count)
        }
        return title.map { ($0, slice.detail) }
      }
      if fitting.allSatisfy({ $0 != nil }) {
        size = candidate
        labels = fitting.compactMap(\.self)
        break
      }
    }
    let texts = labels.map(\.0)
    let layouts = slices.indices.map { index in
      let slice = slices[index], symbol = slice.isOn ? LabelLayout.checkmark : slice.symbol
      let detail = labels[index].1.map { cut($0, under: texts[index], size: size, symbol: symbol, index: index, count: slices.count) }
      return LabelLayout(texts[index], size: size, symbol: symbol, detail: detail)
    }
    let geometry = WheelGeometry(count: slices.count)
    let centers = slices.indices.map { WheelGeometry.point(angle: geometry.mid($0), radius: geometry.labelRadius) }
    let fit = LabelFit(size: size, texts: texts, layouts: layouts, centers: centers)
    known[key] = fit
    return fit
  }

  /// A file, or a text for several, and the format it becomes. The format is shown whole, on two lines
  /// if it has to be. A name gives way to it, but always shows enough to tell it from the others.
  private static func choice(_ slice: Slice, among names: [String], size: CGFloat, index: Int, count: Int) -> (String, String?)? {
    let details: [String?] = slice.detail.map(breaks) ?? [nil]
    for detail in details {
      if slice.isName {
        let name = cutMiddle(slice.title, among: names, detail: detail, size: size, index: index, count: count)
        if detail == nil || !name.contains("…") || name.count >= 9 { return (name, detail) }
      } else if let title = breaks(slice.title).first(where: { fits($0, size: size, detail: detail, index: index, count: count) }) {
        return (title, detail)
      }
    }
    guard size == sizes.last else { return nil }
    // Not even the smallest size shows it whole, so `cut` shortens the format.
    let least = slice.detail.map { _ in "…" }
    if slice.isName { return (cutMiddle(slice.title, among: names, detail: least, size: size, index: index, count: count), slice.detail) }
    return (breaks(slice.title).first { fits($0, size: size, detail: least, index: index, count: count) } ?? slice.title, slice.detail)
  }

  /// As much of a second line as its slice has room for, ending in "…" if some is missing.
  static func cut(_ detail: String, under text: String, size: CGFloat, symbol: String?, index: Int, count: Int) -> String {
    func fits(_ detail: String) -> Bool { Self.fits(text, size: size, symbol: symbol, detail: detail, index: index, count: count) }
    if fits(detail) { return detail }
    // No slice holds more than this many letters.
    for length in stride(from: min(detail.count - 1, 40), to: 0, by: -1) {
      let short = detail.prefix(length).trimmingCharacters(in: .whitespaces) + "…"
      if fits(short) { return short }
    }
    return "…"
  }

  /// A file's name on one line, or split where it has a gap. Too long for that, it loses its middle,
  /// so that the ending still shows. `names` are all names on the page, which must not look the same.
  static func cutMiddle(_ name: String, among names: [String] = [], detail: String? = nil, size: CGFloat, index: Int, count: Int) -> String {
    func fits(_ text: String) -> Bool { Self.fits(text, size: size, detail: detail, index: index, count: count) }
    if fits(name) { return name }
    let letters = Array(name)
    let splits = letters.indices.dropFirst().filter { " _-.".contains(letters[$0]) || " _-".contains(letters[$0 - 1]) }
      .map { (String(letters[..<$0]), String(letters[$0...]).trimmingCharacters(in: .whitespaces)) }
      .filter { !$0.0.allSatisfy(\.isWhitespace) && !$0.1.isEmpty }
      .sorted { max($0.0.count, $0.1.count) < max($1.0.count, $1.1.count) }
    if let whole = splits.lazy.map({ $0.0 + "\n" + $0.1 }).first(where: fits) { return whole }
    // No slice holds more than this many letters.
    for length in stride(from: min(name.count - 1, 60), to: 1, by: -1) {
      let head = name.prefix((length + 1) / 2), tail = name.suffix(length / 2)
      let short = head.trimmingCharacters(in: .whitespaces) + "…\n" + tail.trimmingCharacters(in: .whitespaces)
      guard fits(short) else { continue }
      let same = names.filter { $0 != name && $0.hasPrefix(head) && $0.hasSuffix(tail) }
      return same.isEmpty ? short : cutLate(name, unlike: same, fits: fits) ?? short
    }
    return "…"
  }

  /// "drum take 2 90 bpm.mp3" next to "drum take 3 90 bpm.mp3": keeps the beginning up to where they
  /// differ, and as much of the ending as there is room for. It splits at a gap or after the "…".
  private static func cutLate(_ name: String, unlike others: [String], fits: (String) -> Bool) -> String? {
    let letters = Array(name)
    var end = others.map { zip(letters, $0).prefix { $0 == $1 }.count }.max()! + 1
    while end < letters.count, letters[end - 1].isNumber, letters[end].isNumber { end += 1 }
    for length in stride(from: letters.count - end - 1, to: 2, by: -1) {
      let short = Array(String(letters[..<end]) + "…" + String(letters.suffix(length)).trimmingCharacters(in: .whitespaces))
      let splits = short.indices.dropFirst().filter { " _-".contains(short[$0]) || "_-…".contains(short[$0 - 1]) }
        .map { (String(short[..<$0]), String(short[$0...]).trimmingCharacters(in: .whitespaces)) }
        .sorted { max($0.0.count, $0.1.count) < max($1.0.count, $1.1.count) }
      if let whole = splits.lazy.map({ $0.0 + "\n" + $0.1 }).first(where: fits) { return whole }
    }
    return nil
  }

  /// The title on one line, then every way to split it in two, most even first.
  /// It splits at spaces and between joined words, as in Open|Document.
  static func breaks(_ title: String) -> [String] {
    let letters = Array(title)
    var splits: [(String, String)] = []
    for i in letters.indices.dropFirst() {
      if letters[i - 1] == " ", letters[i] != "/" {
        splits.append((String(letters[..<(i - 1)]), String(letters[i...])))
      } else if letters[i - 1].isLowercase, letters[i].isUppercase {
        splits.append((String(letters[..<i]), String(letters[i...])))
      }
    }
    splits.sort { max($0.0.count, $0.1.count) < max($1.0.count, $1.1.count) }
    return [title] + splits.map { $0.0 + "\n" + $0.1 }
  }

  static func fits(_ text: String, size: CGFloat, symbol: String? = nil, detail: String? = nil, index: Int, count: Int) -> Bool {
    LabelLayout(text, size: size, symbol: symbol, detail: detail).fits(in: index, of: WheelGeometry(count: count))
  }
}

extension Slice {
  /// One of the choices on the review page.
  fileprivate var isChoice: Bool { if case .choice = action { true } else { false } }
}

/// Where a label's icon and lines go, measured from the point they are centred on.
/// It centres what the eye sees: the ink of the icon and the capital letters, not the
/// invisible frames around them. Letters that hang below the line don't pull it off centre.
@MainActor
struct LabelLayout: Equatable {
  struct Line: Equatable {
    let text: String
    let size: CGFloat
    let x: CGFloat
    let baseline: CGFloat
    /// A smaller, quieter line.
    var isDetail = false
  }
  struct Icon: Equatable {
    let image: NSImage
    let center: CGPoint
  }

  /// Marks the chosen option. It takes the place of an icon.
  static let checkmark = "checkmark"

  private(set) var icon: Icon?
  private(set) var lines: [Line] = []
  /// Everything visible, for checking that it fits.
  private(set) var boxes: [CGRect] = []

  init(_ text: String, size: CGFloat, symbol: String?, detail: String? = nil) {
    let font = Self.font(size, .semibold)
    let titles = text.components(separatedBy: "\n")
    let lineHeight = (size * 1.2).rounded(.up)
    let drawn = symbol.flatMap { InkedSymbol.named($0, size: $0 == Self.checkmark ? 15 : 19) }
    let iconHeight = drawn.map { $0.ink.height + LabelFit.symbolGap } ?? 0
    let detailSize = max(size - 3, LabelFit.sizes.last!)
    let details = detail?.components(separatedBy: "\n") ?? [], detailLine = (detailSize * 1.2).rounded(.up)
    let detailHeight = details.isEmpty ? 0 : detailLine * CGFloat(details.count) + 1
    let top = -(iconHeight + font.capHeight + lineHeight * CGFloat(titles.count - 1) + detailHeight) / 2

    if let drawn {
      // The ink is centred; the frame goes wherever that puts it.
      icon = Icon(image: drawn.image, center: CGPoint(x: drawn.offset.x, y: top + drawn.ink.height / 2 + drawn.offset.y))
      boxes.append(CGRect(x: -drawn.ink.width / 2, y: top, width: drawn.ink.width, height: drawn.ink.height))
    }
    var baseline = top + iconHeight + font.capHeight
    for title in titles {
      add(title, font, size, baseline)
      baseline += lineHeight
    }
    baseline += 1 + detailLine - lineHeight
    for detail in details {
      add(detail, Self.font(detailSize, .medium), detailSize, baseline, isDetail: true)
      baseline += detailLine
    }
  }

  /// Whether everything visible keeps its distance from the edges of a slice.
  func fits(in index: Int, of geometry: WheelGeometry) -> Bool {
    let center = WheelGeometry.point(angle: geometry.mid(index), radius: geometry.labelRadius)
    // The second line's boxes come last.
    let firstDetail = boxes.count - lines.count(where: \.isDetail)
    return boxes.enumerated().allSatisfy { place, box in
      geometry.contains(
        box.offsetBy(dx: center.x, dy: center.y), in: index, margin: place < firstDetail ? LabelFit.margin : LabelFit.detailMargin)
    }
  }

  /// Only a symbol.
  init(symbol: String, size: CGFloat) {
    guard let drawn = InkedSymbol.named(symbol, size: size) else { return }
    icon = Icon(image: drawn.image, center: drawn.offset)
    boxes = [CGRect(x: -drawn.ink.width / 2, y: -drawn.ink.height / 2, width: drawn.ink.width, height: drawn.ink.height)]
  }

  private mutating func add(_ text: String, _ font: NSFont, _ size: CGFloat, _ baseline: CGFloat, isDetail: Bool = false) {
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
    let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
    let advance = CTLineGetTypographicBounds(line, nil, nil, nil)
    lines.append(Line(text: text, size: size, x: advance / 2 - ink.midX, baseline: baseline, isDetail: isDetail))
    boxes.append(
      CGRect(x: -ink.width / 2, y: baseline - font.capHeight, width: ink.width, height: font.capHeight - font.descender / 2))
  }

  /// The same face as `.system(size:weight:design: .rounded)`.
  static func font(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
    let font = NSFont.systemFont(ofSize: size, weight: weight)
    return font.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? font
  }
}

/// A symbol, and the part of its frame that is really drawn (y down).
@MainActor
struct InkedSymbol {
  let image: NSImage
  let ink: CGRect

  /// Where the middle of the frame goes to put the middle of the ink on a point.
  var offset: CGPoint { CGPoint(x: image.size.width / 2 - ink.midX, y: image.size.height / 2 - ink.midY) }

  private struct Key: Hashable { let name: String, size: CGFloat }
  private static var known: [Key: InkedSymbol] = [:]

  static func named(_ name: String, size: CGFloat) -> InkedSymbol? {
    let key = Key(name: name, size: size)
    if let symbol = known[key] { return symbol }
    let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: .semibold)
    guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
    else { return nil }
    image.isTemplate = true
    let scale: CGFloat = 4
    let wide = Int((image.size.width * scale).rounded(.up)), high = Int((image.size.height * scale).rounded(.up))
    var ink = CGRect(origin: .zero, size: image.size)
    if let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: wide, pixelsHigh: high, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
      let context = NSGraphicsContext(bitmapImageRep: bitmap)
    {
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = context
      image.draw(in: CGRect(x: 0, y: 0, width: wide, height: high))
      NSGraphicsContext.restoreGraphicsState()
      var left = wide, right = -1, top = high, bottom = -1
      for y in 0..<high {
        for x in 0..<wide where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.4 {
          left = min(left, x)
          right = max(right, x)
          top = min(top, y)
          bottom = max(bottom, y)
        }
      }
      if right >= left {
        ink = CGRect(
          x: CGFloat(left) / scale, y: CGFloat(top) / scale,
          width: CGFloat(right - left + 1) / scale, height: CGFloat(bottom - top + 1) / scale)
      }
    }
    let symbol = InkedSymbol(image: image, ink: ink)
    known[key] = symbol
    return symbol
  }
}
