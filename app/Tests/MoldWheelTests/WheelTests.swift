import AppKit
import SwiftUI
import Testing
@testable import MoldWheel

struct FakeConverter: Converter {
  var list: [Format]
  var fails = false
  func formats(for files: [URL]) -> [Format] { list }
  func convert(_ files: [URL], to format: String, into folder: URL, quality: Double, combine: Bool) -> AsyncStream<ConvertEvent> {
    AsyncStream { c in
      for f in files {
        c.yield(fails ? .failed(source: f, message: "Broken file")
          : .finished(source: f, outputs: [folder.appending(path: f.deletingPathExtension().lastPathComponent + "." + format)]))
      }
      c.finish()
    }
  }
}

func formats(_ n: Int, group: String = "image") -> [Format] {
  (0..<n).map { Format(id: "\(group)\($0)", title: "\(group)\($0)", group: group) }
}

@MainActor
func model(_ list: [Format], fails: Bool = false) -> WheelModel {
  WheelModel(converter: FakeConverter(list: list, fails: fails), defaults: UserDefaults(suiteName: "mold-tests-\(UUID())")!)
}

@MainActor
func settle(_ done: () -> Bool) async {
  for _ in 0..<400 where !done() { try? await Task.sleep(for: .milliseconds(5)) }
}

let photo = URL(filePath: "/tmp/Harbor at dusk.heic")

