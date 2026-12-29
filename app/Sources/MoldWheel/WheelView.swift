import SwiftUI

/// Neutral greys only; the one colour is the green while converting. Highlights stand out by brightness and stay see-through.
struct Tone {
  /// The slice being pointed at, and the piece that circles while files are read.
  let strong: Color
  /// The same slice while the mouse button is held down on it.
  let pressed: Color
  /// Text on `strong`.
  let onStrong: Color
  /// Options that are switched on, and the wheel while files are dragged over it.
  let quiet: Color
  /// Makes small glass as dark as the slices, or white text over a white desktop is hard to read.
  let caption: Color?
  /// The symbol in the hole, and the thin edge that keeps it readable on any desktop.
  let hole: Color
  let holeEdge: Color
  /// The edge of a slice, only with Increase Contrast.
  let edge: Color?

  init(_ scheme: ColorScheme, _ contrast: ColorSchemeContrast = .standard) {
    let isDark = scheme == .dark, isIncreased = contrast == .increased
    strong = Color(white: isDark ? (isIncreased ? 1 : 0.85) : (isIncreased ? 0 : 0.2)).opacity(isIncreased ? 0.95 : 0.8)
    pressed = Color(white: isDark ? 0.66 : (isIncreased ? 0.3 : 0.05)).opacity(isIncreased ? 0.95 : 0.85)
    onStrong = isDark ? .black : .white
    quiet = isDark ? .white.opacity(isIncreased ? 0.3 : 0.13) : .black.opacity(isIncreased ? 0.25 : 0.12)
    caption = isDark ? Color(white: isIncreased ? 0 : 0.2).opacity(isIncreased ? 0.6 : 0.4) : nil
    hole = Color(white: isDark ? (isIncreased ? 1 : 0.72) : (isIncreased ? 0 : 0.28))
    holeEdge = Color(white: isDark ? 0 : 1).opacity(isIncreased ? 1 : 0.5)
    edge = isIncreased ? Color(white: isDark ? 1 : 0).opacity(0.7) : nil
  }
}

public struct WheelView: View {
  /// The window: the wheel, the text above or below it, and the shadow of that text.
  public nonisolated static let side: CGFloat = 480
  /// The drawing area of the wheel itself, in the middle of the window.
  static let ring: CGFloat = 420
  /// How far the text can reach from the wheel's centre. With less room than this under it, it goes above.
  public static let captionReach: CGFloat = 230

