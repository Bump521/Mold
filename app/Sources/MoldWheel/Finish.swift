import AppKit
import SwiftUI

/// How the donut ends a conversion: it draws in as the circle closes, springs out past its size
/// and settles, while green sparks fly off the rim.
enum Pop {
  /// The size it draws in to.
  static let squeezed = 0.94
  /// Drawing in takes the last part of closing the circle.
  static let squeezeDuration = 0.22
  static let duration = 0.55

  static func squeeze(closingIn duration: Double) -> Animation {
    let own = min(squeezeDuration, duration)
    return .easeInOut(duration: own).delay(duration - own)
  }

  /// How far from `squeezed` back to full size, `time` after the circle closed. It starts at speed,
  /// so it goes about as far past full size as it was drawn in.
  static func progress(_ time: Double) -> Double {
    guard time < duration else { return 1 }
    let pull = 17.0, damping = 0.52, speed = 46.0
    let swing = pull * (1 - damping * damping).squareRoot()
    let wave = cos(swing * time) + (damping * pull - speed) / swing * sin(swing * time)
    // Whatever little swing is left at the end is taken out evenly.
    let left = exp(-damping * pull * time) * wave * (1 - pow(time / duration, 4))
    return 1 - left
  }
}

struct PopAnimation: CustomAnimation {
  func animate<V: VectorArithmetic>(value: V, time: TimeInterval, context: inout AnimationContext<V>) -> V? {
    time < Pop.duration ? value.scaled(by: Pop.progress(time)) : nil
  }
}

/// One spark: thrown off the rim and a little upwards, slowed by the air, pulled down, gone in well under a second.
struct Spark {
  var angle: Double
  var speed: Double
  var size: Double
  var life: Double

  static let count = 48
  /// Sparks are gone before they reach the edge of the window.
  static let reach = WheelView.side / 2
  private static let drag = 4.2, gravity = 820.0, lift = 90.0

  static func burst(seed: Int) -> [Spark] {
    var random = Dice(state: UInt64(truncatingIfNeeded: seed) &* 0x9E37_79B9_7F4A_7C15 &+ 1)
    return (0..<count).map { index in
      let spread = Double.random(in: -1.2...1.2, using: &random)
      return Spark(
        angle: (Double(index) + 0.5 + spread) / Double(count) * WheelGeometry.turn, speed: .random(in: 110...390, using: &random),
        size: .random(in: 2.5...7.5, using: &random), life: .random(in: 0.42...0.78, using: &random))
    }
  }

  /// Measured from the wheel's centre, y down.
  func position(at time: Double) -> CGPoint {
    let slowed = (1 - exp(-Self.drag * time)) / Self.drag
    let start = WheelGeometry.point(angle: angle, radius: WheelGeometry.outerRadius * Pop.squeezed - size)
    let way = WheelGeometry.point(angle: angle, radius: 1)
    return CGPoint(x: start.x + way.x * speed * slowed, y: start.y + (way.y * speed - Self.lift) * slowed + Self.gravity / Self.drag * (time - slowed))
  }

  func opacity(at time: Double) -> Double {
    guard time >= 0, time < life else { return 0 }
    let place = position(at: time)
    let room = Self.reach - size - max(abs(place.x), abs(place.y))
    let old = WheelMotion.clamp((time / life - 0.35) / 0.65)
    return (1 - old * old) * WheelMotion.clamp(room / 22)
  }

  private struct Dice: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
      state &+= 0x9E37_79B9_7F4A_7C15
      var z = state
      z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
      z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
      return z ^ (z >> 31)
    }
  }
}

/// The sparks of one finished conversion. Each display frame only moves small layers.
struct Sparks: NSViewRepresentable {
  var seed: Int
  var isShown: Bool
  var onEnd: () -> Void

  func makeNSView(context: Context) -> SparksView { SparksView(seed: seed, isDark: context.environment.colorScheme == .dark) }
  func updateNSView(_ view: SparksView, context: Context) {
    view.onEnd = onEnd
    view.isHidden = !isShown
  }
  static func dismantleNSView(_ view: SparksView, coordinator: ()) { view.stop() }
}

final class SparksView: NSView {
  var onEnd: (() -> Void)?
  private let sparks: [Spark]
  private let dots: [CALayer]
  private var began: Double?
  private var link: CADisplayLink?

  init(seed: Int, isDark: Bool) {
    sparks = Spark.burst(seed: seed)
    let picture = GreenGlass.art(isDark: isDark).spark
    dots = sparks.map { spark in
      let dot = CALayer()
      dot.contents = picture
      // Half of the picture is the glow around the spark.
      dot.bounds = CGRect(x: 0, y: 0, width: spark.size * 2, height: spark.size * 2)
      dot.opacity = 0
      return dot
    }
    super.init(frame: CGRect(x: 0, y: 0, width: WheelView.side, height: WheelView.side))
    wantsLayer = true
    for dot in dots { layer?.addSublayer(dot) }
  }

  @available(*, unavailable) required init?(coder: NSCoder) { nil }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func viewDidMoveToWindow() {
    stop()
    guard let window else { return }
    let link = displayLink(target: self, selector: #selector(tick))
    let most = Float(window.screen?.maximumFramesPerSecond ?? 120)
    link.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, most), maximum: most, preferred: most)
    link.add(to: .main, forMode: .common)
    self.link = link
  }

  func stop() {
    link?.invalidate()
    link = nil
  }

  @objc private func tick(_ link: CADisplayLink) { advance(to: link.targetTimestamp) }

  func advance(to time: Double) {
    let from = began ?? time
    began = from
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for (spark, dot) in zip(sparks, dots) {
      let place = spark.position(at: time - from)
      dot.position = CGPoint(x: bounds.midX + place.x, y: bounds.midY - place.y)
      dot.opacity = Float(spark.opacity(at: time - from))
    }
    CATransaction.commit()
    guard sparks.allSatisfy({ time - from >= $0.life }) else { return }
    stop()
    onEnd?()
    onEnd = nil
  }
}
