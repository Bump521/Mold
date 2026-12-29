import Foundation
import Observation

public struct Slice: Identifiable, Equatable, Sendable {
  public enum Action: Equatable, Sendable {
    case choose, paste, showLast, saveTo, quality, settings
    case setQuality(Double)
    case shortcuts, setShortcut(Shortcut), toggleLogin, about, quit
    case group(String), format(Format), combine, more(WheelModel.Page)
    /// Several files that don't all become the same: picking for each kind, leaving files out,
    /// changing one of the choices on the review page, and starting.
    case byKind, skip, choice(Int), convertAll
    case size(SizeStep)
    /// On the order page: makes the PDF, a file's place, and more files.
    case join, place(Int), turn(Int)
    case show, copy, another, startOver
    case errors, error(Failure), copyErrors
  }
  public var title: String
  /// A second, smaller line: the value a slice stands at, such as the folder's name.
  public var detail: String?
  public var symbol: String?
  public var action: Action
  public var isOn = false
  public var isEnabled = true
  /// The title is a file's name, which is cut in the middle to fit.
  public var isName = false
  /// What the page is for, so it stands out a little: Convert on the review page.
  public var isMain = false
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
  /// It was to go into one archive with others. The message names the file to blame, which may not be this one.
  public let isShared: Bool

  public init(file: URL, message: String, isShared: Bool = false) {
    self.file = file
    self.message = message
    self.isShared = isShared
  }

  /// The message, with the file's name if it needs that.
  var reason: String { isShared || message.contains(file.lastPathComponent) ? message : "\(file.lastPathComponent): \(message)" }
}

/// System work the wheel asks its host to do.
@MainActor
public protocol WheelHost: AnyObject {
  func chooseFiles()
  func filesOnClipboard() -> [URL]
  func chooseFolder()
  func reveal(_ urls: [URL])
  func copy(_ urls: [URL])
  func copy(_ text: String)
  /// Brings `WheelModel.settings` up to date. Called when they are about to show.
  func refreshSettings()
  func use(_ shortcut: Shortcut)
  func openAccessibilitySettings()
  func setOpensAtLogin(_ isOn: Bool)
  func openLoginSettings()
  func dismiss()
  func quit()
}

@MainActor
@Observable
public final class WheelModel {
  public enum Page: Equatable, Sendable {
    case home, quality, settings, shortcuts
    case reading, formats(group: String?, offset: Int), order
    /// Every choice made for several files, before they are converted.
    case review(offset: Int)
    case size(SizePage)
    case converting, done, errors(offset: Int)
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
  /// The first page has at least this many formats of the file's own kind, if there are that many.
  private static let fewestOwn = 4
  public let settings = WheelSettings()

  public private(set) var page: Page = .home { didSet { if page != .order { leaveOrder() } } }
  /// Changes on every page turn, so the view can replay the sweep.
  public private(set) var turn = 0
  /// Set when the last page turn went back, or returned to the review with a choice that was changed: the
  /// slice, on the page now showing, that had opened the page just left. The view shrinks that page into it.
  public private(set) var returnedTo: Int?
  public private(set) var files: [URL] = []
  /// What the files being chosen for can become.
  public var formats: [Format] { plan.formats }
  /// Which file becomes what.
  private(set) var plan = Plan()
  var sizing = Sizing()
  let orderPage = OrderPage()
  /// What the conversion on show has saved, growing as each file is done.
  public private(set) var outputs: [URL] = []
  public private(set) var failures: [Failure] = []
  /// What the last conversion that saved anything saved. A later one that saves nothing leaves it alone.
  public private(set) var lastOutputs: [URL] = []
  /// nil while the engine has not reported a fraction.
  public private(set) var progress: Double?
  /// The files are saved and the green is closing the circle.
  public private(set) var isFinishing = false
  /// The results on show are those of a conversion that was stopped part of the way.
  public private(set) var wasStopped = false
  /// Counts conversions, so each one starts with an empty wheel.
  public private(set) var run = 0
  /// The buttons that were showing when the conversion began. Their slices stay and fill up.
  public private(set) var filling: [Slice] = []
  public private(set) var note: String?
  public var highlighted: Int? {
    // Another file was pointed at, so its reason takes the place of the message.
    didSet {
      if highlighted != oldValue, note != nil, highlightedFailure != nil { note = nil }
      if highlighted != nil, isCheckHighlighted { isCheckHighlighted = false }
    }
  }
  /// The pointer or the keyboard is on the checkbox under the wheel.
  public var isCheckHighlighted = false {
    didSet { if isCheckHighlighted, highlighted != nil { highlighted = nil } }
  }
  /// The slice the mouse button is held down on.
  public var pressed: Int?
  /// The line of text goes above the wheel when there is no room under it.
  public var isCaptionAbove = false
  public var isDropTarget = false
  /// 1 when fully open.
  public var isOpen = false

