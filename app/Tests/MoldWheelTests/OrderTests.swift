import AppKit
import SwiftUI
import Testing
@testable import MoldWheel

/// Takes any files, and remembers what it was asked to make of them.
private final class PDFMaker: Converter, @unchecked Sendable {
  private(set) var asked: [(files: [URL], format: String, combine: Bool)] = []
  private(set) var send: AsyncStream<ConvertEvent>.Continuation?
  var list = [Format(id: "png", title: "PNG", group: "image"), Format(id: "pdf", title: "PDF", group: "document")]
  func inspect(_ files: [URL]) -> [FileInfo] { files.map { _ in FileInfo(kind: list.first?.group ?? "", formats: list, canCombine: true) } }
  func convert(_ picks: [Pick], into folder: URL, quality: Double) -> AsyncStream<ConvertEvent> {
    asked += picks.map { ($0.files, $0.format.id, $0.combine) }
    return AsyncStream { send = $0 }
  }
}

/// Named so that they are sorted, unless a test wants something else. None of them exists.
private func files(_ count: Int) -> [URL] { (1...count).map { URL(filePath: "/tmp/scan \($0).png") } }

private let left: UInt16 = 123, right: UInt16 = 124, down: UInt16 = 125, up: UInt16 = 126, tab: UInt16 = 48, escape: UInt16 = 53, enter: UInt16 = 36

@MainActor
extension Bench {
  /// The numbers of the scans in their order.
  var numbers: [Int] { model.orderPage.order.items.compactMap { Int($0.file.deletingPathExtension().lastPathComponent.split(separator: " ").last ?? "") } }

  func showOrder(_ files: [URL]) async {
    model.load(files)
    await settle { if case .formats = model.page { true } else { false } }
    model.press(model.slices.firstIndex { $0.action == .combine } ?? 99)
  }

  func on(_ index: Double) -> CGPoint {
    let geometry = model.geometry
    return WheelGeometry.point(angle: geometry.mid(1) + (index - 1) * geometry.width, radius: 105)
  }

  func click(_ point: CGPoint) {
    mouse(.leftMouseDown, point)
    mouse(.leftMouseUp, point)
  }

  func drag(from: Int, to: Int) {
    mouse(.leftMouseDown, place(from))
    for step in 1...20 { mouse(.leftMouseDragged, on(Double(from) + Double(to - from) * Double(step) / 20)) }
  }
}

@Suite struct Order {
  private func order(_ count: Int) -> WheelOrder {
    var order = WheelOrder()
    order.take(files(count))
    return order
  }

  @Test func namesAreSortedAsInFinder() {
    var order = WheelOrder()
    order.take(["b 10.png", "b 9.png", "a.pdf", "B 1.png", "é.png", "f.png"].map { URL(filePath: "/tmp/\($0)") })
    #expect(order.items.map(\.name) == ["a.pdf", "B 1.png", "b 9.png", "b 10.png", "é.png", "f.png"])
  }

  @Test func theSameFilesKeepTheirOrder() {
    var order = order(5)
    order.move(4, to: 0)
    let kept = order.files
    order.take(files(5).reversed())
    #expect(order.files == kept)
    order.take(files(4))
    #expect(order.files == files(4))
    // Twice the same file is two pages.
    order.take([photo, photo])
    #expect(order.items.count == 2 && Set(order.items.map(\.id)).count == 2)
    order.take([photo])
    #expect(order.items.count == 1)
  }

  @Test func theLiftedFileGoesWhereItIsBrought() {
    var order = order(5)
    order.lift(3, followsPointer: true)
    order.bring(to: 0)
    #expect(order.files == [3, 0, 1, 2, 4].map { files(5)[$0] } && order.place == 0 && order.moves == 0)
    order.bring(to: 9)
    #expect(order.place == 0)
    order.putBack()
    #expect(order.files == files(5) && order.lifted == nil && order.moves == 0)
    order.lift(0, followsPointer: true)
    order.bring(to: 4)
    order.putDown()
    #expect(order.files == [1, 2, 3, 4, 0].map { files(5)[$0] } && order.moves == 1 && order.news == "scan 1.png, 5 of 5")
    order.move(4, to: -3)
    #expect(order.files == files(5) && order.news == "scan 1.png, 1 of 5")
    order.move(0, to: -1)
    #expect(order.moves == 2, "it was there already")
  }

  @Test func upTo24FilesAreAllOnTheRing() {
    for count in [2, 7, 24] {
      #expect(order(count).slots == (0..<count).map { .place($0) })
    }
  }

