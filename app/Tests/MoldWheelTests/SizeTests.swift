import AppKit
import SwiftUI
import Testing
@testable import MoldWheel

/// Knows how big its files are, and writes real ones when asked for a size.
final class SizingConverter: Converter, @unchecked Sendable {
  var list: [Format]
  var known: [URL: FileMeasure]
  private(set) var picks: [Pick] = []
  var send: AsyncStream<ConvertEvent>.Continuation?
  /// What a resized file weighs and measures, or nil to wait for `send`.
  var result: (bytes: Int, width: Int?)?
  private var made: [URL: FileMeasure] = [:]

  init(_ known: [URL: FileMeasure], list: [Format] = formats(3)) {
    self.known = known
    self.list = list
  }

  func inspect(_ files: [URL]) -> [FileInfo] {
    files.map { FileInfo(kind: list.first?.group ?? "", formats: list, measure: known[$0] ?? made[$0]) }
  }

  func convert(_ picks: [Pick], into folder: URL, quality: Double) -> AsyncStream<ConvertEvent> {
    self.picks += picks
    return AsyncStream { stream in
      send = stream
      guard let result else { return }
      for file in picks[0].files {
        let output = folder.appending(path: file.lastPathComponent)
        try? Data(count: result.bytes).write(to: output)
        made[output] = FileMeasure(bytes: result.bytes, width: result.width, height: result.width)
        stream.yield(.finished(source: file, outputs: [output]))
      }
      stream.finish()
    }
  }
}

private let file = URL(filePath: "/tmp/photo.jpg"), other = URL(filePath: "/tmp/small.jpg")
private let big = FileMeasure(bytes: 8_400_000, width: 4032, height: 3024, canScale: true)
private let small = FileMeasure(bytes: 300_000, width: 800, height: 600, canScale: true)
private let video = FileMeasure(bytes: 2_600_000_000, width: 1920, height: 1080, canScale: true, smallestBytes: 40_200_000, longestSide: 4096)

@MainActor
private func opened(_ measures: [FileMeasure], _ step: String? = nil) async -> (Bench, SizingConverter) {
  let files = measures.count == 1 ? [file] : measures.indices.map { URL(filePath: "/tmp/\($0).jpg") }
  let engine = SizingConverter(Dictionary(uniqueKeysWithValues: zip(files, measures))), bench = Bench(engine)
  bench.model.load(files)
  await settle { bench.model.page == .formats(group: nil, offset: 0) }
  bench.tap("Resize")
  if let step { bench.tap(step) }
  return (bench, engine)
}

extension Bench {
  func tap(_ title: String) {
    guard let index = model.slices.firstIndex(where: { $0.title == title }) else {
      Issue.record("no \(title) in \(model.slices.map(\.title))")
      return
    }
    model.press(index)
  }
  /// What the pill says while this slice is pointed at.
  func point(_ title: String) -> String? {
    model.highlighted = model.slices.firstIndex { $0.title == title }
    return model.caption
  }
  func type(_ text: String) { for letter in text { key(letter == "." ? 47 : 18, String(letter)) } }
  var titles: [String] { model.slices.map(\.title) }
}

@MainActor
@Suite struct Resizing {
  // MARK: The way in

  @Test func resizeStandsOnTheFirstPageOnly() async {
    for (list, expected) in [
      (formats(3), ["image0", "image1", "image2", "Resize"]),
      (formats(7), (0..<7).map { "image\($0)" } + ["Resize"]),
      (formats(8), (0..<6).map { "image\($0)" } + ["Resize", "More"]),
      (formats(12) + formats(3, group: "archive"), (0..<5).map { "image\($0)" } + ["Archive", "Resize", "More"]),
      ([], ["Resize"]),
    ] {
      let m = model(SizingConverter([file: big], list: list))
      m.load([file])
      await settle { m.page == .formats(group: nil, offset: 0) }
      #expect(m.slices.map(\.title) == expected)
      if m.slices.last?.title == "More" {
        m.press(7)
        #expect(!m.slices.contains { $0.title == "Resize" } && m.slices.count > 2)
      }
    }
  }

