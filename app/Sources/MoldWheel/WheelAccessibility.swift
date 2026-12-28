import SwiftUI

/// What VoiceOver finds in the wheel.
struct WheelAccessibility: ViewModifier {
  var model: WheelModel

  func body(content: Content) -> some View {
    content
      .accessibilityElement()
      .accessibilityLabel(model.page == .reading ? "Reading files" : model.page == .converting ? "Converting" : "")
      .accessibilityChildren {
        ForEach(Array(model.slices.enumerated()), id: \.offset) { index, slice in
          Button(slice.title) { model.press(index) }
            .disabled(!slice.isEnabled)
            .accessibilityAddTraits(slice.isOn ? .isSelected : [])
        }
      }
  }
}