  public var folder: URL {
    didSet {
      defaults.set(folder.path, forKey: "folder")
      folderName = Self.name(of: folder)
    }
  }
  /// The folder's name as Finder shows it. Remembered, because the wheel reads it on every mouse move.
  public private(set) var folderName: String
  public var quality: Double { didSet { defaults.set(quality, forKey: "quality") } }

  @ObservationIgnored public weak var host: (any WheelHost)?
  @ObservationIgnored let converter: any Converter
  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private var work: Task<Void, Never>?
  /// The way back: each page passed through, the slice pressed there, and what was decided by then.
  private var trail: [Step] = []
  /// The slice being pressed while it picks files, so the pages that follow can go back to it.
  @ObservationIgnored private var opener: Step?

  private struct Step { let page: Page, index: Int, plan: Plan, sizing: Sizing }
  /// What is being converted, such as "5 files", and to what.
  @ObservationIgnored private var job = (files: "", target: "")
  /// The files the results on show were made from, how many results were saved of how many, and the name of the folder.
  @ObservationIgnored private var converted: (files: [URL], saved: Int, total: Int, folder: String) = ([], 0, 0, "")
  /// What a single file became after a limit in bytes, such as "1.9 MB".
  private(set) var outcome: String?

  public init(converter: any Converter, defaults: UserDefaults = .standard) {
    self.converter = converter
    self.defaults = defaults
    let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    let saved = defaults.string(forKey: "folder").map { URL(filePath: $0, directoryHint: .isDirectory) }
    folder = saved.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil } ?? downloads
    folderName = ""
    quality = defaults.object(forKey: "quality") as? Double ?? 0.85
    folderName = Self.name(of: folder)
  }

  private static func name(of folder: URL) -> String { FileManager.default.displayName(atPath: folder.path) }

  // MARK: Slices

  private static let qualities = [("Best", 1.0), ("Balanced", 0.85), ("Small", 0.6)]

  public var slices: [Slice] {
    switch page {
    case .home:
      [
        Slice("Choose…", "plus", .choose),
        Slice("Paste", "doc.on.clipboard.fill", .paste),
        Slice("Quality", "dial.medium.fill", .quality, detail: Self.qualities.first { isQuality($0.1) }?.0),
        Slice("Settings", "gearshape.fill", .settings),
        Slice("Save To…", "folder.fill", .saveTo, detail: folderName),
        Slice("Last File", "clock.fill", .showLast, isEnabled: !lastOutputs.isEmpty),
      ]
    case .quality:
      Self.qualities.map { Slice($0.0, nil, .setQuality($0.1), isOn: isQuality($0.1)) }
    case .settings:
      [
        Slice("Shortcut", "keyboard.fill", .shortcuts, detail: settings.shortcut.name),
        Slice("Open at Login", "person.crop.circle.fill", .toggleLogin, detail: settings.login == .on ? "On" : "Off"),
        Slice("About", "info.circle.fill", .about),
        Slice("Quit", "power", .quit),
      ]
    case .shortcuts:
      Shortcut.all.map { Slice($0.name, nil, .setShortcut($0), isOn: $0 == settings.shortcut) }
    case .errors(let offset):
      errorSlices(offset: offset)
    case .review(let offset):
      reviewSlices(offset: offset)
    case .size(let page):
      sizeSlices(page)
    case .reading, .converting:
      []
    case .formats(let group, let offset):
      formatSlices(group: group, offset: offset)
    case .order:
      orderSlices
    case .done:
      doneSlices
    }
  }

  private func isQuality(_ value: Double) -> Bool { abs(quality - value) < 0.01 }

