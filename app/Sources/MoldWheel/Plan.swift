import Foundation

/// What becomes of each of the files: the choices made, and the files still to choose for.
/// A value, so every step of the way back can keep the plan as it was there.
struct Plan: Equatable, Sendable {
  struct Choice: Equatable, Sendable {
    /// Places in `Plan.files`. For one PDF in the order of its pages.
    let files: [Int]
    /// nil leaves the files out.
    let format: Format?
    /// All of them go into one PDF.
    let combine: Bool
    /// The files keep their own format and are brought to this size. `format` only says which.
    let size: FileSize?
    /// The file's name, or how many there are of what.
    let name: String
  }

  /// Files that are chosen for together, for as long as Apply to All is on.
  private struct Batch: Equatable, Sendable {
    var files: [Int]
    /// How many there were before some got a choice of their own.
    let size: Int

    init(_ files: [Int]) {
      self.files = files
      size = files.count
    }
  }

  /// The files that can become something, in the order they came.
  let files: [URL]
  /// The others.
  let refused: [URL]
  private(set) var choices: [Choice] = []
  /// The next format is for the whole batch.
  private(set) var isForAll = true
  /// The place of the choice being changed, if one is.
  private(set) var reopened: Int?

  /// Thousands of files are of only a few sorts, so what they can become is compared once for each sort.
  private let sorts: [FileInfo]
  /// The sort of each file.
  private let sort: [Int]
  /// How big each file is, nil where it can't be brought to a size.
  private let measures: [FileMeasure?]
  /// Still to choose for, the first one now.
  private var batches: [Batch] = []
  /// Where the next choice goes, so that one that is made again keeps its place.
  private var place = 0

  // The wheel reads these on every mouse move, so they are worked out when the plan changes.

  /// The files the next format is for. Empty when everything is decided.
  private(set) var current: [Int] = []
  /// What all of those can become, in the order of the first one.
  private(set) var formats: [Format] = []
  /// They are of several kinds.
  private(set) var isMixed = false
  /// They can become one PDF.
  private(set) var canCombine = false
  /// They were put in this order by hand, for the choice being changed.
  private(set) var isOrdered = false
  /// All of them can be brought to some size, or there is a reason to give why not.
  private(set) var canResize = false
  /// What to call them.
  private(set) var caption = ""

  init(files all: [URL] = [], infos: [FileInfo] = []) {
    var files: [URL] = [], refused: [URL] = [], sorts: [FileInfo] = [], sort: [Int] = [], known: [FileInfo: Int] = [:]
    var measures: [FileMeasure?] = []
    for (file, var info) in zip(all, infos) {
      guard !info.formats.isEmpty || info.measure != nil || info.canCombine else {
        refused.append(file)
        continue
      }
      measures.append(info.measure)
      // Hardly two files are equally big, and it makes no difference to the formats.
      info.measure = nil
      if known[info] == nil {
        known[info] = sorts.count
        sorts.append(info)
      }
      files.append(file)
      sort.append(known[info]!)
    }
    (self.files, self.refused, self.sorts, self.sort, self.measures) = (files, refused, sorts, sort, measures)
    if !files.isEmpty { batches = split(Array(files.indices)).map(Batch.init) }
    update()
  }

  /// All files together if they share a format or can be one PDF, else each kind by itself, else the files that can become the same.
  private func split(_ all: [Int]) -> [[Int]] {
    guard shared(by: all).isEmpty, !canCombine(all) else { return [all] }
    return parts(of: all) { sorts[$0].kind }.flatMap { shared(by: $0).isEmpty && !canCombine($0) ? parts(of: $0) { $0 } : [$0] }
  }

  private func canCombine(_ all: [Int]) -> Bool { all.count > 1 && all.allSatisfy { sorts[sort[$0]].canCombine } }

  /// `all` divided by something about their sort, in the order each part first shows up.
  private func parts<Key: Hashable>(of all: [Int], by key: (Int) -> Key) -> [[Int]] {
    var order: [Key] = [], parts: [Key: [Int]] = [:]
    for file in all {
      let key = key(sort[file])
      if parts[key] == nil { order.append(key) }
      parts[key, default: []].append(file)
    }
    return order.map { parts[$0]! }
  }

  private func shared(by all: [Int]) -> [Format] {
    guard let first = all.first else { return [] }
    return Set(all.map { sort[$0] }).reduce(sorts[sort[first]].formats) { left, next in
      next == sort[first] ? left : left.filter(sorts[next].formats.contains)
    }
  }

  // MARK: Questions

  var isDecided: Bool { batches.isEmpty }
  /// There is more than one file left in the batch, so Apply to All makes a difference.
  var isBatch: Bool { (batches.first?.files.count ?? 0) > 1 }
  /// The next choice leaves other files as they are.
  var isPartial: Bool { current.count < files.count }
  /// One format for everything: nothing to review.
  var isSimple: Bool { choices.count == 1 && choices[0].format != nil }
  /// Where the one file being chosen for stands among all of them, from 0.
  var position: Int? { current.count == 1 && files.count > 1 ? current[0] : nil }

