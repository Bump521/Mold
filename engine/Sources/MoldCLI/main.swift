import Foundation
import MoldEngine

let usage = """
  mold-cli targets <files...>
  mold-cli convert <files...> --to <format> --out <folder> [--quality 0-1] [--combine]
    --combine  with --to pdf: all files in one PDF, in the order given

  """

func quit(_ message: String) -> Never {
  FileHandle.standardError.write(Data((message + "\n" + usage).utf8))
  exit(2)
}
func emit(_ object: [String: Any]) {
  let data = try! JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes, .sortedKeys])
  FileHandle.standardOutput.write(data + Data([10]))
}

var arguments = Array(CommandLine.arguments.dropFirst())
guard !arguments.isEmpty else { quit("Mold converts files.") }
let command = arguments.removeFirst()
var files: [URL] = [], target: String?, out: URL?, options = Options(), literal = false
while !arguments.isEmpty {
  let a = arguments.removeFirst()
  func next() -> String { if arguments.isEmpty { quit("\(a) needs a value.") }; return arguments.removeFirst() }
  switch literal ? "" : a {
  case "--to": target = next()
  case "--out": out = URL(fileURLWithPath: next())
  case "--quality":
    guard let q = Double(next()), (0...1).contains(q) else { quit("--quality must be between 0 and 1.") }
    options.quality = q
  case "--combine": options.combine = true
  case "--": literal = true
  case let flag where flag.hasPrefix("--"): quit("Unknown option \(flag).")
  default: files.append(URL(fileURLWithPath: a))
  }
}
guard !files.isEmpty else { quit("No files given.") }

switch command {
case "targets":
  emit(["targets": Mold.targets(for: files).map { ["id": $0.id, "title": $0.title, "group": $0.group.rawValue] }])
case "convert":
  guard let target, let out else { quit("convert needs --to and --out.") }
  let work = Task {
    var failures = 0
    for await event in Mold.convert(files, to: target, into: out, options: options) {
      switch event {
      case .started(let s): emit(["event": "started", "source": s.path])
      case .progress(let s, let f): emit(["event": "progress", "source": s.path, "fraction": (f * 1000).rounded() / 1000])
      case .finished(let s, let o): emit(["event": "finished", "source": s.path, "outputs": o.map(\.path)])
      case .failed(let s, let m): emit(["event": "failed", "source": s.path, "message": m])
      case .done(let ok, let bad): failures = bad; emit(["event": "done", "succeeded": ok, "failed": bad])
      }
    }
    if Task.isCancelled {
      // Give running conversions a moment to remove their temporary files.
      try? await Task.detached { try await Task.sleep(for: .milliseconds(500)) }.value
      exit(1)
    }
    exit(failures == 0 ? 0 : 1)
  }
  var signals: [DispatchSourceSignal] = []
  for s in [SIGINT, SIGTERM] {
    signal(s, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: s, queue: .global())
    source.setEventHandler { work.cancel() }
    source.resume()
    signals.append(source)
  }
  dispatchMain()
default: quit("Unknown command \(command).")
}