  private var doneSlices: [Slice] {
    var list: [Slice] = []
    if !outputs.isEmpty {
      list = [Slice("Show in Finder", "finder", .show), Slice("Copy", "doc.on.doc.fill", .copy)]
    }
    list += [
      Slice("Convert Again", "arrow.trianglehead.2.clockwise.rotate.90", .another),
      Slice("New Files", "doc.fill.badge.plus", .startOver),
    ]
    if !failures.isEmpty { list.append(Slice("Errors", "exclamationmark.triangle.fill", .errors)) }
    return list
  }

  /// A slice for each file that failed. Pointing at one shows the reason under the wheel.
  private func errorSlices(offset: Int) -> [Slice] {
    let names = failures.lazy.map {
      var slice = Slice($0.file.lastPathComponent, nil, .error($0))
      slice.isName = true
      return slice
    }
    return paged(names, then: [Slice("Copy List", nil, .copyErrors)], offset: offset) { .errors(offset: $0) }
  }

  /// A slice for each choice. Pressing one opens its formats again.
  private func reviewSlices(offset: Int) -> [Slice] {
    let choices = plan.choices
    var convert = Slice("Convert", nil, .convertAll, isEnabled: choices.contains { $0.format != nil })
    convert.isMain = true
    let list = choices.indices.lazy.map { index in
      let choice = choices[index]
      var slice = Slice(choice.name, nil, .choice(index), detail: choice.combine ? "Merge PDF" : choice.format?.title ?? "Skipped")
      slice.isName = choice.files.count == 1
      return slice
    }
    return paged(list, after: [convert], offset: offset) { .review(offset: $0) }
  }

  /// The review page that a choice is on when there are `count`, and its slice there.
  private static func reviewPlace(of choice: Int, in count: Int) -> (page: Page, index: Int) {
    var shown = range(from: 0, of: count, besides: 1)
    while !shown.contains(choice), shown.upperBound < count { shown = range(from: shown.upperBound, of: count, besides: 1) }
    let isFirst = shown.lowerBound == 0
    return (.review(offset: shown.lowerBound), choice - shown.lowerBound + (isFirst ? 1 : 0))
  }

  private let onePDF = Slice("Merge PDF", nil, .combine)
  /// Also for PDFs, which can't become a PDF by themselves.
  private static let pdf = Format(id: "pdf", title: "PDF", group: "document")

  private var entries: [Slice] {
    var list = formats.map { Slice($0.title, nil, .format($0)) }
    if plan.canCombine { list.insert(onePDF, at: formats.firstIndex { $0.id == "pdf" }.map { $0 + 1 } ?? list.count) }
    return list
  }

  /// If everything fits on one page, it is all there. Otherwise the formats of the file's own kind come
  /// first, and each other kind has one slice after them.
  private func formatSlices(group: String?, offset: Int) -> [Slice] {
    let all = entries
    let page = { Page.formats(group: group, offset: $0) }
    if let group { return paged(all.filter { Self.group(of: $0) == group }, offset: offset, page: page) }
    let byKind = plan.isMixed ? [Slice("By Kind", nil, .byKind)] : []
    let last = resizeSlices + (plan.isPartial ? [Slice("Skip", nil, .skip)] : [])
    guard byKind.count + all.count + last.count > Self.maxSlices else { return byKind + all + last }
    var kinds: [String] = []
    for name in all.compactMap(Self.group(of:)) where !kinds.contains(name) { kinds.append(name) }
    // The engine lists a file's own kind first.
    let own = all.filter { Self.group(of: $0) == kinds[0] }
    var others = kinds.dropFirst().map { name in
      let members = all.filter { Self.group(of: $0) == name }
      return (kind: name, slice: members.count == 1 ? members[0] : Slice(Self.groupTitle(name), nil, .group(name)))
    }
    // The kinds asked for least go behind More if there would be little room left for the file's own kind.
    let onePDF = plan.canCombine ? [onePDF] : []
    var later: [Slice] = []
    for name in ["archive", "document"] {
      let room = Self.maxSlices - 1 - byKind.count - onePDF.count - others.count - last.count
      guard room < min(own.count, Self.fewestOwn), let at = others.firstIndex(where: { $0.kind == name }) else { continue }
      later.insert(others.remove(at: at).slice, at: 0)
    }
    let first = onePDF + others.map(\.slice) + last
    // With too many kinds to stand beside a format and More, they are paged like the formats.
    guard byKind.count + first.count < Self.maxSlices - 1 else {
      return paged(own + others.map(\.slice) + later, after: byKind, then: onePDF + last, offset: offset, page: page)
    }
    return paged(own + later, after: byKind, then: first, offset: offset, page: page)
  }

