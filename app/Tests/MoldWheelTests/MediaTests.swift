import Foundation
import Testing
@testable import MoldWheel

private let tools = "/opt/homebrew/bin/"

/// Runs a tool and returns what it printed.
@discardableResult
private func run(_ tool: String, _ arguments: [String]) async throws -> String {
  try await Task.detached {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(filePath: tools + tool)
    process.arguments = arguments
    process.standardOutput = pipe
    process.standardInput = FileHandle.nullDevice
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    #expect(process.terminationStatus == 0, "\(tool) \(arguments.joined(separator: " "))")
    return String(decoding: data, as: UTF8.self)
  }.value
}

/// Every sound and video format, clicked through the wheel. FFmpeg makes the samples and checks the results.
/// Run again with MOLD_FFMPEG=/none to cover the engine's own sound and video code.
extension EndToEnd {
  nonisolated static let samples: [(String, [String])] = {
    let tone = ["-f", "lavfi", "-i", "sine=frequency=440:duration=2:sample_rate=44100"]
    let picture = ["-f", "lavfi", "-i", "testsrc=size=320x240:rate=30:duration=2"]
    return [
      ("mono 16.flac", tone + ["-sample_fmt", "s16"]),
      ("stereo 24.flac", tone + ["-ac", "2", "-ar", "96000", "-sample_fmt", "s32", "-bits_per_raw_sample", "24"]),
      ("surround.flac", tone + ["-ac", "6", "-ar", "48000"]),
      ("song.mp3", tone + ["-ac", "2"]),
      ("song.wav", tone),
      ("song.m4a", tone),
      ("clip.mp4", picture + tone + ["-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest"]),
      ("silent clip.mov", picture + ["-c:v", "libx264", "-pix_fmt", "yuv420p"]),
    ]
  }()

  func wait(_ seconds: Double = 60, _ done: () -> Bool) async {
    let end = Date.now + seconds
    while !done(), Date.now < end { try? await Task.sleep(for: .milliseconds(5)) }
  }

  /// Clicks the slice for `format`, going through its group and "More" as a person would.
  func pick(_ format: Format) throws {
    let name = format.group.prefix(1).uppercased() + format.group.dropFirst()
    if model.slices.contains(where: { $0.action == .group(format.group) }) { try click(name) }
    for _ in 0..<5 where !model.slices.contains(where: { $0.action == .format(format) }) { try click("More") }
    try click(format.title)
  }

  @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: tools + "ffmpeg")), arguments: samples)
  func soundAndVideoConvert(name: String, arguments: [String]) async throws {
    let source = folder.appending(path: name)
    try await run("ffmpeg", ["-v", "error"] + arguments + [source.path])
    let before = try Data(contentsOf: source)
    model.load([source])
    await wait { !model.formats.isEmpty }
    let targets = model.formats.filter { ["audio", "video"].contains($0.group) || $0.id == "gif" }
    #expect(!targets.isEmpty)
    var report: [String] = []
    for target in targets {
      model.load([source])
      await wait { if case .formats = model.page { true } else { false } }
      try pick(target)
      await wait { model.page == .done }
      if name.hasPrefix("silent"), target.group == "audio" {
        #expect(model.outputs.isEmpty && !model.failures.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "silent clip.\(target.id)").path))
        continue
      }
      guard let output = model.outputs.first else {
        Issue.record("\(name) to \(target.id): \(model.failures)")
        continue
      }
      let found = try await run("ffprobe", ["-v", "error", "-show_entries", "format=duration:stream=codec_name", "-of", "csv=p=0", output.path])
        .split(whereSeparator: \.isWhitespace)
      let seconds = found.compactMap { Double($0) }.last ?? 0
      #expect(abs(seconds - 2) < 0.25, "\(name) to \(target.id) lasts \(seconds) s")
      try await run("ffmpeg", ["-v", "error", "-i", output.path, "-f", "null", "-"])
      if target.group == "audio" {
        // The samples hold a steady tone, so a silent result means the sound was lost.
        let level = try await run("ffmpeg", ["-v", "error", "-i", output.path, "-af", "astats=metadata=1:reset=0,ametadata=print:key=lavfi.astats.Overall.RMS_level:file=-", "-f", "null", "-"])
        let decibels = level.split(separator: "\n").last?.split(separator: "=").last.flatMap { Double($0) } ?? -.infinity
        #expect(decibels > -40, "\(name) to \(target.id) is silent")
      }
      report.append("\(target.id)=\(found.joined(separator: ","))")
    }
    #expect(try Data(contentsOf: source) == before)
    print("MEDIA", name, report.joined(separator: " "))
  }
}
