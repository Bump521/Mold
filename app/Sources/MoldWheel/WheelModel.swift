import Foundation
import Observation

public struct Slice: Identifiable, Equatable, Sendable {
  public enum Action: Equatable, Sendable {
    case choose, paste, showLast, saveTo, quality, settings
    case setQuality(Double)
    case group(String), format(Format), combine, more(group: String?, offset: Int)
    case show, copy, another, startOver, errors
  }
  public var title: String
  /// A second, smaller line: the value a slice stands at, such as the folder's name.
  public var detail: String?
  public var symbol: String?
  public var action: Action
  public var isOn = false
  public var isEnabled = true
  public var id: String { title }

  public init(_ title: String, _ symbol: String? = nil, _ action: Action, detail: String? = nil, isOn: Bool = false, isEnabled: Bool = true) {
    self.title = title
    self.detail = detail
    self.symbol = symbol
    self.action = action
    self.isOn = isOn
    self.isEnabled = isEnabled
  }
}

/// A file that was not converted, and why.
public struct Failure: Equatable, Sendable {
  public let file: URL
  public let message: String

  public init(file: URL, message: String) {
    self.file = file
    self.message = message
  }
}

/// System work the wheel asks its host to do.
@MainActor
public protocol WheelHost: AnyObject {
  func chooseFiles()
  func filesOnClipboard() -> [URL]
  func chooseFolder()
  func reveal(_ urls: [URL])
  func copy(_ urls: [URL])
  func showErrors(_ failures: [Failure])
  func showSettings()
  func dismiss()
  func quit()
}

@MainActor
@Observable
public final class WheelModel {
  public enum Page: Equatable, Sendable {
    case home, quality
    case reading, formats(group: String?, offset: Int)
    case converting, done
  }

  /// What a click in the hole does, and so what is drawn in it.
  public enum Hole: Equatable, Sendable {
    /// The first page: the hole is empty, and a click closes the wheel.
    case empty
    /// One step back.
    case back
    /// Stops the conversion.
    case stop
    /// Closes the wheel, where there is no page to go back to.
    case close
  }

  public static let maxSlices = 8

  public private(set) var page: Page = .home
  /// Changes on every page turn, so the view can replay the sweep.
  public private(set) var turn = 0
  /// Set when the last page turn went back: the slice, on the page now showing, that had opened
  /// the page just left. The view shrinks that page into it.
  public private(set) var returnedTo: Int?
  public private(set) var files: [URL] = []
  public private(set) var formats: [Format] = []
  public private(set) var outputs: [URL] = []
  public private(set) var failures: [Failure] = []
  /// nil while the engine has not reported a fraction.
  public private(set) var progress: Double?
  /// The files are saved and the green is closing the circle.
  public private(set) var isFinishing = false
  /// Counts conversions, so each one starts with an empty wheel.
  public private(set) var run = 0
  /// The buttons that were showing when the conversion began. Their slices stay and fill up.
  public private(set) var filling: [Slice] = []
  public private(set) var note: String?
  public var highlighted: Int?
  /// The slice the mouse button is held down on.
  public var pressed: Int?
  /// The line of text goes above the wheel when there is no room under it.
  public var isCaptionAbove = false
  public var isDropTarget = false
  /// 1 when fully open.
  public var isOpen = false

  public var folder: URL { didSet { defaults.set(folder.path, forKey: "folder") } }
  public var quality: Double { didSet { defaults.set(quality, forKey: "quality") } }

  @ObservationIgnored public weak var host: (any WheelHost)?
  @ObservationIgnored private let converter: any Converter
  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private var work: Task<Void, Never>?
  /// The way back: each page passed through, and the slice pressed there.
  @ObservationIgnored private var trail: [Step] = []
  /// The slice being pressed while it picks files, so the pages that follow can go back to it.
  @ObservationIgnored private var opener: Step?

  private struct Step { let page: Page, index: Int }
  @ObservationIgnored private var lastFormat: (id: String, title: String, combine: Bool)?