  /// A page of `list`, with a last slice that opens the next page. The slices in `leading` and `others` are on
  /// the first page only. From a lazy `list`, only the slices of this page are made, however long it is.
  private func paged(
    _ list: some RandomAccessCollection<Slice>, after leading: [Slice] = [], then others: [Slice] = [],
    offset: Int, page: (Int) -> Page
  ) -> [Slice] {
    let shown = Self.range(from: offset, of: list.count, besides: leading.count + others.count)
    let slices = Array(list.dropFirst(shown.lowerBound).prefix(shown.count))
    if shown.count == list.count { return leading + slices + others }
    let more = Slice("More", nil, .more(page(shown.upperBound < list.count ? shown.upperBound : 0)))
    return (offset == 0 ? leading + slices + others : slices) + [more]
  }

  /// Which of `count` slices are on the page that starts at `offset`, when `extras` more stand on the first page.
  private static func range(from offset: Int, of count: Int, besides extras: Int) -> Range<Int> {
    guard count + extras > maxSlices else { return 0..<count }
    let room = maxSlices - 1, first = room - extras, rest = count - first
    // The later pages share what is left evenly, so none has a single format.
    let pages = (rest + room - 1) / room
    return min(offset, count)..<min(offset + (offset == 0 ? first : (rest + pages - 1) / pages), count)
  }

  private static func group(of slice: Slice) -> String? {
    switch slice.action {
    case .format(let format): format.group
    default: nil
    }
  }

  private static func groupTitle(_ group: String) -> String {
    group == "model" ? "3D" : group.prefix(1).uppercased() + group.dropFirst()
  }

  /// What the page is called, for VoiceOver.
  public var pageTitle: String {
    switch page {
    case .home: "Mold"
    case .quality: "Quality"
    case .settings: "Settings"
    case .shortcuts: "Shortcut"
    case .reading: "Reading \(selection)"
    case .formats(nil, let offset): offset == 0 ? "Formats for \(plan.caption)" : "More formats for \(plan.caption)"
    case .formats(let group?, let offset):
      offset == 0 ? "\(Self.groupTitle(group)) formats" : "More \(group == "model" ? "3D" : group) formats"
    case .order: "Order of \(plan.caption)"
    case .converting: "Converting \(job.files) to \(job.target)"
    case .review(let offset): offset == 0 ? "Review" : "More choices"
    case .size(let page): sizeTitle(page)
    case .done: "Results"
    case .errors(let offset): offset == 0 ? "Errors" : "More errors"
    }
  }

  /// Always says what `back()` does.
  public var hole: Hole {
    switch page {
    case .home: .empty
    // Also while the green closes the circle: the click ends that and shows the results, as stopping does.
    case .converting: .stop
    case .done: .close
    case .quality, .settings, .shortcuts, .reading, .formats, .order, .review, .size, .errors: trail.isEmpty ? .close : .back
    }
  }

  /// The one line of text under the wheel, or nil for none.
  public var caption: String? {
    if let note { return note }
    switch page {
    case .home, .quality: return nil
    case .review: return choiceText
    case .settings: return settings.loginNotice
    case .shortcuts: return settings.shortcutNotice
    case .errors: return reason
    case .size: return sizePrompt?.spoken
    case .reading: return selection
    case .formats: return plan.caption
    case .order: return pointedFile?.name ?? "Drag files into order"
    case .converting: return "\(job.files) to \(job.target)"
    case .done: return result
    }
  }

  /// Whether the next format is for all the files that are left, or nil where there is no such question:
  /// then no checkbox shows under the wheel.
  public var appliesToAll: Bool? {
    guard case .formats = page, plan.isBatch else { return nil }
    return plan.isForAll
  }