  /// Whatever the number of files: each can be reached both ways, and no page starts with a file that was skipped.
  @Test(arguments: [25, 26, 40, 46, 47, 48, 90, 200]) func theWindowShowsEveryFile(count: Int) {
    for way in [1, -1] {
      var order = order(count), seen: Set<Int> = []
      if way == -1 { order.show(count - 1) }
      for _ in 0..<count {
        #expect(order.slots.count == WheelOrder.room)
        let places = order.slots.compactMap { if case .place(let place) = $0 { place } else { nil } }
        #expect(places.first == 0 ? order.slots[0] == .place(0) : order.slots[0] == .more(-1))
        #expect(places.last == count - 1 ? order.slots.last == .place(count - 1) : order.slots.last == .more(1))
        #expect(seen.isEmpty || seen.contains(places[0] - 1) || seen.contains(places.last! + 1) || !seen.isDisjoint(with: places))
        seen.formUnion(places)
        guard order.slots.contains(.more(way)) else { break }
        order.turn(way)
      }
      #expect(seen == Set(0..<count))
    }
    var order = order(count)
    for place in [count - 1, 0, count / 2, 24, 23] {
      order.show(place)
      #expect(order.slot(of: place) != nil)
    }
  }

  /// A picture keeps its view while it glides, and a new page of files gets new ones, except for the one that is carried.
  @Test func onlyTheCarriedFileStaysThroughANewPage() {
    var order = order(40)
    order.lift(2, followsPointer: true)
    let key = order.key(order.items[2]), other = order.key(order.items[20])
    order.bring(to: 22)
    #expect(order.key(order.items[22]) == key)
    order.turn(1)
    #expect(order.key(order.items[22]) == key && order.key(order.items[20]) != other)
    order.putDown()
    #expect(order.key(order.items[22]) == key)
    order.turn(-1)
    #expect(order.offset == 0)
  }
}

@Suite struct LeadGeometry {
  static let all = (7...25).map { WheelGeometry(count: $0, lead: WheelGeometry.leadWidth) }

  @Test func combineKeepsItsWidthAndTheOthersShareTheRest() {
    for g in Self.all {
      #expect(g.width(0) == .pi / 3 && abs(g.width(0) + Double(g.count - 1) * g.width - WheelGeometry.turn) < 1e-9)
      #expect(g.mid(0) == 0 && abs(g.start + .pi / 6) < 1e-9)
      for i in 0..<g.count {
        #expect(abs(g.left(i) + g.width(i) / 2 - g.mid(i)) < 1e-9)
        if i > 0 { #expect(abs(g.left(i) - g.left(i - 1) - g.width(i - 1)) < 1e-9) }
        for part in [0.02, 0.5, 0.98] {
          #expect(g.slice(at: WheelGeometry.point(angle: g.left(i) + part * g.width(i), radius: 105)) == i)
        }
        #expect(g.contains(CGRect(origin: WheelGeometry.point(angle: g.mid(i), radius: 120), size: .zero), in: i, margin: 6))
      }
    }
    #expect(WheelGeometry(count: 1, lead: 1).width(0) == WheelGeometry.turn)
    #expect(WheelGeometry(count: 6, lead: .pi / 3) != WheelGeometry(count: 6))
    #expect(abs(WheelGeometry(count: 6, lead: .pi / 3).mid(4) - WheelGeometry(count: 6).mid(4)) < 1e-9)
  }

  @Test func slicesNeverOverlapAndGrowTogether() {
    for g in [Self.all[0], Self.all[9], Self.all[18]] {
      let paths = (0..<g.count).map { WheelGeometry.piece(from: g.left($0), sweep: g.width($0)) }
      for step in 0..<720 {
        for r in stride(from: 62.0, through: 148, by: 8) {
          let p = WheelGeometry.point(angle: Double(step) * .pi / 360, radius: r)
          #expect(paths.filter { $0.contains(p) }.count <= 1)
        }
      }
      #expect(g.joined(0) == g.pieces && g.joined(1) == WheelGeometry.ring)
      let gaps = (0..<g.count).flatMap { i in stride(from: 61.0, to: 150, by: 1).map { WheelGeometry.point(angle: g.left(i), radius: $0) } }
      var open = gaps.count
      for step in 0...50 {
        let path = g.joined(Double(step) / 50), now = gaps.count { !path.contains($0) }
        #expect(now <= open)
        open = now
      }
      #expect(open == 0)
    }
  }

  @Test func theyShrinkBackIntoAnySlice() throws {
    for g in Self.all {
      for home in 0..<g.count {
        for step in 0...20 {
          let parts = g.returning(to: home, progress: Double(step) / 20), own = try #require(parts[home])
          #expect(abs(own.start + own.sweep / 2 - g.mid(home)) < 1e-6)
          let covered = parts.reduce(0) { $0 + ($1?.sweep ?? 0) }
          #expect(covered <= WheelGeometry.turn + 1e-4 && covered > WheelGeometry.turn - 0.05)
        }
        for (i, part) in g.returning(to: home, progress: 1).enumerated() {
          #expect(abs(part!.start - g.left(i)) < 1e-6 && abs(part!.sweep - g.width(i)) < 1e-6)
        }
        #expect(g.shown(opening: 1, turning: 0, home: home).allSatisfy { $0 == 0 })
      }
      #expect(g.shown(opening: 1, turning: 0, home: nil).allSatisfy { $0 == 0 })
      #expect(g.shown(opening: 1, turning: 1, home: nil).allSatisfy { $0 > 1 - 1e-9 })
      #expect(g.shown(opening: 1, turning: 1, home: 0).allSatisfy { $0 > 1 - 1e-9 })
    }
  }

  @Test func arrowsReachEverySlice() {
    for g in Self.all {
      let enabled = Array(repeating: true, count: g.count)
      var seen: Set = [0], queue = [0]
      while let now = queue.popLast() {
        for arrow in Arrow.allCases {
          if let next = g.slice(from: now, toward: arrow.angle, enabled: enabled), seen.insert(next).inserted { queue.append(next) }
        }
      }
      #expect(seen.count == g.count)
    }
  }
}

@MainActor
@Suite struct OrderLooks {
  private func slices(_ count: Int, offset: Int = 0) -> [Slice] {
    [Slice("Combine", nil, .join)] + (0..<count).map { Slice("\($0 + 1 + offset)", nil, .place($0)) }
  }

