import AppKit
import SwiftUI

/// How the green advances. It glides between the engine's uneven progress reports, never goes
/// back, and only closes the circle once every file is saved.
struct FillMotion {
  /// 0 is empty, 1 is full.
  private(set) var level = 0.0
  private var speed = 0.0
  private var clock = 0.0
  private var last: Double?
  private var finish: (time: Double, level: Double, speed: Double)?

  /// Before the finish, the green stops just short of a full circle.
  static let ceiling = 0.96
  /// How firmly the level follows progress, per second.
  private static let pull = 7.0

  mutating func advance(to progress: Double?, finishing: Bool, time: Double) {
    let step = max(time - (last ?? time), 0)
    last = time
    clock += step
    if finishing {
      close(step)
    } else {
      // Without a report yet, creep up a little to show that work is under way.
      let wanted = progress.map(WheelMotion.clamp) ?? 0.3 * (1 - exp(-clock / 3))
      follow(max(min(wanted, Self.ceiling), level), step)
    }
  }

  /// A critically damped spring, solved exactly so frame timing never changes the path.
  private mutating func follow(_ goal: Double, _ step: Double) {
    let gap = level - goal
    let drift = (speed + Self.pull * gap) * step
    let decay = exp(-Self.pull * step)
    let next = goal + (gap + drift) * decay
    speed = max((speed - Self.pull * drift) * decay, 0)
    level = min(max(next, level), Self.ceiling)
  }

  /// From wherever the level is, at the speed it has, gently to a full circle.
  private mutating func close(_ step: Double) {
    // It starts at the previous frame, so no frame stands still.
    let from = finish ?? (clock - step, level, speed)
    finish = from
    let left = 1 - from.level
    // Already fast and nearly there: arrive sooner instead of braking hard.
    let duration = min(WheelMotion.fillDuration, 3 * left / max(from.speed, 0.001))
    let t = WheelMotion.clamp((clock - from.time) / duration)
    level = from.level + left * t * t * (3 - 2 * t) + from.speed * duration * t * (1 - t) * (1 - t)
  }
}

/// Green glass that fills the slices one after another, clockwise from the top, while files
/// convert. Its lighting is painted once (see `GreenGlass`). Each display frame only moves its
/// front edge and the light on it, so neither the glass under it nor SwiftUI redraws.
struct GreenFill: NSViewRepresentable {
  /// How many slices the wheel has.
  var count: Int
  var progress: Double?
  var finishing: Bool
  var isPaused: Bool

  func makeNSView(context: Context) -> GreenFillView { GreenFillView(count: count) }

  func updateNSView(_ view: GreenFillView, context: Context) {
    view.progress = progress
    view.finishing = finishing
    view.isPaused = isPaused
    view.isDark = context.environment.colorScheme == .dark
  }

  static func dismantleNSView(_ view: GreenFillView, coordinator: ()) { view.stop() }
}

final class GreenFillView: NSView {
  var progress: Double?
  var finishing = false
  var isPaused = false { didSet { link?.isPaused = isPaused } }
  var isDark: Bool? { didSet { if isDark != oldValue { paint() } } }

  private let geometry: WheelGeometry
  /// The left side of the top slice, or 12 o'clock if the wheel is one ring.
  private let start: Double
  private var motion = FillMotion()
  private var link: CADisplayLink?
  /// Light spilling onto the grey glass ahead of the green.
  private let glow = CALayer()
  /// All slices in lit green, cut to the part that is done.
  private let green = CALayer()
  private let outline = CAShapeLayer()
  /// Light catching the front edge.
  private let front = CALayer()

  init(count: Int) {
    geometry = WheelGeometry(count: count)
    start = geometry.count == 1 ? 0 : geometry.start
    let side = WheelView.side
    super.init(frame: CGRect(x: 0, y: 0, width: side, height: side))
    wantsLayer = true
    // Nothing shows in the gaps between slices.
    let slices = CAShapeLayer()
    slices.path = Self.onLayer(geometry.pieces)
    layer?.mask = slices
    green.mask = outline
    green.addSublayer(front)
    for item in [glow, green, outline, front, slices] { item.frame = bounds }
    layer?.addSublayer(glow)
    layer?.addSublayer(green)
    draw()
  }

  @available(*, unavailable) required init?(coder: NSCoder) { nil }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func viewDidMoveToWindow() {
    stop()
    guard let window else { return }
    outline.contentsScale = window.backingScaleFactor
    layer?.mask?.contentsScale = window.backingScaleFactor
    let link = displayLink(target: self, selector: #selector(tick))
    // Every frame the display can show; the default can settle at an uneven 120 a second.
    let most = Float(window.screen?.maximumFramesPerSecond ?? 120)
    link.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, most), maximum: most, preferred: most)
    link.isPaused = isPaused
    link.add(to: .main, forMode: .common)
    self.link = link
  }

  func stop() {
    link?.invalidate()
    link = nil
  }

  @objc private func tick(_ link: CADisplayLink) {
    motion.advance(to: progress, finishing: finishing, time: link.targetTimestamp)
    draw()
    if motion.level >= 1 { stop() }
  }

  private func draw() {
    let sweep = motion.level * WheelGeometry.turn
    // The front flattens and loses its light as it reaches the end.
    let left = WheelMotion.clamp((1 - motion.level) / 0.05)
    let begun = WheelMotion.clamp(motion.level / 0.02)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    outline.path = Self.onLayer(WheelGeometry.piece(from: start, sweep: sweep, gap: 0, rounding: left))
    let turned = CATransform3DMakeRotation(-(start + sweep), 0, 0, 1)
    front.transform = turned
    front.opacity = Float(left)
    glow.transform = turned
    glow.opacity = Float(left * begun)
    CATransaction.commit()
  }

  private func paint() {
    guard let isDark else { return }
    let art = GreenGlass.art(count: geometry.count, isDark: isDark)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    green.contents = art.slices
    front.contents = art.edge
    glow.contents = art.glow
    CATransaction.commit()
  }

  /// Wheel paths have y down and start at the centre; layers have y up and start in a corner.
  private static func onLayer(_ path: Path) -> CGPath {
    let half = WheelView.side / 2
    return path.applying(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: half, ty: half)).cgPath
  }
}