  @Test func onlyWhenEveryFileCanBeSized() async {
    let stuck = FileMeasure(bytes: 500_000, canLimitBytes: false)
    for known in [[file: big], [file: big, other: stuck], [:]] {
      let m = model(SizingConverter(known))
      m.load([file, other])
      await settle { m.page == .formats(group: nil, offset: 0) }
      #expect(!m.slices.contains { $0.title == "Resize" })
    }
  }

  /// With Resize there, still every format can be reached and no page is over full.
  @Test func everyFormatIsStillReachable() async {
    for own in 1...20 {
      for kinds in [0, 1, 3, 6, 8] {
        let list = formats(own) + (0..<kinds).flatMap { formats(1, group: "kind\($0)") }
        let m = model(SizingConverter([file: big], list: list))
        m.load([file])
        await settle { m.page == .formats(group: nil, offset: 0) }
        #expect(m.slices.filter { $0.title == "Resize" }.count == 1)
        var found: Set<String> = []
        repeat {
          #expect(m.slices.count <= WheelModel.maxSlices)
          for slice in m.slices { if case .format(let format) = slice.action { #expect(found.insert(format.id).inserted) } }
          guard m.slices.last?.title == "More" else { break }
          m.press(m.slices.count - 1)
        } while m.page != .formats(group: nil, offset: 0)
        #expect(found.count == list.count, "\(own) and \(kinds)")
      }
    }
  }

  /// A small PDF of words has little to lose, and the wheel says how little before anything is converted.
  @Test func aFileThatCanHardlyShrinkSaysSo() async {
    let (bench, engine) = await opened([FileMeasure(bytes: 81_800, smallestBytes: 74_206)], "KB")
    let m = bench.model
    #expect(m.page == .size(.pad(.kilobytes)) && m.sizePrompt?.hint == "Can't go under 74.3 KB", "no usual number fits")
    bench.type("60")
    #expect(m.sizePrompt?.hint == "Can't go under 74.3 KB" && !m.slices[0].isEnabled)
    m.press(11)
    m.press(11)
    bench.type("75")
    #expect(m.sizePrompt?.hint == nil && m.slices[0].isEnabled)
    m.press(0)
    #expect(engine.picks.map(\.size) == [.bytes(75_000)])
  }

  @Test func aFileThatCannotShrinkSaysSo() async {
    let stuck = FileMeasure(bytes: 81_800, smallestBytes: 81_800)
    let one = await opened([stuck]).0.model
    #expect(one.page == .formats(group: nil, offset: 0) && one.caption == "Already as small as it can be")
    let two = await opened([stuck, FileMeasure(bytes: 40_000, smallestBytes: 10_000)]).0.model
    #expect(two.page == .formats(group: nil, offset: 0) && two.caption == "The largest one can't get any smaller")
  }

  // MARK: Units and numbers

  @Test func unitsThatWorkForEveryFile() {
    func titles(_ files: FileMeasure...) -> [String] { Sizing.units(for: files).map(\.title) }
    #expect(titles(big) == ["MB", "KB", "px wide", "px tall", "%"])
    #expect(titles(small) == ["KB", "px wide", "px tall", "%"])
    #expect(titles(video) == ["GB", "MB", "px wide", "px tall", "%"], "KB is pointless for a big video")
    #expect(titles(FileMeasure(bytes: 5_000_000)) == ["MB", "KB"])
    #expect(titles(big, FileMeasure(bytes: 5_000_000)) == ["MB", "KB"])
    #expect(titles(FileMeasure(bytes: 5_000_000, canLimitBytes: false, canScale: true)) == ["%"])
    #expect(titles(FileMeasure(bytes: 800)).isEmpty && titles().isEmpty)
  }

  @Test func numbersThatWork() {
    func labels(_ unit: SizeUnit, _ files: FileMeasure...) -> [String] { Sizing([], files).numbers(unit).map(unit.label) }
    #expect(labels(.megabytes, big) == ["1 MB", "2 MB", "5 MB"])
    #expect(labels(.kilobytes, big) == ["20 KB", "50 KB", "100 KB", "200 KB", "500 KB", "750 KB"])
    #expect(labels(.megabytes, video) == ["50 MB", "100 MB", "250 MB", "500 MB"])
    #expect(labels(.gigabytes, video) == ["1 GB", "2 GB"])
    let long = FileMeasure(bytes: 900_000_000)
    #expect(labels(.megabytes, long) == ["5 MB", "10 MB", "25 MB", "50 MB", "100 MB", "250 MB", "500 MB"], "the largest seven")
    // One that is already there, or would get too long, is left out.
    #expect(labels(.width, video) == ["640 px", "800 px", "1080 px", "1280 px", "2560 px", "3840 px"])
    #expect(labels(.height, video) == ["480 px", "720 px", "1440 px", "2160 px"])
    #expect(labels(.percent, video) == ["25%", "50%", "75%", "150%", "200%"])
    #expect(labels(.width, FileMeasure(bytes: 9, width: 1000, height: 5000, canScale: true, longestSide: 8000)) == ["640 px", "800 px", "1080 px", "1280 px"])
    // Not for all of them there yet.
    #expect(labels(.width, big, video).contains("1920 px"))
  }

  @Test func aUnitWithoutPresetsOpensThePad() async {
    let (bench, _) = await opened([FileMeasure(bytes: 15_000)], "KB")
    #expect(bench.model.page == .size(.pad(.kilobytes)))
    bench.model.back()
    #expect(bench.model.page == .size(.units) && bench.model.returnedTo == 0)
  }

  // MARK: The sentence

  @Test func theSentenceFillsIn() async {
    let (bench, _) = await opened([big])
    #expect(bench.model.sizePrompt == SizePrompt(words: "Resize to", isUnitOpen: true))
    #expect(bench.model.caption == "Resize to blank")
    #expect(bench.point("MB") == "Shrink to under blank MB")
    #expect(bench.point("px wide") == "Resize to blank pixels wide")
    #expect(bench.point("%") == "Resize to blank%")
    bench.tap("MB")
    #expect(bench.model.caption == "Shrink to under blank MB")
    #expect(bench.point("5 MB") == "Shrink to under 5 MB")
    #expect(bench.point("Other…") == "Shrink to under blank MB")
    bench.model.back()
    bench.tap("px wide")
    #expect(bench.point("1080 px") == "Shrink to 1080 pixels wide")
    bench.model.back()
    bench.tap("%")
    #expect(bench.point("200%") == "Stretch to 200%. Will look softer than the original")
  }

  @Test func severalFilesSayEach() async {
    let (bench, _) = await opened([big, small], "MB")
    #expect(bench.point("5 MB") == "Shrink each to under 5 MB")
    bench.model.back()
    bench.tap("px wide")
    #expect(bench.point("640 px") == "Shrink each to 640 pixels wide")
    #expect(bench.point("1080 px") == "Resize each to 1080 pixels wide. The smaller ones will look softer")
    #expect(bench.point("800 px") == "Resize each to 800 pixels wide")
  }

  @Test func impossibleNumbersSayWhy() {
    func hint(_ number: Double, _ unit: SizeUnit, _ files: FileMeasure...) -> String? { Sizing([], files).hint(number, unit) }
    #expect(hint(25, .megabytes, big) == "Already under 25 MB")
    #expect(hint(25, .megabytes, big, small) == "All are already under 25 MB")
    #expect(hint(3, .megabytes, video) == "Can't go under 40.2 MB")
    #expect(hint(3, .megabytes, video, big) == "One of them can't go under 40.2 MB")
    #expect(hint(1080, .height, video) == "Already 1080 px tall")
    #expect(hint(99999, .width, video) == "The most is 4096 px")
    #expect(hint(99999, .height, video) == "The most is 2304 px")
    #expect(hint(900, .percent, video) == "The most is 213%")
    #expect(hint(100, .percent, video) == "Already at 100%")
    #expect(hint(3840, .width, video) == "Will look softer than the original")
    #expect(hint(1280, .width, video) == nil && hint(5, .megabytes, big) == nil)
    // The number in a hint really works.
    #expect(hint(40.2, .megabytes, video) == nil && hint(4096, .width, video)?.hasPrefix("Will") == true)
  }

  /// Pointing at another slice must not make the text jump.
  @Test func thePillKeepsItsWidth() async {
    for (step, titles) in [(nil, ["MB", "px wide", "%"]), ("MB", ["1 MB", "5 MB"]), ("px wide", ["640 px", "2560 px"])] as [(String?, [String])] {
      let (bench, _) = await opened([big], step)
      func width() -> CGFloat {
        NSHostingView(rootView: SizePill(prompt: bench.model.sizePrompt!, all: bench.model.sizePrompts)).fittingSize.width
      }
      let before = width()
      #expect(before < WheelGeometry.outerRadius * 2)
      for title in titles {
        _ = bench.point(title)
        #expect(abs(width() - before) < 0.5, "\(title)")
      }
    }
    let (bench, _) = await opened([big], "px tall")
    bench.tap("Other…")
    func size() -> CGSize { NSHostingView(rootView: SizePill(prompt: bench.model.sizePrompt!, all: bench.model.sizePrompts)).fittingSize }
    let before = size()
    #expect(before.height == 32, "as tall as the other text")
    for text in ["8", "88", "888", "8888", "88888", "888888"] {
      bench.type("8")
      #expect(bench.model.sizing.typed == text && abs(size().width - before.width) < 0.5)
    }
    #expect(size().height <= Caption.room)
  }

  /// A blank grows with its text and never cuts it.
  @Test func nothingInTheSentenceIsCut() {
    func width(_ prompt: SizePrompt) -> CGFloat { NSHostingView(rootView: SizePill(prompt: prompt, all: [])).fittingSize.width }
    func text(_ text: String) -> CGFloat { (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium)]).width }
    for (number, unit) in [("3840", "px wide"), ("100000", "px tall"), ("888888888888", "MB")] {
      for isUnitOpen in [false, true] {
        let whole = width(SizePrompt(words: "Shrink each to under", number: number, unit: unit, isUnitOpen: isUnitOpen))
        // The margins and the insides of the blank come on top.
        #expect(whole > text("Shrink each to under") + text(number) + text(unit) + 28 + 12)
      }
    }
  }