  var model: WheelModel
  private let checkPress: CheckPress
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorScheme) private var scheme
  @State private var opening = 0.0
  @State private var turning = 1.0
  /// 1 when the slices have grown together for converting.
  @State private var joining = 0.0
  /// The size of the donut as a conversion finishes: drawn in, then popping out.
  @State private var pulse = 1.0
  /// The conversion whose sparks are flying.
  @State private var sparking: Int?
  @State private var openedAt = ContinuousClock.now

  public init(model: WheelModel) { self.init(model: model, checkPress: CheckPress()) }

  init(model: WheelModel, checkPress: CheckPress) {
    self.model = model
    self.checkPress = checkPress
  }

  /// Does the one-time measuring and drawing ahead of time, so the first opening starts at once.
  public static func prepare(for model: WheelModel) {
    _ = LabelFit.page(model.slices)
    _ = LabelFit.pad
    HoleSymbol.prepare()
  }

  /// A fixed moment of the opening, for previews.
  init(model: WheelModel, opening: Double, checkPress: CheckPress = CheckPress()) {
    self.init(model: model, checkPress: checkPress)
    _opening = State(initialValue: opening)
  }

  public var body: some View {
    let ring = isConverting ? model.filling : model.slices
    return ZStack {
      if model.page == .reading {
        BusyRing(opening: opening)
      } else {
        GlassRing(
          opening: opening, turning: turning, returnedTo: model.returnedTo, slices: ring,
          highlighted: model.highlighted, pressed: model.pressed, isDropTarget: model.isDropTarget, joining: isConverting ? joining : nil, pulse: pulse
        )
        if ring.first?.action == .join {
          OrderRing(model: model, opening: opening, turning: turning, joining: isConverting ? joining : nil, pulse: pulse)
        }
      }
      ZStack {
        if isConverting {
          GreenFill(
            count: ring.count, lead: WheelGeometry(for: ring).lead, isJoining: !reduceMotion, progress: model.progress, finishing: model.isFinishing, isPaused: !model.isOpen,
            onClosing: squeeze, onClosed: pop
          )
            .id(model.run)
            .transition(.asymmetric(insertion: .identity, removal: .opacity))
        }
      }
      // A fixed size, so the green stays in place while it fades out.
      .frame(width: Self.ring, height: Self.ring)
      .modifier(WheelScale(opening: opening, pulse: pulse))
      .animation(.easeOut(duration: WheelMotion.turnDuration), value: isConverting)
      // The preview of a file takes the arrow's place.
      HoleSymbol(hole: model.pointedFile == nil ? model.hole : .empty).modifier(WheelScale(opening: opening))
      if let file = model.pointedFile?.file { HolePreview(picture: model.orderPage.pictures[file]).modifier(WheelScale(opening: opening)) }
      if let sparking {
        Sparks(seed: sparking, isShown: model.isOpen) { self.sparking = nil }
          .frame(width: Self.side, height: Self.side)
          .id(sparking)
          .accessibilityHidden(true)
      }
      Pills(model: model, checkPress: checkPress, isShown: opening >= 1)
    }
    .frame(width: Self.side, height: Self.side)
    .modifier(WheelAccessibility(model: model))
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
      // Paint the green before it can be needed.
      if case .formats = model.page { GreenGlass.prepare(isDark: scheme == .dark) }
      if isConverting {
        turning = 1
        joining = 0
        return withAnimation(reduceMotion ? nil : .linear(duration: WheelMotion.turnDuration)) { joining = 1 }
      }
      joining = 0
      // The rest of the finish was skipped.
      if pulse < 1 { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { pulse = 1 } }
      // A page set just as the wheel opens is swept in by the opening. A second animation would speed that up.
      guard model.isOpen, !reduceMotion, ContinuousClock.now - openedAt > .milliseconds(100) else { return }
      turning = 0
      withAnimation(.linear(duration: WheelMotion.turnDuration)) { turning = 1 }
    }
  }

  private var isConverting: Bool { model.page == .converting }

  /// The circle only closes when every file was saved, so nothing else ends in a pop.
  private func squeeze(closingIn duration: Double) {
    guard isConverting, !reduceMotion else { return }
    withAnimation(Pop.squeeze(closingIn: duration)) { pulse = Pop.squeezed }
  }

  private func pop() {
    guard isConverting, !reduceMotion else { return }
    withAnimation(Animation(PopAnimation())) { pulse = 1 }
    sparking = model.run
  }
}

/// What stands under or above the wheel: the text, and past it the checkbox.
private struct Pills: View {
  var model: WheelModel
  var checkPress: CheckPress
  var isShown: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let soft = reduceMotion ? nil : WheelMotion.soft, isForOne = model.position != nil
    ZStack {
      if isShown, let prompt = model.sizePrompt {
        SizeCaption(prompt: prompt, all: model.sizePrompts, isAbove: model.isCaptionAbove).transition(.opacity)
      } else if isShown, let text = model.caption {
        Caption(text: text, position: model.note == nil ? model.position : nil, isSentence: isMessage, isAbove: model.isCaptionAbove)
          // One name fades into the other. A pill changing its width would cut the names on the way.
          .id(isForOne)
          .transition(.opacity)
      }
    }
    .animation(soft, value: isForOne)
    ZStack {
      if isShown, model.showsCheck, let isOn = model.appliesToAll {
        CheckPill(isOn: isOn, isHot: model.isCheckHighlighted, isPressed: checkPress.isDown)
          .offset(y: CheckPill.frame(isAbove: model.isCaptionAbove).midY)
          .transition(.opacity)
      }
    }
    // Not when it makes way for a message, which would show through it.
    .animation(soft, value: model.appliesToAll != nil)
  }

  /// Whether the text is a message to read, not a file's name.
  private var isMessage: Bool {
    if model.note != nil { return true }
    return switch model.page {
    case .done: model.outputs.isEmpty || model.outcome != nil
    case .settings, .shortcuts, .errors: true
    default: false
    }
  }
}

