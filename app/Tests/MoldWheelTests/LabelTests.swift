import AppKit
import SwiftUI
import Testing
@testable import MoldBridge
@testable import MoldWheel

/// Labels stay inside their slices, for every name the engine offers in every position.
@MainActor
@Suite struct Labels {
  /// The engine's own names, one sample file per kind.
  static let titles: Set<String> = {
    let kinds = ["png", "docx", "json", "wav", "mp4", "zip", "ttf", "obj", "srt", "md", "csv", "pdf", "flac", "mov"]
    var titles = Set(kinds.flatMap { EngineConverter().inspect([URL(filePath: "/tmp/sample.\($0)")])[0].formats }.map(\.title))
    // The longest names, in case this Mac doesn't offer them.
    titles.formUnion(["TrueType / OpenType", "Apple Lossless", "OpenDocument", "MessagePack", "Property list", "Comic (CBZ)", "MP4 (HEVC)", "Merge PDF"])
    return titles
  }()

  @Test func everyNameFitsInEveryPosition() {
    #expect(Self.titles.count > 40)
    for title in Self.titles {
      for count in 2...WheelModel.maxSlices {
        for index in 0..<count {
          let fits = LabelFit.breaks(title).contains { LabelFit.fits($0, size: 12, index: index, count: count) }
          #expect(fits, "\(title) in slice \(index) of \(count)")
        }
      }
    }
  }

  @Test func aPageUsesOneSizeAndKeepsEveryLabelInside() {
    let names = ["M4A (AAC)", "WAV", "FLAC", "AIFF", "Apple Lossless", "OGG", "Opus"]
    let slices = names.map { Slice($0, nil, .copy) } + [Slice("More", "ellipsis", .copy)]
    let fit = LabelFit.page(slices)
    #expect(fit.texts[4] == "Apple\nLossless" && fit.texts[1] == "WAV")
    #expect(fit.size >= 12)
    for (index, slice) in slices.enumerated() {
      #expect(LabelFit.fits(fit.texts[index], size: fit.size, symbol: slice.symbol, index: index, count: slices.count))
    }
  }

