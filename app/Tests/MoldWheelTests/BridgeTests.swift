import AppKit
import Testing
@testable import MoldBridge
@testable import MoldWheel

/// A few real conversions through the bridge, one per kind of file.
@Suite struct Bridge {
  /// The wheel shows the kind of the first format directly, so that has to be the file's own kind.
  @Test(arguments: [
    ("png", "image"), ("svg", "image"), ("gif", "image"), ("mp3", "audio"), ("flac", "audio"), ("mp4", "video"), ("avi", "video"),
    ("docx", "document"), ("pdf", "document"), ("md", "document"), ("json", "data"), ("csv", "data"), ("zip", "archive"),
    ("ttf", "font"), ("obj", "model"), ("srt", "subtitle"),
  ])
  func ownKindComesFirst(name: String, group: String) {
    let formats = EngineConverter().inspect([URL(filePath: "/tmp/sample.\(name)")])[0].formats
    #expect(formats.first?.group == group)
  }

  @Test(arguments: [
    ("table.csv", "name,age\nMaya,31\n", "json"),
    ("notes.md", "# Title\n\nHello **there**\n", "html"),
    ("notes.txt", "Hello there\n", "pdf"),
    ("notes.txt", "Hello there\n", "zip"),
  ])
  func converts(name: String, text: String, target: String) async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "mold-bridge-\(UUID())", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appending(path: name)
    try Data(text.utf8).write(to: source)

    let engine = EngineConverter()
    let format = try #require(engine.inspect([source])[0].formats.first { $0.id == target })
    var outputs: [URL] = []
    for await event in engine.convert([Pick(files: [source], format: format)], into: folder, quality: 0.85) {
      if case .finished(_, let urls) = event { outputs += urls }
      if case .failed(_, let message) = event { Issue.record("\(name) to \(target): \(message)") }
    }
    #expect(outputs.count == 1)
    for url in outputs { #expect(try Data(contentsOf: url).count > 0) }
    #expect(try Data(contentsOf: source) == Data(text.utf8))
  }

  func makeFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "mold-bridge-\(UUID())", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  @Test func tellsTheKindOfEachFile() throws {
    let folder = try makeFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let strange = folder.appending(path: "a.xyz")
    try Data([0, 1]).write(to: strange)
    let names = ["a.png", "a.docx", "a.csv", "a.mp3", "a.mp4", "a.zip", "a.ttf", "a.obj", "a.srt"]
    let infos = EngineConverter().inspect([folder, strange] + names.map { folder.appending(path: $0) })
    #expect(infos.map(\.kind) == ["folder", "", "image", "document", "data", "audio", "video", "archive", "font", "model", "subtitle"])
    #expect(infos.prefix(2).allSatisfy { !$0.formats.isEmpty && $0.formats.allSatisfy { $0.group == "archive" } })
  }

  @Test func convertsToTwoFormatsAtOnce() async throws {
    let folder = try makeFolder(), saved = folder.appending(path: "Saved", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: folder) }
    let sources = ["a.csv", "b.csv", "n.md"].map { folder.appending(path: $0) }
    for source in sources { try Data("x,y\n1,2\n".utf8).write(to: source) }
    let engine = EngineConverter(), infos = engine.inspect(sources)
    let json = try #require(infos[0].formats.first { $0.id == "json" }), html = try #require(infos[2].formats.first { $0.id == "html" })
    var outputs: [URL: [String]] = [:]
    for await event in engine.convert([Pick(files: Array(sources[..<2]), format: json), Pick(files: [sources[2]], format: html)], into: saved, quality: 0.85) {
      if case .finished(let source, let urls) = event { outputs[source] = urls.map(\.lastPathComponent) }
      if case .failed(let source, let message) = event { Issue.record("\(source.lastPathComponent): \(message)") }
    }
    #expect(outputs == [sources[0]: ["a.json"], sources[1]: ["b.json"], sources[2]: ["n.html"]])
    #expect(try Set(FileManager.default.contentsOfDirectory(atPath: saved.path)) == ["a.json", "b.json", "n.html"])
  }

  /// Files that finish just after a stop are cleared up, whichever pick they belong to.
  @Test func stoppingTwoFormatsLosesNoFile() async throws {
    let folder = try makeFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let sources = (0..<60).map { folder.appending(path: "\($0).csv") }
    for source in sources { try Data("x,y\n1,2\n".utf8).write(to: source) }
    let engine = EngineConverter(), formats = engine.inspect([sources[0]])[0].formats
    let picks = try ["json", "yaml"].enumerated().map { n, id in
      Pick(files: Array(sources[(n * 30)..<(n * 30 + 30)]), format: try #require(formats.first { $0.id == id }))
    }
    var partly = 0
    for round in 0..<20 {
      let saved = folder.appending(path: "Saved \(round)", directoryHint: .isDirectory)
      let work = Task {
        var names: Set<String> = []
        for await event in engine.convert(picks, into: saved, quality: 0.85) {
          if case .finished(_, let urls) = event { names.formUnion(urls.map(\.lastPathComponent)) }
        }
        return names
      }
      try await Task.sleep(for: .microseconds(round * 300))
      work.cancel()
      let told = await work.value
      if !told.isEmpty, told.count < sources.count { partly += 1 }
      func found() -> Set<String> { Set((try? FileManager.default.contentsOfDirectory(atPath: saved.path)) ?? []) }
      for _ in 0..<200 where found() != told { try await Task.sleep(for: .milliseconds(10)) }
      #expect(found() == told, "round \(round)")
    }
    print("stopped two formats part of the way:", partly, "of 20")
  }
}
