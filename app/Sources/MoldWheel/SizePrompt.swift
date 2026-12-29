import SwiftUI

/// "Shrink to under [25] MB": a sentence with blanks that fill in as the size is picked.
struct SizePrompt: Equatable {
  var words: String
  /// Empty while the number is open.
  var number = ""
  /// nil while the unit is open.
  var unit: String?
  /// The unit is still being chosen, so it stands in a blank too.
  var isUnitOpen = false
  /// The blank leaves room for every number that can be typed.
  var isTyping = false
  /// A quieter second line.
  var hint: String?

  /// The sentence as VoiceOver reads it.
  var spoken: String {
    let blanks = [number, unit ?? ""].map { $0.isEmpty ? "blank" : $0 }
    let sentence = "\(words) \(blanks[0] == blanks[1] ? "blank" : blanks.joined(separator: blanks[1] == "%" ? "" : " "))"
    return [sentence, hint].compactMap(\.self).joined(separator: ". ").replacingOccurrences(of: "px", with: "pixels")
  }
}

/// The sentence, where the wheel's other text goes.
struct SizeCaption: View {
  var prompt: SizePrompt
  /// Everything it can say on this page.
  var all: [SizePrompt]
  var isAbove: Bool

  var body: some View {
    SizePill(prompt: prompt, all: all)
      .frame(width: WheelGeometry.outerRadius * 2, height: Caption.room, alignment: isAbove ? .bottom : .top)
      .offset(y: (Caption.near + Caption.room / 2) * (isAbove ? -1 : 1))
  }
}

/// Looks like `CaptionPill`.
struct SizePill: View {
  var prompt: SizePrompt
  var all: [SizePrompt]
  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 16), tone = Tone(scheme, contrast)
    ZStack(alignment: .top) {
      ZStack { ForEach(all.indices, id: \.self) { SizeText(prompt: all[$0]) } }
        .frame(height: 0)
        .hidden()
      SizeText(prompt: prompt)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 8)
    .overlay { if let edge = tone.edge { shape.strokeBorder(edge) } }
    .glassEffect(.regular.tint(tone.caption), in: shape)
  }
}

private struct SizeText: View {
  var prompt: SizePrompt
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    let quiet = contrast == .increased ? 1 : 0.75
    VStack(spacing: 5) {
      HStack(spacing: 5) {
        Text(prompt.words).fontWeight(.medium).fixedSize().opacity(quiet)
        HStack(spacing: prompt.unit == "%" && !prompt.isUnitOpen ? 2 : 5) {
          blank(prompt.number, width: prompt.isTyping ? 66 : 48)
          if prompt.isUnitOpen { blank(prompt.unit ?? "", width: 60) } else { Text(prompt.unit ?? "").fontWeight(.semibold).fixedSize() }
        }
      }
      .font(.system(size: 13, design: .rounded))
      if let hint = prompt.hint {
        Text(hint).font(.system(size: 11, weight: .medium, design: .rounded)).fixedSize().opacity(quiet)
      }
    }
  }

  private func blank(_ text: String, width: CGFloat) -> some View {
    Text(text.isEmpty ? " " : text)
      .fontWeight(.semibold)
      .monospacedDigit()
      .fixedSize()
      .padding(.horizontal, 6)
      .frame(minWidth: width)
      // Reaches past the line without making it taller.
      .background { RoundedRectangle(cornerRadius: 6).fill(.primary.opacity(contrast == .increased ? 0.3 : 0.14)).padding(.vertical, -2) }
  }
}

extension LabelFit {
  /// The number pad: big digits, and symbols alone for its other two keys.
  static let pad: LabelFit = {
    let keys = ["arrow.right"] + (1...10).map { "\($0 % 10)" } + ["delete.left"], size: CGFloat = 19, geometry = WheelGeometry(count: keys.count)
    return LabelFit(
      size: size, texts: keys,
      layouts: keys.map { Int($0) == nil ? LabelLayout(symbol: $0, size: size) : LabelLayout($0, size: size, symbol: nil) },
      centers: keys.indices.map { WheelGeometry.point(angle: geometry.mid($0), radius: geometry.labelRadius) })
  }()
}