  /// A click on the checkbox. It is no step to go back to.
  public func toggleAppliesToAll() {
    guard appliesToAll != nil else { return }
    note = nil
    let before = slices, first = Page.formats(group: nil, offset: 0), wasOnCheck = isCheckHighlighted
    plan.toggleForAll()
    guard page != first || slices != before else { return }
    // Other formats: they start at their first page, which goes back to where it did before.
    if page != first, let at = trail.lastIndex(where: { $0.page == first }) { trail.removeSubrange(at...) }
    go(first)
    isCheckHighlighted = wasOnCheck
  }

  /// Which file the page is about, such as "2 of 5", or nil when it is about several or the only one.
  public var position: String? {
    guard case .formats = page, let position = plan.position else { return nil }
    return "\(position + 1) of \(plan.files.count)"
  }

  private var result: String {
    let failed = failures.isEmpty ? "" : ", \(failures.count) failed"
    if wasStopped { return "\(converted.saved) of \(converted.total) saved\(failed)" }
    if outputs.isEmpty {
      if failures.count > 1 { return "\(failures.count) files failed" }
      // One PDF fails because of any one of its files.
      return failures.first.map { converted.files.count > 1 ? $0.reason : $0.message } ?? "Nothing was converted"
    }
    if !failures.isEmpty { return "\(outputs.count) saved to \(converted.folder)\(failed)" }
    if let outcome { return "\(outcome), saved to \(converted.folder)" }
    return outputs.count == 1 ? "Saved to \(converted.folder)" : "\(outputs.count) files saved to \(converted.folder)"
  }

  /// The choice pointed at in full, because its slice may have cut the name. Otherwise what Convert will do.
  private var choiceText: String {
    let slices = slices
    if let highlighted, slices.indices.contains(highlighted), case .choice(let index) = slices[highlighted].action {
      let choice = plan.choices[index]
      return choice.format == nil ? "\(choice.name), skipped" : "\(choice.name) to \(slices[highlighted].detail ?? "")"
    }
    guard plan.choices.contains(where: { $0.format != nil }) else { return "Every file is skipped" }
    let summary = plan.summary
    return "\(summary.files) to \(summary.target)"
  }

  /// Why the file pointed at failed. Only this and the choices of the review follow the pointer.
  private var reason: String {
    if let failure = highlightedFailure { return failure.reason }
    return failures.count == 1 ? failures[0].reason : "Point at a file to see why it failed"
  }

  private var highlightedFailure: Failure? {
    guard case .errors = page, let highlighted else { return nil }
    let slices = slices
    guard slices.indices.contains(highlighted), case .error(let failure) = slices[highlighted].action else { return nil }
    return failure
  }

  private var selection: String {
    files.count == 1 ? files[0].lastPathComponent : "\(files.count) files"
  }

  // MARK: Actions

  /// Called each time the wheel opens. Work in progress and fresh results are kept.
  public func prepareToOpen() {
    highlighted = nil
    note = nil
    switch page {
    case .converting, .done: break
    case .errors, .settings, .shortcuts:
      // Opened from the results, so those are still there.
      let hasResults = trail.contains { $0.page == .done }
      trail = []
      go(hasResults ? .done : .home)
    default:
      // Files that were still being read when the wheel closed must not turn the page later.
      work?.cancel()
      trail = []
      go(.home)
    }
  }

  public func load(_ urls: [URL]) {
    // A file can be dropped or copied twice, and is still one file.
    var seen: Set<URL> = []
    let urls = urls.filter { $0.isFileURL && seen.insert($0).inserted }
    guard !urls.isEmpty, page != .converting else { return }
    let hadResults = page == .done || trail.contains { $0.page == .done }
    files = urls
    plan = Plan()
    // Files that no slice asked for, such as dropped ones, leave nothing to go back to.
    trail = opener.map { [$0] } ?? []
    go(.reading)
    let converter = converter
    work?.cancel()
    work = Task {
      let found = await Task.detached(priority: .userInitiated) { Plan(files: urls, infos: converter.inspect(urls)) }.value
      guard !Task.isCancelled else { return }
      if found.files.isEmpty {
        if !goBack() { go(hadResults ? .done : .home) }
        note = urls.count == 1 ? Self.refusal : "Mold can't convert these files"
      } else {
        plan = found
        go(.formats(group: nil, offset: 0))
      }
    }
  }

  private static let refusal = "Mold can't convert this file"

