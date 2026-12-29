import AppKit
import SwiftUI
import Testing
@testable import MoldWheel

struct FakeConverter: Converter {
  var list: [Format]
  var fails = false
  func inspect(_ files: [URL]) -> [FileInfo] { files.map { _ in FileInfo(kind: list.first?.group ?? "", formats: list) } }
  func convert(_ picks: [Pick], into folder: URL, quality: Double) -> AsyncStream<ConvertEvent> {
    AsyncStream { c in
      for pick in picks { for f in pick.files {
        let format = pick.format.id
        c.yield(fails ? .failed(source: f, message: "Broken file")
          : .finished(source: f, outputs: [folder.appending(path: f.deletingPathExtension().lastPathComponent + "." + format)]))
      } }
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
func model(_ converter: any Converter) -> WheelModel {
  WheelModel(converter: converter, defaults: UserDefaults(suiteName: "mold-tests-\(UUID())")!)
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
    #expect(m.slices.map(\.title) == ["Show in Finder", "Copy", "Convert Again", "New Files"])
    #expect(m.slices.allSatisfy { $0.symbol != nil })
    #expect(m.caption == "Saved to \(m.folderName)" && m.hole == .close)
  }

  @Test func ownFormatsComeFirstAndOtherKindsHaveOneSlice() async {
    let m = model(formats(12) + formats(3, group: "archive"))
    m.load([photo])
    await settle { m.page == .formats(group: nil, offset: 0) }
    #expect(m.slices.map(\.title) == (0..<6).map { "image\($0)" } + ["Archive", "More"])
    #expect(m.slices.allSatisfy { $0.symbol == nil }, "a mixed page has no symbols")
    #expect(m.pageTitle == "Formats for Harbor at dusk.heic")
    m.press(7)
    #expect(m.slices.map(\.title) == (6..<12).map { "image\($0)" } + ["More"])
    #expect(m.pageTitle == "More formats for Harbor at dusk.heic")
    m.back()
    #expect(m.page == .formats(group: nil, offset: 0) && m.returnedTo == 7, "one step: back into More")
    m.press(6)
    #expect(m.slices.count == 3 && m.pageTitle == "Archive formats" && m.hole == .back)
    m.back()
    #expect(m.returnedTo == 6)
  }

  /// Whatever an engine offers: each format can be reached, no page is over full, no slice leads to a
  /// single item, and More comes round to where it began.
  @Test func everyFormatIsReachable() async throws {
    for own in 1...30 {
      for others in [[], [1], [2], [9], [1, 8], [3, 12, 1], [2, 2, 2, 2, 2, 2], Array(repeating: 2, count: 8)] {
        let list = formats(own) + others.enumerated().flatMap { formats($1, group: "kind\($0)") }
        let m = model(list)
        m.load([photo])
        await settle { m.page == .formats(group: nil, offset: 0) }
        #expect(m.slices[0].title == "image0")
        var found: Set<String> = []
        func visit() throws {
          let first = m.page
          repeat {
            #expect((1...WheelModel.maxSlices).contains(m.slices.count))
            #expect(first == .formats(group: nil, offset: 0) || m.slices.filter { $0.title != "More" }.count > 1, "a lone item on \(m.page) of \(list.count)")
            for (index, slice) in m.slices.enumerated() {
              if case .format(let format) = slice.action { #expect(found.insert(format.id).inserted) }
              if case .group = slice.action {
                m.press(index)
                try visit()
                m.back()
                #expect(m.returnedTo == index)
              }
            }
            guard let more = m.slices.firstIndex(where: { $0.title == "More" }) else { break }
            #expect(more == m.slices.count - 1)
            m.press(more)
          } while m.page != first
          #expect(m.page == first)
        }
        try visit()
        #expect(found.count == list.count, "\(own) and \(others)")
      }
    }
  }

  @Test func failureIsShownNotHidden() async {
    let m = model(formats(2), fails: true)
    m.load([photo])
    await settle { m.slices.count == 2 && m.page != .home }
    m.press(1)
    await settle { m.page == .done }
    #expect(m.caption == "Broken file")
    #expect(m.outputs.isEmpty)
    #expect(m.slices.map(\.title) == ["Convert Again", "New Files", "Errors"])
    let host = WheelFakeHost()
    m.host = host
    m.press(2)
    #expect(m.page == .errors(offset: 0) && m.caption == "Harbor at dusk.heic: Broken file")
    #expect(m.slices.map(\.title) == ["Harbor at dusk.heic", "Copy List"] && m.hole == .back)
    m.press(1)
    #expect(host.text == "Harbor at dusk.heic\nBroken file" && m.caption == "Copied")
    m.back()
    #expect(m.page == .done && m.returnedTo == 2)
    m.load([photo, URL(filePath: "/tmp/b.heic")])
    await settle { m.slices.count == 2 && m.page != .done }
    m.press(1)
    await settle { m.page == .done }
    #expect(m.caption == "2 files failed")
  }

  @Test func severalFilesCanBecomeOnePDF() async {
    let m = model([Format(id: "png", title: "PNG", group: "image"), Format(id: "pdf", title: "PDF", group: "document")])
    m.load([photo, URL(filePath: "/tmp/b.heic")])
    await settle { !m.slices.isEmpty && m.page != .home }
    #expect(m.slices.map(\.title) == ["PNG", "PDF", "Merge PDF"])
  }

  @Test func unsupportedFileSaysSo() async {
    let m = model([])
    m.load([photo])
    await settle { m.caption != nil && m.page == .home }
    #expect(m.caption == "Mold can't convert this file")
  }

  @Test func unsupportedFileLeavesTheResultsAlone() async throws {
    let engine = ScriptedConverter(), m = model(engine)
    m.load([photo])
    await settle { m.slices.count == 1 }
    m.press(0)
    engine.send?.yield(.finished(source: photo, outputs: [photo]))
    engine.send?.finish()
    await settle { m.page == .done }
    engine.list = []
    m.load([URL(filePath: "/tmp/strange.xyz")])
    await settle { m.page == .done }
    #expect(m.page == .done && m.caption == "Mold can't convert this file" && m.outputs == [photo])
    engine.list = formats(2)
    try press("Convert Again", m)
    await settle { m.slices.count == 2 }
    #expect(m.files == [photo], "the files of the results, not the one that was refused")
  }

  @Test func homeShowsWhatIsSet() throws {
    let host = WheelFakeHost(), m = model(formats(3))
    m.host = host
    #expect(m.slices.map(\.title) == ["Choose…", "Paste", "Quality", "Settings", "Save To…", "Last File"])
    #expect(m.slices.allSatisfy { $0.symbol != nil } && m.pageTitle == "Mold" && m.hole == .empty)
    #expect(m.slices[2].detail == "Balanced" && m.slices[4].detail == "Downloads" && !m.slices[5].isEnabled)
    m.folder = URL(filePath: "/tmp/Holiday photos", directoryHint: .isDirectory)
    #expect(m.slices[4].detail == "Holiday photos")
  }

  @Test func settingsAreInTheWheel() throws {
    let host = WheelFakeHost(), m = model(formats(3))
    m.host = host
    try press("Settings", m)
    #expect(m.page == .settings && m.pageTitle == "Settings" && m.hole == .back && m.caption == nil && host.refreshed == 1)
    #expect(m.slices.map(\.title) == ["Shortcut", "Open at Login", "About", "Quit"])
    #expect(m.slices.map(\.detail) == ["⌃⌥ Click", "Off", nil, nil])
    m.settings.version = "1.2"
    try press("About", m)
    #expect(m.caption == "Mold 1.2")
    try press("Quit", m)
    #expect(host.quits == 1)
    try press("Shortcut", m)
    #expect(m.slices.map(\.title) == Shortcut.all.map(\.name) && m.slices.map(\.isOn) == [true, false, false, false])
    let turn = m.turn
    try press("⌃⌘ M", m)
    #expect(host.used == [.standIn] && m.turn == turn, "it stays on the page")
    m.back()
    #expect(m.page == .settings && m.returnedTo == 0)
    m.back()
    #expect(m.page == .home && m.returnedTo == 3)
  }

  @Test func settingsSayWhatIsWrong() throws {
    let host = WheelFakeHost(), m = model(formats(3))
    m.host = host
    m.showShortcuts()
    #expect(m.page == .shortcuts && m.caption == nil)
    m.settings.needsPermission = true
    #expect(m.caption?.contains("Control\u{2011}Command\u{2011}M") == true)
    m.press(0)
    #expect(host.opened == ["accessibility"] && host.used.isEmpty)
    m.press(3)
    #expect(host.used.map(\.name) == ["⌥ Space"])
    m.settings.shortcut = host.used[0]
    m.settings.needsPermission = false
    m.settings.isShortcutTaken = true
    #expect(m.caption == "macOS or another app already uses Option\u{2011}Space. Choose another shortcut.")
    m.back()
    #expect(m.page == .settings && m.caption == nil)
    try press("Open at Login", m)
    m.settings.login = .on
    #expect(m.slices[1].detail == "On")
    try press("Open at Login", m)
    #expect(host.login == [true, false])
    m.settings.login = .needsApproval
    #expect(m.caption?.contains("Login Items") == true)
    try press("Open at Login", m)
    #expect(host.opened == ["accessibility", "login"])
  }

  /// Command-Comma and the menu open the settings from anywhere, and back leads to where you were.
  @Test func settingsOpenFromEveryPage() async throws {
    let m = model(formats(12), fails: true)
    m.showSettings()
    m.showShortcuts()
    #expect(m.page == .shortcuts)
    m.showSettings()
    #expect(m.page == .settings && m.returnedTo == 0)
    m.back()
    #expect(m.page == .home && m.returnedTo == 3)
    m.load([photo])
    #expect(!m.showSettings() && m.page == .reading)
    await settle { m.page == .formats(group: nil, offset: 0) }
    #expect(m.showSettings())
    m.back()
    #expect(m.page == .formats(group: nil, offset: 0) && m.returnedTo != nil)
    m.press(0)
    #expect(!m.showSettings() && m.page == .converting)
    await settle { m.page == .done }
    // Closing the wheel on a page behind the results keeps them.
    for open in [{ _ = m.showSettings() }, { m.showShortcuts() }, { m.press(2) }] {
      open()
      #expect(m.page != .done)
      m.prepareToOpen()
      #expect(m.page == .done && m.hole == .close)
    }
  }

  @Test func everyFailureCanBeRead() async throws {
    let files = (0..<20).map { URL(filePath: "/tmp/photo \($0).heic") }, m = model(formats(2), fails: true)
    m.load(files)
    await settle { m.slices.count == 3 }
    m.press(0)
    await settle { m.page == .done }
    try press("Errors", m)
    var read: Set<String> = []
    for page in 0..<4 {
      #expect(m.slices.count <= 8 && m.slices.last?.title == "More")
      #expect(m.caption == "Point at a file to see why it failed")
      for (index, slice) in m.slices.enumerated() where slice.isName {
        m.highlighted = index
        #expect(m.caption == "\(slice.title): Broken file")
        read.insert(slice.title)
      }
      if read.count == 20 { break }
      #expect(page < 3)
      try press("More", m)
    }
    #expect(read.count == 20)
    m.press(0)
    m.highlighted = nil
    #expect(m.caption?.hasSuffix(": Broken file") == true, "a click keeps the reason")
    let kept = m.caption
    m.highlighted = 1
    #expect(m.caption != kept && m.caption == "\(m.slices[1].title): Broken file")
    try press("More", m)
    #expect(m.page == .errors(offset: 0))
    m.back()
    #expect(m.page == .done)
  }

  @Test func pickingAQualityStaysOnThePage() throws {
    let m = model(formats(3))
    try press("Quality", m)
    #expect(m.pageTitle == "Quality" && m.hole == .back)
    let turn = m.turn
    m.highlighted = 2
    try press("Small", m)
    #expect(m.page == .quality && m.turn == turn && m.highlighted == 2 && m.quality == 0.6)
    #expect(m.slices.filter(\.isOn).map(\.title) == ["Small"])
    m.back()
    #expect(m.page == .home && m.returnedTo == 2 && m.slices[2].detail == "Small")
  }

  /// Both windows close the wheel and open it again, whatever was picked.
  @Test func cancellingAPickerComesBackToTheFirstPage() throws {
    let host = WheelFakeHost(), m = model(formats(3))
    m.host = host
    host.onChoose = { m.prepareToOpen() }
    for title in ["Choose…", "Save To…"] {
      let before = m.slices
      try press(title, m)
      #expect(m.page == .home && m.slices == before && m.hole == .empty && m.caption == nil)
      #expect(m.highlighted == nil && m.returnedTo == nil)
    }
    m.back()
    #expect(host.dismissed == 1)
  }

  @Test func closingTheWheelForgetsFilesStillBeingRead() async {
    let m = model(formats(3))
    m.load([photo])
    m.prepareToOpen()
    try? await Task.sleep(for: .milliseconds(50))
    #expect(m.page == .home)
  }

  /// On every page the hole says what a click in it then does.
  @Test func theHoleTellsTheTruth() async throws {
    let host = WheelFakeHost(), m = model(formats(12) + formats(3, group: "archive"))
    m.host = host
    host.clipboard = [photo]
    func check() async {
      let page = m.page, dismissed = host.dismissed
      switch m.hole {
      case .empty, .close:
        m.back()
        #expect(host.dismissed == dismissed + 1, "\(page)")
      case .back:
        m.back()
        #expect(host.dismissed == dismissed && m.page != page && m.returnedTo != nil, "\(page)")
      case .stop:
        m.back()
        await settle { m.page != page }
        #expect(host.dismissed == dismissed && m.page != page, "\(page)")
      }
    }
    #expect(m.hole == .empty)
    await check()
    try press("Quality", m)
    #expect(m.hole == .back)
    await check()
    try press("Paste", m)
    #expect(m.page == .reading && m.hole == .back)
    await check()
    for isDropped in [false, true] {
      func start() async throws {
        m.prepareToOpen()
        if isDropped { m.load([photo]) } else { try press("Paste", m) }
        #expect(m.hole == (isDropped ? .close : .back))
        await settle { m.page == .formats(group: nil, offset: 0) }
      }
      try await start()
      #expect(m.hole == (isDropped ? .close : .back))
      await check()
      for title in ["Archive", "More"] {
        try await start()
        try press(title, m)
        #expect(m.hole == .back)
        await check()
      }
      try await start()
      m.press(0)
      #expect(m.hole == .stop)
      await settle { m.isFinishing }
      #expect(m.hole == .stop)
      await check()
      #expect(m.page == .done && m.hole == .close)
      try press("Convert Again", m)
      await settle { m.page == .formats(group: nil, offset: 0) }
      #expect(m.hole == .back)
      await check()
      #expect(m.page == .done)
      await check()
      #expect(m.page == .home)
    }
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
    try press("Choose…", m)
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
    let m = model(ScriptedConverter(formats(12) + formats(3, group: "archive")))
    m.load([photo])
    await settle { m.slices.count == 8 }
    try press("Archive", m)
    m.press(2)
    #expect(m.page == .converting && m.pageTitle == "Converting Harbor at dusk.heic to archive2")
    m.back()
    await settle { m.page != .converting }
    #expect(m.page == .formats(group: "archive", offset: 0) && m.returnedTo == 2)
  }

  @Test func convertAgainGoesBackToTheResults() async throws {
    let host = WheelFakeHost(), engine = ScriptedConverter(formats(3)), m = model(engine)
    let output = URL(filePath: "/tmp/Harbor.image0")
    m.host = host
    m.load([photo])
    await settle { m.slices.count == 3 }
    m.press(0)
    engine.send?.yield(.finished(source: photo, outputs: [output]))
    engine.send?.finish()
    await settle { m.page == .done }
    try press("Convert Again", m)
    await settle { m.slices.count == 3 }
    m.back()
    #expect(m.page == .done && m.returnedTo == 2 && m.caption == "Saved to Downloads")
    // Stopped before it saved anything, a new conversion leaves those results as they were.
    try press("Convert Again", m)
    await settle { m.slices.count == 3 }
    m.press(1)
    m.back()
    await settle { m.page != .converting }
    #expect(m.returnedTo == 1)
    m.back()
    #expect(m.page == .done && m.returnedTo == 2 && m.outputs == [output] && m.caption == "Saved to Downloads")
    // New results replace them, so there is nothing left to go back to.
    try press("Convert Again", m)
    await settle { m.slices.count == 3 }
    m.press(1)
    engine.send?.yield(.failed(source: photo, message: "Broken file"))
    engine.send?.finish()
    await settle { m.page == .done }
    #expect(m.outputs.isEmpty)
    m.back()
    #expect(host.dismissed == 1 && m.page == .home)
    // The last file that was saved can still be found.
    try press("Last File", m)
    #expect(host.revealed == [output])
  }

  @Test func moreComesRoundToTheFirstPage() async {
    let m = model(formats(12) + formats(3, group: "archive"))
    m.load([photo])
    await settle { m.slices.count == 8 }
    m.press(7)
    m.press(m.slices.count - 1)
    #expect(m.page == .formats(group: nil, offset: 0) && m.returnedTo == nil)
    #expect(m.hole == .close, "coming round is not a step to undo")
  }
}

@MainActor
final class WheelFakeHost: WheelHost {
  var clipboard: [URL] = []
  var dismissed = 0
  var refreshed = 0
  var quits = 0
  var text = ""
  var used: [Shortcut] = []
  var login: [Bool] = []
  var opened: [String] = []
  var revealed: [URL] = []
  var onChoose: () -> Void = {}
  func chooseFiles() { onChoose() }
  func filesOnClipboard() -> [URL] { clipboard }
  func chooseFolder() { onChoose() }
  func reveal(_ urls: [URL]) { revealed = urls }
  func copy(_ urls: [URL]) {}
  func copy(_ text: String) { self.text = text }
  func refreshSettings() { refreshed += 1 }
  func use(_ shortcut: Shortcut) { used.append(shortcut) }
  func openAccessibilitySettings() { opened.append("accessibility") }
  func setOpensAtLogin(_ isOn: Bool) { login.append(isOn) }
  func openLoginSettings() { opened.append("login") }
  func dismiss() { dismissed += 1 }
  func quit() { quits += 1 }
}
