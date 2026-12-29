import SwiftUI

/// Where a file's picture, its place number and its name go. The same in every slot, so a picture can travel from one to the next.
@MainActor
struct OrderLayout: Equatable {
  let numberSize: CGFloat
  let numberRadius: CGFloat
  /// Where the pictures are centred, together with their names.
  let radius: CGFloat
  /// The circle every picture fits.
  let diameter: CGFloat
  /// How wide a name can be, or nil where there is only room for the picture.
  let nameWidth: CGFloat?

  static let nameSize: CGFloat = 11
  /// Between a picture and the letters under it.
  static let nameGap: CGFloat = 6
  static let lifted = 1.12

  private static var known: [[Int]: OrderLayout] = [:]

  static func of(_ slices: [Slice]) -> OrderLayout {
    let widest = slices.map { if case .place = $0.action { $0.title.count } else { 0 } }.max() ?? 1
    let key = [slices.count, widest]
    if let layout = known[key] { return layout }
    let layout = OrderLayout(files: slices.count - 1, geometry: WheelGeometry(for: slices), digits: widest)
    known[key] = layout
    return layout
  }

  private init(files: Int, geometry: WheelGeometry, digits: Int) {
    // Beyond 999 files there is no room for letters of a proper size.
    let size: CGFloat = files <= 5 ? 13 : files <= 12 ? 12 : digits < 3 ? 11 : digits == 3 ? 10 : 8
    let number = Self.box(LabelLayout(String(repeating: "8", count: digits), size: size, symbol: nil))
    let margin = min(max(geometry.width * 6, 1.5), 6)
    // As near the hole as it fits on every side of the ring. Three digits only just do.
    let near = stride(from: 71.0, to: 110, by: 1).first { radius in
      (1...max(files, 1)).allSatisfy {
        let center = WheelGeometry.point(angle: geometry.mid($0), radius: radius)
        return geometry.contains(number.offsetBy(dx: center.x, dy: center.y), in: $0, margin: min(margin, 4))
      }
    }
    numberSize = size
    numberRadius = near ?? 110
    // With more files than this a name would be cut down to a few letters.
    let named: [Int: (CGFloat, CGFloat, CGFloat)] = [2: (103, 44, 62), 3: (109, 48, 64)]
    if let (radius, diameter, name) = named[files] {
      (self.radius, self.diameter, nameWidth) = (radius, diameter, name)
      return
    }
    nameWidth = nil
    let inner = numberRadius + hypot(number.width, number.height) / 2 + 3, outer = WheelGeometry.outerRadius - max(margin, 4)
    // As far out as it goes, where the slices are widest, unless the number is in the way.
    let wide = (outer + WheelGeometry.gap / 2 + margin) / (1 + sin(geometry.width / 2))
    radius = max(wide, (inner + outer) / 2)
    diameter = 2 * (outer - radius)
  }

  /// The label of each slice: Combine, and the numbers of the files.
  static func labels(_ slices: [Slice]) -> LabelFit {
    let layout = of(slices), geometry = WheelGeometry(for: slices)
    // It has the shape of the first of six slices, or of fewer.
    let combine = LabelFit.sizes.first { LabelFit.fits(slices[0].title, size: $0, index: 0, count: min(slices.count, 6)) } ?? 10
    var layouts = [LabelLayout(slices[0].title, size: combine, symbol: nil)]
    var centers = [WheelGeometry.point(angle: 0, radius: (WheelGeometry.outerRadius + WheelGeometry.innerRadius) / 2)]
    for (index, slice) in slices.enumerated().dropFirst() {
      if let symbol = slice.symbol {
        layouts.append(LabelLayout(symbol: symbol, size: 13))
      } else {
        layouts.append(LabelLayout(slice.title, size: layout.numberSize, symbol: nil))
      }
      centers.append(WheelGeometry.point(angle: geometry.mid(index), radius: slice.symbol == nil ? layout.numberRadius : layout.radius))
    }
    return LabelFit(size: layout.numberSize, texts: slices.map(\.title), layouts: layouts, centers: centers)
  }

