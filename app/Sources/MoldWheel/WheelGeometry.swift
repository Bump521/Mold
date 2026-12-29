import CoreGraphics
import SwiftUI

/// All wheel maths. Angles are clockwise from 12 o'clock, in radians, y down.
public struct WheelGeometry: Sendable, Equatable {
  public static let outerRadius: CGFloat = 150
  public static let innerRadius: CGFloat = 60
  public static let gap: CGFloat = 4
  /// Small enough that the rim and the hole still read as true circles.
  public static let outerCorner: CGFloat = 7
  public static let innerCorner: CGFloat = 3
  public static let turn = 2 * Double.pi

  public var count: Int
  /// The width of the first slice where it is wider than the others, which then share the rest of the circle evenly.
  public var lead: Double?

  public init(count: Int, lead: Double? = nil) {
    self.count = max(count, 1)
    self.lead = count > 1 ? lead : nil
  }

  /// The width of every slice, except of a `lead`.
  public var width: Double { lead.map { (Self.turn - $0) / Double(count - 1) } ?? Self.turn / Double(count) }

  public func width(_ index: Int) -> Double { index == 0 ? lead ?? width : width }

  /// The first slice is centred on 12 o'clock.
  public var start: Double { -width(0) / 2 }

  /// Where a slice begins, clockwise.
  public func left(_ index: Int) -> Double { index == 0 ? start : start + width(0) + Double(index - 1) * width }

  public func mid(_ index: Int) -> Double { index == 0 ? 0 : left(index) + width / 2 }

  /// How far out labels are centred. Wide slices use the middle of the band. Narrow ones use
  /// their centre of area, a little further out because they taper towards the hole.
  public var labelRadius: CGFloat {
    let outer = Self.outerRadius, inner = Self.innerRadius
    let half = width / 2
    let area = 2 / 3 * (pow(outer, 3) - pow(inner, 3)) / (pow(outer, 2) - pow(inner, 2)) * sin(half) / half
    return max((outer + inner) / 2, area)
  }

  /// `offset` is measured from the centre of the hole.
  public func slice(at offset: CGPoint) -> Int? {
    let distance = hypot(offset.x, offset.y)
    guard distance >= Self.innerRadius, distance <= Self.outerRadius else { return nil }
    var angle = atan2(Double(offset.x), Double(-offset.y)) - start
    angle = angle.truncatingRemainder(dividingBy: Self.turn)
    if angle < 0 { angle += Self.turn }
    guard angle >= width(0) else { return 0 }
    return min(1 + Int((angle - width(0)) / width), count - 1)
  }

  /// Where an arrow key leads: round the ring by the shorter way, one slice at a time, or straight
  /// across from the far side. It stays where no slice lies further that way. From nowhere it picks
  /// the slice in that direction.
  func slice(from current: Int?, toward angle: Double, enabled: [Bool]) -> Int? {
    /// The way from a slice to the arrow's direction, positive for clockwise.
    func turn(_ index: Int) -> Double { atan2(sin(angle - mid(index)), cos(angle - mid(index))) }
    let step = 0.001
    let others = enabled.indices.filter { enabled[$0] && $0 != current }
    // Of two that are equally close, the upper one.
    let nearest = others.min {
      let a = abs(turn($0)), b = abs(turn($1))
      return abs(a - b) > step ? a < b : cos(mid($0)) > cos(mid($1)) + step
    }
    guard let current, enabled.indices.contains(current) else { return nearest }
    let away = abs(turn(current))
    var next = nearest
    if away < .pi - step {
      let way = turn(current) > 0 ? 1 : -1
      next = (1..<max(count, 2)).lazy.map { ((current + way * $0) % count + count) % count }.first { enabled[$0] }
    }
    guard let next else { return current }
    let gain = away - abs(turn(next))
    // With the ring's two halves an arrow sideways is no closer to either, so it goes to the other one.
    return gain > step || (gain > -step && away > .pi / 2 - step) ? next : current
  }

