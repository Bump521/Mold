import SwiftUI

/// Neutral greys only; the one colour is the green while converting. Highlights stand out by brightness and stay see-through.
struct Tone {
  /// The slice being pointed at, and the piece that circles while files are read.
  let strong: Color
  /// Text on `strong`.
  let onStrong: Color
  /// Options that are switched on, and the wheel while files are dragged over it.
  let quiet: Color

  init(_ scheme: ColorScheme) {
    let isDark = scheme == .dark
    strong = Color(white: isDark ? 0.85 : 0.2).opacity(0.8)
    onStrong = isDark ? .black : .white
    quiet = isDark ? .white.opacity(0.15) : .black.opacity(0.12)
  }
}

public struct WheelView: View {
  public static let side: CGFloat = 420

  var model: WheelModel
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorScheme) private var scheme
  @State private var opening = 0.0
  @State private var turning = 1.0
  @State private var openedAt = ContinuousClock.now

  public init(model: WheelModel) { self.model = model }

  /// Does the one-time measuring and drawing ahead of time, so the first opening starts at once.
  public static func prepare(for model: WheelModel) {
    _ = LabelFit.page(model.slices)
  }

  /// A fixed moment of the opening, for previews.
  public init(model: WheelModel, opening: Double) {
    self.model = model
    _opening = State(initialValue: opening)
  }

  public var body: some View {
    ZStack {
      if model.page == .reading {
        BusyRing(opening: opening)
        .accessibilityElement()
        .accessibilityLabel("Reading files")
      } else {
        GlassRing(
          opening: opening, turning: turning, returnedTo: model.returnedTo, slices: isConverting ? model.filling : model.slices,
          highlighted: model.highlighted, isDropTarget: model.isDropTarget, isBlank: isConverting
        )
        .accessibilityLabel(isConverting ? "Converting" : "")
        .accessibilityChildren {
          ForEach(Array(model.slices.enumerated()), id: \.offset) { index, slice in
            Button(slice.title) { model.press(index) }
              .disabled(!slice.isEnabled)
              .accessibilityAddTraits(slice.isOn ? .isSelected : [])
          }
        }
      }
      ZStack {
        if isConverting {
          GreenFill(count: model.filling.count, progress: model.progress, finishing: model.isFinishing, isPaused: !model.isOpen)
            .id(model.run)
            .transition(.asymmetric(insertion: .identity, removal: .opacity))
        }
      }
      // A fixed size, so the green stays in place while it fades out.
      .frame(width: Self.side, height: Self.side)
      .modifier(WheelScale(opening: opening))
      .animation(.easeOut(duration: WheelMotion.turnDuration), value: isConverting)
      if let text = model.caption, opening >= 1 { caption(text) }
    }
    .frame(width: Self.side, height: Self.side)
    .onChange(of: model.isOpen, initial: true) { _, open in
      if open {
        turning = 1
        openedAt = .now
        withAnimation(reduceMotion ? nil : .linear(duration: WheelMotion.openDuration)) { opening = 1 }
      } else {
        withAnimation(reduceMotion ? nil : .easeOut(duration: WheelMotion.closeDuration)) { opening = 0 }
      }
    }
    .onChange(of: model.turn) {
      // Paint the green for this many slices before it can be needed.
      if case .formats = model.page { GreenGlass.prepare(count: model.slices.count, isDark: scheme == .dark) }
      // A page set just as the wheel opens is swept in by the opening. A second animation would speed that up.
      guard model.isOpen, !reduceMotion, ContinuousClock.now - openedAt > .milliseconds(100) else { return }
      // Converting keeps the slices where they are and only clears their labels.
      guard !isConverting else { return turning = 1 }
      turning = 0
      withAnimation(.linear(duration: WheelMotion.turnDuration)) { turning = 1 }
    }
  }

  private var isConverting: Bool { model.page == .converting }

  private func caption(_ text: String) -> some View {
    Text(text)
      .font(.system(size: 13, weight: .medium, design: .rounded))
      .lineLimit(1)
      .truncationMode(.middle)
      .padding(.horizontal, 14)
      .frame(height: 32)
      .glassEffect(.regular, in: .capsule)
      .frame(maxWidth: WheelGeometry.outerRadius * 2)
      .offset(y: WheelGeometry.outerRadius + 28)
      .transition(.opacity)
  }
}