  private static let shapes = [0.3, 0.5625, 0.707, 0.75, 1, 1.333, 1.5, 1.7778, 3]

  /// Numbers, pictures and names are inside their slices, clear of each other, for pictures of any shape.
  /// Only three digits may reach into the gap a little, with the empty corners of their box.
  @Test(arguments: 2...24) func everythingFits(count: Int) {
    for offset in [0, 76, 876] where offset == 0 || count == 24 {
      let slices = slices(count, offset: offset), geometry = WheelGeometry(for: slices), layout = OrderLayout.of(slices), labels = LabelFit.page(slices)
      #expect(LabelFit.fits("Combine", size: labels.layouts[0].lines[0].size, index: 0, count: min(count + 1, 6)) && labels.layouts[0].lines[0].size >= 13)
      #expect(layout.numberSize >= 10 && layout.diameter > (count <= 7 ? 40 : 22))
      let margin = min(max(geometry.width * 6, 1.5), 6) - 0.01
      for index in 1...count {
        let number = OrderLayout.box(labels.layouts[index]).offsetBy(dx: labels.centers[index].x, dy: labels.centers[index].y)
        #expect(geometry.contains(number, in: index, margin: layout.numberSize == 10 ? -1.5 : min(margin, 3.9)), "number \(index) of \(count)")
        for shape in Self.shapes {
          let size = Picture.size(shape, in: layout.diameter), center = WheelGeometry.point(angle: geometry.mid(index), radius: layout.radius)
          let name = layout.nameWidth.map { OrderLayout.name("Interview with everybody", width: $0) }
          let under = name.map { $0.lines[0].baseline * 2 + OrderLayout.nameGap } ?? 0
          var boxes = [CGRect(x: center.x - size.width / 2, y: center.y - (size.height + under) / 2, width: size.width, height: size.height)]
          if let name { boxes.append(name.boxes[0].offsetBy(dx: center.x, dy: boxes[0].maxY + OrderLayout.nameGap + name.lines[0].baseline)) }
          for box in boxes {
            #expect(geometry.contains(box, in: index, margin: margin), "\(shape) at \(index) of \(count)")
            #expect(!box.insetBy(dx: -2, dy: -2).intersects(number), "\(shape) at \(index) of \(count)")
          }
        }
      }
    }
  }

