import Foundation
import Testing
@testable import MoldWheel

/// Reports exactly what a test tells it to.
final class ScriptedConverter: Converter, @unchecked Sendable {
  private(set) var send: AsyncStream<ConvertEvent>.Continuation?
  var list: [Format]
  init(_ list: [Format] = [Format(id: "pdf", title: "PDF", group: "document")]) { self.list = list }
  func inspect(_ files: [URL]) -> [FileInfo] { files.map { _ in FileInfo(kind: list.first?.group ?? "", formats: list) } }
  func convert(_ picks: [Pick], into: URL, quality: Double) -> AsyncStream<ConvertEvent> {
    AsyncStream { send = $0 }
  }
}

@MainActor
@Suite struct Fill {
  let converter = ScriptedConverter()
  let model: WheelModel
  let a = URL(filePath: "/tmp/a.png"), b = URL(filePath: "/tmp/b.png")

  init() { model = WheelModel(converter: converter, defaults: UserDefaults(suiteName: "mold-tests-\(UUID())")!) }

  func start(_ files: [URL], slice: Int = 0) async {
    model.load(files)
    await settle { !model.slices.isEmpty && model.page != .home }
    model.press(slice)
  }

  /// Runs the motion at `rate` frames a second with jumpy progress, then finishes.
  func levels(rate: Double) -> [Double] {
    var motion = FillMotion(), levels: [Double] = []
    let end = 1.6, total = end + WheelMotion.fillDuration
    for frame in 0...Int((total * rate).rounded(.up)) {
      let t = Double(frame) / rate
      let progress: Double? = t < 0.3 ? nil : t < 0.7 ? 0.25 : t < 1.1 ? 0.2 : t < 1.4 ? 0.8 : 1
      motion.advance(to: progress, finishing: t >= end, time: 100 + t)
      levels.append(motion.level)
      if t < end { #expect(motion.level <= FillMotion.ceiling) }
    }
    return levels
  }

  @Test(arguments: [60.0, 120, 165]) func goesSmoothlyRoundTheCircle(rate: Double) {
    let levels = levels(rate: rate)
    let steps = zip(levels.dropFirst(), levels).map { ($0 - $1) * rate }
    #expect(levels[0] == 0 && abs(levels.last! - 1) < 1e-9)
    #expect(steps.allSatisfy { $0 >= -1e-9 }, "it never goes back")
    // No jump in speed from one frame to the next, even where progress jumps.
    let jerk = zip(steps.dropFirst(), steps).map { abs($0 - $1) * rate }.max()!
    #expect(jerk < 40, "largest change in speed: \(jerk) circles per second squared")
  }

  @Test func instantConversionStillFillsTheWholeWheel() {
    var motion = FillMotion()
    var seen: [Double] = []
    for frame in 0...60 {
      motion.advance(to: nil, finishing: true, time: Double(frame) / 120)
      seen.append(motion.level)
    }
    #expect(seen[0] == 0 && seen[25] > 0.4 && seen[25] < 0.6 && seen[52] == 1)
  }

  @Test func resultsAreReadyBeforeTheGreenFinishes() async throws {
    await start([a])
    let output = URL(filePath: "/tmp/a.pdf")
    converter.send?.yield(.finished(source: a, outputs: [output]))
    converter.send?.finish()
    await settle { model.isFinishing }
    #expect(model.page == .converting && model.outputs == [output])
    model.back()
    // Far less time than the green would need.
    for _ in 0..<1000 where model.page == .converting { await Task.yield() }
    #expect(model.page == .done, "a click skips the rest of the animation")
  }

  @Test func failureNeverFills() async {
    await start([a, b])
    converter.send?.yield(.failed(source: a, message: "Broken file"))
    await settle { model.progress != nil }
    #expect(model.progress == 0)
    converter.send?.yield(.finished(source: b, outputs: [b]))
    await settle { model.progress == 0.5 }
    converter.send?.finish()
    await settle { model.page == .done }
    #expect(!model.isFinishing && model.failures == [Failure(file: a, message: "Broken file")])
    #expect(model.caption == "1 saved to Downloads, 1 failed")
    #expect(model.slices.map(\.title) == ["Show in Finder", "Copy", "Convert Again", "New Files", "Errors"])
  }

  @Test func cancellingNeverFills() async {
    await start([a])
    converter.send?.yield(.progress(source: a, fraction: 0.4))
    await settle { model.progress != nil }
    model.back()
    await settle { model.page != .converting }
    #expect(!model.isFinishing && model.outputs.isEmpty)
    if case .formats = model.page {} else { Issue.record("should be back at the formats") }
  }

  @Test func stoppingKeepsWhatWasSaved() async {
    await start([a, b])
    converter.send?.yield(.finished(source: a, outputs: [a]))
    await settle { model.outputs == [a] }
    model.back()
    await settle { model.page == .done }
    #expect(model.page == .done && model.outputs == [a] && model.lastOutputs == [a])
    #expect(model.caption == "1 of 2 saved" && !model.isFinishing && model.hole == .close && model.wasStopped)
    #expect(model.slices.map(\.title) == ["Show in Finder", "Copy", "Convert Again", "New Files"])
    // Stopping the next one before it saves anything leaves these results, and what they say, as they were.
    model.press(2)
    await settle { !model.slices.isEmpty && model.page != .done }
    model.press(0)
    #expect(model.page == .converting && !model.wasStopped)
    model.back()
    await settle { model.page != .converting }
    model.back()
    #expect(model.page == .done && model.wasStopped && model.caption == "1 of 2 saved")
    // One that runs to its end is not a stopped one.
    model.press(2)
    await settle { !model.slices.isEmpty && model.page != .done }
    model.press(0)
    for file in [a, b] { converter.send?.yield(.finished(source: file, outputs: [file])) }
    converter.send?.finish()
    await settle { model.page == .done }
    #expect(!model.wasStopped && model.caption == "2 files saved to Downloads")
  }

  /// The file was saved, but the wheel had not heard of it yet when the stop came.
  @Test func aFileThatFinishesAsYouStopIsReported() async {
    await start([a, b])
    converter.send?.yield(.finished(source: a, outputs: [a]))
    model.back()
    await settle { model.page != .converting }
    #expect(model.page == .done && model.outputs == [a] && model.caption == "1 of 2 saved")
  }

  @Test func stoppingAfterTheLastFileIsNotAStop() async {
    await start([a, b])
    for file in [a, b] { converter.send?.yield(.finished(source: file, outputs: [file])) }
    model.back()
    await settle { model.page == .done }
    #expect(model.caption == "2 files saved to Downloads" && !model.wasStopped)
  }

  @Test func stoppingWithOneSavedAndOneFailed() async {
    await start([a, b, photo])
    converter.send?.yield(.finished(source: a, outputs: [a]))
    converter.send?.yield(.failed(source: b, message: "Broken file"))
    await settle { !model.failures.isEmpty }
    model.back()
    await settle { model.page == .done }
    #expect(model.caption == "1 of 3 saved, 1 failed" && model.slices.last?.title == "Errors")
  }

  @Test func combiningFilesCountsAsOneJob() async {
    await start([a, b], slice: 1)
    #expect(model.page == .order)
    model.press(0)
    converter.send?.yield(.progress(source: a, fraction: 0.8))
    await settle { model.progress != nil }
    #expect(model.progress == 0.8)
    model.back()
  }

  @Test func theSlicesStayWhileConverting() async {
    await start([a, b])
    #expect(model.page == .converting && model.slices.isEmpty)
    #expect(model.filling.map(\.title) == ["PDF", "Merge PDF"], "the wheel keeps the slices it had")
    model.back()
  }

  /// The painted green covers the whole donut without a gap and lets the glass show through.
  @Test(arguments: [true, false]) func greenGlassIsOneRing(isDark: Bool) throws {
    let image = GreenGlass.art(isDark: isDark).ring
    let bytes = try #require(image.dataProvider?.data as Data?)
    func alpha(_ point: CGPoint) -> Double {
      Double(bytes[(Int((210 + point.y) * 2) * image.width + Int((210 + point.x) * 2)) * 4 + 3]) / 255
    }
    for step in 0..<720 {
      let middle = alpha(WheelGeometry.point(angle: Double(step) * .pi / 360, radius: 105))
      #expect(middle > 0.6 && middle < 0.9)
    }
    #expect(alpha(.zero) == 0)
  }

  /// The gaps only ever get smaller, and end as the plain donut.
  @Test(arguments: 1...8) func slicesGrowTogetherIntoOneRing(count: Int) {
    let geometry = WheelGeometry(count: count)
    let points = (0..<count).flatMap { index in
      stride(from: 61.0, to: 150, by: 1).map { WheelGeometry.point(angle: geometry.start + Double(index) * geometry.width, radius: $0) }
    }
    var open = count == 1 ? 0 : points.count
    for step in 0...100 {
      // On macOS 26, SwiftUI's own `contains` is wrong level with the ring's centre.
      let path = geometry.joined(Double(step) / 100).cgPath
      let left = points.count { !path.contains($0) }
      #expect(left <= open, "step \(step)")
      #expect((0..<count).allSatisfy { path.contains(WheelGeometry.point(angle: geometry.mid($0), radius: 105)) })
      #expect(!path.contains(.zero))
      open = left
    }
    #expect(open == 0)
    #expect(geometry.joined(0) == geometry.pieces && geometry.joined(1) == WheelGeometry.ring)
  }

  /// Drawn in, then past full size once, and back, without a jump at either end.
  @Test func popsOutAndSettles() {
    let sizes = (0...600).map { Pop.squeezed + (1 - Pop.squeezed) * Pop.progress(Double($0) / 1000) }
    #expect(abs(sizes[0] - Pop.squeezed) < 1e-9 && sizes.last == 1)
    #expect(sizes.max()! > 1.04 && sizes.max()! < 1.08)
    #expect(zip(sizes, sizes.dropFirst()).allSatisfy { abs($0 - $1) < 0.004 })
    #expect(sizes[200...].allSatisfy { $0 > 0.98 })
  }

  @Test func sparksFallAndFadeInsideTheWindow() {
    for seed in 1...50 {
      for spark in Spark.burst(seed: seed) {
        #expect(spark.life < 0.8 && spark.opacity(at: spark.life) == 0)
        for step in 0..<80 where spark.opacity(at: Double(step) / 100) > 0 {
          let place = spark.position(at: Double(step) / 100)
          // The glow reaches as far again as the spark itself.
          #expect(max(abs(place.x), abs(place.y)) + spark.size <= WheelView.side / 2)
        }
      }
    }
  }

  @Test func theFinishIsAnnouncedOnce() {
    let view = GreenFillView(count: 6, isJoining: true)
    var closing: [Double] = [], closed = 0
    view.onClosing = { closing.append($0) }
    view.onClosed = { closed += 1 }
    view.progress = 1
    // However long it waits, nothing happens before the files are saved.
    for frame in 0..<240 { view.advance(to: Double(frame) / 120) }
    #expect(closing.isEmpty && closed == 0)
    view.finishing = true
    for frame in 240..<360 { view.advance(to: Double(frame) / 120) }
    #expect(closing == [WheelMotion.fillDuration] && closed == 1)
  }
}