/// One piece of the donut, drawn around the middle of its frame.
struct Piece: Shape {
  var start: Double
  var sweep: Double
  var scale: Double

  func path(in rect: CGRect) -> Path {
    WheelGeometry.piece(from: start, sweep: sweep)
      .applying(CGAffineTransform(translationX: rect.midX, y: rect.midY).scaledBy(x: scale, y: scale))
  }
}

/// Every slice is its own piece of Liquid Glass; the desktop shows between them.
struct GlassRing: View, @preconcurrency Animatable {
  var opening: Double
  var turning: Double
  /// The slice this page turn shrinks into, or nil when it sweeps in a new page.
  var returnedTo: Int?
  var slices: [Slice]
  var highlighted: Int?
  var isDropTarget: Bool
  /// Slices without their labels.
  var isBlank = false

  var animatableData: AnimatablePair<Double, Double> {
    get { AnimatablePair(opening, turning) }
    set { opening = newValue.first; turning = newValue.second }
  }

  var body: some View {
    let geometry = WheelGeometry(count: slices.count)
    let scale = WheelMotion.scale(opening)
    let opened = WheelMotion.sweep(opening) * WheelGeometry.turn
    let labels = LabelFit.page(slices)
    let sweep = min(opened, WheelMotion.sweep(turning) * WheelGeometry.turn)
    let home = turning < 1 ? returnedTo.flatMap { slices.indices.contains($0) ? $0 : nil } : nil
    let returning = home.map { geometry.returning(to: $0, progress: WheelMotion.sweep(turning)) }
    // Spacing 0: neighbours stay separate buttons instead of melting together.
    GlassEffectContainer(spacing: 0) {
      ZStack {
        ForEach(Array(slices.enumerated()), id: \.offset) { index, slice in
          let passed = sweep - Double(index) * geometry.width
          if let home, let returning, opening > 0.001 {
            if let part = returning[index] {
              GlassSlice(
                slice: slice, label: labels.layouts[index],
                isHot: highlighted == index && slice.isEnabled && index != home, isDropTarget: isDropTarget, isBlank: isBlank,
                start: part.start, sweep: part.sweep,
                center: WheelGeometry.point(angle: geometry.mid(index), radius: geometry.labelRadius), scale: scale,
                shown: index == home ? WheelMotion.clamp((turning - 0.6) / 0.4) : WheelMotion.clamp((part.sweep / geometry.width - 0.45) / 0.55)
              )
              .equatable()
            }
          } else if opening > 0.001, passed > 0.02 {
            GlassSlice(
              slice: slice, label: labels.layouts[index],
              isHot: highlighted == index && slice.isEnabled, isDropTarget: isDropTarget, isBlank: isBlank,
              start: geometry.start + Double(index) * geometry.width, sweep: min(passed, geometry.width),
              center: WheelGeometry.point(angle: geometry.mid(index), radius: geometry.labelRadius), scale: scale,
              shown: WheelMotion.clamp((passed / geometry.width - 0.45) / 0.55)
            )
            .equatable()
          }
        }
        // While a page turns, the rest of the circle stays whole.
        if home == nil, turning < 1, opened - sweep > 0.02 {
          Color.clear
            .frame(width: WheelView.side, height: WheelView.side)
            .glassEffect(.regular, in: Piece(start: geometry.start + sweep, sweep: opened - sweep, scale: scale))
        }
      }
    }
  }
}