  var currentFiles: [URL] { current.map { files[$0] } }
  var currentMeasures: [FileMeasure] { current.compactMap { measures[$0] } }
  func measure(of file: URL) -> FileMeasure? { files.firstIndex(of: file).flatMap { measures[$0] } }

  var picks: [Pick] {
    choices.compactMap { choice -> Pick? in
      guard let format = choice.format else { return nil }
      let files = choice.files.map { self.files[$0] }
      if let size = choice.size { return Pick(files: files, size: size, title: format.title) }
      return Pick(files: files, format: format, combine: choice.combine)
    }
  }

  /// The files behind each result, the way the engine puts them together: see "Several files at once" in its contract.
  var results: [[URL]] {
    choices.flatMap { choice -> [[URL]] in
      guard let format = choice.format else { return [] }
      let single = { (files: [Int]) in files.map { [self.files[$0]] } }
      if choice.combine { return [choice.files.map { files[$0] }] }
      guard format.group == "archive" else { return single(choice.files) }
      // Files go into one archive together, but an archive is packed again by itself.
      let loose = choice.files.filter { sorts[sort[$0]].kind != "archive" }.map { files[$0] }
      return (loose.isEmpty ? [] : [loose]) + single(choice.files.filter { sorts[sort[$0]].kind == "archive" })
    }
  }

  /// What is about to be converted, and to what.
  var summary: (files: String, target: String) {
    let kept = choices.filter { $0.format != nil }, all = kept.flatMap(\.files)
    let formats = Set(kept.compactMap(\.format))
    let title = kept.count == 1 && kept[0].combine ? "one PDF" : formats.first?.title ?? ""
    let sized = kept.filter { $0.size != nil }.count
    let several = sized == 0 ? "formats" : sized == kept.count ? "sizes" : "formats and sizes"
    return (
      all.count == 1 ? files[all[0]].lastPathComponent : "\(all.count) files",
      formats.count > 1 ? "\(formats.count) \(several)" : title
    )
  }

  private func name(of all: [Int]) -> String {
    guard !all.isEmpty else { return "" }
    if all.count == 1 { return files[all[0]].lastPathComponent }
    let kinds = Set(all.map { sorts[sort[$0]].kind })
    guard all.count < files.count, kinds.count == 1, let kind = kinds.first else { return "\(all.count) files" }
    return switch kind {
    case "folder": "\(all.count) folders"
    case "": "\(all.count) other files"
    case "model": "\(all.count) 3D files"
    default: "\(all.count) \(kind) files"
    }
  }

  // MARK: Changes

  /// Decides for the current files, and moves on to the next ones. No format leaves them out.
  /// `combining` has them in the order they get in one PDF.
  mutating func choose(_ format: Format?, combining order: [URL]? = nil, size: FileSize? = nil) {
    guard !current.isEmpty else { return }
    let places = Dictionary(zip(currentFiles, current), uniquingKeysWith: { first, _ in first })
    let chosen = order.map { $0.compactMap { places[$0] } } ?? current
    choices.insert(Choice(files: chosen, format: format, combine: order != nil, size: size, name: name(of: current)), at: place)
    isOrdered = false
    place += 1
    batches[0].files.removeFirst(current.count)
    if batches[0].files.isEmpty { batches.removeFirst() }
    update()
  }

  mutating func splitByKind() {
    guard let batch = batches.first else { return }
    batches.replaceSubrange(0...0, with: parts(of: batch.files) { sorts[$0].kind }.map(Batch.init))
    update()
  }

  /// Takes back a choice, to make it again. Only when everything is decided.
  mutating func reopen(_ index: Int) {
    let choice = choices.remove(at: index)
    batches = [Batch(choice.files)]
    (place, reopened) = (index, index)
    if choice.files.count > 1 { isForAll = true }
    isOrdered = choice.combine
    update()
  }

  mutating func toggleForAll() {
    isForAll.toggle()
    update()
  }

  private mutating func update() {
    let batch = batches.first
    current = batch.map { isForAll ? $0.files : [$0.files[0]] } ?? []
    formats = shared(by: current)
    isMixed = Set(current.map { sorts[sort[$0]].kind }).count > 1
    canCombine = canCombine(current)
    let known = currentMeasures
    canResize = !known.isEmpty && known.count == current.count && (!Sizing.units(for: known).isEmpty || Sizing.stuck(known) != nil)
    let isStarted = batch.map { $0.files.count < $0.size } ?? false
    caption = isStarted && current.count > 1 ? "\(current.count) files left" : name(of: current)
  }
}