  @Test func everythingIsOnTheMiddleLineOfItsSlice() async {
    for count in [2, 5, 7, 16, 24, 40] {
      let bench = Bench(PDFMaker())
      await bench.showOrder(files(count))
      let slices = bench.model.slices, geometry = bench.model.geometry, labels = LabelFit.page(slices)
      func turned(_ point: CGPoint) -> Double {
        let angle = atan2(Double(point.x), Double(-point.y))
        return angle < -0.001 ? angle + WheelGeometry.turn : angle
      }
      for index in slices.indices { #expect(abs(turned(labels.centers[index]) - geometry.mid(index)) < 1e-9) }
      for layout in labels.layouts { #expect(layout.boxes.allSatisfy { abs($0.midX) < 0.01 }) }
      for layout in labels.layouts where layout.lines.isEmpty { #expect(abs(layout.boxes[0].midY) < 0.01) }
      #expect(bench.model.poses.count == min(count, count > 24 ? 23 : 24))
      for pose in bench.model.poses { #expect(pose.angle == geometry.mid(pose.index) && pose.lift == 0) }
    }
  }

  @Test func namesLoseTheirMiddle() {
    #expect(OrderLayout.name("Itinerary", width: 64).lines[0].text == "Itinerary")
    let short = OrderLayout.name("Harbor at dusk 0412", width: 64)
    #expect(short.lines[0].text.hasPrefix("Har") && short.lines[0].text.hasSuffix("12") && short.boxes[0].width <= 64)
  }

  /// All of them reach the same distance from their middle, so none can stick out where another fits.
  @Test func picturesFitTheSameCircle() {
    for shape in Self.shapes {
      let size = Picture.size(shape, in: 60)
      #expect((59...60).contains(hypot(size.width, size.height)) && abs(size.width / size.height / shape - 1) < 0.03)
    }
    // The preview keeps clear of the ring.
    #expect(Pictures.large / 2 + 8 < WheelGeometry.innerRadius)
  }

  @Test func picturesComeFromTheFilesAndFallBackToTheIcon() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "mold-order-\(UUID())", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 600, pixelsHigh: 300, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let wide = folder.appending(path: "wide.png"), broken = folder.appending(path: "broken.png")
    try rep.representation(using: .png, properties: [:])!.write(to: wide)
    try Data("no picture".utf8).write(to: broken)
    let pictures = Pictures()
    pictures.fetch([wide, broken, wide], small: 30)
    await settle { pictures[wide].drawn != nil && pictures[broken].drawn != nil }
    let drawn = try #require(pictures[wide].drawn), size = pictures[wide].size(in: 30)
    #expect(!drawn.isIcon && abs(pictures[wide].aspect - 2) < 0.03)
    #expect(drawn.small.width == Int(size.width * 2) && drawn.small.height == Int(size.height * 2))
    #expect(pictures[broken].drawn?.isIcon == true)
    pictures.forget()
    #expect(pictures[wide].drawn == nil)
  }
}

@MainActor
@Suite struct OrderFlow {
  private func titles(_ list: [Format], canCombine: Bool = true) async -> [String] {
    let maker = PDFMaker(), m = model(maker)
    maker.list = list
    m.load(canCombine ? files(3) : [photo])
    await settle { if case .formats = m.page { true } else { false } }
    return m.slices.map(\.title)
  }

  /// Always on the first page, never hidden in a kind, and never first unless it is alone.
  @Test func onePDFIsOnTheFirstPage() async {
    let pdf = Format(id: "pdf", title: "PDF", group: "document"), zip = Format(id: "zip", title: "ZIP", group: "archive")
    #expect(await titles([zip, pdf] + formats(2)) == ["ZIP", "PDF", "One PDF", "image0", "image1"])
    #expect(await titles(formats(3)) == ["image0", "image1", "image2", "One PDF"])
    #expect(await titles([]) == ["One PDF"])
    #expect(await titles([pdf], canCombine: false) == ["PDF"])
    #expect(await titles(formats(9) + formats(2, group: "document") + [zip]) == ["image0", "image1", "image2", "image3", "One PDF", "Document", "ZIP", "More"])
    // Exactly full without it.
    #expect(await titles(formats(8)) == ["image0", "image1", "image2", "image3", "image4", "image5", "One PDF", "More"])
    for own in 1...20 {
      for others in [[], [1], [3, 1], [2, 2, 2, 2, 2], [2, 2, 2, 2, 2, 2], Array(repeating: 2, count: 9)] {
        let maker = PDFMaker(), m = model(maker)
        maker.list = formats(own) + others.enumerated().flatMap { formats($1, group: "kind\($0)") }
        m.load(files(3))
        await settle { m.page == .formats(group: nil, offset: 0) }
        #expect(m.slices.count { $0.action == .combine } == 1 && m.slices[0].action != .combine && m.slices.count <= WheelModel.maxSlices)
        var found: Set<String> = []
        for _ in 0..<20 {
          for (index, slice) in m.slices.enumerated() {
            if case .format(let format) = slice.action { #expect(found.insert(format.id).inserted) }
            guard case .group = slice.action else { continue }
            m.press(index)
            for _ in 0..<5 {
              #expect(!m.slices.contains { $0.action == .combine })
              for case .format(let format) in m.slices.map(\.action) { found.insert(format.id) }
              guard let more = m.slices.firstIndex(where: { $0.title == "More" }) else { break }
              m.press(more)
              if case .formats(_, 0) = m.page { break }
            }
            while m.page != .formats(group: nil, offset: 0), case .formats(.some, _) = m.page { m.back() }
          }
          guard let more = m.slices.firstIndex(where: { $0.title == "More" }) else { break }
          m.press(more)
          if m.page == .formats(group: nil, offset: 0) { break }
          #expect(!m.slices.contains { $0.action == .combine })
        }
        #expect(found.count == maker.list.count, "\(own) and \(others)")
      }
    }
  }

  @Test func theDefaultAsksForAPDF() {
    let pdf = FileInfo(kind: "image", formats: [Format(id: "pdf", title: "PDF", group: "document")]), other = FileInfo(kind: "image", formats: formats(3))
    #expect(Plan(files: files(2), infos: [pdf, pdf]).canCombine)
    #expect(!Plan(files: files(1), infos: [pdf]).canCombine && !Plan(files: files(2), infos: [pdf, other]).canCombine)
  }

  @Test func filesBecomeOnePDFInTheirOrder() async throws {
    let maker = PDFMaker(), bench = Bench(maker), m = bench.model
    await bench.showOrder([3, 1, 2].map { files(3)[$0 - 1] })
    #expect(m.page == .order && m.hole == .back && m.caption == "Drag files into order" && m.pageTitle == "Order of 3 files")
    #expect(m.slices.map(\.title) == ["Combine", "1", "2", "3"] && bench.numbers == [1, 2, 3])
    m.highlighted = 2
    #expect(m.caption == "scan 2.png" && m.pointedFile?.file == files(3)[1])
    m.highlighted = 0
    #expect(m.caption == "Drag files into order" && m.pointedFile == nil)
    m.moveFile(2, to: 0)
    m.press(0)
    #expect(m.page == .converting && m.caption == "3 files to one PDF" && m.filling.count == 4)
    #expect(maker.asked.count == 1 && maker.asked[0].combine && maker.asked[0].format == "pdf")
    #expect(maker.asked[0].files == [3, 1, 2].map { files(3)[$0 - 1] })
    let output = URL(filePath: "/tmp/scans.pdf")
    maker.send?.yield(.finished(source: files(3)[2], outputs: [output]))
    maker.send?.finish()
    await settle { m.page == .done }
    #expect(m.caption == "Saved to \(m.folderName)" && m.outputs == [output])
    // They are in this order when the page opens again.
    m.press(try #require(m.slices.firstIndex { $0.action == .another }))
    await settle { m.page == .formats(group: nil, offset: 0) }
    m.press(try #require(m.slices.firstIndex { $0.action == .combine }))
    #expect(bench.numbers == [3, 1, 2])
  }

  @Test func theOrderSurvivesGoingBackAndStopping() async throws {
    let maker = PDFMaker(), bench = Bench(maker), m = bench.model
    await bench.showOrder(files(4))
    m.moveFile(0, to: 3)
    let one = try #require(m.returnedTo == nil ? 2 : nil)
    m.back()
    #expect(m.page == .formats(group: nil, offset: 0) && m.returnedTo == one)
    m.press(one)
    #expect(bench.numbers == [2, 3, 4, 1])
    m.press(0)
    m.back()
    await settle { m.page != .converting }
    #expect(m.page == .order && m.returnedTo == 0 && bench.numbers == [2, 3, 4, 1])
    m.showSettings()
    m.back()
    #expect(m.page == .order && bench.numbers == [2, 3, 4, 1])
    // The same files again, however they arrive.
    await bench.showOrder(files(4).reversed())
    #expect(bench.numbers == [2, 3, 4, 1])
    await bench.showOrder(files(5))
    #expect(bench.numbers == [1, 2, 3, 4, 5])
  }

  /// It can be any of the files that stops the PDF, and the wheel says which.
  @Test func aFailureNamesItsFile() async throws {
    let maker = PDFMaker(), bench = Bench(maker), m = bench.model
    await bench.showOrder(files(4))
    m.moveFile(3, to: 0)
    m.press(0)
    maker.send?.yield(.progress(source: files(4)[0], fraction: 0.5))
    maker.send?.yield(.failed(source: files(4)[2], message: "This file is protected with a password"))
    maker.send?.finish()
    await settle { m.page == .done }
    #expect(m.caption == "scan 3.png: This file is protected with a password" && m.outputs.isEmpty && !m.wasStopped)
    #expect(m.slices.map(\.title) == ["Convert Again", "New Files", "Errors"])
    m.press(0)
    await settle { m.page == .formats(group: nil, offset: 0) }
    m.press(2)
    #expect(m.page == .order && bench.numbers == [4, 1, 2, 3])
  }

  @Test func picturesAreOnlyKeptForTheFilesInTheWheel() async {
    let bench = Bench(PDFMaker()), m = bench.model
    await bench.showOrder(files(3))
    let picture = m.orderPage.pictures[files(3)[0]]
    m.back()
    #expect(m.orderPage.pictures[files(3)[0]] === picture)
    m.prepareToOpen()
    #expect(m.orderPage.pictures[files(3)[0]] !== picture)
  }
}

@MainActor
@Suite struct OrderMouse {
  private func bench(_ count: Int) async -> Bench {
    let bench = Bench(PDFMaker())
    await bench.showOrder(files(count))
    return bench
  }

  @Test func draggingMovesAFileAndTheOthersMakeWay() async {
    let bench = await bench(7), m = bench.model, before = m.slices
    bench.mouse(.leftMouseDown, bench.place(6))
    #expect(m.pressed == 6)
    // A hand is never quite still.
    bench.mouse(.leftMouseDragged, CGPoint(x: bench.place(6).x + 2, y: bench.place(6).y))
    #expect(!m.isCarrying)
    var seen: [[Int]] = []
    for step in 0...80 {
      bench.mouse(.leftMouseDragged, bench.on(6 - Double(step) / 20))
      if seen.last != bench.numbers { seen.append(bench.numbers) }
      #expect(m.slices == before, "the glass and the numbers stay as they are")
      if step > 2 {
        #expect(m.isCarrying && m.pressed == nil && m.caption == "scan 6.png")
        let own = m.poses.first { $0.lift == 1 }
        #expect(abs((own?.angle ?? 0) - m.geometry.mid(1) - (5 - Double(step) / 20) * m.geometry.width) < 1e-6, "right under the pointer")
        #expect(m.highlighted == own?.index)
      }
    }
    #expect(seen == [[1, 2, 3, 4, 5, 6, 7], [1, 2, 3, 4, 6, 5, 7], [1, 2, 3, 6, 4, 5, 7], [1, 2, 6, 3, 4, 5, 7], [1, 6, 2, 3, 4, 5, 7]])
    bench.mouse(.leftMouseUp, bench.on(2))
    #expect(!m.isCarrying && m.page == .order && bench.numbers == [1, 6, 2, 3, 4, 5, 7] && m.highlighted == 2)
    #expect(m.poses.allSatisfy { $0.lift == 0 && $0.angle == m.geometry.mid($0.index) })
  }

  @Test func aDragCanEndAnywhere() async {
    let bench = await bench(7), m = bench.model
    for end in [CGPoint(x: 400, y: 20), CGPoint(x: 0, y: 3), CGPoint(x: -20, y: 170)] {
      bench.drag(from: 1, to: 3)
      bench.mouse(.leftMouseDragged, end)
      bench.mouse(.leftMouseUp, end)
      #expect(m.page == .order && !m.isCarrying && bench.host.asked.isEmpty)
    }
    // In the middle of the hole there is no direction, so the file stays where it was.
    bench.drag(from: 2, to: 5)
    let before = bench.numbers
    bench.mouse(.leftMouseDragged, CGPoint(x: 1, y: -2))
    #expect(bench.numbers == before)
    bench.mouse(.leftMouseUp, .zero)
    #expect(m.page == .order && bench.numbers == before)
  }

  /// Over Combine the file waits at the end it had come to.
  @Test func combineIsNeverPassed() async throws {
    let bench = await bench(7), m = bench.model
    bench.drag(from: 5, to: 7)
    for offset in [-60.0, -10, 0, 30] {
      bench.mouse(.leftMouseDragged, CGPoint(x: offset, y: -120))
      #expect(bench.numbers.last == 5 && m.highlighted == 7)
      #expect(m.orderPage.angle == m.geometry.mid(7))
    }
    bench.mouse(.leftMouseUp, CGPoint(x: 0, y: -120))
    #expect(m.page == .order && bench.numbers == [1, 2, 3, 4, 6, 7, 5])
    bench.drag(from: 3, to: 1)
    bench.mouse(.leftMouseDragged, CGPoint(x: -20, y: -120))
    #expect(bench.numbers.first == 3 && m.orderPage.angle == m.geometry.mid(1))
    bench.key(escape, "\u{1b}")
  }

  @Test func escPutsEverythingBack() async {
    let bench = await bench(7), m = bench.model
    bench.drag(from: 6, to: 2)
    bench.key(escape, "\u{1b}")
    #expect(m.page == .order && !m.isCarrying && bench.numbers == [1, 2, 3, 4, 5, 6, 7])
    // The button is still down, but the drag is over.
    bench.mouse(.leftMouseDragged, bench.place(4))
    #expect(!m.isCarrying)
    bench.mouse(.leftMouseUp, bench.place(4))
    #expect(m.page == .order && !m.isCarrying && bench.numbers == [1, 2, 3, 4, 5, 6, 7])
    bench.key(escape, "\u{1b}")
    #expect(m.page == .formats(group: nil, offset: 0))
  }

  @Test func aClickPicksUpAndTheNextPutsDown() async {
    let bench = await bench(7), m = bench.model
    for end in [bench.place(3), CGPoint(x: 210, y: 190), CGPoint(x: 5, y: -110)] {
      bench.click(bench.place(1))
      #expect(m.isCarrying && m.pressed == nil)
      // Now without the button.
      m.highlight(at: bench.place(2))
      m.highlight(at: end)
      #expect(m.isCarrying)
      let order = bench.numbers
      bench.click(end)
      #expect(!m.isCarrying && m.page == .order && bench.host.asked.isEmpty && bench.numbers == order)
    }
    // A click in the hole is no way back while a file is up.
    bench.click(bench.place(4))
    bench.click(.zero)
    #expect(m.page == .order && !m.isCarrying)
    bench.click(.zero)
    #expect(m.page == .formats(group: nil, offset: 0))
  }

  @Test func pressingCombineStillWorks() async {
    let bench = await bench(3)
    bench.click(bench.place(0))
    #expect(bench.model.page == .converting)
  }

  /// Another page puts the file down first.
  @Test func nothingStaysInTheAir() async {
    let bench = await bench(5), m = bench.model
    bench.click(bench.place(1))
    m.highlight(at: bench.place(3))
    m.showSettings()
    #expect(m.page == .settings && !m.isCarrying && bench.numbers == [2, 3, 1, 4, 5])
  }

  @Test func theRingShowsTheRestOfTheFiles() async {
    let bench = await bench(40), m = bench.model
    #expect(m.slices.count == 25 && m.slices.last?.title == "Later Files" && m.slices[23].title == "23")
    #expect(m.place(at: 24) == nil)
    bench.click(bench.place(24))
    #expect(m.page == .order && m.slices[1].title == "Earlier Files" && m.slices[2].title == "18" && m.slices[24].title == "40")
    bench.click(bench.place(1))
    #expect(m.slices[1].title == "1")
  }

  @Test func aFileCanBeCarriedFrom3To38() async {
    let bench = await bench(40), m = bench.model
    bench.drag(from: 3, to: 24)
    #expect(bench.numbers[22] == 3 && m.highlighted == 23, "beside the way to the others")
    #expect(m.slices.last?.title == "Later Files", "not at once")
    await settle { m.slices.last?.title == "40" }
    #expect(m.isCarrying && bench.numbers[39] == 3 && m.highlighted == 24)
    let end = m.slices.firstIndex { $0.title == "38" }!
    bench.mouse(.leftMouseDragged, bench.place(end))
    bench.mouse(.leftMouseUp, bench.place(end))
    #expect(bench.numbers == [1, 2] + Array(4...38) + [3, 39, 40])
    #expect(m.highlighted == end && m.pointedFile?.name == "scan 3.png")
  }

  @Test func escComesBackFromAnotherPage() async {
    let bench = await bench(100), m = bench.model
    bench.drag(from: 5, to: 24)
    await settle { m.orderPage.order.offset >= 44 }
    #expect(m.orderPage.order.offset == 44, "it moves on for as long as the file is held there")
    bench.key(escape, "\u{1b}")
    #expect(bench.numbers == Array(1...100) && m.orderPage.order.offset == 0 && m.highlighted == 5)
    try? await Task.sleep(for: .milliseconds(450))
    #expect(m.orderPage.order.offset == 0, "and stops with it")
  }

  /// Leaving the way to more files in time stays on the page.
  @Test func passingOverTheWayToMoreDoesNotMoveOn() async {
    let bench = await bench(40), m = bench.model
    bench.drag(from: 20, to: 24)
    try? await Task.sleep(for: .milliseconds(100))
    bench.mouse(.leftMouseDragged, bench.place(22))
    try? await Task.sleep(for: .milliseconds(450))
    #expect(m.orderPage.order.offset == 0 && bench.numbers[21] == 20)
    bench.mouse(.leftMouseUp, bench.place(22))
  }
}

@MainActor
@Suite struct OrderKeys {
  private func bench(_ count: Int) async -> Bench {
    let bench = Bench(PDFMaker())
    await bench.showOrder(files(count))
    return bench
  }

  @Test(arguments: [(UInt16(36), "\r"), (49, " ")]) func returnPicksUpAndPutsDown(code: UInt16, typed: String) async {
    let bench = await bench(7), m = bench.model
    m.highlighted = 2
    bench.key(code, typed)
    #expect(m.isCarrying && m.highlighted == 2)
    bench.key(tab, "\t")
    bench.key(tab, "\t")
    #expect(bench.numbers == [1, 3, 4, 2, 5, 6, 7] && m.highlighted == 4)
    bench.key(tab, "\u{19}", .shift)
    #expect(bench.numbers == [1, 3, 2, 4, 5, 6, 7])
    // The pointer is somewhere else, and has no say.
    m.highlight(at: bench.place(6))
    #expect(bench.numbers == [1, 3, 2, 4, 5, 6, 7] && m.highlighted == 3)
    bench.key(code, typed)
    #expect(!m.isCarrying && m.page == .order && m.highlighted == 3)
    bench.key(code, typed)
    bench.key(tab, "\t")
    bench.key(escape, "\u{1b}")
    #expect(!m.isCarrying && m.page == .order && bench.numbers == [1, 3, 2, 4, 5, 6, 7] && m.highlighted == 3)
    for _ in 0..<2 { bench.key(tab, "\t") }
    #expect(m.highlighted == 5 && bench.numbers == [1, 3, 2, 4, 5, 6, 7], "put down, Tab points again")
  }

  /// Arrows go towards their own side of the ring, a place at a time, and stop at the ends.
  @Test func arrowsMoveOnePlace() async {
    let bench = await bench(7), m = bench.model
    m.highlighted = 1
    bench.key(enter, "\r")
    for expected in [2, 3, 4] {
      bench.key(down)
      #expect(m.highlighted == expected)
    }
    #expect(bench.numbers == [2, 3, 4, 1, 5, 6, 7])
    bench.key(left)
    bench.key(up)
    bench.key(up)
    #expect(m.highlighted == 7)
    bench.key(up)
    bench.key(tab, "\t")
    #expect(m.highlighted == 7 && bench.numbers.last == 1, "Combine is not a place")
  }

  @Test func optionArrowsMoveWithoutPickingUp() async {
    let bench = await bench(7), m = bench.model
    bench.key(down, "", .option)
    #expect(bench.numbers == Array(1...7) && m.highlighted == nil)
    m.highlighted = 1
    bench.key(down, "", .option)
    bench.key(down, "", .option, isRepeat: true)
    #expect(bench.numbers == [2, 3, 1, 4, 5, 6, 7] && m.highlighted == 3 && !m.isCarrying)
    bench.key(down)
    #expect(bench.numbers == [2, 3, 1, 4, 5, 6, 7] && m.highlighted == 4)
    m.highlighted = 0
    bench.key(down, "", .option)
    #expect(bench.numbers == [2, 3, 1, 4, 5, 6, 7] && m.highlighted == 0)
  }

  @Test func numbersPressNothing() async {
    let bench = await bench(7)
    bench.key(18, "1")
    bench.key(20, "3")
    #expect(bench.model.page == .order && !bench.model.isCarrying)
  }

  @Test func theWindowGoesAlong() async {
    let bench = await bench(40), m = bench.model
    m.highlighted = 23
    bench.key(enter, "\r")
    for _ in 0..<3 { bench.key(tab, "\t") }
    #expect(bench.numbers[25] == 23 && m.pointedFile?.name == "scan 23.png")
    #expect(m.slices[m.highlighted ?? 0].title == "26")
    for _ in 0..<25 { bench.key(tab, "\u{19}", .shift) }
    #expect(bench.numbers[0] == 23 && m.highlighted == 1)
    bench.key(enter, "\r")
    // The way to the others is a button like any other.
    m.highlighted = 24
    bench.key(enter, "\r")
    #expect(m.slices.last?.title == "40" && !m.isCarrying)
  }
}

@MainActor
@Suite(.serialized) struct OrderVoice {
  private func actions(_ element: Element) -> [NSAccessibilityCustomAction] {
    element.object.perform(#selector(NSAccessibilityElement.accessibilityCustomActions))?.takeUnretainedValue() as? [NSAccessibilityCustomAction] ?? []
  }

  @Test func filesSayTheirPlaceAndCanBeMoved() async throws {
    let bench = Bench(PDFMaker())
    bench.listen()
    await bench.showOrder(files(3))
    await settle { bench.names == ["Combine", "scan 1.png", "scan 2.png", "scan 3.png", "Back"] }
    #expect(bench.names == ["Combine", "scan 1.png", "scan 2.png", "scan 3.png", "Back"])
    let slots = try #require(bench.wheel).children
    #expect(bench.wheel?.label == "Order of 3 files")
    #expect(slots.map(\.value) == [nil, "1 of 3", "2 of 3", "3 of 3", nil])
    #expect(actions(slots[1]).map(\.name) == ["Move Later", "Move to End"])
    #expect(actions(slots[2]).map(\.name) == ["Move Earlier", "Move to Start", "Move Later", "Move to End"])
    #expect(actions(slots[3]).map(\.name) == ["Move Earlier", "Move to Start"] && actions(slots[0]).isEmpty)
    #expect(bench.hit(bench.place(2))?.label == "scan 2.png")
    let first = slots[1], end = try #require(actions(first).last)
    #expect(end.name == "Move to End")
    _ = end.handler?() ?? (end.target as AnyObject?)?.perform(end.selector, with: end) as Any
    await settle { bench.numbers == [2, 3, 1] }
    #expect(bench.numbers == [2, 3, 1])
    await settle { bench.names[3] == "scan 1.png" }
    #expect(bench.names == ["Combine", "scan 2.png", "scan 3.png", "scan 1.png", "Back"])
    #expect(bench.wheel?.children[3].object === first.object, "VoiceOver stays with the file")
  }

  @Test func newPlacesAreAnnounced() async {
    let bench = Bench(PDFMaker())
    var heard: [String] = []
    bench.view.speaker.say = { text, _ in heard.append(text) }
    try? await Task.sleep(for: .milliseconds(50))
    await bench.showOrder(files(7))
    await settle { heard.last?.hasPrefix("Order") == true }
    #expect(heard.last == "Order of 7 files. Drag files into order")
    let before = heard.count
    bench.model.moveFile(2, to: 3)
    await settle { heard.count == before + 1 }
    bench.model.highlighted = 1
    bench.key(enter, "\r")
    bench.key(tab, "\t")
    await settle { heard.count == before + 2 }
    bench.key(enter, "\r")
    // A drag says only where it ended.
    bench.drag(from: 7, to: 5)
    try? await Task.sleep(for: .milliseconds(50))
    bench.mouse(.leftMouseUp, bench.place(5))
    await settle { heard.count == before + 3 }
    #expect(heard.dropFirst(before) == ["scan 3.png, 4 of 7", "scan 1.png, 2 of 7", "scan 7.png, 5 of 7"])
  }

  /// Moving the pointer with a file in the air must not redraw the glass or what VoiceOver reads.
  @Test func carryingWithinASlotChangesOnlyTheAngle() async {
    let bench = Bench(PDFMaker())
    await bench.showOrder(files(7))
    bench.drag(from: 6, to: 3)
    final class Count: @unchecked Sendable { var changes = 0 }
    let count = Count(), m = bench.model
    withObservationTracking { _ = (m.slices, m.caption, m.highlighted, m.pageTitle, m.pointedFile) } onChange: { count.changes += 1 }
    let angle = m.orderPage.angle
    bench.mouse(.leftMouseDragged, bench.on(3.3))
    #expect(count.changes == 0 && m.orderPage.angle != angle)
    bench.mouse(.leftMouseDragged, bench.on(3.7))
    #expect(count.changes > 0)
    bench.mouse(.leftMouseUp, bench.on(3.7))
  }
}