  // MARK: The pad

  @Test func thePadIsAClock() async {
    let (bench, _) = await opened([big], "KB")
    bench.tap("Other…")
    let slices = bench.model.slices
    #expect(slices.count == 12)
    for hour in 1...9 { #expect(slices[hour].title == "\(hour)") }
    #expect(slices[0].action == .size(.go) && slices[10].title == "0" && slices[11].title == "Delete")
    #expect(!slices[0].isEnabled && !slices[11].isEnabled)
    for index in [3, 10, 10] { bench.model.press(index) }
    #expect(bench.model.sizing.typed == "300" && bench.model.slices[0].isEnabled && bench.model.slices[11].isEnabled)
    #expect(bench.model.caption == "Shrink to under 300 KB")
    bench.model.press(11)
    #expect(bench.model.sizing.typed == "30")
    // Every key is where the mouse finds it.
    let geometry = WheelGeometry(count: 12)
    for index in 0..<12 { #expect(geometry.slice(at: bench.place(index)) == index) }
    bench.mouse(.leftMouseDown, bench.place(7))
    bench.mouse(.leftMouseUp, bench.place(7))
    #expect(bench.model.sizing.typed == "307")
  }

  @Test func typingANumber() {
    var sizing = Sizing()
    func type(_ text: String, _ unit: SizeUnit) -> String {
      sizing.clear()
      for letter in text { sizing.type(String(letter), unit) }
      return sizing.typed
    }
    #expect(type("0012", .width) == "12")
    #expect(type("12345678", .width) == "123456")
    #expect(type("1.5", .width) == "15" && type("1.5", .kilobytes) == "15" && type("1.5", .percent) == "15")
    #expect(type("1..5", .megabytes) == "1.5" && type(".5", .gigabytes) == "0.5" && sizing.number == 0.5)
    #expect(type("5.", .megabytes) == "5." && sizing.number == 5)
    #expect(type("0.0", .megabytes) == "0.0" && sizing.number == nil)
    #expect(type(".", .megabytes) == "0.")
    sizing.delete()
    #expect(sizing.typed.isEmpty)
    sizing.delete()
    #expect(sizing.typed.isEmpty && sizing.number == nil)
  }

  @Test func theKeyboardTypesTheNumber() async {
    let (bench, engine) = await opened([big], "MB")
    let turn = bench.model.turn
    bench.type("0")
    #expect(bench.model.turn == turn, "no number starts with 0")
    bench.type("2")
    #expect(bench.model.page == .size(.pad(.megabytes)) && bench.model.sizing.typed == "2")
    bench.key(18, "1", isRepeat: true)
    bench.type(".5")
    #expect(bench.model.caption == "Shrink to under 2.5 MB")
    bench.key(51)
    #expect(bench.model.sizing.typed == "2.")
    bench.key(51)
    bench.key(51)
    bench.key(36, "\r")
    #expect(bench.model.page == .size(.pad(.megabytes)), "nothing to go with")
    bench.type("90")
    bench.key(36, "\r")
    #expect(bench.model.page == .size(.pad(.megabytes)) && bench.model.caption?.hasSuffix("Already under 90 MB") == true)
    bench.key(51)
    bench.key(51)
    bench.model.highlighted = 5
    bench.type("3")
    #expect(bench.model.highlighted == nil)
    bench.key(36, "\r", isRepeat: true)
    #expect(engine.picks.isEmpty)
    bench.key(36, "\r")
    #expect(bench.model.page == .converting && engine.picks == [Pick(files: [file], size: .bytes(3_000_000), title: "under 3 MB")])
  }

  @Test func otherPagesKeepTheirDigits() async {
    let (bench, engine) = await opened([big])
    bench.type("1")
    #expect(bench.model.page == .size(.numbers(.megabytes)), "on the unit page a digit picks a slice")
    // Return presses the highlighted slice of the number page, and the arrows move on both.
    bench.key(125)
    #expect(bench.model.highlighted != nil)
    bench.tap("Other…")
    bench.key(124)
    #expect(bench.model.highlighted == 3)
    bench.key(49, " ")
    #expect(bench.model.sizing.typed == "3")
    // The pointer still rests on the digit that was clicked. Return goes and doesn't type it again.
    #expect(bench.model.highlighted == 3)
    bench.key(36, "\r")
    #expect(bench.model.page == .converting && engine.picks.map(\.size) == [.bytes(3_000_000)])
  }

  @Test func arrowsReachAllTwelve() {
    let geometry = WheelGeometry(count: 12)
    for dimmed in [[], [0], [11], [0, 11]] as [Set<Int>] {
      let enabled = (0..<12).map { !dimmed.contains($0) }
      for start in 0..<12 where enabled[start] {
        var seen: Set = [start], queue = [start]
        while let current = queue.popLast() {
          for arrow in Arrow.allCases {
            if let next = geometry.slice(from: current, toward: arrow.angle, enabled: enabled), seen.insert(next).inserted { queue.append(next) }
          }
        }
        #expect(seen.count == 12 - dimmed.count)
      }
    }
  }

  // MARK: There and back

  @Test func backLeadsThroughEveryPage() async {
    let (bench, _) = await opened([big], "px wide")
    let m = bench.model
    #expect(m.hole == .back)
    bench.type("9")
    #expect(m.page == .size(.pad(.width)) && m.hole == .back)
    // The settings leave the number alone.
    m.showSettings()
    m.back()
    #expect(m.page == .size(.pad(.width)) && m.sizing.typed == "9")
    bench.key(53, "\u{1b}")
    #expect(m.page == .size(.numbers(.width)) && m.returnedTo == m.slices.firstIndex { $0.title == "Other…" })
    bench.tap("Other…")
    #expect(m.sizing.typed.isEmpty)
    m.back()
    m.back()
    #expect(m.page == .size(.units) && m.returnedTo == 2)
    m.back()
    #expect(m.page == .formats(group: nil, offset: 0) && m.returnedTo == 3)
    #expect(m.hole == .close, "the files were dropped")
    bench.tap("Resize")
    m.prepareToOpen()
    #expect(m.page == .home)
  }

  @Test func newFilesStartAgain() async {
    let (bench, engine) = await opened([big], "px wide")
    engine.known[other] = small
    bench.model.load([other])
    await settle { bench.model.page == .formats(group: nil, offset: 0) }
    bench.tap("Resize")
    #expect(bench.titles == ["KB", "px wide", "px tall", "%"] && bench.model.slices[1].detail == "800 now")
  }

  @Test func stoppingGoesBackToTheNumber() async {
    let (bench, _) = await opened([big], "px wide")
    bench.type("900")
    bench.key(36, "\r")
    #expect(bench.model.page == .converting && bench.model.filling.count == 12)
    #expect(bench.model.caption == "photo.jpg to 900 px wide" && bench.model.pageTitle == "Converting photo.jpg to 900 px wide")
    bench.model.back()
    await settle { bench.model.page != .converting }
    #expect(bench.model.page == .size(.pad(.width)) && bench.model.sizing.typed == "900" && bench.model.returnedTo == 0)
  }

  // MARK: Going

  private func finish(_ step: String, _ number: String, _ result: (Int, Int?), files: [FileMeasure] = [big]) async throws -> (Bench, SizingConverter) {
    let folder = FileManager.default.temporaryDirectory.appending(path: "mold-size-\(UUID())", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let (bench, engine) = await opened(files, step)
    engine.result = result
    bench.model.folder = folder
    bench.tap(number)
    await settle { bench.model.page == .done }
    return (bench, engine)
  }

  @Test func theResultSaysWhatItBecame() async throws {
    let size = 1_900_000.formatted(.byteCount(style: .file))
    var (bench, engine) = try await finish("MB", "2 MB", (1_900_000, 4032))
    #expect(engine.picks == [Pick(files: [file], size: .bytes(2_000_000), title: "under 2 MB")])
    #expect(bench.model.caption == "\(size), saved to \(bench.model.folderName)")
    (bench, engine) = try await finish("MB", "2 MB", (1_900_000, 2400))
    #expect(bench.model.caption == "\(size) at 2400 px wide, saved to \(bench.model.folderName)")
    (bench, engine) = try await finish("px wide", "1080 px", (900_000, 1080))
    #expect(engine.picks[0].size == .width(1080) && bench.model.caption == "Saved to \(bench.model.folderName)")
    (bench, engine) = try await finish("MB", "2 MB", (1_900_000, 2400), files: [big, big])
    #expect(engine.picks[0].format.title == "under 2 MB each" && bench.model.caption == "2 files saved to \(bench.model.folderName)")
    #expect(bench.titles == ["Show in Finder", "Copy", "Convert Again", "New Files"])
  }

  @Test func convertAgainForgetsTheOldSize() async throws {
    let (bench, engine) = try await finish("MB", "2 MB", (1_900_000, 4032))
    let before = bench.model.caption
    bench.tap("Convert Again")
    await settle { bench.model.page == .formats(group: nil, offset: 0) }
    engine.result = nil
    bench.tap("image0")
    bench.model.back()
    await settle { bench.model.page != .converting }
    bench.model.back()
    #expect(bench.model.page == .done && bench.model.caption == before)
    bench.tap("Convert Again")
    await settle { bench.model.page == .formats(group: nil, offset: 0) }
    bench.tap("image0")
    engine.send?.yield(.finished(source: file, outputs: [file]))
    engine.send?.finish()
    await settle { bench.model.page == .done }
    #expect(bench.model.caption == "Saved to \(bench.model.folderName)")
  }

  // MARK: Drawing

  @Test func everyPageFits() async {
    for files in [[big], [small], [video], [big, video]] {
      let (bench, _) = await opened(files)
      Labels.expectFit(bench.model.slices, atLeast: 13)
      for unit in bench.titles {
        bench.tap(unit)
        Labels.expectFit(bench.model.slices, atLeast: 13)
        bench.model.back()
      }
    }
  }

  /// The icon must not make the names beside it smaller.
  @Test func resizeLeavesTheFormatsTheirSize() async {
    for names in [["JPEG", "HEIC", "TIFF", "WebP", "AVIF"], ["MP4 (HEVC)", "WebM", "GIF", "Apple Lossless", "MOV", "MP3"]] {
      let list = names.map { Format(id: $0, title: $0, group: "image") }, m = model(SizingConverter([file: big], list: list))
      m.load([file])
      await settle { m.page == .formats(group: nil, offset: 0) }
      let slices = m.slices, plain = slices.dropLast() + [Slice("Resize", nil, .size(.open))]
      #expect(LabelFit.page(slices).size == LabelFit.page(Array(plain)).size)
    }
  }

  @Test func theKeysAreCentred() async {
    let (bench, _) = await opened([big], "KB")
    bench.tap("Other…")
    let page = LabelFit.page(bench.model.slices), geometry = WheelGeometry(count: 12)
    #expect(page.size == 19 && page.layouts.count == 12)
    for (index, layout) in page.layouts.enumerated() {
      let center = WheelGeometry.point(angle: geometry.mid(index), radius: geometry.labelRadius)
      #expect(layout.boxes.count == 1 && (layout.icon != nil) == [0, 11].contains(index))
      #expect(geometry.contains(layout.boxes[0].offsetBy(dx: center.x, dy: center.y), in: index, margin: LabelFit.margin))
      #expect(abs(layout.boxes[0].midX) < 0.01)
      if let line = layout.lines.first { #expect(abs(layout.boxes[0].minY + line.baseline) < 0.01) } else { #expect(abs(layout.boxes[0].midY) < 0.01) }
    }
  }

  @Test func twelveSlicesGrowTogether() {
    let geometry = WheelGeometry(count: 12), pieces = geometry.pieces, half = geometry.joined(0.5)
    for index in 0..<12 {
      let middle = WheelGeometry.point(angle: geometry.mid(index), radius: 105)
      #expect(pieces.contains(middle) && half.contains(middle))
      let gap = WheelGeometry.point(angle: geometry.mid(index) + geometry.width / 2, radius: 70)
      #expect(!pieces.contains(gap) && half.contains(gap))
    }
  }

  // MARK: VoiceOver

  @Test func voiceOverFindsTheKeysAndHearsTheNumber() async {
    let (bench, _) = await opened([big], "px wide")
    bench.listen()
    final class Heard { var texts: [String] = [] }
    let heard = Heard()
    bench.view.speaker.say = { text, _ in heard.texts.append(text) }
    // The first page turn it hears is the one to this page.
    await settle { heard.texts.count == 1 }
    heard.texts = []
    #expect(bench.model.pageTitle == "Width")
    bench.type("9")
    await settle { heard.texts.count == 1 }
    bench.type("0")
    await settle { heard.texts.count == 2 }
    #expect(heard.texts == ["Width. Shrink to 9 pixels wide", "Shrink to 90 pixels wide"])
    let keys = ["Resize"] + (1...10).map { "\($0 % 10)" } + ["Delete", "Back"]
    await settle { bench.names == keys }
    #expect(bench.names == keys)
    for index in 0..<12 { #expect(bench.hit(bench.place(index))?.label == keys[index]) }
    let geometry = WheelGeometry(count: 12), middle = WheelView.side / 2
    for (index, key) in (bench.wheel?.children.dropLast() ?? []).enumerated() {
      let target = bench.panel.convertPoint(fromScreen: key.target)
      #expect(geometry.slice(at: CGPoint(x: target.x - middle, y: middle - target.y)) == index)
    }
  }
}