  /// Whether a box lies inside a slice, at least `margin` from all four of its edges.
  func contains(_ box: CGRect, in index: Int, margin: CGFloat) -> Bool {
    let nearest = hypot(max(box.minX, min(0, box.maxX)), max(box.minY, min(0, box.maxY)))
    guard nearest >= Self.innerRadius + margin else { return false }
    for x in [box.minX, box.maxX] {
      for y in [box.minY, box.maxY] {
        let distance = hypot(x, y)
        guard distance <= Self.outerRadius - margin else { return false }
        guard count > 1 else { continue }
        let turned = atan2(Double(x), Double(-y)) - mid(index)
        let away = width(index) / 2 - abs(atan2(sin(turned), cos(turned)))
        guard away >= .pi / 2 || distance * sin(away) >= Self.gap / 2 + margin else { return false }
      }
    }
    return true
  }

  /// A page going back into the slice that opened it. At 0 that slice is the whole circle; it
  /// shrinks evenly from the far side to its own place at 1, uncovering the other slices.
  /// Gives what shows of each slice, nil for nothing yet.
  func returning(to home: Int, progress: Double) -> [(start: Double, sweep: Double)?] {
    let cover = (Self.turn - width(home)) / 2 * (1 - WheelMotion.clamp(progress))
    return (0..<count).map { index in
      let left = left(index), width = width(index)
      guard index != home else { return (left - cover, width + 2 * cover) }
      // Measured clockwise from the right side of `home`.
      let from = left - self.left(home) - self.width(home) + (index < home ? Self.turn : 0)
      let low = max(from, cover), high = min(from + width, Self.turn - self.width(home) - cover)
      return high - low > 0.02 ? (left + low - from, high - low) : nil
    }
  }

  /// All slices together.
  var pieces: Path {
    var path = Path()
    for index in 0..<count { path.addPath(Self.piece(from: left(index), sweep: width(index))) }
    return path
  }

  /// The slices growing together into the whole donut. At 0 they are separate. The gaps close from
  /// the hole out to the rim, and at 1 they are gone.
  func joined(_ progress: Double) -> Path {
    if progress <= 0 { return pieces }
    if progress >= 1 || count == 1 { return Self.ring }
    let outer = Self.outerRadius, inner = Self.innerRadius
    /// How long the gaps still are, from the rim in.
    let length = (outer - inner) * (1 - progress)
    // The last bit of a gap is a dimple in the rim that flattens out.
    let size = min(length / 9.5, 1)
    let half = Self.gap / 2 * size, c = Self.outerCorner * size
    let corner = Double(asin((half + c) / (outer - c)))
    func at(_ angle: Double, _ radius: CGFloat) -> CGPoint { CGPoint(x: cos(angle) * radius, y: sin(angle) * radius) }
    var path = Path()
    func arc(_ center: CGPoint, _ radius: CGFloat, _ from: Double, _ to: Double, back: Bool = false) {
      path.addArc(center: center, radius: radius, startAngle: .radians(from), endAngle: .radians(to), clockwise: back)
    }
    for index in 0..<count {
      let a = left(index) - .pi / 2, b = a + width(index)
      arc(.zero, outer, a + corner, b - corner)
      arc(at(b - corner, outer - c), c, b - corner, b + .pi / 2)
      arc(at(b, outer - length + half), half, b - .pi / 2, b - 1.5 * .pi, back: true)
      arc(at(b + corner, outer - c), c, b - .pi / 2, b + corner)
    }
    path.closeSubpath()
    path.move(to: CGPoint(x: inner, y: 0))
    path.addArc(center: .zero, radius: inner, startAngle: .radians(Self.turn), endAngle: .zero, clockwise: true)
    path.closeSubpath()
    return path
  }

  public static func isHole(_ offset: CGPoint) -> Bool {
    hypot(offset.x, offset.y) < innerRadius
  }

  public static func point(angle: Double, radius: CGFloat) -> CGPoint {
    CGPoint(x: sin(angle) * radius, y: -cos(angle) * radius)
  }

  /// The whole donut: two true circles, the inner one reversed so it cuts the hole.
  public static var ring: Path {
    var path = Path()
    path.addArc(center: .zero, radius: outerRadius, startAngle: .zero, endAngle: .radians(turn), clockwise: false)
    path.closeSubpath()
    path.move(to: CGPoint(x: innerRadius, y: 0))
    path.addArc(center: .zero, radius: innerRadius, startAngle: .radians(turn), endAngle: .zero, clockwise: true)
    path.closeSubpath()
    return path
  }