/// One button. Equatable, so slices that have finished moving are skipped.
struct GlassSlice: View, @preconcurrency Equatable {
  var slice: Slice
  var label: LabelLayout
  var isHot: Bool
  var isDropTarget: Bool
  var isBlank: Bool
  var start: Double
  var sweep: Double
  /// Where the label is centred.
  var center: CGPoint
  var scale: Double
  var shown: Double
  @Environment(\.colorScheme) private var scheme

  static func == (a: Self, b: Self) -> Bool {
    a.slice == b.slice && a.label == b.label && a.isHot == b.isHot && a.isDropTarget == b.isDropTarget && a.isBlank == b.isBlank && a.start == b.start
      && a.sweep == b.sweep && a.center == b.center && a.scale == b.scale && a.shown == b.shown
  }

  var body: some View {
    SliceLabel(slice: slice, label: label, isHot: isHot, shown: shown)
      .opacity(isBlank ? 0 : 1)
      .animation(.easeOut(duration: 0.18), value: isBlank)
      .scaleEffect(scale)
      .offset(x: center.x * scale, y: center.y * scale)
      .frame(width: WheelView.side, height: WheelView.side)
      .glassEffect(.regular.tint(tint), in: Piece(start: start, sweep: sweep, scale: scale))
  }

  private var tint: Color? {
    if isHot { return Tone(scheme).strong }
    return isDropTarget || (slice.isOn && !isBlank) ? Tone(scheme).quiet : nil
  }
}

struct SliceLabel: View {
  var slice: Slice
  var label: LabelLayout
  var isHot: Bool
  /// 0...1, as the sweep passes the middle of the slice.
  var shown: Double
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    ZStack {
      if let icon = label.icon {
        Image(nsImage: icon.image)
          .renderingMode(.template)
          .fixedSize()
          .frame(width: 0, height: 0)
          .offset(x: icon.center.x, y: icon.center.y)
      }
      ForEach(label.lines, id: \.baseline) { line in
        Text(line.text)
          .font(.system(size: label.size, weight: .semibold, design: .rounded))
          .fixedSize()
          // Puts the middle of the baseline exactly on the offset.
          .frame(width: 0, height: 0, alignment: .centerFirstTextBaseline)
          .offset(x: line.x, y: line.baseline)
      }
    }
    .foregroundStyle(isHot ? AnyShapeStyle(Tone(scheme).onStrong) : AnyShapeStyle(.primary))
    .scaleEffect(0.8 + 0.2 * shown)
    .opacity(shown * (slice.isEnabled ? 1 : 0.35))
  }
}

/// Grows and shrinks its content together with the glass.
struct WheelScale: ViewModifier, @preconcurrency Animatable {
  var opening: Double

  var animatableData: Double {
    get { opening }
    set { opening = newValue }
  }

  func body(content: Content) -> some View {
    content.scaleEffect(WheelMotion.scale(opening)).opacity(opening > 0.001 ? 1 : 0)
  }
}

/// The whole donut without buttons. While files are read, a grey piece circles round it.
struct BusyRing: View, @preconcurrency Animatable {
  var opening: Double

  var animatableData: Double {
    get { opening }
    set { opening = newValue }
  }

  var body: some View {
    let scale = opening > 0.001 ? WheelMotion.scale(opening) : 0.001
    Orbit().scaleEffect(scale)
      .frame(width: WheelView.side, height: WheelView.side)
      .glassEffect(.regular, in: Piece(start: 0, sweep: WheelGeometry.turn, scale: scale))
  }
}

/// The grey piece going round. Only its rotation changes, so the glass under it is never redrawn.
struct Orbit: View {
  @State private var angle = 0.0
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    Piece(start: 0, sweep: WheelGeometry.turn * 0.24, scale: 1)
      .fill(Tone(scheme).strong)
      .rotationEffect(.radians(angle))
      .onAppear {
        withAnimation(.linear(duration: 1.1).repeatForever(autoreverses: false)) { angle = WheelGeometry.turn }
      }
  }
}
