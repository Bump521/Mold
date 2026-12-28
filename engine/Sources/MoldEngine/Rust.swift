import Foundation

/// The bundled Rust helper, for formats macOS has no support for.
/// Without it those formats simply aren't offered.
enum Rust {
  static let path: String? = {
    var places: [String] = []
    if let override = ProcessInfo.processInfo.environment["MOLD_RUST"] { places = [override] } else {
      places = [Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/mold-rust").path]
      // During development, look for Cargo's output in the folders above this program.
      var folder = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent()
      while let f = folder, f.path != "/" {
        places += ["rust/target/release/mold-rust", "engine/rust/target/release/mold-rust"].map { f.appendingPathComponent($0).path }
        folder = f.deletingLastPathComponent()
      }
    }
    return places.first(where: FileManager.default.isExecutableFile(atPath:))
  }()
  static var available: Bool { path != nil }

  static func run(_ operation: String, _ input: URL, _ output: URL, _ extra: [String] = [], name: String, _ job: Job) throws {
    guard let path else { throw Failure("This copy of Mold is incomplete. Download Mold again to convert this file.") }
    do { try job.run(path, [operation, input.path, output.path] + extra) } catch let error as Job.ToolError {
      throw Failure(message(for: error.text, operation, name))
    }
  }

  /// The helper's own errors are technical, so only the ones a person can use are passed on.
  private static func message(for text: String, _ operation: String, _ name: String) -> String {
    if text.contains("No space left") { return Failure.noSpace.message }
    if text.contains("no sound") { return "\(name) has no audio in it." }
    if text.contains("too long for a WAV") { return "\(name) is too long for a WAV file. Try another format." }
    if text.contains("no 3D shapes") { return "\(name) has no 3D shapes Mold can read." }
    if operation == "yaml", let line = text.firstMatch(of: #/line ([0-9]+)/#) { return "\(name) couldn't be read. Check line \(line.1)." }
    return "\(name) couldn't be converted. It may be damaged."
  }

  /// Runs an operation that produces JSON.
  static func json(_ operation: String, _ s: Source, _ job: Job) throws -> Value {
    let out = job.temp("json")
    try run(operation, s.url, out, name: s.name, job)
    return try JSON.parse(String(decoding: Data(contentsOf: out), as: UTF8.self))
  }
}