/// The text under or above the wheel. It grows away from the wheel.
struct Caption: View {
  var text: String
  var position: String?
  var isSentence: Bool
  var isAbove: Bool

  /// From the wheel's centre to the near side of the text.
  static let near = WheelGeometry.outerRadius + 12
  /// What is left for it in the window.
  static let room = WheelView.captionReach - near

  var body: some View {
    CaptionPill(text: text, position: position, isSentence: isSentence)
      .frame(width: WheelGeometry.outerRadius * 2, height: Self.room, alignment: isAbove ? .bottom : .top)
      .offset(y: (Self.near + Self.room / 2) * (isAbove ? -1 : 1))
  }
}

struct CaptionPill: View {
  var text: String
  /// Which of several files the text names. It is never cut.
  var position: String?
  /// Sentences wrap, up to three lines. Names stay on one line and lose their middle, so the ending still shows.
  var isSentence: Bool
  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast

  static let font = Font.system(size: 13, weight: .medium, design: .rounded)
  /// With one line of text.
  static let height: CGFloat = 32
  private static let padding: CGFloat = 14, spacing: CGFloat = 8

  static func width(of text: String) -> CGFloat {
    (text as NSString).size(withAttributes: [.font: LabelLayout.font(13, .medium)]).width
  }

  /// How wide the pill is with this text on one line.
  static func width(_ text: String, position: String?) -> CGFloat {
    min(width(of: text) + (position.map { spacing + width(of: $0) } ?? 0) + padding * 2, WheelGeometry.outerRadius * 2)
  }

  /// With a little to spare, so that drawing it never needs a second line after all.
  static func isOneLine(_ text: String) -> Bool {
    !text.contains("\n") && width(of: text) + 2 <= WheelGeometry.outerRadius * 2 - padding * 2
  }

  var body: some View {
    // One line makes a capsule; more lines keep the same corners.
    let shape = RoundedRectangle(cornerRadius: Self.height / 2), tone = Tone(scheme, contrast)
    HStack(spacing: Self.spacing) {
      Text(text)
        .multilineTextAlignment(.center)
        .lineLimit(isSentence ? 3 : 1)
        .truncationMode(isSentence ? .tail : .middle)
      if let position {
        Text(position)
          .opacity(contrast == .increased ? 1 : 0.7)
          .fixedSize()
          .layoutPriority(1)
      }
    }
    .font(Self.font)
    .padding(.horizontal, Self.padding)
    .padding(.vertical, 8)
    .overlay { if let edge = tone.edge { shape.strokeBorder(edge) } }
    .glassEffect(.regular.tint(tone.caption), in: shape)
  }
}

/// What a click in the hole does: a faint arrow back or a cross, straight on the desktop.
struct HoleSymbol: View {
  var hole: WheelModel.Hole
  @State private var isHovered = false
  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast

  private static let size: CGFloat = 17

  /// Measures the symbols before they are needed.
  static func prepare() {
    for name in [WheelModel.Hole.back, .close].compactMap(name(for:)) { _ = InkedSymbol.named(name, size: size) }
  }

