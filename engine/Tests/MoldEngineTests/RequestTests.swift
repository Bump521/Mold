import Foundation
import PDFKit
import Testing
@testable import MoldEngine

/// Files described one by one, and one conversion made of several requests.
struct RequestTests {
  let folder: URL
  var out: URL { folder.appendingPathComponent("out") }

  init() throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("mold-tests-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  func file(_ name: String, _ text: String = "hello\n") throws -> URL {
    let url = folder.appendingPathComponent(name)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
    return url
  }
  func picture(_ name: String, side: Int = 20) throws -> URL {
    let url = folder.appendingPathComponent(name), canvas = try Images.canvas(side, side)
    try Images.write([Images.Frame(image: canvas.makeImage()!, properties: [:], delay: 0)], as: url.pathExtension, to: url, quality: 1)
    return url
  }

  struct Result {
    var events: [Event] = []
    var outputs: [URL: [URL]] = [:]
    var errors: [URL: String] = [:]
    var fractions: [Double] = []
    var done: [[Int]] = []
    /// The most pieces that were under way at the same time.
    var busiest = 0
    var names: Set<String> { Set(outputs.values.joined().map(\.lastPathComponent)) }
  }
  func convert(_ requests: [Request], stopAfter limit: Int = .max) async -> Result {
    // A task of its own, so that a test can stop it.
    await Task {
      var result = Result(), running = 0
      for await event in Mold.convert(requests, into: out) {
        result.events.append(event)
        switch event {
        case .started: running += 1
        case .progress(_, let fraction): result.fractions.append(fraction)
        case .finished(let source, let outputs): running -= 1; result.outputs[source, default: []] += outputs
        case .failed(let source, let message): running -= 1; result.errors[source] = message
        case .done(let succeeded, let failed): result.done.append([succeeded, failed])
        }
        result.busiest = max(result.busiest, running)
        if result.outputs.count >= limit { withUnsafeCurrentTask { $0?.cancel() } }
      }
      return result
    }.value
  }
  func saved() -> Set<String> { Set((try? FileManager.default.contentsOfDirectory(atPath: out.path)) ?? []) }

  @Test func describesEachFile() throws {
    let empty = folder.appendingPathComponent("Trip.photos")
    try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
    let files = [try file("a.csv", "x\n1\n"), empty, try picture("b.png"), try file("c.xyz", "\0\u{1}"), try file("d.zip")]
    let infos = Mold.inspect(files)
    #expect(infos.map(\.group) == [.data, nil, .image, nil, .archive])
    #expect(infos.map(\.isFolder) == [false, true, false, false, false])
    #expect(infos.map { $0.targets.first?.group } == [.data, .archive, .image, .archive, .archive])
    #expect(!infos[0].targets.contains { $0.id == "csv" } && !infos[2].targets.contains { $0.id == "png" })
    #expect(Mold.inspect([]).isEmpty)
  }

  @Test func answersStayInOrder() throws {
    let files = try (0..<300).map { try file("\($0).\(["csv", "md", "zip"][$0 % 3])", "a\n") }
    #expect(Mold.inspect(files).map(\.group) == (0..<300).map { [Group.data, .document, .archive][$0 % 3] })
  }

  @Test func eachRequestHasItsOwnFormat() async throws {
    let table = try file("t.csv", "a,b\n1,2\n"), note = try file("n.md", "# Hi\n"), photo = try picture("p.png")
    let r = await convert([
      Request(files: [table], target: "json"), Request(files: [note], target: "html"), Request(files: [photo], target: "jpg"),
    ])
    #expect(r.outputs.mapValues { $0.map(\.lastPathComponent) } == [table: ["t.json"], note: ["n.html"], photo: ["p.jpg"]])
    #expect(r.errors.isEmpty && saved() == r.names)
    #expect(r.done == [[3, 0]])
    if case .done = r.events.last {} else { Issue.record("done isn't last") }
  }

  @Test func nothingToDoIsStillDone() async {
    #expect(await convert([]).done == [[0, 0]])
    #expect(await convert([Request(files: [], target: "zip")]).done == [[0, 0]])
  }

  /// The wheel finds the file again by the address it gave.
  @Test func eventsCarryTheAddressAsGiven() async throws {
    _ = try file("n.md")
    let given = URL(fileURLWithPath: folder.path + "/none/../n.md")
    #expect(given != given.standardizedFileURL)
    #expect(await convert([Request(files: [given], target: "html")]).outputs.keys.map(\.absoluteString) == [given.absoluteString])
  }

