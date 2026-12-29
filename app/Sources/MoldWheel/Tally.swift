import Foundation

/// How far a conversion is, counted in results: an archive or one PDF made of many files is one.
struct Tally {
  let total: Int
  private(set) var saved = 0
  private(set) var failed = 0
  /// The result each file goes into.
  private var places: [URL: Int] = [:]
  /// The results made of several files.
  private var shared: Set<Int> = []
  private var settled: Set<Int> = []
  /// How far the results being worked on are.
  private var running: [Int: Double] = [:]
  /// Something was heard about how far it is.
  private var isKnown = false

  init(_ results: [[URL]]) {
    total = results.count
    for (index, files) in results.enumerated() {
      for file in files { places[file] = index }
      if files.count > 1 { shared.insert(index) }
    }
  }

  /// nil while there is nothing to go by: one result, and no word of how far it is.
  var progress: Double? {
    guard isKnown || total > 1 && saved + failed + running.count > 0 else { return nil }
    return min((Double(saved) + running.values.reduce(0, +)) / Double(max(total, 1)), 1)
  }

  var isComplete: Bool { saved + failed >= total }

  mutating func hear(_ event: ConvertEvent) {
    switch event {
    case .progress(let source, let fraction):
      guard let place = open(source) else { return }
      running[place] = fraction
      if fraction < 1 { isKnown = true }
    case .finished(let source, _):
      if settle(source) { saved += 1 }
    // A failure can name any of the files that went into the result. It must not look like progress.
    case .failed(let source, _):
      if settle(source) { failed += 1 }
      isKnown = true
    }
  }

  func isShared(_ source: URL) -> Bool { places[source].map(shared.contains) ?? false }

  /// The result this file goes into, unless that is over.
  private func open(_ source: URL) -> Int? { places[source].flatMap { settled.contains($0) ? nil : $0 } }

  /// False when the result was already counted.
  private mutating func settle(_ source: URL) -> Bool {
    guard let place = open(source) else { return false }
    settled.insert(place)
    running[place] = nil
    return true
  }
}