  public func press(_ index: Int) {
    let slices = slices
    guard slices.indices.contains(index), slices[index].isEnabled else { return }
    note = nil
    opener = Step(page: page, index: index, plan: plan, sizing: sizing)
    defer { opener = nil }
    switch slices[index].action {
    case .choose: host?.chooseFiles()
    case .paste:
      let urls = host?.filesOnClipboard() ?? []
      if urls.isEmpty { note = "Copy a file first" } else { load(urls) }
    case .showLast:
      host?.reveal(lastOutputs)
      finish()
    case .show:
      host?.reveal(outputs)
      finish()
    case .copy:
      host?.copy(outputs)
      finish()
    case .saveTo: host?.chooseFolder()
    case .quality: enter(.quality, from: index)
    case .settings: enterSettings(from: index)
    case .shortcuts: enter(.shortcuts, from: index)
    case .setShortcut(let shortcut):
      // Picked already, but macOS has to allow it first.
      if shortcut == settings.shortcut, settings.needsPermission {
        host?.openAccessibilitySettings()
      } else {
        host?.use(shortcut)
      }
    case .toggleLogin:
      if settings.login == .needsApproval { host?.openLoginSettings() } else { host?.setOpensAtLogin(settings.login == .off) }
    case .about: showVersion()
    case .quit: host?.quit()
    case .setQuality(let value): quality = value
    case .group(let name): enter(.formats(group: name, offset: 0), from: index)
    case .errors: enter(.errors(offset: 0), from: index)
    // Keeps the reason when the pointer moves on.
    case .error(let failure): note = failure.reason
    case .copyErrors:
      host?.copy(failures.map { $0.isShared ? $0.message : "\($0.file.lastPathComponent)\n\($0.message)" }.joined(separator: "\n\n"))
      note = "Copied"
    case .more(let next):
      // Round to the first page, which goes back to where it did before.
      // Only the pages since the last change count: an earlier visit is a step of its own.
      let recent = (trail.lastIndex { $0.plan != plan } ?? -1) + 1
      if let at = trail[recent...].firstIndex(where: { $0.page == next }) {
        trail.removeSubrange(at...)
        go(next)
      } else {
        enter(next, from: index)
      }
    case .format(let format): choose(format, from: index)
    case .combine:
      prepareOrder()
      enter(.order, from: index)
    case .join: choose(Self.pdf, combining: orderPage.order.files, from: index)
    case .place(let place): pickUpOrPutDown(place)
    case .turn(let way): turnFiles(way)
    case .size(let step): take(step, from: index)
    case .skip: choose(nil, from: index)
    case .byKind:
      var next = plan
      next.splitByKind()
      enter(.formats(group: nil, offset: 0), from: index, with: next)
    case .choice(let choice):
      var next = plan
      next.reopen(choice)
      enter(.formats(group: nil, offset: 0), from: index, with: next)
    case .convertAll: convert(plan, from: index)
    case .another: load(converted.files)
    case .startOver:
      trail = []
      go(.home)
    }
  }

  /// Opens the settings from any page. False while files are being read or converted.
  @discardableResult
  public func showSettings() -> Bool {
    note = nil
    switch page {
    case .reading, .converting: return false
    case .settings: break
    default:
      if let at = trail.lastIndex(where: { $0.page == .settings }) {
        // One of its own pages is open.
        trail.removeSubrange((at + 1)...)
        goBack()
      } else {
        let index = slices.firstIndex { $0.action == .settings }
        enterSettings(from: index ?? highlighted ?? 0)
      }
    }
    return true
  }

  /// Opens the shortcuts, inside the settings.
  public func showShortcuts() {
    guard showSettings(), let index = slices.firstIndex(where: { $0.action == .shortcuts }) else { return }
    press(index)
  }

  public func showVersion() { note = "Mold \(settings.version)" }

  /// Shows a message under the wheel until the next step.
  public func tell(_ message: String) { note = message }

  private func enterSettings(from index: Int) {
    host?.refreshSettings()
    enter(.settings, from: index)
  }

  /// Esc or a click in the hole: one step back, then close.
  public func back() {
    note = nil
    if isCarrying { return putBack() }
    switch page {
    // The conversion itself turns the page, once it knows what was saved.
    case .converting: work?.cancel()
    case .done: finish()
    default:
      if page == .reading { work?.cancel() }
      if !goBack() { host?.dismiss() }
    }
  }

