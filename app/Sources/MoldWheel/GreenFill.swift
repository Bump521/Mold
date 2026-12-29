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
  /// How long closing the circle takes, once that has begun.
  private(set) var closing: Double?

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
    closing = duration
    let t = WheelMotion.clamp((clock - from.time) / duration)
    level = from.level + left * t * t * (3 - 2 * t) + from.speed * duration * t * (1 - t) * (1 - t)
  }
}

/// Green glass that goes round the whole donut, clockwise from the top, while files convert. Its lighting is painted once (see `GreenGlass`). Each display frame only moves its
/// front edge and the light on it, so neither the glass under it nor SwiftUI redraws.
struct GreenFill: NSViewRepresentable {
  /// How many slices the wheel had. They grow together as the green sets off.
  var count: Int
  /// The first slice's width, where it differs.
  var lead: Double?
  /// False if the slices are whole at once, without moving.
  var isJoining: Bool
  var progress: Double?
  var finishing: Bool
  var isPaused: Bool
  /// The circle starts to close, and will take this long.
  var onClosing: (Double) -> Void
  var onClosed: () -> Void

  func makeNSView(context: Context) -> GreenFillView { GreenFillView(count: count, lead: lead, isJoining: isJoining) }

  func updateNSView(_ view: GreenFillView, context: Context) {
    view.progress = progress
    view.finishing = finishing
    view.isPaused = isPaused
    view.onClosing = onClosing
    view.onClosed = onClosed
    view.isDark = context.environment.colorScheme == .dark
  }

  static func dismantleNSView(_ view: GreenFillView, coordinator: ()) { view.stop() }
}

final class GreenFillView: NSView {
  var progress: Double?
  var finishing = false
  var isPaused = false { didSet { link?.isPaused = isPaused } }
  var onClosing: ((Double) -> Void)?
  var onClosed: (() -> Void)?
  var isDark: Bool? { didSet { if isDark != oldValue { paint() } } }

  private let geometry: WheelGeometry
  /// Seconds since the slices started to grow together, or nil once they are one.
  private var joining: Double?
  private var last: Double?
  private var motion = FillMotion()
  private var link: CADisplayLink?
  /// Light spilling onto the grey glass ahead of the green.
  private let glow = CALayer()
  /// The donut in lit green, cut to the part that is done.
  private let green = CALayer()
  private let outline = CAShapeLayer()
  /// Light catching the front edge, and the edge at 12 o'clock it set off from.
  private let front = CALayer(), back = CALayer()
  /// Keeps the green and its glow inside the donut, and out of the gaps until they have closed.
  private let gaps = CAShapeLayer()

  init(count: Int, lead: Double? = nil, isJoining: Bool) {
    geometry = WheelGeometry(count: count, lead: lead)
    joining = isJoining ? 0 : nil
    let side = WheelView.ring
    super.init(frame: CGRect(x: 0, y: 0, width: side, height: side))
    wantsLayer = true
    green.mask = outline
    green.addSublayer(back)
    green.addSublayer(front)
    for item in [glow, green, outline, front, back, gaps] { item.frame = bounds }
    back.transform = CATransform3DMakeScale(-1, 1, 1)
    gaps.path = Self.onLayer(isJoining ? geometry.pieces : WheelGeometry.ring)
    layer?.mask = gaps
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
    gaps.contentsScale = window.backingScaleFactor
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

  @objc private func tick(_ link: CADisplayLink) { advance(to: link.targetTimestamp) }

  func advance(to time: Double) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    if let joining {
      let now = joining + max(time - (last ?? time), 0)
      self.joining = now < WheelMotion.turnDuration ? now : nil
      gaps.path = Self.onLayer(geometry.joined(WheelMotion.sweep(now / WheelMotion.turnDuration)))
    }
    last = time
    motion.advance(to: progress, finishing: finishing, time: time)
    draw()
    if let closing = motion.closing {
      onClosing?(closing)
      onClosing = nil
    }
    if motion.level >= 1 {
      stop()
      onClosed?()
      onClosed = nil
    }
  }

  private func draw() {
    let sweep = motion.level * WheelGeometry.turn
    // The front flattens and loses its light as it reaches the end.
    let left = WheelMotion.clamp((1 - motion.level) / 0.05)
    let begun = WheelMotion.clamp(motion.level / 0.02)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    green.opacity = Float(WheelMotion.clamp(motion.level / 0.006))
    outline.path = Self.onLayer(WheelGeometry.piece(from: 0, sweep: sweep, gap: 0, rounding: left))
    let turned = CATransform3DMakeRotation(-sweep, 0, 0, 1)
    front.transform = turned
    front.opacity = Float(left)
    back.opacity = Float(left * begun)
    glow.transform = turned
    glow.opacity = Float(left * begun)
    CATransaction.commit()
  }

  private func paint() {
    guard let isDark else { return }
    let art = GreenGlass.art(isDark: isDark)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    green.contents = art.ring
    front.contents = art.edge
    back.contents = art.edge
    glow.contents = art.glow
    CATransaction.commit()
  }

  /// Wheel paths have y down and start at the centre; layers have y up and start in a corner.
  private static func onLayer(_ path: Path) -> CGPath {
    let half = WheelView.ring / 2
    return path.applying(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: half, ty: half)).cgPath
  }
}
