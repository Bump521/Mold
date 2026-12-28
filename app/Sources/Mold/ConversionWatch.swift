import Foundation
import MoldWheel
import Observation

/// What a conversion is doing, as the menu bar and quitting need to know it.
enum Activity: Equatable {
  case idle
  /// nil while there is no fraction to show.
  case converting(Double?)
  /// The files are saved; only the wheel's animation is left.
  case finishing
}

/// Follows the wheel's conversions, also while the wheel is closed.
@MainActor
final class ConversionWatch {
  private(set) var activity = Activity.idle
  /// Called on every change.
  var onChange: (Activity) -> Void = { _ in }
  /// Called when a conversion ends on its results: when it is done, or was stopped after saving something.
  var onEnd: () -> Void = {}
  private let model: WheelModel

  init(model: WheelModel) { self.model = model }

  func start() {
    let now = withObservationTracking {
      Self.activity(of: model)
    } onChange: { [weak self] in
      // This arrives just before the change, so look once it has been made.
      Task { @MainActor in self?.start() }
    }
    guard now != activity else { return }
    activity = now
    onChange(now)
    // Stopped before anything was saved, it goes back to the formats instead.
    if now == .idle, model.page == .done { onEnd() }
  }

  /// Reads only what matters now, so the wheel's other changes cost nothing here.
  static func activity(of model: WheelModel) -> Activity {
    guard model.page == .converting else { return .idle }
    return model.isFinishing ? .finishing : .converting(model.progress)
  }
}