  /// Digits have nothing below the line.
  static func box(_ number: LabelLayout) -> CGRect {
    let box = number.boxes[0]
    return CGRect(x: box.minX, y: box.minY, width: box.width, height: number.lines[0].baseline * 2)
  }

  // MARK: Names

  private static var names: [String: LabelLayout] = [:]

  /// A name on one line. Too long, it loses its middle, so that the ending still shows.
  static func name(_ name: String, width: CGFloat) -> LabelLayout {
    let key = "\(width) \(name)"
    if let label = names[key] { return label }
    func label(_ text: String) -> LabelLayout? {
      let label = LabelLayout(text, size: nameSize, symbol: nil)
      return label.boxes[0].width <= width ? label : nil
    }
    let short = stride(from: min(name.count - 1, 40), to: 1, by: -1).lazy.map { length in
      name.prefix((length + 1) / 2).trimmingCharacters(in: .whitespaces) + "…" + name.suffix(length / 2).trimmingCharacters(in: .whitespaces)
    }
    let found = label(name) ?? short.compactMap(label).first ?? LabelLayout("…", size: nameSize, symbol: nil)
    names[key] = found
    return found
  }
}

/// Where a picture is at one moment.
struct OrderPose: Equatable, Identifiable {
  let id: [Int]
  var item: WheelOrder.Item
  /// Its slice.
  var index: Int
  var angle: Double
  /// 1 while it is in the air.
  var lift = 0.0
}

extension WheelModel {
  /// Where every picture on the ring is, or is on its way to.
  var poses: [OrderPose] {
    let order = orderPage.order, geometry = WheelGeometry(for: orderSlices)
    return order.slots.enumerated().compactMap { index, slot in
      guard case .place(let place) = slot else { return nil }
      let item = order.items[place], isLifted = item.id == order.lifted?.id
      return OrderPose(
        id: order.key(item), item: item, index: index + 1, angle: isLifted ? orderPage.angle ?? geometry.mid(index + 1) : geometry.mid(index + 1), lift: isLifted ? 1 : 0)
    }
  }
}

/// How the pictures move. Previews use the same springs.
enum OrderMotion {
  /// Making way, and settling into a slot.
  static let glide = Spring(duration: 0.3, bounce: 0.12)
  /// Close behind the pointer, and round the ring without a jump when the pointer crosses the hole.
  static let follow = Spring(duration: 0.1, bounce: 0)
}

/// The files' pictures, on top of the glass. Only they move while a file is dragged; the glass stays as it is.
struct OrderRing: View, @preconcurrency Animatable {
  var model: WheelModel
  var opening = 1.0
  var turning = 1.0
  /// While converting: how far the slices have grown together.
  var joining: Double?
  var pulse = 1.0
  /// Previews say where everything is; the app lets SwiftUI move it there.
  var fixed: [OrderPose]?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
    let slices = model.orderSlices, geometry = WheelGeometry(for: slices), layout = OrderLayout.of(slices), order = model.orderPage.order
    let shown = geometry.shown(opening: opening, turning: turning, home: model.returnedTo)
    let isStill = reduceMotion || fixed != nil, isHeld = order.lifted?.followsPointer == true
    ZStack {
      // They fade like the labels.
      if (joining ?? 0) < 0.6 {
        ForEach(fixed ?? model.poses) { pose in
          OrderPicture(
            picture: model.orderPage.pictures[pose.item.file], name: layout.nameWidth.map { OrderLayout.name(pose.item.file.deletingPathExtension().lastPathComponent, width: $0) },
            diameter: layout.diameter, isHot: joining == nil && model.highlighted == pose.index, lift: pose.lift
          )
          .scaleEffect(0.8 + 0.2 * shown[pose.index])
          .opacity(shown[pose.index])
          .modifier(OnRing(angle: pose.angle, radius: layout.radius))
          .animation(isStill ? nil : .spring(pose.lift > 0 && isHeld ? OrderMotion.follow : OrderMotion.glide), value: pose.angle)
          .zIndex(pose.item.id == order.top ? 1 : 0)
          .transition(.opacity)
        }
      }
    }
    .animation(isStill ? nil : .easeOut(duration: 0.16), value: order.offset)
    .opacity(1 - (joining ?? 0) / 0.6)
    .scaleEffect(opening > 0.001 ? WheelMotion.scale(opening) * pulse : 0.001)
    .frame(width: WheelView.ring, height: WheelView.ring)
    .accessibilityHidden(true)
  }
}

