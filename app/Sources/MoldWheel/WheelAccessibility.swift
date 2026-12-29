import AppKit
import SwiftUI

/// What VoiceOver finds in the wheel: a group with the page's title, holding a button for each
/// slice, the checkbox under the wheel, and a button for the hole.
struct WheelAccessibility: ViewModifier {
  var model: WheelModel

  func body(content: Content) -> some View {
    content
      .accessibilityElement()
      // The frame would follow the glass otherwise, which starts out tiny and hides the slices.
      .contentShape(.accessibility, Rectangle())
      .accessibilityLabel(model.pageTitle)
      .accessibilityValue(model.news ?? "", isEnabled: model.news != nil)
      .accessibilityChildren { WheelElements(model: model) }
      .accessibilityAction(.escape) { model.back() }
  }
}

/// Only described to VoiceOver, never drawn. Each element has the shape of what it stands for,
/// so VoiceOver's frame and the pointer find it at its real place on the ring.
private struct WheelElements: View {
  var model: WheelModel

  var body: some View {
    let slices = model.slices
    let geometry = WheelGeometry(count: slices.count)
    ZStack {
      ForEach(Array(slices.enumerated()), id: \.offset) { index, slice in
        let label = WheelGeometry.point(angle: geometry.mid(index), radius: geometry.labelRadius)
        // The box round a narrow slice reaches over its neighbours, so on the number pad it is a spot round the digit.
        let place = slices.count > WheelModel.maxSlices
          ? AnyShape(Spot(center: label)) : AnyShape(Piece(start: geometry.start + Double(index) * geometry.width, sweep: geometry.width, scale: 1))
        let frame = place.path(in: .zero).boundingRect
        Button(slice.title) { act { model.press(index) } }
          .accessibilityLabel(slice.spokenTitle)
          .accessibilityValue(slice.spokenValue ?? "", isEnabled: slice.spokenValue != nil)
          .accessibilityAddTraits(slice.isOn ? .isSelected : [])
          .disabled(!slice.isEnabled)
          .frame(width: WheelView.ring, height: WheelView.ring)
          .contentShape(.accessibility, place)
          // The middle of a wide slice's frame can be in the hole.
          .accessibilityActivationPoint(CGPoint(x: label.x - frame.minX, y: label.y - frame.minY))
      }
      if model.page == .converting { ConversionProgress(model: model) }
      if model.showsCheck, let isOn = model.appliesToAll {
        let place = CheckPill.frame(isAbove: model.isCaptionAbove)
        Toggle(CheckPill.title, isOn: Binding(get: { isOn }, set: { _ in act { model.toggleCheck() } }))
          .toggleStyle(.checkbox)
          .frame(width: place.width, height: place.height)
          .contentShape(.accessibility, Rectangle())
          .offset(y: place.midY)
      }
      if let title = model.hole.title {
        Button(title) { act { model.back() } }
          .frame(width: WheelGeometry.innerRadius * 2, height: WheelGeometry.innerRadius * 2)
          .contentShape(.accessibility, Circle())
      }
    }
    .frame(width: WheelView.side, height: WheelView.side)
  }

  /// VoiceOver waits for a button to finish, and a file picker would keep it waiting.
  private func act(_ action: @escaping @MainActor () -> Void) {
    let turn = model.turn
    RunLoop.main.perform(inModes: [.common]) {
      MainActor.assumeIsolated { if model.turn == turn { action() } }
    }
  }
}

private struct Spot: Shape {
  var center: CGPoint

  func path(in rect: CGRect) -> Path {
    Path(ellipseIn: CGRect(x: rect.midX + center.x, y: rect.midY + center.y, width: 0, height: 0).insetBy(dx: -24, dy: -24))
  }
}

extension Slice {
  /// Symbols such as ⌃ don't read well.
  fileprivate var spokenTitle: String {
    if case .setShortcut(let shortcut) = action { shortcut.spokenName }
    else if case .size = action { title.replacingOccurrences(of: "px", with: "pixels") }
    else { title }
  }

  /// What the slice stands at, or why its file failed.
  fileprivate var spokenValue: String? {
    if case .error(let failure) = action { failure.message } else { detail }
  }
}