  var body: some View {
    let tone = Tone(scheme, contrast)
    ZStack {
      if let name = Self.name(for: hole), let symbol = InkedSymbol.named(name, size: Self.size) {
        Image(nsImage: symbol.image)
          .renderingMode(.template)
          .offset(x: symbol.offset.x, y: symbol.offset.y)
          .id(name)
          .transition(.opacity)
      }
    }
    .foregroundStyle(tone.hole)
    .shadow(color: tone.holeEdge, radius: 0.5)
    .shadow(color: scheme == .dark ? .black : .white, radius: 1)
    .opacity(isHovered || contrast == .increased ? 1 : 0.85)
    .frame(width: WheelGeometry.innerRadius * 2, height: WheelGeometry.innerRadius * 2)
    .contentShape(.circle)
    .onHover { isHovered = $0 }
    .animation(.easeOut(duration: WheelMotion.turnDuration), value: hole)
  }

  static func name(for hole: WheelModel.Hole) -> String? {
    switch hole {
    case .empty: nil
    case .back: "chevron.backward"
    case .stop, .close: "xmark"
    }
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

/// Every slice is its own piece of Liquid Glass; the desktop shows between them. Only while files convert are they one.
struct GlassRing: View, @preconcurrency Animatable {
  var opening: Double
  var turning: Double
  /// The slice this page turn shrinks into, or nil when it sweeps in a new page.
  var returnedTo: Int?
  var slices: [Slice]
  var highlighted: Int?
  var pressed: Int?
  var isDropTarget: Bool
  /// While converting: how far the slices have grown together into one ring.
  var joining: Double?
  var pulse = 1.0

  var animatableData: AnimatablePair<AnimatablePair<Double, Double>, AnimatablePair<Double, Double>> {
    get { AnimatablePair(AnimatablePair(opening, turning), AnimatablePair(joining ?? 0, pulse)) }
    set {
      opening = newValue.first.first
      turning = newValue.first.second
      if joining != nil { joining = newValue.second.first }
      pulse = newValue.second.second
    }
  }

  var body: some View {
    if let joining {
      JoinedRing(slices: slices, joining: joining, scale: opening > 0.001 ? WheelMotion.scale(opening) * pulse : 0.001)
    } else {
      ring
    }
  }

  private var ring: some View {
    let geometry = WheelGeometry(for: slices)
    let scale = WheelMotion.scale(opening) * pulse
    let opened = WheelMotion.sweep(opening) * WheelGeometry.turn
    let labels = LabelFit.page(slices)
    let sweep = min(opened, WheelMotion.sweep(turning) * WheelGeometry.turn)
    let home = turning < 1 ? returnedTo.flatMap { slices.indices.contains($0) ? $0 : nil } : nil
    let returning = home.map { geometry.returning(to: $0, progress: WheelMotion.sweep(turning)) }
    // Spacing 0: neighbours stay separate buttons instead of melting together.
    return GlassEffectContainer(spacing: 0) {
      ZStack {
        ForEach(Array(slices.enumerated()), id: \.offset) { index, slice in
          let passed = sweep - geometry.left(index) + geometry.start, width = geometry.width(index)
          if let home, let returning, opening > 0.001 {
            if let part = returning[index] {
              GlassSlice(
                slice: slice, label: labels.layouts[index],
                isHot: highlighted == index && slice.isEnabled && index != home, isPressed: pressed == index, isDropTarget: isDropTarget,
                start: part.start, sweep: part.sweep,
                center: labels.centers[index], scale: scale,
                shown: index == home ? WheelMotion.clamp((turning - 0.6) / 0.4) : WheelMotion.clamp((part.sweep / width - 0.45) / 0.55)
              )
              .equatable()
            }
          } else if opening > 0.001, passed > 0.02 {
            GlassSlice(
              slice: slice, label: labels.layouts[index],
              isHot: highlighted == index && slice.isEnabled, isPressed: pressed == index, isDropTarget: isDropTarget,
              start: geometry.left(index), sweep: min(passed, width),
              center: labels.centers[index], scale: scale,
              shown: WheelMotion.clamp((passed / width - 0.45) / 0.55)
            )
            .equatable()
          }
        }
        // While a page turns, the rest of the circle stays whole.
        if home == nil, turning < 1, opened - sweep > 0.02 {
          Color.clear
            .frame(width: WheelView.ring, height: WheelView.ring)
            .glassEffect(.regular, in: Piece(start: geometry.start + sweep, sweep: opened - sweep, scale: scale))
        }
      }
    }
  }
}

/// The slices as one piece of glass while files convert: the gaps close and the labels fade.
struct JoinedRing: View {
  var slices: [Slice]
  var joining: Double
  var scale: Double
  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    let geometry = WheelGeometry(for: slices), labels = LabelFit.page(slices)
    let shape = Joined(geometry: geometry, progress: WheelMotion.sweep(joining), scale: scale)
    ZStack {
      if joining < 0.6 {
        ForEach(Array(slices.enumerated()), id: \.offset) { index, slice in
          let center = labels.centers[index]
          SliceLabel(slice: slice, label: labels.layouts[index], isHot: false, shown: 1)
            .offset(x: center.x, y: center.y)
        }
        .opacity(1 - joining / 0.6)
        .scaleEffect(scale)
      }
    }
    .frame(width: WheelView.ring, height: WheelView.ring)
    .overlay { if let edge = Tone(scheme, contrast).edge { shape.stroke(edge) } }
    .glassEffect(.regular, in: shape)
  }

  struct Joined: Shape {
    var geometry: WheelGeometry
    var progress: Double
    var scale: Double

    func path(in rect: CGRect) -> Path {
      geometry.joined(progress).applying(CGAffineTransform(translationX: rect.midX, y: rect.midY).scaledBy(x: scale, y: scale))
    }
  }
}

/// One button. Equatable, so slices that have finished moving are skipped.
struct GlassSlice: View, @preconcurrency Equatable {
  var slice: Slice
  var label: LabelLayout
  var isHot: Bool
  var isPressed: Bool
  var isDropTarget: Bool
  var start: Double
  var sweep: Double
  /// Where the label is centred.
  var center: CGPoint
  var scale: Double
  var shown: Double
  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast

