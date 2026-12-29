import AppKit
import Observation
import SwiftUI

/// The checkbox under the filename when there are several files: "Apply to All".
struct CheckPill: View {
  var isOn: Bool
  var isHot: Bool
  var isPressed: Bool
  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  static let title = "Apply to All"
  /// Between this pill and the filename.
  static let gap: CGFloat = 4
  /// How far past its edge a click still counts, but not on the side of the filename.
  static let slack: CGFloat = 4
  private static let box: CGFloat = 14
  private static let spacing: CGFloat = 7
  /// The box stands a little closer to the round end than the text does, which looks even.
  private static let inset = (leading: CGFloat(11), trailing: CGFloat(14))

  /// Clicks are resolved without layout, so the label is measured once.
  static let size = CGSize(
    width: inset.leading + box + spacing + CaptionPill.width(of: title).rounded(.up) + inset.trailing, height: CaptionPill.height)

  /// Its place, measured from the centre of the hole, y down. The filename stays nearest the wheel.
  static func frame(isAbove: Bool) -> CGRect {
    let near = Caption.near + CaptionPill.height + gap
    return CGRect(x: -size.width / 2, y: isAbove ? -near - size.height : near, width: size.width, height: size.height)
  }

  /// `offset` is measured from the centre of the hole, y down.
  static func contains(_ offset: CGPoint, isAbove: Bool) -> Bool {
    let frame = frame(isAbove: isAbove)
    return frame.insetBy(dx: -slack, dy: 0).union(frame.offsetBy(dx: 0, dy: isAbove ? -slack : slack)).contains(offset)
  }

  /// On, between or right beside the two pills, where a near miss must not close the wheel.
  static func surrounds(_ offset: CGPoint, caption: CGFloat, isAbove: Bool) -> Bool {
    let half = max(caption, size.width) / 2 + slack, away = isAbove ? -offset.y : offset.y
    return abs(offset.x) <= half && away >= WheelGeometry.outerRadius && away <= WheelView.captionReach + slack
  }

  var body: some View {
    let tone = Tone(scheme, contrast), shape = RoundedRectangle(cornerRadius: CaptionPill.height / 2)
    HStack(spacing: Self.spacing) {
      ZStack {
        let edge = RoundedRectangle(cornerRadius: 4)
        edge.fill(.primary.opacity(0.07))
        edge.strokeBorder(.primary.opacity(contrast == .increased ? 1 : 0.55), lineWidth: 1)
        Tick()
          .stroke(style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
          .opacity(isOn ? 1 : 0)
          .animation(reduceMotion ? nil : WheelMotion.soft, value: isOn)
      }
      .frame(width: Self.box, height: Self.box)
      Text(Self.title).font(CaptionPill.font).fixedSize()
    }
    .foregroundStyle(isHot ? AnyShapeStyle(tone.onStrong) : AnyShapeStyle(.primary))
    .padding(.leading, Self.inset.leading)
    .padding(.trailing, Self.inset.trailing)
    .frame(width: Self.size.width, height: Self.size.height, alignment: .leading)
    .overlay { if let edge = tone.edge { shape.strokeBorder(isHot ? tone.onStrong : edge) } }
    .glassEffect(.regular.tint(isHot ? (isPressed ? tone.pressed : tone.strong) : tone.caption), in: shape)
  }

  private struct Tick: Shape {
    func path(in rect: CGRect) -> Path {
      var path = Path()
      path.addLines([CGPoint(x: 3.6, y: 7.4), CGPoint(x: 6, y: 9.9), CGPoint(x: 10.4, y: 4.3)])
      return path
    }
  }
}

extension WheelMotion {
  /// Small things that change in place.
  static let soft = Animation.easeOut(duration: 0.15)
}

/// Whether the mouse button is down on the checkbox. For the slices `WheelModel.pressed` says so.
@MainActor
@Observable
final class CheckPress { var isDown = false }

extension WheelModel {
  /// The checkbox makes way for a message of more than one line, which needs its room.
  var showsCheck: Bool { appliesToAll != nil && note.map { CaptionPill.isOneLine($0) } != false }
}