  @Test func eachRequestMakesItsOwnArchive() async throws {
    let files = try ["a.txt", "b.txt", "c.txt", "d.txt"].map { try file($0) }, old = await convert([Request(files: [files[0]], target: "tar")])
    let tar = try #require(old.outputs[files[0]]?.first)
    let r = await convert([Request(files: [tar, files[0], files[1]], target: "zip"), Request(files: [files[2], files[3]], target: "zip")])
    // The first loose file stands for an archive, not the first file.
    #expect(Set(r.outputs.keys) == [tar, files[0], files[2]])
    #expect(r.names == ["a.zip", "Archive.zip", "Archive 2.zip"] && r.done == [[3, 0]])
    for (lead, inside) in [(files[0], ["a.txt", "b.txt"]), (files[2], ["c.txt", "d.txt"])] {
      let archive = try #require(r.outputs[lead]?.first)
      let opened = await convert([Request(files: [archive], target: "folder")])
      let found = try FileManager.default.contentsOfDirectory(atPath: #require(opened.outputs[archive]?.first).path)
      #expect(found.sorted() == inside)
    }
  }

  @Test func onePDFBesideSingleFiles() async throws {
    let pages = try (0..<4).map { try picture("page \($0).png") }, single = try picture("single.png"), other = try picture("other.png")
    let r = await convert([
      Request(files: pages, target: "pdf", combine: true), Request(files: [single], target: "pdf"), Request(files: [other], target: "jpg"),
    ])
    #expect(r.names == ["page 0 combined.pdf", "single.pdf", "other.jpg"] && r.done == [[3, 0]])
    #expect(try PDFDocument(url: #require(r.outputs[pages[0]]?.first))?.pageCount == 4)
  }

  /// Each picture is a PDF of its own on the way, which must not count as the whole.
  @Test func onePDFFillsUpFileByFile() async throws {
    let pages = try (0..<4).map { try picture("page \($0).png") }
    #expect(await convert([Request(files: pages, target: "pdf", combine: true)]).fractions == [0.25, 0.5, 0.75, 1])
  }

  @Test func sameNamesNeverOverwriteEachOther() async throws {
    let files = try (0..<40).map { try file("\($0)/n.md", "number \($0)\n") }
    let r = await convert(files.map { Request(files: [$0], target: "html") })
    #expect(r.names.count == 40 && saved() == r.names && r.done == [[40, 0]])
    for (n, file) in files.enumerated() {
      #expect(try String(contentsOf: #require(r.outputs[file]?.first), encoding: .utf8).contains("number \(n)<"))
    }
  }

  @Test func onlyOneFileGetsAFreeName() throws {
    let files = try (0..<200).map { try file("s\($0)", "\($0)") }, to = folder.appendingPathComponent("taken")
    let won = files.concurrentMap { (try? Job.moveUnlessTaken($0, to)) == true }
    #expect(won.filter { $0 }.count == 1)
    #expect(try String(contentsOf: to, encoding: .utf8) == won.firstIndex(of: true).map(String.init))
  }

  @Test func stoppingKeepsWhatIsFinished() async throws {
    // Large enough that they can't all be done before the test gets to stop them, however busy the Mac is.
    let one = try picture("one.png", side: 1500), files = (0..<200).map { folder.appendingPathComponent("\($0).png") }
    for file in files { try FileManager.default.copyItem(at: one, to: file) }
    let r = await convert([
      Request(files: Array(files[..<80]), target: "jpg"), Request(files: Array(files[80..<160]), target: "tiff"),
      Request(files: Array(files[160...]), target: "zip"),
    ], stopAfter: 5)
    #expect(r.outputs.count >= 5 && r.outputs.count < 161)
    #expect(r.errors.isEmpty && r.done.isEmpty)
    // The conversions that were cut off need a moment to clear up.
    for _ in 0..<200 where saved() != r.names { try await Task.sleep(for: .milliseconds(10)) }
    #expect(saved() == r.names)
  }

  /// Sizes, formats and one PDF side by side. The file to blame is named as it was given.
  @Test func sizesAndOnePDFBesideFormats() async throws {
    let a = try picture("a.png"), b = try picture("b.png"), note = try file("n.md", "# Hi\n"), sound = try file("deep/s.xyz", "\0")
    let odd = folder.appendingPathComponent("deep/../b.png"), bad = folder.appendingPathComponent("deep/../deep/s.xyz")
    let infos = Mold.inspect([a, note, sound])
    #expect(infos.map(\.canCombine) == [true, true, false] && infos.map { $0.measure?.width } == [20, nil, nil])
    let r = await convert([
      Request(files: [a, odd], size: .percent(50)), Request(files: [note, odd], target: "pdf", combine: true),
      Request(files: [note, bad], target: "pdf", combine: true), Request(files: [note], target: "html"),
    ])
    #expect(r.names == ["a 50%.png", "b 50%.png", "n combined.pdf", "n.html"] && r.done == [[4, 1]])
    #expect(r.outputs[odd]?.count == 1 && Array(r.errors.keys) == [bad], "\(sound.lastPathComponent) stopped its PDF")
  }

  @Test func oneBadFileStopsNothing() async throws {
    let good = try file("good.json", "[1]"), bad = try file("bad.json", "[1"), note = try file("n.md", "# Hi\n")
    let loose = try file("a.txt"), gone = folder.appendingPathComponent("gone.txt")
    let r = await convert([
      Request(files: [bad, good], target: "yaml"), Request(files: [note], target: "html"), Request(files: [loose, gone], target: "zip"),
    ])
    #expect(r.names == ["good.yaml", "n.html"] && saved() == r.names && r.done == [[2, 2]])
    #expect(r.errors[bad]?.hasPrefix("bad.json couldn't be read.") == true)
    // One missing file means no archive. The message names it, though the first file stands for the archive.
    #expect(r.errors[loose] == "gone.txt can't be found. It may have been moved or deleted.")
  }

  /// Many formats don't mean more conversions at the same time.
  @Test func allRequestsShareOneQueue() async throws {
    let clips = try (0..<8).map { try file("\($0).mp4") }, cores = max(2, ProcessInfo.processInfo.activeProcessorCount)
    let notes = try (0..<60).map { try file("\($0).md") }
    let light = await convert(notes.map { Request(files: [$0], target: "html") })
    #expect(light.done == [[60, 0]] && light.busiest <= cores)
    let heavy = await convert((clips + notes.prefix(8)).map { Request(files: [$0], target: "zip") })
    #expect(heavy.done == [[16, 0]] && heavy.busiest <= 2)
  }
}