  public init(converter: any Converter, defaults: UserDefaults = .standard) {
    self.converter = converter
    self.defaults = defaults
    let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    let saved = defaults.string(forKey: "folder").map { URL(filePath: $0, directoryHint: .isDirectory) }
    folder = saved.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil } ?? downloads
    quality = defaults.object(forKey: "quality") as? Double ?? 0.85
  }

  // MARK: Slices

  public var slices: [Slice] {
    switch page {
    case .home:
      [
        Slice("Choose", "plus", .choose),
        Slice("Paste", "doc.on.clipboard.fill", .paste),
        Slice("Quality", "dial.medium.fill", .quality),
        Slice("Settings", "gearshape.fill", .settings),
        Slice("Save to", "folder.fill", .saveTo),
        Slice("Last file", "clock.fill", .showLast, isEnabled: !outputs.isEmpty),
      ]
    case .quality:
      [("Best", 1.0), ("Balanced", 0.85), ("Small", 0.6)].map {
        Slice($0.0, nil, .setQuality($0.1), isOn: abs(quality - $0.1) < 0.01)
      }
    case .reading, .converting:
      []
    case .formats(let group, let offset):
      formatSlices(group: group, offset: offset)
    case .done:
      doneSlices
    }
  }

  private var doneSlices: [Slice] {
    let again = Slice("Another", "arrow.trianglehead.2.clockwise.rotate.90", .another)
    let new = Slice("New", "plus", .startOver)
    guard !outputs.isEmpty else { return [again, new] }
    return [Slice("Show", "folder.fill", .show), Slice("Copy", "doc.on.doc.fill", .copy), again, new]
  }

  private var entries: [Slice] {
    var list = formats.map { Slice($0.title, nil, .format($0)) }
    if files.count > 1, let pdf = formats.firstIndex(where: { $0.id == "pdf" }) {
      list.insert(Slice("One PDF", nil, .combine), at: pdf + 1)
    }
    return list
  }

  private func formatSlices(group: String?, offset: Int) -> [Slice] {
    var list = entries
    if let group {
      list = list.filter { Self.group(of: $0) == group }
    } else if list.count > Self.maxSlices {
      var groups: [String] = []
      for name in list.compactMap(Self.group(of:)) where !groups.contains(name) { groups.append(name) }
      if groups.count > 1 {
        list = groups.map { name in
          let members = list.filter { Self.group(of: $0) == name }
          return members.count == 1 ? members[0] : Slice(Self.groupTitle(name), Self.groupSymbol(name), .group(name))
        }
      }
    }
    guard list.count > Self.maxSlices else { return list }
    let page = Array(list.dropFirst(offset).prefix(Self.maxSlices - 1))
    return page + [Slice("More", "ellipsis", .more(group: group, offset: offset + Self.maxSlices - 1))]
  }

  private static func group(of slice: Slice) -> String? {
    switch slice.action {
    case .format(let format): format.group
    case .combine: "document"
    default: nil
    }
  }

  private static func groupTitle(_ group: String) -> String {
    group == "model" ? "3D" : group.prefix(1).uppercased() + group.dropFirst()
  }

  private static func groupSymbol(_ group: String) -> String {
    switch group {
    case "image": "photo.fill"
    case "document": "doc.fill"
    case "data": "tablecells.fill"
    case "audio": "waveform"
    case "video": "film.fill"
    case "archive": "archivebox.fill"
    case "font": "textformat"
    case "model": "cube.fill"
    case "subtitle": "captions.bubble.fill"
    default: "square.fill"
    }
  }

  /// What the page is called, for VoiceOver.
  public var pageTitle: String { "Mold" }

  public var hole: Hole { page == .home ? .empty : .back }

  /// The one line of text under the wheel, or nil for none.
  public var caption: String? {
    if let note { return note }
    switch page {
    case .home, .quality: return nil
    case .reading, .formats: return subject
    case .converting: return lastFormat.map { "\(subject) to \($0.title)" }
    case .done:
      if outputs.isEmpty { return failures.first?.message ?? "Nothing was converted" }
      let saved = outputs.count == 1 ? outputs[0].lastPathComponent : "\(outputs.count) files saved"
      return failures.isEmpty ? saved : "\(saved), \(failures.count) failed"
    }
  }

  private var subject: String {
    files.count == 1 ? files[0].lastPathComponent : "\(files.count) files"
  }

  // MARK: Actions

  /// Called each time the wheel opens. Work in progress and fresh results are kept.
  public func prepareToOpen() {
    highlighted = nil
    note = nil
    if page != .converting, page != .done {
      trail = []
      go(.home)
    }
  }

  public func load(_ urls: [URL]) {
    let urls = urls.filter(\.isFileURL)
    guard !urls.isEmpty, page != .converting else { return }
    files = urls
    formats = []
    // Files that no slice asked for, such as dropped ones, leave nothing to go back to.
    trail = opener.map { [$0] } ?? []
    go(.reading)
    let converter = converter
    work?.cancel()
    work = Task {
      let found = await Task.detached(priority: .userInitiated) { converter.formats(for: urls) }.value
      guard !Task.isCancelled else { return }
      formats = found
      if found.isEmpty {
        if !goBack() { go(.home) }
        note = urls.count == 1 ? "Mold can't convert this file" : "These files share no format"
      } else {
        go(.formats(group: nil, offset: 0))
      }
    }
  }

  public func press(_ index: Int) {
    let slices = slices
    guard slices.indices.contains(index), slices[index].isEnabled else { return }
    note = nil
    opener = Step(page: page, index: index)
    defer { opener = nil }
    switch slices[index].action {
    case .choose: host?.chooseFiles()
    case .paste:
      let urls = host?.filesOnClipboard() ?? []
      if urls.isEmpty { note = "Copy a file first" } else { load(urls) }
    case .showLast, .show:
      host?.reveal(outputs)
      finish()
    case .copy:
      host?.copy(outputs)
      finish()
    case .saveTo: host?.chooseFolder()
    case .quality: enter(.quality, from: index)
    case .settings: host?.showSettings()
    case .setQuality(let value):
      quality = value
      goBack()
    case .group(let name): enter(.formats(group: name, offset: 0), from: index)
    case .errors: host?.showErrors(failures)
    case .more:
      if case .formats(let group, let offset) = page {
        let total = group == nil ? entries.count : entries.filter { Self.group(of: $0) == group }.count
        let next = offset + Self.maxSlices - 1
        if next < total {
          enter(.formats(group: group, offset: next), from: index)
        } else {
          // Round to the first page, which goes back to where it did before.
          let first = Page.formats(group: group, offset: 0)
          if let at = trail.firstIndex(where: { $0.page == first }) { trail.removeSubrange(at...) }
          go(first)
        }
      }
    case .format(let format): convert(to: format.id, title: format.title, combine: false, from: index)
    case .combine: convert(to: "pdf", title: "one PDF", combine: true, from: index)
    case .another: load(files)
    case .startOver:
      trail = []
      go(.home)
    }
  }

  /// Esc or a click in the hole: one step back, then close.
  public func back() {
    note = nil
    switch page {
    case .converting where isFinishing:
      work?.cancel()
      go(.done)
    case .converting:
      work?.cancel()
      goBack()
    case .done: finish()
    default:
      if page == .reading { work?.cancel() }
      if !goBack() { host?.dismiss() }
    }
  }

  /// `offset` is measured from the centre of the hole.
  public func highlight(at offset: CGPoint) {
    let slices = slices
    let index = slices.isEmpty ? nil : WheelGeometry(count: slices.count).slice(at: offset)
    let enabled = index.flatMap { slices[$0].isEnabled ? $0 : nil }
    if highlighted != enabled { highlighted = enabled }
  }

  private func finish() {
    host?.dismiss()
    trail = []
    page = .home
  }

  private func convert(to id: String, title: String, combine: Bool, from index: Int) {
    lastFormat = (id, title, combine)
    outputs = []
    failures = []
    progress = nil
    isFinishing = false
    run += 1
    filling = slices
    // The last results are gone now, so their page is no longer a step back.
    trail.removeAll { $0.page == .done }
    enter(.converting, from: index)
    let stream = converter.convert(files, to: id, into: folder, quality: quality, combine: combine)
    let total = combine ? 1 : Double(max(files.count, 1))
    work = Task {
      var fractions: [URL: Double] = [:]
      var saved: [URL] = []
      var failed: [Failure] = []
      for await event in stream {
        if Task.isCancelled { return }
        switch event {
        case .progress(let source, let fraction): fractions[source] = fraction
        case .finished(let source, let urls):
          fractions[source] = 1
          saved += urls
        case .failed(let source, let message):
          // A failed file must not look like progress.
          fractions[source] = 0
          failed.append(Failure(file: source, message: message))
        }
        if total > 1 || fractions.values.contains(where: { $0 < 1 }) || progress != nil {
          progress = min(fractions.values.reduce(0, +) / total, 1)
        }
      }
      if Task.isCancelled { return }
      outputs = saved
      failures = failed
      if failed.isEmpty, !saved.isEmpty {
        // The files are already saved; this only lets the green close the circle.
        isFinishing = true
        try? await Task.sleep(for: .seconds(WheelMotion.fillDuration + 0.05))
        if Task.isCancelled { return }
      }
      go(.done)
    }
  }

  /// Opens a page from the slice that was pressed for it.
  private func enter(_ next: Page, from index: Int) {
    trail.append(Step(page: page, index: index))
    go(next)
  }

  /// Returns to the page before this one, or does nothing if there is none.
  @discardableResult
  private func goBack() -> Bool {
    guard let step = trail.popLast() else { return false }
    go(step.page, returningTo: step.index)
    return true
  }

  private func go(_ next: Page, returningTo index: Int? = nil) {
    page = next
    returnedTo = index
    highlighted = nil
    turn += 1
  }
}
