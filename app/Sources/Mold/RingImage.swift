import AppKit

/// The ring in the menu bar. It fills clockwise from the top while Mold converts.
enum RingImage {
  /// The full ring, which is also what a finished conversion ends on.
  case full
  /// Filled up to this step.
  case filling(Int)
  /// Converting without a number to show: the ring in even pieces. It stands still, because
  /// anything moving in the menu bar would keep the Mac busy.
  case unknown

  /// About one step for each pixel round the ring on a sharp display. Smaller ones can't be seen.
  static let steps = 64
  private static let radius: CGFloat = 5.25
  private static let width: CGFloat = 4

  init(_ activity: Activity) {
    switch activity {
    case .idle, .finishing: self = .full
    case .converting(nil): self = .unknown
    case .converting(let fraction?): self = .filling(Int(min(max(fraction, 0), 1) * Double(Self.steps)))
    }
  }

  /// For VoiceOver.
  var value: String {
    switch self {
    case .full: ""
    case .filling(let step): "Converting, \(step * 100 / Self.steps)%"
    case .unknown: "Converting"
    }
  }

  /// A template, so macOS colors it for a light or dark menu bar.
  var image: NSImage {
    let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { [self] rect in
      let center = NSPoint(x: rect.midX, y: rect.midY)
      func stroke(from start: CGFloat, turn: CGFloat, opacity: CGFloat = 1) {
        let path = NSBezierPath()
        path.appendArc(withCenter: center, radius: Self.radius, startAngle: 90 - start * 360, endAngle: 90 - (start + turn) * 360, clockwise: true)
        path.lineWidth = Self.width
        NSColor.black.withAlphaComponent(opacity).setStroke()
        path.stroke()
      }
      switch self {
      case .full: Self.strokeCircle(center, opacity: 1)
      case .filling(let step):
        Self.strokeCircle(center, opacity: 0.3)
        if step == Self.steps { Self.strokeCircle(center, opacity: 1) } else if step > 0 {
          stroke(from: 0, turn: CGFloat(step) / CGFloat(Self.steps))
        }
      case .unknown:
        let pieces = 6
        for piece in 0..<pieces { stroke(from: (CGFloat(piece) + 0.11) / CGFloat(pieces), turn: 0.78 / CGFloat(pieces)) }
      }
      return true
    }
    image.isTemplate = true
    return image
  }

  private static func strokeCircle(_ center: NSPoint, opacity: CGFloat) {
    let ring = NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    ring.lineWidth = width
    NSColor.black.withAlphaComponent(opacity).setStroke()
    ring.stroke()
  }
}

extension RingImage: Equatable {}