extension WheelGeometry {
  /// How much of each slice's label shows as the page turns, as in `GlassRing`.
  func shown(opening: Double, turning: Double, home: Int?) -> [Double] {
    func part(_ sweep: Double, _ index: Int) -> Double { WheelMotion.clamp((sweep / width(index) - 0.45) / 0.55) }
    if turning < 1, let home, home < count {
      return returning(to: home, progress: WheelMotion.sweep(turning)).enumerated().map { index, now in
        index == home ? WheelMotion.clamp((turning - 0.6) / 0.4) : part(now?.sweep ?? 0, index)
      }
    }
    let sweep = min(WheelMotion.sweep(opening), WheelMotion.sweep(turning)) * Self.turn
    return (0..<count).map { part(sweep - left($0) + start, $0) }
  }
}

/// Moves along the ring, always upright.
struct OnRing: ViewModifier, @preconcurrency Animatable {
  var angle: Double
  var radius: CGFloat

  var animatableData: Double {
    get { angle }
    set { angle = newValue }
  }

  func body(content: Content) -> some View {
    let place = WheelGeometry.point(angle: angle, radius: radius)
    content.offset(x: place.x, y: place.y)
  }
}

/// A file's first page, with its name under it where there is room. The two together are centred.
struct OrderPicture: View {
  var picture: Picture
  var name: LabelLayout?
  var diameter: CGFloat
  /// On the slice that is pointed at.
  var isHot: Bool
  var lift: Double
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let size = picture.size(in: diameter)
    // From the middle of the baseline up to the top of the letters.
    let letters = name.map { $0.lines[0].baseline * 2 } ?? 0
    let under = name == nil ? 0 : OrderLayout.nameGap + letters
    ZStack {
      PageImage(image: picture.drawn?.small, isIcon: picture.drawn?.isIcon == true, size: size)
        .background {
          if lift > 0 {
            RoundedRectangle(cornerRadius: PageImage.corner).fill(.black.opacity(0.4 * lift)).blur(radius: 4).offset(y: 2)
          }
        }
        .offset(y: -under / 2)
      if let line = name?.lines[0] {
        Text(line.text)
          .font(.system(size: line.size, weight: .semibold, design: .rounded))
          .foregroundStyle(isHot ? AnyShapeStyle(Tone(scheme).onStrong) : AnyShapeStyle(.primary))
          .fixedSize()
          .frame(width: 0, height: 0, alignment: .centerFirstTextBaseline)
          .offset(x: line.x, y: (size.height + under) / 2)
      }
    }
    .scaleEffect(1 + (OrderLayout.lifted - 1) * lift)
    .animation(reduceMotion ? nil : .spring(OrderMotion.glide), value: lift)
  }
}

/// A picture of a page, or a grey one until it is there.
struct PageImage: View {
  static let corner: CGFloat = 2
  var image: CGImage?
  var isIcon: Bool
  var size: CGSize

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Self.corner)
    if let image, isIcon {
      Image(decorative: image, scale: 1).resizable().frame(width: size.width, height: size.height)
    } else {
      ZStack {
        if let image { Image(decorative: image, scale: 1).resizable() } else { Rectangle().fill(.quaternary) }
      }
      .frame(width: size.width, height: size.height)
      .clipShape(shape)
      // Or a white page would melt into light glass.
      .overlay { shape.strokeBorder(.black.opacity(0.2), lineWidth: 0.5) }
    }
  }
}

/// The file pointed at, larger, in the hole.
struct HolePreview: View {
  var picture: Picture

  var body: some View {
    let size = picture.size(in: Pictures.large)
    PageImage(image: picture.drawn?.large, isIcon: picture.drawn?.isIcon == true, size: size)
      .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
      .accessibilityHidden(true)
  }
}
