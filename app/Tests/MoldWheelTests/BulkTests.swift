import Foundation
import Testing
@testable import MoldWheel

/// Knows files by their ending, and puts results together as engine/CONTRACT.md says.
final class MixedConverter: Converter, @unchecked Sendable {
  private(set) var picks: [Pick] = []
  private(set) var send: AsyncStream<ConvertEvent>.Continuation?
  /// Waits for the test to send the events.
  var isHeld = false
  /// Files that can't be read, by their whole name.
  var broken: Set<String> = []
  /// How big files are, by their ending. Those can be brought to a size.
  var measures: [String: FileMeasure] = [:]

  static let kinds: [String: (kind: String, own: [String])] = [
    "mp3": ("audio", ["wav", "flac", "m4a"]), "png": ("image", ["jpg", "heic", "pdf"]),
    "pdf": ("document", ["txt"]), "stl": ("model", ["obj"]), "": ("folder", []), "xyz": ("", []), "zip": ("archive", ["folder", "tar"]),
    // These two share nothing, though both are archives.
    "gz": ("archive", ["folder"]), "7z": ("archive", ["iso"]),
    // More than fit on a page.
    "srt": ("subtitle", (0..<11).map { "sub\($0)" }),
  ]

  /// Files with another ending can become nothing.
  static func info(_ file: URL) -> FileInfo {
    guard let (kind, own) = kinds[file.pathExtension] else { return FileInfo(kind: "", formats: []) }
    func format(_ id: String, _ group: String) -> Format { Format(id: id, title: id.uppercased(), group: group) }
    let packs = kind == "archive" ? [] : ["zip", "tar"]
    let formats = own.map { format($0, $0 == "pdf" ? "document" : kind) } + packs.map { format($0, "archive") }
    return FileInfo(kind: kind, formats: formats, canCombine: own.contains("pdf") || file.pathExtension == "pdf")
  }

  static func jobs(_ pick: Pick) -> [[URL]] {
    if pick.combine { return [pick.files] }
    guard pick.format.group == "archive", pick.format.id != "folder" else { return pick.files.map { [$0] } }
    let loose = pick.files.filter { info($0).kind != "archive" }
    return (loose.isEmpty ? [] : [loose]) + pick.files.filter { info($0).kind == "archive" }.map { [$0] }
  }

  func inspect(_ files: [URL]) -> [FileInfo] {
    files.map {
      var info = Self.info($0)
      info.measure = measures[$0.pathExtension]
      return info
    }
  }

  func convert(_ picks: [Pick], into folder: URL, quality: Double) -> AsyncStream<ConvertEvent> {
    self.picks = picks
    return AsyncStream { stream in
      send = stream
      guard !isHeld else { return }
      for pick in picks {
        for job in Self.jobs(pick) {
          let name = job[0].deletingPathExtension().lastPathComponent
          stream.yield(
            job.contains { broken.contains($0.lastPathComponent) } ? .failed(source: job[0], message: "Broken file")
              : .finished(source: job[0], outputs: [folder.appending(path: "\(name).\(pick.format.id)")]))
        }
      }
      stream.finish()
    }
  }
}

private let big = FileMeasure(bytes: 8_400_000, width: 4032, height: 3024, canScale: true)

private func files(_ names: String...) -> [URL] { names.map { URL(filePath: "/tmp/\($0)", directoryHint: .notDirectory) } }

private func plan(_ files: [URL]) -> Plan { Plan(files: files, infos: files.map(MixedConverter.info)) }

/// Everything that shows, to see that a way back leads to the very same page.
private struct Look: Equatable {
  let page: WheelModel.Page, slices: [Slice], caption: String?, position: String?, appliesToAll: Bool?

  @MainActor init(_ m: WheelModel) {
    (page, slices, caption, position, appliesToAll) = (m.page, m.slices, m.caption, m.position, m.appliesToAll)
  }
}

@Suite struct Plans {
  let songs = files("a.mp3", "b.mp3", "c.mp3")

  @Test func theFirstFileOrAllOfThem() {
    var p = plan(songs)
    #expect(p.current == [0, 1, 2] && p.isForAll && p.isBatch && !p.isPartial && p.caption == "3 files" && p.position == nil)
    p.toggleForAll()
    #expect(p.current == [0] && p.caption == "a.mp3" && p.position == 0 && p.isPartial)
    p.choose(p.formats[0])
    #expect(p.current == [1] && p.position == 1)
    p.toggleForAll()
    #expect(p.current == [1, 2] && p.caption == "2 files left")
    p.choose(p.formats[1])
    #expect(p.isDecided && !p.isSimple && p.current.isEmpty && p.formats.isEmpty && p.caption == "")
    #expect(p.choices.map(\.name) == ["a.mp3", "2 audio files"])
    #expect(p.picks.map(\.files) == [[songs[0]], [songs[1], songs[2]]] && p.picks.map(\.format.id) == ["wav", "flac"])
  }