  /// `offset` is measured from the centre of the hole.
  public func highlight(at offset: CGPoint) {
    if isCarrying { return carry(to: offset) }
    let isOnCheck = appliesToAll != nil && CheckPill.contains(offset, isAbove: isCaptionAbove)
    if isCheckHighlighted != isOnCheck { isCheckHighlighted = isOnCheck }
    let slices = slices
    let index = slices.isEmpty ? nil : WheelGeometry(for: slices).slice(at: offset)
    let enabled = index.flatMap { slices[$0].isEnabled ? $0 : nil }
    if highlighted != enabled { highlighted = enabled }
  }

  private func finish() {
    host?.dismiss()
    trail = []
    page = .home
  }

  /// The one way from a picked format into the plan, and on to the next question. No format leaves the files out.
  /// `combining` has the current files in the order they get in one PDF.
  func choose(_ format: Format?, combining order: [URL]? = nil, size: FileSize? = nil, from index: Int) {
    var next = plan
    next.choose(format, combining: order, size: size)
    if !next.isDecided {
      enter(.formats(group: nil, offset: 0), from: index, with: next)
    } else if let choice = next.reopened {
      // Back into the slice that opened it. If it was split, that is where its first part stands.
      let place = Self.reviewPlace(of: choice, in: next.choices.count)
      enter(place.page, from: index, with: next, returningTo: place.index)
    } else if next.isSimple {
      convert(next, from: index)
    } else {
      enter(.review(offset: 0), from: index, with: next)
    }
  }

  /// `decided` may be further than `plan`, which stays as it is on the page to come back to.
  private func convert(_ decided: Plan, from index: Int) {
    job = decided.summary
    let earlier = (outputs, failures, wasStopped)
    outputs = []
    failures = decided.refused.map { Failure(file: $0, message: Self.refusal) }
    wasStopped = false
    progress = nil
    isFinishing = false
    run += 1
    filling = slices
    enter(.converting, from: index)
    let files = files, folderName = folderName
    let stream = converter.convert(decided.picks, into: folder, quality: quality)
    var tally = Tally(decided.results)
    // One PDF fails with the file to blame, an archive with its first one.
    let combined = Set(decided.picks.filter(\.combine).flatMap(\.files))
    work = Task {
      // Stopping ends the stream, but what was saved just before that still arrives.
      for await event in stream {
        tally.hear(event)
        switch event {
        case .progress: break
        case .finished(_, let urls): outputs += urls
        case .failed(let source, let message): failures.append(Failure(file: source, message: message, isShared: tally.isShared(source) && !combined.contains(source)))
        }
        if progress != tally.progress { progress = tally.progress }
      }
      let isCutShort = Task.isCancelled && !tally.isComplete
      if isCutShort, outputs.isEmpty {
        // As if it had never started: the results from before are back too.
        (outputs, failures, wasStopped) = earlier
        goBack()
        return
      }
      if !outputs.isEmpty { lastOutputs = outputs }
      converted = (files, tally.saved, tally.total, folderName)
      outcome = decided.picks.count == 1 ? await outcome(of: decided.picks[0], outputs) : nil
      wasStopped = isCutShort
      if failures.isEmpty, !outputs.isEmpty, !isCutShort {
        // The files are already saved; this only lets the green close the circle. A click skips it.
        isFinishing = true
        try? await Task.sleep(for: .seconds(WheelMotion.fillDuration + WheelMotion.popPause))
      }
      note = nil
      trail = []
      go(.done)
    }
  }

  /// Opens a page from the slice that was pressed for it, with what that decided.
  func enter(_ next: Page, from index: Int, with changed: Plan? = nil, returningTo place: Int? = nil) {
    trail.append(Step(page: page, index: index, plan: plan, sizing: sizing))
    if let changed { plan = changed }
    go(next, returningTo: place)
  }

  /// Returns to the page before this one, or does nothing if there is none.
  @discardableResult
  private func goBack() -> Bool {
    guard let step = trail.popLast() else { return false }
    plan = step.plan
    sizing = step.sizing
    go(step.page, returningTo: step.index)
    return true
  }

  private func go(_ next: Page, returningTo index: Int? = nil) {
    page = next
    returnedTo = index
    highlighted = nil
    isCheckHighlighted = false
    pressed = nil
    turn += 1
  }
}
