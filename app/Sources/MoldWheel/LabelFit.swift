import AppKit
import CoreText

/// Chooses the text size and line breaks for a page, from the real shape of each slice.
/// Every label on a page gets the same size: the largest at which they all fit.
@MainActor
struct LabelFit: Equatable {
  static let sizes: [CGFloat] = [14, 13, 12, 11, 10, 9]
  /// The least space between the text and any edge of its slice.
  static let margin: CGFloat = 6
  /// Between the bottom of what is visible of an icon and the top of the letters.
  static let symbolGap: CGFloat = 7

  let size: CGFloat
  /// One entry per slice, with "\n" where the label wraps.
  let texts: [String]
  let layouts: [LabelLayout]

  private static var known: [[String]: LabelFit] = [:]

  static func page(_ slices: [Slice]) -> LabelFit {
    let key = slices.map { ($0.symbol == nil ? "-" : "+") + $0.title }
    if let fit = known[key] { return fit }
    var size = sizes.last!, texts = slices.map(\.title)
    for candidate in sizes {
      let fitting = slices.enumerated().map { index, slice in
        breaks(slice.title).first {
          fits($0, size: candidate, symbol: slice.symbol, index: index, count: slices.count)
        }
      }
      if !fitting.contains(nil) {
        size = candidate
        texts = fitting.compactMap(\.self)
        break
      }
    }
    let fit = LabelFit(
      size: size, texts: texts, layouts: zip(texts, slices).map { LabelLayout($0, size: size, symbol: $1.symbol) })
    known[key] = fit
    return fit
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

  static func fits(_ text: String, size: CGFloat, symbol: String? = nil, index: Int, count: Int) -> Bool {
    let geometry = WheelGeometry(count: count)
    let center = WheelGeometry.point(angle: geometry.mid(index), radius: geometry.labelRadius)
    return LabelLayout(text, size: size, symbol: symbol).boxes.allSatisfy {
      geometry.contains($0.offsetBy(dx: center.x, dy: center.y), in: index, margin: margin)
    }
  }
}

/// Where a label's icon and lines go, measured from the point they are centred on.
/// It centres what the eye sees: the ink of the icon and the capital letters, not the
/// invisible frames around them. Letters that hang below the line don't pull it off centre.
@MainActor
struct LabelLayout: Equatable {
  struct Line: Equatable {
    let text: String
    let x: CGFloat
    let baseline: CGFloat
  }
  struct Icon: Equatable {
    let image: NSImage
    let center: CGPoint
  }

  let size: CGFloat
  private(set) var icon: Icon?
  private(set) var lines: [Line] = []
  /// Everything visible, for checking that it fits.
  private(set) var boxes: [CGRect] = []

  init(_ text: String, size: CGFloat, symbol: String?) {
    self.size = size
    let font = Self.font(size)
    let titles = text.components(separatedBy: "\n")
    let lineHeight = (size * 1.2).rounded(.up)
    let drawn = symbol.flatMap(Self.symbol)
    let iconHeight = drawn.map { $0.ink.height + LabelFit.symbolGap } ?? 0
    let top = -(iconHeight + font.capHeight + lineHeight * CGFloat(titles.count - 1)) / 2

    if let drawn {
      let (image, ink) = drawn
      // The ink is centred; the frame goes wherever that puts it.
      icon = Icon(
        image: image,
        center: CGPoint(x: image.size.width / 2 - ink.midX, y: top + image.size.height / 2 - ink.minY))
      boxes.append(CGRect(x: -ink.width / 2, y: top, width: ink.width, height: ink.height))
    }
    for (index, title) in titles.enumerated() {
      let line = CTLineCreateWithAttributedString(NSAttributedString(string: title, attributes: [.font: font]))
      let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
      let advance = CTLineGetTypographicBounds(line, nil, nil, nil)
      let baseline = top + iconHeight + font.capHeight + lineHeight * CGFloat(index)
      lines.append(Line(text: title, x: advance / 2 - ink.midX, baseline: baseline))
      boxes.append(
        CGRect(x: -ink.width / 2, y: baseline - font.capHeight, width: ink.width, height: font.capHeight - font.descender / 2))
    }
  }

  /// The same face as `.system(size:weight:.semibold, design: .rounded)`.
  private static func font(_ size: CGFloat) -> NSFont {
    let font = NSFont.systemFont(ofSize: size, weight: .semibold)
    return font.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? font
  }

  private static var symbols: [String: (image: NSImage, ink: CGRect)] = [:]

  /// The icon, and the part of its frame that is really drawn (y down).
  private static func symbol(_ name: String) -> (image: NSImage, ink: CGRect)? {
    if let known = symbols[name] { return known }
    let configuration = NSImage.SymbolConfiguration(pointSize: 19, weight: .semibold)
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
    symbols[name] = (image, ink)
    return (image, ink)
  }
}