@Suite struct Geometry {
  @Test func everySliceIsFoundAtItsMiddle() {
    for count in 1...8 {
      let g = WheelGeometry(count: count)
      for i in 0..<count { #expect(g.slice(at: WheelGeometry.point(angle: g.mid(i), radius: 105)) == i) }
    }
  }

  @Test func holeAndOutsideAreNotSlices() {
    let g = WheelGeometry(count: 6)
    #expect(g.slice(at: .zero) == nil)
    #expect(g.slice(at: CGPoint(x: 0, y: -151)) == nil)
    #expect(WheelGeometry.isHole(.zero))
  }

  @Test func finishedRingIsAPerfectCircle() {
    let box = WheelGeometry.ring.boundingRect
    #expect(abs(box.width - 300) < 0.01 && abs(box.height - 300) < 0.01)
    #expect(!WheelGeometry.ring.cgPath.contains(.zero))
    #expect(abs(box.midX) < 0.01 && abs(box.midY) < 0.01)
  }

  @Test func buttonsNeverOverlapOrLeaveTheRing() {
    for count in 2...8 {
      let g = WheelGeometry(count: count)
      let paths = (0..<count).map { WheelGeometry.piece(from: g.start + Double($0) * g.width, sweep: g.width) }
      for step in 0..<720 {
        for r in stride(from: 40.0, through: 160, by: 6) {
          let p = WheelGeometry.point(angle: Double(step) * .pi / 360, radius: r)
          let hits = paths.filter { $0.contains(p) }.count
          #expect(hits <= 1)
          if r < 59 || r > 151 { #expect(hits == 0) }
        }
      }
    }
  }

  /// Going back, the slice that was pressed starts as the whole circle and ends in its own place,
  /// and at every moment the slices together cover the circle once.
  @Test func pagesShrinkIntoTheSliceThatOpenedThem() throws {
    for count in 1...8 {
      let g = WheelGeometry(count: count)
      for home in 0..<count {
        for step in 0...40 {
          let parts = g.returning(to: home, progress: Double(step) / 40)
          let own = try #require(parts[home])
          #expect(abs(own.start + own.sweep / 2 - g.mid(home)) < 0.0001)
          for (index, part) in parts.enumerated() where index != home {
            guard let part else { continue }
            let left = g.start + Double(index) * g.width
            #expect(part.start >= left - 0.0001 && part.start + part.sweep <= left + g.width + 0.0001)
          }
          let covered = parts.reduce(0) { $0 + ($1?.sweep ?? 0) }
          #expect(covered <= WheelGeometry.turn + 0.0001 && covered > WheelGeometry.turn - 0.05)
        }
        #expect(abs(g.returning(to: home, progress: 0)[home]!.sweep - WheelGeometry.turn) < 0.0001)
        for (index, part) in g.returning(to: home, progress: 1).enumerated() {
          #expect(abs(part!.start - (g.start + Double(index) * g.width)) < 0.0001 && abs(part!.sweep - g.width) < 0.0001)
        }
      }
    }
  }

  @Test func opensOnTheCursorAndOnlyMovesAtEdges() {
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    #expect(WheelGeometry.center(cursor: CGPoint(x: 700, y: 400), visible: screen) == CGPoint(x: 700, y: 400))
    #expect(WheelGeometry.center(cursor: .zero, visible: screen) == CGPoint(x: 158, y: 158))
  }

  @Test func motionStartsTinyAndEndsWhole() {
    #expect(WheelMotion.scale(0) < 0.05 && WheelMotion.sweep(0) == 0)
    #expect(WheelMotion.scale(1) == 1 && WheelMotion.sweep(1) == 1)
  }
}

@MainActor
@Suite struct Flow {
  @Test func fileToFormatToDone() async {
    let m = model(formats(3))
    m.load([photo])
    await settle { m.slices.count == 3 }
    m.press(0)
    await settle { m.page == .done }
    #expect(m.outputs.map(\.lastPathComponent) == ["Harbor at dusk.image0"])
    #expect(m.slices.map(\.title) == ["Show", "Copy", "Another", "New"])
  }

  @Test func manyFormatsAreGroupedThenPaged() async {
    let m = model(formats(12) + formats(3, group: "archive"))
    m.load([photo])
    await settle { !m.slices.isEmpty && m.page != .home }
    #expect(m.slices.map(\.title) == ["Image", "Archive"])
    m.press(0)
    var seen = Set(m.slices.map(\.title))
    #expect(m.slices.count == 8 && m.slices.last?.title == "More")
    m.press(7)
    seen.formUnion(m.slices.map(\.title))
    #expect(seen.count == 13)
    m.back()
    #expect(m.page == .formats(group: "image", offset: 0) && m.returnedTo == 7, "one step: back into More")
    m.back()
    #expect(m.slices.count == 2 && m.returnedTo == 0)
  }

  @Test func failureIsShownNotHidden() async {
    let m = model(formats(2), fails: true)
    m.load([photo])
    await settle { m.slices.count == 2 && m.page != .home }
    m.press(1)
    await settle { m.page == .done }
    #expect(m.caption == "Broken file")
    #expect(m.outputs.isEmpty)
  }

  @Test func severalFilesCanBecomeOnePDF() async {
    let m = model([Format(id: "png", title: "PNG", group: "image"), Format(id: "pdf", title: "PDF", group: "document")])
    m.load([photo, URL(filePath: "/tmp/b.heic")])
    await settle { !m.slices.isEmpty && m.page != .home }
    #expect(m.slices.map(\.title) == ["PNG", "PDF", "One PDF"])
  }

  @Test func unsupportedFileSaysSo() async {
    let m = model([])
    m.load([photo])
    await settle { m.caption != nil && m.page == .home }
    #expect(m.caption == "Mold can't convert this file")
  }

  @Test func fileWindowsOpenAroundTheWheelOnItsScreen() {
    let left = CGRect(x: -2560, y: 0, width: 2560, height: 1440), size = CGSize(width: 911, height: 448)
    #expect(WheelGeometry.origin(of: size, around: CGPoint(x: -1200, y: 700), visible: left) == CGPoint(x: -1656, y: 476))
    for corner in [CGPoint(x: -2402, y: 158), CGPoint(x: -158, y: 1282), CGPoint(x: -158, y: 158)] {
      let frame = CGRect(origin: WheelGeometry.origin(of: size, around: corner, visible: left), size: size)
      #expect(left.contains(frame))
    }
  }

  // MARK: Going back

  private func press(_ title: String, _ m: WheelModel) throws {
    m.press(try #require(m.slices.firstIndex { $0.title == title }))
  }

  @Test func settingsGoBackIntoTheSlicePressed() throws {
    let host = WheelFakeHost(), m = model([])
    m.host = host
    try press("Settings", m)
    #expect(m.returnedTo == nil, "going in builds up")
    try press("Shortcut", m)
    #expect(m.returnedTo == nil)
    m.press(1)
    #expect(m.page == .settings && m.returnedTo == 0 && host.shortcutIndex == 1)
    let turn = m.turn
    try press("At login", m)
    #expect(m.turn == turn && m.slices[1].isOn, "switching an option turns no page")
    m.back()
    #expect(m.page == .home && m.returnedTo == 3)
    try press("Quality", m)
    #expect(m.returnedTo == nil)
    m.press(2)
    #expect(m.page == .home && m.returnedTo == 2)
    m.back()
    #expect(host.dismissed == 1)
  }

  @Test func filesGoBackToTheSliceThatPickedThem() async throws {
    let host = WheelFakeHost(), m = model(formats(3))
    m.host = host
    host.clipboard = [photo]
    try press("Paste", m)
    await settle { m.slices.count == 3 }
    m.back()
    #expect(m.page == .home && m.returnedTo == 1 && host.dismissed == 0)
    // The file window closes the wheel and opens it again.
    host.onChoose = { m.prepareToOpen(); m.load([photo]) }
    try press("Choose", m)
    await settle { m.slices.count == 3 }
    m.back()
    #expect(m.page == .home && m.returnedTo == 0)
    // Dropped files came from no slice.
    m.load([photo])
    await settle { m.slices.count == 3 }
    m.back()
    #expect(host.dismissed == 1)
  }

  @Test func cancellingGoesBackIntoTheFormat() async throws {
    let m = model(formats(12) + formats(3, group: "archive"))
    m.load([photo])
    await settle { m.slices.count == 2 }
    m.press(1)
    m.press(2)
    #expect(m.page == .converting)
    m.back()
    #expect(m.page == .formats(group: "archive", offset: 0) && m.returnedTo == 2)
  }

  @Test func anotherGoesBackToTheResults() async throws {
    let host = WheelFakeHost(), m = model(formats(3))
    m.host = host
    m.load([photo])
    await settle { m.slices.count == 3 }
    m.press(0)
    await settle { m.page == .done }
    try press("Another", m)
    await settle { m.slices.count == 3 }
    m.back()
    #expect(m.page == .done && m.returnedTo == 2 && m.caption == "Harbor at dusk.image0")
    // A new conversion replaces those results, so there is nothing left to go back to.
    try press("Another", m)
    await settle { m.slices.count == 3 }
    m.press(1)
    m.back()
    #expect(m.returnedTo == 1)
    m.back()
    #expect(host.dismissed == 1)
  }

  @Test func moreComesRoundToTheFirstPage() async {
    let m = model(formats(12) + formats(3, group: "archive"))
    m.load([photo])
    await settle { m.slices.count == 2 }
    m.press(0)
    m.press(7)
    m.press(m.slices.count - 1)
    #expect(m.page == .formats(group: "image", offset: 0) && m.returnedTo == nil)
    m.back()
    #expect(m.page == .formats(group: nil, offset: 0) && m.returnedTo == 0)
  }
}

@MainActor
final class WheelFakeHost: WheelHost {
  var shortcutNames = ["A", "B"]
  var shortcutIndex = 0
  var opensAtLogin = false
  var clipboard: [URL] = []
  var dismissed = 0
  var onChoose: () -> Void = {}
  func chooseFiles() { onChoose() }
  func filesOnClipboard() -> [URL] { clipboard }
  func chooseFolder() {}
  func reveal(_ urls: [URL]) {}
  func copy(_ urls: [URL]) {}
  func dismiss() { dismissed += 1 }
  func quit() {}
}
