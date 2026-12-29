import Foundation

/// What a size is given in.
public enum SizeUnit: CaseIterable, Sendable {
  case gigabytes, megabytes, kilobytes, width, height, percent

  var title: String {
    switch self {
    case .gigabytes: "GB"
    case .megabytes: "MB"
    case .kilobytes: "KB"
    case .width: "px wide"
    case .height: "px tall"
    case .percent: "%"
    }
  }

  /// Decimal, as Finder counts. nil for the units that aren't about bytes.
  var bytes: Double? {
    switch self {
    case .gigabytes: 1e9
    case .megabytes: 1e6
    case .kilobytes: 1e3
    default: nil
    }
  }

  /// "0.5 GB" is a size people ask for. Half a pixel isn't.
  var takesFractions: Bool { self == .gigabytes || self == .megabytes }

  /// The numbers people ask for most. 25 MB is the limit of most mail.
  fileprivate var usual: [Double] {
    switch self {
    case .gigabytes: [1, 2, 4, 8]
    case .megabytes: [1, 2, 5, 10, 25, 50, 100, 250, 500]
    case .kilobytes: [20, 50, 100, 200, 500, 750]
    case .width: [640, 800, 1080, 1280, 1920, 2560, 3840]
    case .height: [480, 720, 1080, 1440, 2160]
    case .percent: [25, 50, 75, 150, 200, 300]
    }
  }

  func size(_ number: Double) -> FileSize {
    switch self {
    case .width: .width(Int(number))
    case .height: .height(Int(number))
    case .percent: .percent(number)
    default: .bytes(Int((number * (bytes ?? 1)).rounded()))
    }
  }

  static func text(_ number: Double) -> String { number == number.rounded() ? String(Int(number)) : String(number) }

  /// "25 MB", "1080 px", "50%"
  func label(_ number: Double) -> String {
    switch self {
    case .width, .height: "\(Self.text(number)) px"
    case .percent: "\(Self.text(number))%"
    default: "\(Self.text(number)) \(title)"
    }
  }

  /// "under 25 MB", "1080 px wide", "50%"
  func target(_ number: Double) -> String {
    switch self {
    case .width, .height: "\(Self.text(number)) \(title)"
    case .percent: label(number)
    default: "under \(label(number))"
    }
  }
}

/// The size being put together, and what the files allow.
struct Sizing: Equatable {
  let files: [URL]
  let measures: [FileMeasure]
  /// The units that have a number for every file.
  let units: [SizeUnit]
  /// The numbers offered for each unit.
  private let presets: [SizeUnit: [Double]]
  /// The number typed on the pad.
  private(set) var typed = ""

  /// They stand beside "Other…" on a page of eight.
  static let mostPresets = 7
  static let mostDigits = 6

  init(_ files: [URL] = [], _ measures: [FileMeasure] = []) {
    self.files = files
    self.measures = measures
    units = Self.units(for: measures)
    presets = Dictionary(uniqueKeysWithValues: units.map { unit in
      (unit, Array(unit.usual.filter { Self.problem(unit.size($0), measures) == nil }.suffix(Self.mostPresets)))
    })
  }

  /// What to say when no size works because a file can't get any smaller, or nil if some size works.
  static func stuck(_ files: [FileMeasure]) -> String? {
    guard units(for: files).isEmpty, files.allSatisfy(\.canLimitBytes), smallest(files) > 0 else { return nil }
    return files.count == 1 ? "Already as small as it can be" : "The largest one can't get any smaller"
  }

  /// The least that can be typed, where only a limit in bytes has one.
  func least(_ unit: SizeUnit) -> String? {
    let least = Self.smallest(measures)
    return unit.bytes == nil || least == 0 ? nil : Self.floor(measures)
  }

  func numbers(_ unit: SizeUnit) -> [Double] { presets[unit] ?? [] }

  // MARK: What works

  static func units(for files: [FileMeasure]) -> [SizeUnit] {
    files.isEmpty ? [] : SizeUnit.allCases.filter { has($0, files) }
  }

  /// Whether some whole number of this unit works for all files.
  private static func has(_ unit: SizeUnit, _ files: [FileMeasure]) -> Bool {
    guard let bytes = unit.bytes else {
      return files.allSatisfy { $0.canScale && (unit == .percent || (unit == .width ? $0.width : $0.height) ?? 0 > 0) }
    }
    guard files.allSatisfy(\.canLimitBytes) else { return false }
    let least = max((Double(smallest(files)) / bytes).rounded(.up), 1)
    // From 1000 KB on, MB says it better.
    return least * bytes < Double(largest(files)) && (unit != .kilobytes || least < 1000)
  }

  private static func smallest(_ files: [FileMeasure]) -> Int { files.reduce(0) { max($0, $1.smallestBytes) } }
  private static func largest(_ files: [FileMeasure]) -> Int { files.reduce(0) { max($0, $1.bytes) } }

