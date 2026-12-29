import AppKit

/// The pages that bring files to a size: the unit, then the number, then maybe a number pad.
public enum SizePage: Equatable, Sendable {
  case units, numbers(SizeUnit), pad(SizeUnit)
}

public enum SizeStep: Equatable, Sendable {
  case open, unit(SizeUnit), number(Double), other
  /// The keys of the pad.
  case digit(Int), delete, go
}

extension WheelModel {
  /// The files a size would be for: those the wheel is asking about.
  private var filesToSize: [URL] { files }

  /// The slice that opens the pages for a size, if all the files can be brought to one.
  var resizeSlices: [Slice] {
    let files = filesToSize, known = files.compactMap { measures[$0] }
    guard known.count == files.count, !Sizing.units(for: known).isEmpty else { return [] }
    return [Slice("Resize", "arrow.up.left.and.arrow.down.right", .size(.open))]
  }

  // MARK: Slices

  func sizeSlices(_ page: SizePage) -> [Slice] {
    switch page {
    case .units:
      sizing.units.map { Slice($0.title, nil, .size(.unit($0)), detail: sizing.now($0)) }
    case .numbers(let unit):
      sizing.numbers(unit).map { Slice(unit.label($0), nil, .size(.number($0))) } + [Slice("Other…", nil, .size(.other))]
    case .pad(let unit):
      // Laid out like a clock: each digit at its own hour.
      [Slice("Resize", "arrow.right", .size(.go), isEnabled: canGo(unit))]
        + (1...10).map { Slice("\($0 % 10)", nil, .size(.digit($0 % 10))) }
        + [Slice("Delete", "delete.left", .size(.delete), isEnabled: !sizing.typed.isEmpty)]
    }
  }

  private func canGo(_ unit: SizeUnit) -> Bool { sizing.number.map { sizing.problem($0, unit) == nil } ?? false }

  func sizeTitle(_ page: SizePage) -> String {
    switch page {
    case .units: "Resize"
    case .numbers(.width), .pad(.width): "Width"
    case .numbers(.height), .pad(.height): "Height"
    case .numbers(.percent), .pad(.percent): "Percent"
    case .numbers, .pad: "File size"
    }
  }

  // MARK: The sentence

  /// The sentence under the wheel, filled in as far as the size is known, or nil where there is none.
  var sizePrompt: SizePrompt? {
    guard note == nil, case .size(let page) = page else { return nil }
    let slices = slices
    let step: SizeStep? = highlighted.flatMap {
      if slices.indices.contains($0), case .size(let step) = slices[$0].action { step } else { nil }
    }
    switch page {
    case .units:
      if case .unit(let unit) = step { return prompt(unit, isUnitOpen: true) }
      return prompt(nil, isUnitOpen: true)
    case .numbers(let unit):
      if case .number(let number) = step { return prompt(unit, SizeUnit.text(number)) }
      return prompt(unit)
    case .pad(let unit):
      return prompt(unit, sizing.typed, isTyping: true)
    }
  }

  private func prompt(_ unit: SizeUnit?, _ typed: String = "", isUnitOpen: Bool = false, isTyping: Bool = false) -> SizePrompt {
    let number = Double(typed).flatMap { $0 > 0 ? $0 : nil }
    var verb = "Resize"
    if let unit, unit.bytes != nil { verb = "Shrink" }
    if let unit, let number, sizing.problem(number, unit) == nil {
      switch sizing.change(number, unit) {
      case .shrinks: verb = "Shrink"
      case .stretches: verb = "Stretch"
      case .mixed: break
      }
    }
    let each = sizing.files.count > 1 ? " each" : ""
    return SizePrompt(
      words: "\(verb)\(each) to\(unit?.bytes == nil ? "" : " under")", number: typed, unit: unit?.title, isUnitOpen: isUnitOpen,
      isTyping: isTyping, hint: unit.flatMap { unit in number.flatMap { sizing.hint($0, unit) } })
  }