private struct ConversionProgress: View {
  var model: WheelModel

  var body: some View {
    // Steps of 5 percent: VoiceOver may read out every change.
    let progress = model.progress.map { ($0 * 20 + 0.001).rounded(.down) / 20 }
    ProgressView(value: progress)
      .accessibilityLabel("Progress")
      .accessibilityValue(Text(progress ?? 0, format: .percent), isEnabled: progress != nil)
      .accessibilityAddTraits(.updatesFrequently)
      .frame(width: WheelView.ring, height: WheelView.ring)
      .contentShape(.accessibility, Piece(start: 0, sweep: WheelGeometry.turn, scale: 1))
  }
}

extension WheelModel.Hole {
  /// What the button in the hole is called, or nil when there is none.
  var title: String? {
    switch self {
    case .empty: nil
    case .back: "Back"
    case .stop: "Stop"
    case .close: "Close"
    }
  }
}

extension WheelModel {
  /// The text under the wheel, where the page's title doesn't say it already.
  fileprivate var news: String? {
    let text = caption.flatMap { pageTitle.contains($0) ? nil : $0 }
    let parts = [text, note == nil ? position : nil].compactMap(\.self)
    return parts.isEmpty ? nil : parts.joined(separator: ", ")
  }

  /// The file the page is about when it is one of several: "drum take 3.mp3, 2 of 5".
  fileprivate var place: String? {
    guard note == nil, let caption, let position else { return nil }
    return "\(caption), \(position)"
  }
}

/// Tells VoiceOver what changed: a new page, a message, the end of a conversion.
/// While the wheel is closed the notification does that.
@MainActor
final class WheelSpeaker {
  private struct Moment: Sendable {
    var turn: Int, run: Int, page: WheelModel.Page, title: String, news: String?, note: String?, typed: String, ending: String, isOpen: Bool
    var place: String?, caption: String?, isForAll: Bool?

    @MainActor init(_ model: WheelModel) {
      turn = model.turn
      run = model.run
      page = model.page
      title = model.pageTitle
      news = model.news
      note = model.note
      typed = model.sizing.typed
      ending = model.wasStopped ? "Conversion stopped" : model.outputs.isEmpty ? "Conversion failed" : "Conversion finished"
      isOpen = model.isOpen
      place = model.place
      caption = model.caption
      isForAll = model.appliesToAll
    }
  }

  var say: (String, NSAccessibilityPriorityLevel) -> Void = { _, _ in }
  private var last: Moment?
  /// The last conversion whose results were shown. Coming back to them is no news.
  private var shownRun = 0
  private var listening: Task<Void, Never>?

  init(_ model: WheelModel) {
    listening = Task { [weak self, model] in
      // One moment for everything that changes together, so a page and its message are one sentence.
      for await moment in Observations({ Moment(model) }) {
        guard let self else { return }
        heard(moment)
      }
    }
  }

  deinit { listening?.cancel() }

  private func heard(_ now: Moment) {
    defer {
      last = now
      if now.page == .done { shownRun = now.run }
    }
    // A wheel that has just opened is read out by VoiceOver itself, as any new window is.
    guard let last, last.isOpen, now.isOpen else { return }
    if now.turn == last.turn, let isForAll = now.isForAll, let before = last.isForAll, isForAll != before {
      // The checkbox itself is read out by VoiceOver. This is what it now stands for.
      if let text = now.place ?? now.caption { say(text, .medium) }
    } else if let note = now.note {
      say(note, .high)
    } else if now.turn != last.turn, let place = now.place, let caption = now.caption {
      // The file first, because that is what changed. The title doesn't have to name it again.
      let name = " for \(caption)"
      say("\(place). \(now.title.hasSuffix(name) ? String(now.title.dropLast(name.count)) : now.title)", .medium)
    } else if now.turn == last.turn, now.typed != last.typed, let news = now.news {
      say(news, .high)
    } else if now.turn != last.turn {
      let hasEnded = now.page == .done && now.run != shownRun
      let title = hasEnded ? now.ending : now.title
      say([title, now.news].compactMap(\.self).joined(separator: ". "), hasEnded ? .high : .medium)
    }
  }
}