  @Test func namesSayWhatTheFilesAre() {
    var p = plan(files("a.mp3", "b.mp3", "c.stl", "d.stl", "one", "two", "e.xyz", "f.xyz", "g.png", "h.srt", "i.srt"))
    #expect(p.caption == "11 files" && p.isMixed)
    p.splitByKind()
    var names: [String] = []
    while !p.isDecided {
      names.append(p.caption)
      #expect(!p.isMixed)
      p.choose(nil)
    }
    #expect(names == ["2 audio files", "2 3D files", "2 folders", "2 other files", "g.png", "2 subtitle files"])
    #expect(p.picks.isEmpty && p.results.isEmpty)
  }

  /// By kind the songs are fine, but the archives still have nothing in common.
  @Test func filesThatShareNothingAreSplitByThemselves() {
    var p = plan(files("a.mp3", "b.gz", "c.mp3", "d.7z", "e.gz"))
    #expect(p.current == [0, 2] && p.caption == "2 audio files")
    p.choose(p.formats[0])
    #expect(p.current == [1, 4] && p.caption == "2 archive files" && p.formats.map(\.id) == ["folder"])
    p.choose(p.formats[0])
    #expect(p.current == [3] && p.position == 3 && p.formats.map(\.id) == ["iso"])
  }

  @Test func aSplitChoiceKeepsItsPlace() {
    var p = plan(songs + files("d.png"))
    p.splitByKind()
    p.choose(p.formats[0])
    p.choose(nil)
    p.toggleForAll()
    p.reopen(0)
    #expect(p.isForAll && p.current == [0, 1, 2] && p.reopened == 0 && p.caption == "3 audio files")
    p.toggleForAll()
    p.choose(p.formats[1])
    p.choose(nil)
    p.choose(p.formats[0])
    #expect(p.isDecided && p.choices.map(\.name) == ["a.mp3", "b.mp3", "c.mp3", "d.png"])
    #expect(p.choices.map { $0.format?.id } == ["flac", nil, "wav", nil])
    #expect(p.summary == ("2 files", "2 formats"))
  }

  /// Whatever is picked, in any order: every file ends up in one choice, with a format it can become.
  @Test func everyFileIsDecidedOnce() {
    let endings = Array(MixedConverter.kinds.keys)
    for round in 0..<400 {
      let all = (0..<Int.random(in: 1...12)).map { index in
        let ending = endings.randomElement()!
        return URL(filePath: "/tmp/file\(index)" + (ending.isEmpty ? "" : "." + ending))
      }
      func canBecome(_ files: [Int], _ format: Format) -> Bool { files.allSatisfy { MixedConverter.info(all[$0]).formats.contains(format) } }
      var p = plan(all), reopenings = 3
      while true {
        if p.isDecided {
          #expect(p.choices.flatMap(\.files).sorted() == Array(all.indices), "round \(round)")
          #expect(p.choices.allSatisfy { choice in choice.format.map { canBecome(choice.files, $0) } ?? true })
          #expect(p.results == p.picks.flatMap(MixedConverter.jobs))
          guard reopenings > 0 else { break }
          reopenings -= 1
          p.reopen(p.choices.indices.randomElement()!)
        }
        #expect(!p.formats.isEmpty && p.formats.allSatisfy { canBecome(p.current, $0) })
        switch Int.random(in: 0..<5) {
        case 0 where p.isBatch: p.toggleForAll()
        case 1 where p.isMixed: p.splitByKind()
        case 2 where p.isPartial: p.choose(nil)
        default: p.choose(p.formats.randomElement()!)
        }
      }
    }
  }
}

@Suite struct Tallies {
  let all = files("a.png", "b.png", "c.png"), other = files("d.zip")[0]

  @Test func aSharedResultIsOne() {
    var tally = Tally([all, [other]])
    #expect(tally.total == 2 && tally.progress == nil && tally.isShared(all[1]) && !tally.isShared(other))
    tally.hear(.progress(source: all[0], fraction: 0.5))
    #expect(tally.progress == 0.25)
    tally.hear(.finished(source: all[0], outputs: []))
    #expect(tally.progress == 0.5 && tally.saved == 1 && !tally.isComplete)
    tally.hear(.finished(source: other, outputs: []))
    #expect(tally.progress == 1 && tally.isComplete)
  }

  /// A failure can name the file to blame, which need not be the one that told of the progress.
  @Test func aFailureCountsForTheResultItsFileWentInto() {
    var tally = Tally([all, [other]])
    tally.hear(.progress(source: all[0], fraction: 0.8))
    #expect(tally.progress == 0.4)
    tally.hear(.failed(source: all[2], message: ""))
    #expect(tally.progress == 0 && tally.failed == 1 && !tally.isComplete)
    // Whatever else is heard about that result, it is over.
    tally.hear(.failed(source: all[1], message: ""))
    tally.hear(.progress(source: all[0], fraction: 0.9))
    #expect(tally.progress == 0 && tally.failed == 1 && !tally.isComplete)
    tally.hear(.finished(source: other, outputs: []))
    #expect(tally.progress == 0.5 && tally.isComplete)
  }