  /// Every sentence this page can show by pointing. The widest one sets the width, so the text stays put.
  var sizePrompts: [SizePrompt] {
    guard case .size(let page) = page else { return [] }
    switch page {
    case .units:
      return [prompt(nil, isUnitOpen: true)] + sizing.units.map { prompt($0, isUnitOpen: true) }
    case .numbers(let unit):
      return [prompt(unit)] + sizing.numbers(unit).map { prompt(unit, SizeUnit.text($0)) }
    case .pad(let unit):
      var prompt = prompt(unit, isTyping: true)
      guard unit.bytes == nil else { return [prompt] }
      prompt.hint = sizing.softer
      return [prompt] + ["Shrink", "Stretch"].map {
        var other = prompt
        other.words = other.words.replacingOccurrences(of: "Resize", with: $0)
        return other
      }
    }
  }

  // MARK: Actions

  func take(_ step: SizeStep, from index: Int) {
    switch step {
    case .open:
      let files = filesToSize
      sizing = Sizing(files, files.compactMap { measures[$0] })
      enter(.size(.units), from: index)
    // With nothing to offer, straight on to typing one.
    case .unit(let unit) where sizing.numbers(unit).isEmpty:
      sizing.clear()
      enter(.size(.pad(unit)), from: index)
    case .unit(let unit): enter(.size(.numbers(unit)), from: index)
    case .number(let number): resize(to: number, from: index)
    case .other:
      guard let unit = sizeUnit else { return }
      sizing.clear()
      enter(.size(.pad(unit)), from: index)
    case .digit(let digit): type("\(digit)")
    case .delete: sizing.delete()
    case .go: if let number = sizing.number { resize(to: number, from: index) }
    }
  }

  private var sizeUnit: SizeUnit? {
    switch page {
    case .size(.numbers(let unit)), .size(.pad(let unit)): unit
    default: nil
    }
  }

  private func resize(to number: Double, from index: Int) {
    guard let unit = sizeUnit else { return }
    let each = sizing.files.count > 1 && unit.bytes != nil ? " each" : ""
    convert(Pick(files: sizing.files, size: unit.size(number), title: unit.target(number) + each), from: index)
  }

  /// What one file became after a limit in bytes: "1.9 MB", and the width if it had to lose pixels.
  func outcome(of pick: Pick, _ outputs: [URL]) async -> String? {
    guard case .bytes = pick.size, pick.files.count == 1, outputs.count == 1 else { return nil }
    let converter = converter, output = outputs[0], before = measures[pick.files[0]]?.width
    return await Task.detached(priority: .userInitiated) { () -> String? in
      guard let bytes = try? FileManager.default.attributesOfItem(atPath: output.path)[.size] as? Int else { return nil }
      let size = bytes.formatted(.byteCount(style: .file))
      guard let before, let now = converter.inspect([output]).first?.measure?.width, now < before else { return size }
      return "\(size) at \(now) px wide"
    }.value
  }

  // MARK: Keys

  private func type(_ key: String) { sizing.type(key, sizeUnit ?? .width) }

  /// On the number page and the pad, digits are the number itself. Returns whether the key was one of these.
  func takeSizeKey(_ event: NSEvent) -> Bool {
    guard let unit = sizeUnit else { return false }
    let isPad = page == .size(.pad(unit))
    let isPoint = [".", ","].contains(event.characters ?? "")
    if let key = isPoint ? "." : event.digit.map(String.init) {
      guard !event.isARepeat else { return true }
      if isPad {
        type(key)
        // Or Return would press the key the pointer happens to rest on.
        highlighted = nil
      } else {
        var next = sizing
        next.clear()
        guard next.type(key, unit), let other = slices.firstIndex(where: { $0.action == .size(.other) }) else { return true }
        sizing = next
        enter(.size(.pad(unit)), from: other)
      }
      return true
    }
    guard isPad else { return false }
    switch event.keyCode {
    case 51, 117:
      sizing.delete()
      highlighted = nil
    case 36, 76:
      guard highlighted == nil else { return false }
      if !event.isARepeat { _ = press(.size(.go)) }
    default: return false
    }
    return true
  }
}