  /// A piece of the donut: even gaps from the hole to the rim, with rounded corners.
  /// `rounding` goes from 1, the usual corners, to 0, square ones.
  public static func piece(from start: Double, sweep: Double, gap: CGFloat = gap, rounding: CGFloat = 1) -> Path {
    if sweep >= turn - 0.0001 { return ring }
    let outer = outerRadius, inner = innerRadius, half = gap / 2
    // Shrink the corners while a piece is still too thin for them.
    let s = CGFloat(sin(min(sweep, .pi) / 2))
    let room = s < 0.999 ? (inner * s - half) / (1 - s) : outerCorner
    guard sweep > 0, room > 0.01 else { return Path() }
    let c = min(outerCorner * rounding, room), d = min(innerCorner * rounding, room)

    let a = start - .pi / 2, b = start + sweep - .pi / 2
    let outerTurn = Double(asin((half + c) / (outer - c)))
    let innerTurn = Double(asin((half + d) / (inner + d)))
    func at(_ angle: Double, _ radius: CGFloat) -> CGPoint {
      CGPoint(x: cos(angle) * radius, y: sin(angle) * radius)
    }
    var path = Path()
    func arc(_ center: CGPoint, _ radius: CGFloat, _ from: Double, _ to: Double, back: Bool = false) {
      path.addArc(center: center, radius: radius, startAngle: .radians(from), endAngle: .radians(to), clockwise: back)
    }
    arc(.zero, outer, a + outerTurn, b - outerTurn)
    arc(at(b - outerTurn, outer - c), c, b - outerTurn, b + .pi / 2)
    arc(at(b - innerTurn, inner + d), d, b + .pi / 2, b - innerTurn + .pi)
    arc(.zero, inner, b - innerTurn, a + innerTurn, back: true)
    arc(at(a + innerTurn, inner + d), d, a + innerTurn + .pi, a + 1.5 * .pi)
    arc(at(a + outerTurn, outer - c), c, a - .pi / 2, a + outerTurn)
    path.closeSubpath()
    return path
  }

  /// Where the wheel's centre goes: on the cursor, moved only as far as needed to stay on screen.
  public static func center(cursor: CGPoint, visible: CGRect, margin: CGFloat = 8) -> CGPoint {
    let reach = outerRadius + margin
    // Windows sit on whole points; rounding here keeps the hole centred on the cursor.
    let cursor = CGPoint(x: cursor.x.rounded(), y: cursor.y.rounded())
    guard visible.width >= reach * 2, visible.height >= reach * 2 else { return cursor }
    return CGPoint(
      x: min(max(cursor.x, visible.minX + reach), visible.maxX - reach).rounded(),
      y: min(max(cursor.y, visible.minY + reach), visible.maxY - reach).rounded()
    )
  }

  /// Where a window of this size goes to be centred on the wheel and stay on the wheel's screen.
  public static func origin(of size: CGSize, around center: CGPoint, visible: CGRect) -> CGPoint {
    // A window too big for the screen keeps its top left corner in view.
    CGPoint(
      x: max(min(center.x - size.width / 2, visible.maxX - size.width), visible.minX).rounded(),
      y: min(max(center.y - size.height / 2, visible.minY), visible.maxY - size.height).rounded()
    )
  }
}

/// Opening motion, as a function of linear time 0...1.
public enum WheelMotion {
  public static let openDuration = 0.32
  public static let turnDuration = 0.28
  public static let closeDuration = 0.16
  /// The green's last stretch round the circle once the files are saved.
  public static let fillDuration = 0.42
  /// From then until the results show. The donut pops out in it.
  public static let popPause = 0.13

  /// Grows from almost nothing, and is full size by half way. From then on finished
  /// slices do not change, so each frame only redraws the leading edge.
  public static func scale(_ t: Double) -> Double { 0.03 + 0.97 * (1 - pow(1 - clamp(t * 2), 3)) }
  /// Travels round the circle.
  public static func sweep(_ t: Double) -> Double {
    let t = clamp(t)
    return t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
  }
  public static func clamp(_ x: Double) -> Double { min(max(x, 0), 1) }
}