  static func == (a: Self, b: Self) -> Bool {
    a.slice == b.slice && a.label == b.label && a.isHot == b.isHot && a.isPressed == b.isPressed && a.isDropTarget == b.isDropTarget && a.start == b.start
      && a.sweep == b.sweep && a.center == b.center && a.scale == b.scale && a.shown == b.shown
  }

  var body: some View {
    SliceLabel(slice: slice, label: label, isHot: isHot, shown: shown)
      .scaleEffect(scale)
      .offset(x: center.x * scale, y: center.y * scale)
      .frame(width: WheelView.ring, height: WheelView.ring)
      .overlay { if let edge = tone.edge { Piece(start: start, sweep: sweep, scale: scale).stroke(isHot ? tone.onStrong : edge) } }
      .glassEffect(.regular.tint(tint), in: Piece(start: start, sweep: sweep, scale: scale))
  }

  private var tone: Tone { Tone(scheme, contrast) }

  private var tint: Color? {
    if isHot { return isPressed ? tone.pressed : tone.strong }
    return isDropTarget || slice.isOn || slice.isMain ? tone.quiet : nil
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
          .font(.system(size: line.size, weight: line.isDetail ? .medium : .semibold, design: .rounded))
          .opacity(line.isDetail ? (isHot ? 0.95 : 0.8) : 1)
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
  var pulse = 1.0

  var animatableData: AnimatablePair<Double, Double> {
    get { AnimatablePair(opening, pulse) }
    set { opening = newValue.first; pulse = newValue.second }
  }

  func body(content: Content) -> some View {
    content.scaleEffect(WheelMotion.scale(opening) * pulse).opacity(opening > 0.001 ? 1 : 0)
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
      .frame(width: WheelView.ring, height: WheelView.ring)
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
