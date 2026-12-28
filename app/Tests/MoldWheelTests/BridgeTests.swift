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
    let formats = EngineConverter().formats(for: [URL(filePath: "/tmp/sample.\(name)")])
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
    #expect(engine.formats(for: [source]).contains { $0.id == target })
    var outputs: [URL] = []
    for await event in engine.convert([source], to: target, into: folder, quality: 0.85, combine: false) {
      if case .finished(_, let urls) = event { outputs += urls }
      if case .failed(_, let message) = event { Issue.record("\(name) to \(target): \(message)") }
    }
    #expect(outputs.count == 1)
    for url in outputs { #expect(try Data(contentsOf: url).count > 0) }
    #expect(try Data(contentsOf: source) == Data(text.utf8))
  }
}
