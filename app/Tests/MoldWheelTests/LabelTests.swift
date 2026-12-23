import Foundation
import Testing
@testable import MoldBridge
@testable import MoldWheel

/// Labels stay inside their slices, for every name the engine offers in every position.
@MainActor
@Suite struct Labels {
  /// The engine's own names, one sample file per kind.
  static let titles: Set<String> = {
    let kinds = ["png", "docx", "json", "wav", "mp4", "zip", "ttf", "obj", "srt", "md", "csv", "pdf", "flac", "mov"]
    var titles = Set(kinds.flatMap { EngineConverter().formats(for: [URL(filePath: "/tmp/sample.\($0)")]) }.map(\.title))
    // The longest names, in case this Mac doesn't offer them.
    titles.formUnion(["TrueType / OpenType", "Apple Lossless", "OpenDocument", "MessagePack", "Property list", "Comic (CBZ)", "MP4 (HEVC)", "One PDF"])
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
    let slices = names.map { Slice($0, nil, .copy) } + [Slice("More", "ellipsis", .more)]
    let fit = LabelFit.page(slices)
    #expect(fit.texts[4] == "Apple\nLossless" && fit.texts[1] == "WAV")
    #expect(fit.size >= 12)
    for (index, slice) in slices.enumerated() {
      #expect(LabelFit.fits(fit.texts[index], size: fit.size, symbol: slice.symbol, index: index, count: slices.count))
    }
  }

  @Test func theWheelsOwnPagesFit() {
    let model = WheelModel(converter: EngineConverter(), defaults: UserDefaults(suiteName: "mold-tests-\(UUID())")!)
    let groups = ["Image", "Document", "Data", "Audio", "Video", "Archive", "Font", "Subtitle"].map { Slice($0, "doc.fill", .copy) }
    let done = [Slice("Show", "folder.fill", .show), Slice("Copy", "doc.on.doc.fill", .copy), Slice("Another", "arrow.trianglehead.2.clockwise.rotate.90", .another), Slice("New", "plus", .startOver)]
    for slices in [model.slices, groups, done] {
      let fit = LabelFit.page(slices)
      print("LABELS", fit.size, fit.texts)
      for (index, slice) in slices.enumerated() {
        #expect(LabelFit.fits(fit.texts[index], size: fit.size, symbol: slice.symbol, index: index, count: slices.count), "\(slice.title)")
      }
    }
  }

  /// What is visible is centred on the slice, whatever the icon's own frame looks like.
  @Test(arguments: [nil, "plus", "ellipsis", "folder.fill", "doc.on.clipboard.fill", "arrow.trianglehead.2.clockwise.rotate.90"])
  func labelsAreCentredOnWhatIsVisible(symbol: String?) throws {
    for text in ["Paste", "Apple\nLossless", "Copy"] {
      let layout = LabelLayout(text, size: 14, symbol: symbol)
      #expect(layout.boxes.allSatisfy { abs($0.midX) < 0.01 })
      let top = try #require(layout.boxes.map(\.minY).min()), bottom = try #require(layout.lines.last).baseline
      #expect(abs(top + bottom) < 0.01, "\(text) with \(symbol ?? "no icon")")
      if symbol != nil { #expect(abs(layout.boxes[1].minY - layout.boxes[0].maxY - LabelFit.symbolGap) < 0.01) }
    }
  }

  @Test func narrowSlicesHoldTheirLabelsFurtherOut() {
    #expect((2...5).allSatisfy { WheelGeometry(count: $0).labelRadius == 105 })
    #expect(WheelGeometry(count: 6).labelRadius > 105 && WheelGeometry(count: 8).labelRadius > WheelGeometry(count: 6).labelRadius)
    #expect(WheelGeometry(count: 8).labelRadius < 109)
  }
}