  /// How many times as wide and tall a file gets, or nil if that isn't known.
  private static func scale(_ file: FileMeasure, to size: FileSize) -> Double? {
    switch size {
    case .bytes: nil
    case .width(let pixels): file.width.map { Double(pixels) / Double(max($0, 1)) }
    case .height(let pixels): file.height.map { Double(pixels) / Double(max($0, 1)) }
    case .percent(let percent): percent / 100
    }
  }

  /// The largest scale at which no side of the file gets too long.
  private static func most(_ file: FileMeasure) -> Double {
    let side = max(file.width ?? 0, file.height ?? 0)
    return side == 0 ? .infinity : Double(file.longestSide) / Double(side)
  }

  private static func floor(_ files: [FileMeasure]) -> String {
    "\(files.count == 1 ? "Can't" : "One of them can't") go under \(amount(Double(smallest(files)), .up))"
  }

  /// Why the files can't be brought to this size, or nil if they can.
  private static func problem(_ size: FileSize, _ files: [FileMeasure]) -> String? {
    let isOne = files.count == 1
    if case .bytes(let limit) = size {
      let least = smallest(files)
      if limit < least { return floor(files) }
      return limit >= largest(files) ? "\(isOne ? "Already" : "All are already") under \(amount(Double(limit)))" : nil
    }
    let limits = files.compactMap { file -> Double? in
      guard (scale(file, to: size) ?? 1) > most(file) else { return nil }
      return switch size {
      case .width: Double(file.width ?? 0) * most(file)
      case .height: Double(file.height ?? 0) * most(file)
      default: 100 * most(file)
      }
    }
    if let limit = limits.min() {
      let unit: SizeUnit = if case .percent = size { .percent } else { .width }
      return "The most is \(unit.label((limit + 0.001).rounded(.down)))"
    }
    guard files.allSatisfy({ scale($0, to: size) == 1 }) else { return nil }
    let now = switch size {
    case .width(let pixels): SizeUnit.width.target(Double(pixels))
    case .height(let pixels): SizeUnit.height.target(Double(pixels))
    default: "at 100%"
    }
    return "\(isOne ? "Already" : "All are already") \(now)"
  }

  /// "3.1 MB", in the unit that suits it.
  private static func amount(_ bytes: Double, _ rule: FloatingPointRoundingRule = .toNearestOrAwayFromZero) -> String {
    let unit: SizeUnit = bytes >= 1e9 ? .gigabytes : bytes >= 1e6 ? .megabytes : .kilobytes
    return unit.label((bytes / (unit.bytes ?? 1) * 10).rounded(rule) / 10)
  }

  func problem(_ number: Double, _ unit: SizeUnit) -> String? { Self.problem(unit.size(number), measures) }

  enum Change { case shrinks, stretches, mixed }

  /// What the number does to the files. A limit in bytes only ever shrinks.
  func change(_ number: Double, _ unit: SizeUnit) -> Change {
    if unit.bytes != nil { return .shrinks }
    let scales = measures.compactMap { Self.scale($0, to: unit.size(number)) }
    return scales.allSatisfy { $0 < 1 } ? .shrinks : scales.allSatisfy { $0 > 1 } ? .stretches : .mixed
  }

  /// What there is to say about the number: why it can't work, or what it costs.
  func hint(_ number: Double, _ unit: SizeUnit) -> String? {
    if let problem = problem(number, unit) { return problem }
    return switch change(number, unit) {
    case .shrinks: nil
    case .stretches: softer
    case .mixed: measures.contains { (Self.scale($0, to: unit.size(number)) ?? 1) > 1 } ? "The smaller ones will look softer" : nil
    }
  }

  var softer: String { "Will look softer than the original\(measures.count == 1 ? "" : "s")" }

  /// Where a single file stands now: "4032 now".
  func now(_ unit: SizeUnit) -> String? {
    guard measures.count == 1, let file = measures.first else { return nil }
    if unit == .width || unit == .height { return (unit == .width ? file.width : file.height).map { "\($0) now" } }
    guard let bytes = unit.bytes else { return nil }
    let number = Double(file.bytes) / bytes
    return "\(SizeUnit.text(number < 100 ? (number * 10).rounded() / 10 : number.rounded())) now"
  }

  // MARK: Typing

  /// The number typed so far, or nil if there is none.
  var number: Double? { Double(typed).flatMap { $0 > 0 ? $0 : nil } }

  /// Adds a digit or the point. False if it makes no sense there.
  @discardableResult
  mutating func type(_ key: String, _ unit: SizeUnit) -> Bool {
    guard typed.count < Self.mostDigits else { return false }
    if key == "." {
      guard unit.takesFractions, !typed.contains(".") else { return false }
      typed += typed.isEmpty ? "0." : "."
      return true
    }
    if key == "0", typed.isEmpty { return false }
    typed += key
    return true
  }

  mutating func delete() {
    typed = String(typed.dropLast())
    if typed == "0" { typed = "" }
  }

  mutating func clear() { typed = "" }
}