  @Test func oneResultWaitsForWord() {
    var tally = Tally([[other]])
    tally.hear(.finished(source: other, outputs: []))
    #expect(tally.progress == nil && tally.isComplete)
    tally = Tally([[other]])
    tally.hear(.progress(source: other, fraction: 0.4))
    #expect(tally.progress == 0.4)
    tally.hear(.finished(source: other, outputs: []))
    #expect(tally.progress == 1)
  }
}

@MainActor
@Suite struct Bulk {
  let converter = MixedConverter()
  let host = WheelFakeHost()
  let m: WheelModel
  let five = files("a.mp3", "b.mp3", "c.mp3", "d.mp3", "e.mp3")
  let mixed = files("a.mp3", "b.png", "c.mp3", "d.png", "e.mp3")

  init() {
    m = model(converter)
    m.host = host
  }

  /// Pastes the files on the first page.
  private func open(_ files: [URL]) async {
    host.clipboard = files
    m.prepareToOpen()
    if m.page == .done { m.press(m.slices.firstIndex { $0.action == .startOver }!) }
    m.press(1)
    await settle { m.page != .reading }
  }

  private func press(_ titles: String...) throws {
    for title in titles { m.press(try #require(m.slices.firstIndex { $0.title == title }, "no \(title) in \(m.slices.map(\.title))")) }
  }

  private var titles: [String] { m.slices.map(\.title) }
  private var details: [String?] { m.slices.map(\.detail) }

  // MARK: Choosing

  @Test func oneClickStillConvertsEverything() async throws {
    await open(five)
    #expect(titles == ["WAV", "FLAC", "M4A", "ZIP", "TAR"], "no Skip and no By Kind")
    #expect(m.caption == "5 files" && m.position == nil && m.appliesToAll == true)
    try press("WAV")
    #expect(m.page == .converting && m.caption == "5 files to WAV" && m.pageTitle == "Converting 5 files to WAV" && m.filling.count == 5)
    await settle { m.page == .done }
    #expect(converter.picks == [Pick(files: five, format: MixedConverter.info(five[0]).formats[0])])
    #expect(m.caption == "5 files saved to Downloads" && m.outputs.count == 5)
  }

  @Test func oneFileHasNoneOfThis() async throws {
    await open([five[0], five[0]])
    #expect(m.files.count == 1, "the same file twice is one file")
    #expect(m.appliesToAll == nil && m.position == nil && m.caption == "a.mp3" && !titles.contains("Skip"))
    let turn = m.turn
    m.toggleAppliesToAll()
    #expect(m.turn == turn && m.appliesToAll == nil)
    try press("WAV")
    #expect(m.page == .converting && m.caption == "a.mp3 to WAV")
  }

  @Test func fileByFile() async throws {
    await open(five)
    m.toggleAppliesToAll()
    for (index, file) in five.enumerated() {
      #expect(m.caption == file.lastPathComponent && m.position == "\(index + 1) of 5")
      #expect(m.pageTitle == "Formats for \(file.lastPathComponent)" && titles.last == "Skip")
      #expect(m.appliesToAll == (index < 4 ? false : nil), "the last file needs no checkbox")
      try press(["WAV", "FLAC", "Skip", "WAV", "M4A"][index])
    }
    #expect(m.page == .review(offset: 0) && m.pageTitle == "Review" && m.caption == "4 files to 3 formats" && m.position == nil && m.appliesToAll == nil)
    #expect(titles == ["Convert", "a.mp3", "b.mp3", "c.mp3", "d.mp3", "e.mp3"])
    #expect(details == [nil, "WAV", "FLAC", "Skipped", "WAV", "M4A"])
    #expect(m.slices.map(\.isMain) == [true, false, false, false, false, false])
    m.highlighted = 2
    #expect(m.caption == "b.mp3 to FLAC", "the whole name, which the slice may have cut")
    m.highlighted = 3
    #expect(m.caption == "c.mp3, skipped")
    m.highlighted = 0
    #expect(m.caption == "4 files to 3 formats")
    #expect(m.slices.map(\.isName) == [false, true, true, true, true, true])
    converter.isHeld = true
    try press("Convert")
    #expect(m.caption == "4 files to 3 formats" && m.pageTitle == "Converting 4 files to 3 formats" && m.filling.count == 6)
    converter.send?.yield(.finished(source: five[0], outputs: [five[0]]))
    await settle { m.progress != nil }
    #expect(m.progress == 0.25, "the skipped file does not count")
    m.back()
    await settle { m.page == .done }
    #expect(m.caption == "1 of 4 saved")
  }

  @Test func allTheRestAtFileThree() async throws {
    await open(five)
    m.toggleAppliesToAll()
    try press("WAV", "FLAC")
    #expect(m.position == "3 of 5")
    m.toggleAppliesToAll()
    #expect(m.caption == "3 files left" && m.position == nil && m.appliesToAll == true && titles.last == "Skip")
    try press("M4A")
    #expect(titles == ["Convert", "a.mp3", "b.mp3", "3 audio files"] && details == [nil, "WAV", "FLAC", "M4A"])
    #expect(m.slices.map(\.isName) == [false, true, true, false])
    try press("Convert")
    await settle { m.page == .done }
    #expect(converter.picks.map(\.files) == [[five[0]], [five[1]], Array(five[2...])])
    #expect(m.outputs.count == 5 && m.caption == "5 files saved to Downloads")
  }

  @Test func theSameFormatForEachIsNamed() async throws {
    await open(files("a.mp3", "b.mp3"))
    m.toggleAppliesToAll()
    try press("WAV", "WAV", "Convert")
    #expect(m.caption == "2 files to WAV")
  }

  /// The checkbox turns the page only when there is something else to show, and never adds a step back.
  @Test func theCheckboxIsNoStep() async throws {
    await open(five)
    m.isCheckHighlighted = true
    var turn = m.turn
    m.toggleAppliesToAll()
    #expect(m.turn == turn + 1 && m.returnedTo == nil && m.isCheckHighlighted, "Skip came in, and the keyboard is still on the checkbox")
    try press("WAV")
    turn = m.turn
    m.highlighted = 2
    m.toggleAppliesToAll()
    #expect(m.turn == turn && m.highlighted == 2 && m.caption == "4 files left", "the same slices stay where they are")
    m.back()
    #expect(m.caption == "a.mp3" && m.returnedTo == 0)
    m.back()
    #expect(m.page == .home && m.returnedTo == 1)
  }

  /// From inside a kind or behind More it starts at the first page, and back still leads to the file before.
  @Test func theCheckboxLeavesAKindAndMore() async throws {
    for title in ["Archive", "More"] {
      await open(files("a.srt", "b.srt", "c.srt"))
      m.toggleAppliesToAll()
      try press("SUB0", title)
      #expect(m.page != .formats(group: nil, offset: 0) && m.caption == "b.srt")
      m.toggleAppliesToAll()
      #expect(m.page == .formats(group: nil, offset: 0) && m.returnedTo == nil && m.caption == "2 files left")
      m.back()
      #expect(m.caption == "a.srt" && m.returnedTo == 0)
      m.back()
      #expect(m.page == .home)
    }
  }

  @Test func moreGoesRoundWithinOneFile() async throws {
    await open(files("a.srt", "b.srt"))
    m.toggleAppliesToAll()
    try press("SUB0")
    let first = Look(m)
    #expect(titles.suffix(3) == ["Archive", "Skip", "More"])
    try press("More")
    #expect(!titles.contains("Skip"), "on the first page only")
    try press("More")
    #expect(Look(m) == first)
    m.back()
    #expect(m.caption == "a.srt", "to the file before, not round again")
  }

  // MARK: Kinds

  @Test func byKindAsksForEachKind() async throws {
    await open(mixed)
    #expect(titles == ["By Kind", "ZIP", "TAR"] && m.caption == "5 files")
    try press("By Kind")
    #expect(m.caption == "3 audio files" && m.appliesToAll == true && titles == ["WAV", "FLAC", "M4A", "ZIP", "TAR", "Skip"])
    m.toggleAppliesToAll()
    #expect(m.caption == "a.mp3" && m.position == "1 of 5")
    try press("WAV")
    #expect(m.caption == "c.mp3" && m.position == "3 of 5", "its place among all the files")
    m.toggleAppliesToAll()
    #expect(m.caption == "2 files left")
    try press("FLAC")
    #expect(m.caption == "2 image files" && m.appliesToAll == true)
    #expect(titles == ["JPG", "HEIC", "PDF", "Merge PDF", "ZIP", "TAR", "Skip"])
    try press("JPG")
    #expect(titles == ["Convert", "a.mp3", "2 audio files", "2 image files"])
    try press("Convert")
    await settle { m.page == .done }
    #expect(m.outputs.map(\.lastPathComponent).sorted() == ["a.wav", "b.jpg", "c.flac", "d.jpg", "e.flac"])
  }

  @Test func nothingInCommonGoesByKind() async throws {
    await open(files("a.mp3", "b.gz", "c.mp3"))
    #expect(m.caption == "2 audio files" && !titles.contains("By Kind") && m.note == nil)
    try press("WAV")
    #expect(m.caption == "b.gz" && m.position == "2 of 3" && m.appliesToAll == nil && titles == ["FOLDER", "Skip"])
    try press("FOLDER")
    #expect(titles == ["Convert", "2 audio files", "b.gz"])
  }

  @Test func aFileThatCanBecomeNothingIsReported() async throws {
    await open(files("a.mp3", "strange.what", "c.mp3"))
    #expect(m.caption == "2 files" && m.appliesToAll == true)
    try press("WAV")
    #expect(m.caption == "2 files to WAV", "one choice for all that can be converted")
    await settle { m.page == .done }
    #expect(m.failures == [Failure(file: files("strange.what")[0], message: "Mold can't convert this file")])
    #expect(m.caption == "2 saved to Downloads, 1 failed")
    await open(files("a.what", "b.what"))
    #expect(m.page == .home && m.caption == "Mold can't convert these files")
  }

  // MARK: Review

  @Test func skippingEverythingConvertsNothing() async throws {
    await open(files("a.mp3", "b.mp3"))
    m.toggleAppliesToAll()
    try press("Skip", "Skip")
    #expect(titles == ["Convert", "a.mp3", "b.mp3"] && m.slices.map(\.isEnabled) == [false, true, true])
    #expect(m.caption == "Every file is skipped")
    m.press(0)
    #expect(m.page == .review(offset: 0) && converter.picks.isEmpty)
    try press("b.mp3", "WAV")
    #expect(m.slices[0].isEnabled)
    try press("Convert")
    #expect(m.caption == "b.mp3 to WAV")
  }

  @Test func aChoiceCanBeChanged() async throws {
    await open(five)
    m.toggleAppliesToAll()
    try press("WAV", "WAV", "WAV", "WAV", "WAV")
    let review = Look(m)
    try press("c.mp3")
    #expect(m.caption == "c.mp3" && m.position == "3 of 5" && m.appliesToAll == nil && titles.last == "Skip" && m.hole == .back)
    m.back()
    #expect(Look(m) == review && m.returnedTo == 3)
    try press("c.mp3", "FLAC")
    #expect(m.page == .review(offset: 0) && m.returnedTo == 3 && details == [nil, "WAV", "WAV", "FLAC", "WAV", "WAV"])
    // Undone one at a time: the new choice, then the way to it.
    m.back()
    #expect(m.caption == "c.mp3" && m.returnedTo == 1)
    m.back()
    #expect(Look(m) == review)
  }

  @Test func aBatchCanBeSplitThere() async throws {
    await open(mixed)
    try press("By Kind", "WAV", "JPG", "3 audio files")
    #expect(m.caption == "3 audio files" && m.appliesToAll == true)
    m.toggleAppliesToAll()
    try press("FLAC")
    m.toggleAppliesToAll()
    #expect(m.caption == "2 files left")
    try press("M4A")
    #expect(titles == ["Convert", "a.mp3", "2 audio files", "2 image files"] && m.returnedTo == 1)
    #expect(details == [nil, "FLAC", "M4A", "JPG"])
  }

  @Test func theReviewHasPagesToo() async throws {
    let all = (0..<20).map { URL(filePath: "/tmp/song \($0).mp3") }
    await open(all)
    m.toggleAppliesToAll()
    for _ in all { try press("WAV") }
    var seen: [String] = []
    repeat {
      #expect(m.slices.count <= WheelModel.maxSlices && titles.last == "More")
      #expect(m.pageTitle == (seen.isEmpty ? "Review" : "More choices") && titles.contains("Convert") == seen.isEmpty)
      seen += m.slices.filter(\.isName).map(\.title)
      try press("More")
    } while m.page != .review(offset: 0) && seen.count < 40
    #expect(seen == all.map(\.lastPathComponent))
    #expect(m.returnedTo == nil)
    // A choice made again leads back to its own page, also when a split moved the pages.
    for song in ["song 2.mp3", "song 9.mp3", "song 19.mp3"] {
      while !titles.contains(song) { try press("More") }
      let page = m.page, index = titles.firstIndex(of: song)
      try press(song, "FLAC")
      #expect(m.page == page && m.returnedTo == index && m.slices[index!].detail == "FLAC")
    }
    // Coming round to the first page must not undo what was changed on a later one.
    while m.page != .review(offset: 0) { try press("More") }
    #expect(m.slices.first { $0.title == "song 2.mp3" }?.detail == "FLAC")
    m.back()
    #expect(m.page != .home && m.returnedTo != nil)
  }

  @Test func aSplitBatchIsFoundOnAnotherPage() async throws {
    let songs = (0..<12).map { URL(filePath: "/tmp/song \($0).mp3") }
    await open(songs + files("x.png", "y.png", "z.png"))
    try press("By Kind")
    m.toggleAppliesToAll()
    for _ in songs { try press("WAV") }
    m.toggleAppliesToAll()
    try press("JPG", "More", "3 image files")
    m.toggleAppliesToAll()
    try press("JPG", "HEIC", "Skip")
    #expect(m.slices[try #require(m.returnedTo)].title == "x.png")
    var seen: [String] = []
    while m.page != .review(offset: 0) { try press("More") }
    repeat {
      seen += m.slices.filter(\.isName).map(\.title)
      try press("More")
    } while m.page != .review(offset: 0) && seen.count < 40
    #expect(seen == songs.map(\.lastPathComponent) + ["x.png", "y.png", "z.png"])
  }

  /// Any walk through the choices can be undone page by page, exactly, back to the first page.
  @Test func backUndoesEverything() async {
    let all = files("a.mp3", "b.png", "c.mp3", "d.srt", "e.png", "folder", "f.srt", "g.srt", "h.stl")
    var reviews = 0, furthest = 0
    converter.isHeld = true
    for round in 0..<60 {
      converter.measures = round % 2 == 0 ? [:] : ["png": big, "mp3": FileMeasure(bytes: 4_000_000)]
      await open(all)
      // Each page as it was left. The checkbox is no step, and a page is left with it as it is then.
      var looks: [Look] = []
      for _ in 0..<40 {
        if case .formats(nil, 0) = m.page, m.appliesToAll != nil, Int.random(in: 0..<3) == 0 { m.toggleAppliesToAll() }
        let open = m.slices.indices.filter {
          // Round to the first page is a way back as well.
          if case .more(let next) = m.slices[$0].action { return !isFirst(next) }
          switch m.slices[$0].action {
          // These change the page, and are no steps.
          case .place, .turn, .size(.digit), .size(.delete), .convertAll: return false
          default: return m.slices[$0].isEnabled
          }
        }
        guard let index = open.randomElement() else { break }
        let look = Look(m)
        m.press(index)
        if m.page == .converting {
          // One format for everything. Stopping leads back to the same page.
          m.back()
          await settle { m.page != .converting }
          #expect(Look(m) == look)
          break
        }
        // The number pad is a clock.
        let isPad = m.slices.first?.action == .size(.go)
        #expect(isPad ? m.slices.count == 12 : (1...WheelModel.maxSlices).contains(m.slices.count))
        looks.append(look)
        if case .review = m.page { reviews += 1 }
      }
      furthest = max(furthest, looks.count)
      for look in looks.reversed() {
        m.back()
        #expect(Look(m) == look && m.returnedTo != nil, "round \(round)")
      }
      m.back()
      #expect(m.page == .home && m.returnedTo == 1 && m.hole == .empty)
    }
    #expect(reviews > 0 && furthest > 10)
  }

  private func isFirst(_ page: WheelModel.Page) -> Bool {
    switch page {
    case .formats(_, 0), .review(0): true
    default: false
    }
  }

  // MARK: Converting

  @Test func anArchiveIsOneResult() async throws {
    converter.isHeld = true
    await open(five)
    try press("ZIP")
    converter.send?.yield(.finished(source: five[0], outputs: [five[0]]))
    converter.send?.finish()
    await settle { m.isFinishing }
    #expect(m.isFinishing && m.progress != 0.2, "it used to stop at a fifth of the ring")
    m.back()
    await settle { m.page == .done }
    #expect(m.caption == "Saved to Downloads" && !m.wasStopped)
  }

  /// Loose files go into one archive and each archive is packed again by itself, in every choice.
  @Test func resultsAreCountedNotFiles() async throws {
    let all = files("a.png", "b.png", "c.png", "one.zip", "two.zip", "d.mp3")
    converter.isHeld = true
    await open(all)
    #expect(titles == ["By Kind", "TAR"])
    try press("TAR")
    #expect(m.caption == "6 files to TAR")
    converter.send?.yield(.finished(source: all[0], outputs: [all[0]]))
    await settle { m.progress != nil }
    #expect(m.progress == 1.0 / 3)
    converter.send?.yield(.finished(source: all[3], outputs: [all[3]]))
    await settle { m.outputs.count == 2 }
    m.back()
    await settle { m.page == .done }
    #expect(m.caption == "2 of 3 saved")
  }

  @Test func onePDFInAPlan() async throws {
    converter.isHeld = true
    await open(mixed)
    try press("By Kind", "WAV", "Merge PDF", "Merge")
    #expect(details == [nil, "WAV", "Merge PDF"])
    try press("Convert")
    #expect(m.caption == "5 files to 2 formats" && converter.picks.map(\.combine) == [false, true])
    converter.send?.yield(.progress(source: mixed[1], fraction: 0.8))
    await settle { m.progress != nil }
    #expect(m.progress == 0.2, "three songs and one PDF")
    // The file to blame, not the one the progress came from.
    converter.send?.yield(.failed(source: mixed[3], message: "d.png is damaged."))
    await settle { !m.failures.isEmpty }
    #expect(m.progress == 0)
    for song in [0, 2, 4] { converter.send?.yield(.finished(source: mixed[song], outputs: [mixed[song]])) }
    m.back()
    await settle { m.page == .done }
    #expect(!m.wasStopped && m.caption == "3 saved to Downloads, 1 failed", "all four were over before the stop")
  }

  @Test func onePDFAloneIsNamed() async throws {
    await open(files("a.png", "b.png"))
    try press("Merge PDF", "Merge")
    #expect(m.caption == "2 files to one PDF")
  }

  // MARK: With Resize and One PDF

  @Test func everythingStandsOnOnePage() async throws {
    converter.measures = ["png": big, "pdf": FileMeasure(bytes: 4_000_000)]
    await open(files("a.png", "b.pdf", "c.png", "d.pdf", "e.png"))
    #expect(titles == ["By Kind", "ZIP", "TAR", "Merge PDF", "Resize"])
    m.toggleAppliesToAll()
    #expect(titles == ["JPG", "HEIC", "PDF", "ZIP", "TAR", "Resize", "Skip"])
    try press("JPG")
    m.toggleAppliesToAll()
    #expect(m.caption == "4 files left" && titles == ["By Kind", "ZIP", "TAR", "Merge PDF", "Resize", "Skip"])
    // By kind there is more room for the kind itself.
    try press("By Kind")
    #expect(m.caption == "2 document files" && titles == ["TXT", "ZIP", "TAR", "Merge PDF", "Resize", "Skip"])
    try press("Skip")
    #expect(m.caption == "2 image files" && titles == ["JPG", "HEIC", "PDF", "Merge PDF", "ZIP", "TAR", "Resize", "Skip"])
  }

  /// The kinds asked for least make room for the files' own formats.
  @Test func archivesGoBehindMoreFirst() async throws {
    converter.measures = ["png": big, "srt": big]
    await open(files("a.srt", "b.png"))
    m.toggleAppliesToAll()
    #expect(titles == ["SUB0", "SUB1", "SUB2", "SUB3", "Archive", "Resize", "Skip", "More"])
    let list = (0..<9).map { Format(id: "i\($0)", title: "I\($0)", group: "image") }
      + ["pdf", "txt"].map { Format(id: $0, title: $0.uppercased(), group: "document") }
      + ["zip", "tar"].map { Format(id: $0, title: $0.uppercased(), group: "archive") }
    let engine = SizingConverter(Dictionary(uniqueKeysWithValues: five.map { ($0, big) }), list: list), other = model(engine)
    other.load(five)
    await settle { other.page == .formats(group: nil, offset: 0) }
    #expect(other.slices.map(\.title) == ["I0", "I1", "I2", "I3", "Merge PDF", "Document", "Resize", "More"])
    other.toggleAppliesToAll()
    #expect(other.slices.map(\.title) == ["I0", "I1", "I2", "I3", "Document", "Resize", "Skip", "More"])
    other.press(7)
    #expect(other.slices.suffix(2).map(\.title) == ["Archive", "More"])
  }

  @Test func eachFileGetsItsOwnSize() async throws {
    converter.isHeld = true
    converter.measures = ["png": big, "mp3": FileMeasure(bytes: 40_000_000)]
    await open(files("a.png", "b.png", "c.mp3"))
    m.toggleAppliesToAll()
    try press("Resize")
    #expect(m.appliesToAll == nil && !m.showsCheck, "the question was about the format page")
    try press("px wide", "1920 px")
    #expect(m.caption == "b.png" && m.position == "2 of 3")
    try press("JPG", "Resize", "MB", "25 MB")
    #expect(titles == ["Convert", "a.png", "b.png", "c.mp3"] && details == [nil, "1920 px wide", "JPG", "under 25 MB"])
    #expect(m.caption == "3 files to 3 formats and sizes")
    // Made again, it comes back to its place.
    try press("a.png", "Resize", "%", "50%")
    #expect(details == [nil, "50%", "JPG", "under 25 MB"] && m.returnedTo == 1)
    try press("Convert")
    #expect(converter.picks.map(\.size) == [.percent(50), nil, .bytes(25_000_000)] && converter.picks.map(\.files.count) == [1, 1, 1])
  }

  /// The order belongs to the choice, however many PDFs are made.
  @Test func onePDFKeepsItsOrderInTheReview() async throws {
    converter.isHeld = true
    await open(files("a.png", "b.png", "x.pdf", "y.pdf", "s.mp3"))
    try press("By Kind", "Merge PDF")
    #expect(m.orderPage.order.items.map(\.name) == ["a.png", "b.png"] && m.pageTitle == "Order of 2 image files")
    m.moveFile(1, to: 0)
    try press("Merge", "Merge PDF")
    m.moveFile(1, to: 0)
    try press("Merge", "WAV")
    #expect(details == [nil, "Merge PDF", "Merge PDF", "WAV"])
    try press("2 image files", "Merge PDF")
    #expect(m.orderPage.order.items.map(\.name) == ["b.png", "a.png"])
    try press("Merge", "Convert")
    #expect(converter.picks.map { $0.files.map(\.lastPathComponent) } == [["b.png", "a.png"], ["y.pdf", "x.pdf"], ["s.mp3"]])
    #expect(converter.picks.map(\.combine) == [true, true, false])
    converter.send?.yield(.failed(source: files("x.pdf")[0], message: "This file is protected"))
    await settle { !m.failures.isEmpty }
    #expect(m.failures[0].reason == "x.pdf: This file is protected")
  }

  /// The message of an archive names the bad file itself, so the first file's name would only mislead.
  @Test func aSharedFailureSpeaksForItself() async throws {
    converter.isHeld = true
    await open(five)
    try press("ZIP")
    converter.send?.yield(.failed(source: five[0], message: "c.mp3 can't be found."))
    converter.send?.finish()
    await settle { m.page == .done }
    try press("Errors")
    #expect(m.caption == "c.mp3 can't be found.")
    m.press(0)
    #expect(m.caption == "c.mp3 can't be found.")
    try press("Copy List")
    #expect(host.text == "c.mp3 can't be found.")
  }

  @Test func filesOfSeveralFormatsCanFail() async throws {
    converter.broken = ["c.mp3", "d.png"]
    await open(mixed)
    try press("By Kind", "WAV", "JPG", "Convert")
    await settle { m.page == .done }
    #expect(m.caption == "3 saved to Downloads, 2 failed" && Set(m.failures.map(\.file)) == [mixed[2], mixed[3]])
  }

  @Test func stoppingKeepsThePlan() async throws {
    converter.isHeld = true
    await open(mixed)
    try press("By Kind", "WAV", "JPG")
    let review = Look(m)
    try press("Convert")
    m.back()
    await settle { m.page != .converting }
    #expect(Look(m) == review && m.returnedTo == 0)
    try press("2 image files", "HEIC", "Convert")
    #expect(converter.picks.map(\.format.id) == ["wav", "heic"])
    m.back()
    await settle { m.page != .converting }
    // Started from a format, it goes back to that format with nothing decided.
    await open(five)
    try press("WAV")
    m.back()
    await settle { m.page != .converting }
    #expect(m.returnedTo == 0 && m.caption == "5 files" && m.appliesToAll == true)
  }

  @Test func convertAgainStartsFromTheWholeSelection() async throws {
    await open(five)
    m.toggleAppliesToAll()
    try press("Skip", "WAV", "WAV", "Skip", "Skip", "Convert")
    await settle { m.page == .done }
    #expect(m.outputs.count == 2 && m.caption == "2 files saved to Downloads")
    try press("Convert Again")
    await settle { m.page == .formats(group: nil, offset: 0) }
    #expect(m.files == five && m.caption == "5 files" && m.appliesToAll == true && !titles.contains("Skip"))
    m.back()
    #expect(m.page == .done && m.returnedTo == 2)
  }

  @Test func settingsAndNewFilesOnTheWay() async throws {
    await open(five)
    m.toggleAppliesToAll()
    try press("WAV")
    let look = Look(m)
    m.showSettings()
    #expect(m.appliesToAll == nil && m.position == nil)
    m.showShortcuts()
    m.back()
    m.back()
    #expect(Look(m) == look)
    // Dropped files start afresh, with nothing to go back to.
    m.load(mixed)
    await settle { m.page != .reading }
    #expect(m.caption == "5 files" && m.appliesToAll == true && titles.first == "By Kind" && m.hole == .close)
    try press("By Kind", "WAV", "JPG")
    m.showSettings()
    m.back()
    #expect(m.page == .review(offset: 0) && titles.count == 3)
    m.prepareToOpen()
    #expect(m.page == .home && m.hole == .empty)
  }

  // MARK: Thousands of files

  /// All of this is read on every mouse move, so it must not depend on how many files there are.
  @Test func thousandsOfFilesAreAsQuickAsFive() async throws {
    let clock = ContinuousClock()
    let many = (0..<5000).map { URL(filePath: "/tmp/file \($0)." + ["mp3", "png", "mp3", "stl"][$0 % 4]) }
    func move() -> Double {
      let time = clock.measure {
        for step in 0..<200 {
          _ = (m.slices, m.caption, m.position, m.appliesToAll, m.pageTitle)
          m.highlight(at: WheelGeometry.point(angle: Double(step) / 32, radius: 105))
        }
      }
      return time / .microseconds(200)
    }
    var report: [String] = []
    func check(_ name: String) {
      // The best of a few, as other work can get in between. In a debug build a page of slices takes some 20.
      let cost = (0..<5).map { _ in move() }.min()!
      report.append("\(name) \(Int(cost)) µs")
      #expect(cost < 1000, "\(name)")
    }
    let loading = clock.measure { m.load(many) }
    #expect(loading < .milliseconds(200))
    await settle { m.page != .reading }
    #expect(m.caption == "5000 files")
    check("all files")
    let split = try clock.measure { try press("By Kind") }
    #expect(m.caption == "2500 audio files")
    check("a kind")
    m.toggleAppliesToAll()
    let picks = try clock.measure { for _ in 0..<300 { try press("WAV") } }
    check("one file")
    m.toggleAppliesToAll()
    #expect(m.caption == "2200 files left")
    try press("FLAC", "JPG", "OBJ")
    #expect(m.page == .review(offset: 0))
    check("review")
    converter.isHeld = true
    let start = try clock.measure { try press("Convert") }
    #expect(m.caption == "5000 files to 4 formats")
    let heard = await clock.measure {
      for file in many { converter.send?.yield(.failed(source: file, message: "Broken file")) }
      converter.send?.finish()
      // The other tests share the main thread.
      for _ in 0..<10 { await settle { m.page == .done } }
    }
    #expect(m.failures.count == 5000)
    try press("Errors")
    check("errors")
    print("5000 files, for each mouse move:", report.joined(separator: ", "))
    print("5000 files: load \(loading), By Kind \(split), 300 picks \(picks), start \(start), 5000 events \(heard)")
  }
}