  static func expectFit(_ slices: [Slice], atLeast size: CGFloat = 10) {
    let fit = LabelFit.page(slices), geometry = WheelGeometry(count: slices.count)
    #expect(fit.size >= size, "\(fit.texts)")
    for (index, layout) in fit.layouts.enumerated() {
      let center = WheelGeometry.point(angle: geometry.mid(index), radius: geometry.labelRadius)
      #expect(layout.lines.allSatisfy { $0.size == ($0.isDetail ? max(fit.size - 3, 10) : fit.size) })
      #expect(
        layout.boxes.allSatisfy { geometry.contains($0.offsetBy(dx: center.x, dy: center.y), in: index, margin: LabelFit.margin) },
        "\(slices[index].title)")
    }
  }

  static func home(folder: String, quality: String = "Balanced") -> [Slice] {
    [
      Slice("Choose…", "plus", .choose), Slice("Paste", "doc.on.clipboard.fill", .paste),
      Slice("Quality", "dial.medium.fill", .quality, detail: quality), Slice("Settings", "gearshape.fill", .settings),
      Slice("Save To…", "folder.fill", .saveTo, detail: folder), Slice("Last File", "clock.fill", .showLast),
    ]
  }

  static func options(_ names: [String], chosen: Int?) -> [Slice] {
    names.enumerated().map { Slice($1, nil, .quality, isOn: $0 == chosen) }
  }

  @Test func theWheelsOwnPagesFit() {
    let model = WheelModel(converter: EngineConverter(), defaults: UserDefaults(suiteName: "mold-tests-\(UUID())")!)
    let groups = ["Image", "Document", "Data", "Audio", "Video", "Archive", "Font", "Subtitle"].map { Slice($0, "doc.fill", .copy) }
    let again = [Slice("Convert Again", "arrow.trianglehead.2.clockwise.rotate.90", .another), Slice("New Files", "doc.fill.badge.plus", .startOver)]
    let done = [Slice("Show in Finder", "finder", .show), Slice("Copy", "doc.on.doc.fill", .copy)] + again
    let errors = [Slice("Errors", "exclamationmark.triangle.fill", .errors)]
    for slices in [model.slices, Self.home(folder: "Downloads"), groups, done, done + errors, again, again + errors] {
      Self.expectFit(slices, atLeast: 12)
    }
  }

  @Test func theSettingsFit() {
    let model = WheelModel(converter: EngineConverter(), defaults: UserDefaults(suiteName: "mold-tests-\(UUID())")!)
    model.showSettings()
    for shortcut in Shortcut.all {
      model.settings.shortcut = shortcut
      Self.expectFit(model.slices, atLeast: 13)
      #expect(LabelFit.page(model.slices).layouts[0].lines.last?.text == shortcut.name, "shown whole")
    }
    model.showShortcuts()
    Self.expectFit(model.slices, atLeast: 13)
  }

  /// Every message fits the three lines there are under the wheel.
  @Test func theSettingsMessagesFit() {
    let settings = WheelSettings()
    var messages: [String?] = []
    for shortcut in Shortcut.all {
      settings.shortcut = shortcut
      for isTaken in [true, false] {
        settings.isShortcutTaken = isTaken
        settings.needsPermission = shortcut == .click
        messages.append(settings.shortcutNotice)
      }
    }
    settings.login = .needsApproval
    messages.append(settings.loginNotice)
    let font = NSFont.systemFont(ofSize: 13, weight: .medium)
    for message in messages.compactMap(\.self) {
      let box = (message as NSString).boundingRect(
        with: CGSize(width: 272, height: 1000), options: .usesLineFragmentOrigin, attributes: [.font: font])
      #expect(box.height < 16.5 * 3, "\(message)")
    }
  }

  /// Photos numbered by a camera can be told apart, even with eight on a page.
  @Test func numberedPhotosShowTheirNumber() {
    let slices = (1...8).map { index in
      var slice = Slice("IMG_402\(index).heic", nil, .copyErrors)
      slice.isName = true
      return slice
    }
    for (index, text) in LabelFit.page(slices).texts.enumerated() { #expect(text.contains("402\(index + 1)"), "\(text)") }
  }

  @Test func longFileNamesKeepTheirEnding() {
    let names = ["Interview with the whole team about the new building, part 2.mov", "a.jpg", "WWWWWWWWWWWWWWWWWWWWWWW.numbers", "写真とビデオのフォルダ.zip"]
    for count in 1...8 {
      let slices = (0..<count).map { index in
        var slice = Slice(names[index % names.count], nil, .copyErrors)
        slice.isName = true
        return slice
      }
      Self.expectFit(slices)
      for (slice, text) in zip(slices, LabelFit.page(slices).texts) {
        let isWhole = text.filter { !$0.isWhitespace } == slice.title.filter { !$0.isWhitespace }
        #expect(isWhole || (text.contains("…") && text.count >= 8 && slice.title.hasSuffix(String(text.suffix(2)))), "\(text)")
      }
    }
  }

  static func review(_ choices: [(String, String)]) -> [Slice] {
    var main = Slice("Convert", nil, .convertAll)
    main.isMain = true
    return [main] + choices.enumerated().map { index, choice in
      var slice = Slice(choice.0, nil, .choice(index), detail: choice.1)
      slice.isName = !choice.0.hasSuffix(" files")
      return slice
    }
  }

  /// Every format is shown whole under every kind of name, in every place there is.
  @Test func theChoicesOnTheReviewPageFit() {
    let names = ["Interview with the whole team about the new building, part 2.mov", "drum take 3 90 bpm.mp3", "20 image files", "a.jpg", "128 subtitle files", "WWWWWWWWWWWWWWWWWWWWWWW.numbers", "写真とビデオのフォルダ.zip"]
    let kinds = ["TrueType / OpenType", "MP4 (HEVC)", "WAV", "Apple Lossless", "Skipped", "Comic (CBZ)", "Property list", "OpenDocument"]
    func letters(_ text: String) -> String { text.filter { !$0.isWhitespace } }
    for count in 2...WheelModel.maxSlices {
      for shift in 0..<(names.count * kinds.count) {
        let slices = Self.review((1..<count).map { (names[($0 + shift) % names.count], kinds[($0 + shift) % kinds.count]) })
        Self.expectFit(slices)
        for (slice, layout) in zip(slices, LabelFit.page(slices).layouts).dropFirst() {
          let format = layout.lines.filter(\.isDetail).map(\.text).joined(), name = layout.lines.filter { !$0.isDetail }.map(\.text).joined()
          #expect(letters(format) == letters(slice.detail!), "\(format) of \(slice.title) in \(count)")
          #expect(letters(name) == letters(slice.title) || (slice.isName && name.contains("…") && name.count >= 8), "\(name)")
          #expect(abs(layout.boxes.map(\.minY).min()! + layout.lines.last!.baseline) < 0.01, "centred")
        }
      }
    }
  }

  /// A format no slice has room for is cut, and stays inside.
  @Test func aFormatThatIsFarTooLongIsCut() {
    for count in 2...WheelModel.maxSlices {
      let slices = Self.review((1..<count).map { ($0 % 2 == 0 ? "20 image files" : "drum take \($0).mp3", String(repeating: "W", count: 60)) })
      Self.expectFit(slices)
    }
  }

  /// Names that differ only where they would be cut keep that part.
  @Test func similarNamesCanBeToldApart() {
    for count in 3...WheelModel.maxSlices {
      for format in ["WAV", "Apple Lossless"] {
        let slices = Self.review((1..<count).map { ("drum take \($0) 90 bpm.mp3", format) })
        Self.expectFit(slices)
        for (index, text) in LabelFit.page(slices).texts.enumerated().dropFirst() {
          #expect(text.contains("\(index)") && text.hasSuffix(".mp3"), "\(text) in \(count)")
        }
      }
    }
  }

  @Test func nothingIsEverSmallerThanTenPoints() {
    #expect(LabelFit.sizes.allSatisfy { $0 >= 10 })
    for size in LabelFit.sizes {
      #expect(LabelLayout("Save To…", size: size, symbol: "folder.fill", detail: "Downloads").lines.allSatisfy { $0.size >= 10 })
    }
  }

  @Test func theSecondLineIsCutToFitAndNeverChangesTheTitles() throws {
    let usual = LabelFit.page(Self.home(folder: "Downloads"))
    #expect(usual.layouts[4].lines.map(\.text) == ["Save To…", "Downloads"])
    #expect(usual.layouts[2].lines.map(\.text) == ["Quality", "Balanced"])
    for folder in ["Client invoices and receipts, 2026", "WWWWWWWWWWWWWWWW", String(repeating: "long ", count: 60), "写真とビデオのフォルダ", "A", ""] {
      let slices = Self.home(folder: folder), fit = LabelFit.page(slices)
      Self.expectFit(slices)
      #expect(fit.size == usual.size && fit.texts == usual.texts)
      #expect(fit.layouts[4].lines[0] == usual.layouts[4].lines[0] && fit.layouts[4].icon == usual.layouts[4].icon)
      let shown = try #require(fit.layouts[4].lines.last).text
      #expect(shown == folder || (shown.hasSuffix("…") && folder.hasPrefix(shown.dropLast()) && shown.count > 4), "\(shown)")
    }
  }

  /// Choosing another option moves the checkmark and nothing else.
  @Test func movingTheCheckmarkLeavesTheOtherLabelsAlone() {
    for names in [["Best", "Balanced", "Small"], ["Apple Lossless", "OpenDocument", "MessagePack", "Property list", "TrueType / OpenType", "Comic (CBZ)"]] {
      let pages = names.indices.map { LabelFit.page(Self.options(names, chosen: $0)) }
      for (chosen, page) in pages.enumerated() {
        Self.expectFit(Self.options(names, chosen: chosen))
        #expect(page.size == pages[0].size && page.texts == pages[0].texts)
        for index in names.indices {
          #expect((page.layouts[index].icon != nil) == (index == chosen))
          // The same slice on another page where it is not the chosen one either.
          let other = pages.indices.first { $0 != index && $0 != chosen }!
          if index != chosen { #expect(page.layouts[index] == pages[other].layouts[index]) }
        }
      }
    }
    let names = ["Best", "Balanced", "Small"]
    #expect(LabelFit.page(Self.options(names, chosen: nil)).size == LabelFit.page(Self.options(names, chosen: 1)).size)
  }

  /// What is visible is centred on the slice, whatever the icon's own frame looks like.
  @Test(arguments: [nil, "plus", "ellipsis", "folder.fill", "doc.on.clipboard.fill", "arrow.trianglehead.2.clockwise.rotate.90", "finder", "doc.fill.badge.plus", "checkmark"])
  func labelsAreCentredOnWhatIsVisible(symbol: String?) throws {
    for text in ["Paste", "Apple\nLossless", "Copy"] {
      for detail in [nil, "Downloads"] {
        let layout = LabelLayout(text, size: 14, symbol: symbol, detail: detail)
        #expect(layout.boxes.allSatisfy { abs($0.midX) < 0.01 })
        let top = try #require(layout.boxes.map(\.minY).min()), bottom = try #require(layout.lines.last).baseline
        #expect(abs(top + bottom) < 0.01, "\(text) with \(symbol ?? "no icon")")
        if symbol != nil { #expect(abs(layout.boxes[1].minY - layout.boxes[0].maxY - LabelFit.symbolGap) < 0.01) }
      }
    }
  }

  @Test func theHolesSymbolsAreCentredOnTheirInk() throws {
    for hole in [WheelModel.Hole.back, .stop, .close] {
      let symbol = try #require(HoleSymbol.name(for: hole).flatMap { InkedSymbol.named($0, size: 17) })
      #expect(abs(symbol.ink.midX - symbol.image.size.width / 2 + symbol.offset.x) < 0.01)
      #expect(abs(symbol.ink.midY - symbol.image.size.height / 2 + symbol.offset.y) < 0.01)
      #expect(max(symbol.ink.width, symbol.ink.height) < WheelGeometry.innerRadius / 2)
    }
    #expect(HoleSymbol.name(for: .empty) == nil)
  }

  /// Up to three lines, and never past the reach the wheel's place on the screen is chosen by.
  @Test func theTextGrowsToThreeLinesAndStaysInTheWindow() {
    // Only measured, never shown.
    func height(_ text: String, isSentence: Bool = true) -> CGFloat {
      NSHostingView(rootView: CaptionPill(text: text, isSentence: isSentence).frame(width: WheelGeometry.outerRadius * 2)).fittingSize.height
    }
    let sentence = "This file is protected with a password. "
    #expect(height("a.png") == 32)
    #expect(height(String(repeating: sentence, count: 3), isSentence: false) == 32)
    #expect((45...50).contains(height(sentence + sentence)))
    let most = height(String(repeating: sentence, count: 20))
    #expect(most > 60 && most <= Caption.room)
    // With room for the shadow.
    #expect(WheelView.captionReach + 10 <= WheelView.side / 2)
  }

  @Test func narrowSlicesHoldTheirLabelsFurtherOut() {
    #expect((2...5).allSatisfy { WheelGeometry(count: $0).labelRadius == 105 })
    #expect(WheelGeometry(count: 6).labelRadius > 105 && WheelGeometry(count: 8).labelRadius > WheelGeometry(count: 6).labelRadius)
    #expect(WheelGeometry(count: 8).labelRadius < 109)
  }
}
