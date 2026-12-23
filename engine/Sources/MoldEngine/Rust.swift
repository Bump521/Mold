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
    guard let path else { throw Failure("This copy of Mold is missing its helper for this format.") }
    do { try job.run(path, [operation, input.path, output.path] + extra) } catch let error as Job.ToolError {
      let why = error.text.split(separator: "\n").last.map(String.init) ?? "unknown error"
      throw Failure("\(name) couldn't be converted (\(why)).")
    }
  }

  /// Runs an operation that produces JSON.
  static func json(_ operation: String, _ s: Source, _ job: Job) throws -> Value {
    let out = job.temp("json")
    try run(operation, s.url, out, name: s.url.lastPathComponent, job)
    return try JSON.parse(String(decoding: Data(contentsOf: out), as: UTF8.self))
  }
}
