import Foundation
import ModelIO

enum Fonts {
  static func convert(_ s: Source, to target: String, job: Job) throws -> [Output] {
    let name = s.url.lastPathComponent
    if s.format == "woff2" {
      let raw = job.temp()
      try Rust.run("unwoff2", s.url, raw, name: name, job)
      let otf = try FileHandle(forReadingFrom: raw).read(upToCount: 4) == Data("OTTO".utf8), ext = otf ? "otf" : "ttf"
      let font = job.temp(ext)
      try FileManager.default.moveItem(at: raw, to: font)
      if target == "ttf" { return [Output(file: font, stem: s.stem, ext: ext)] }
      return try convert(Source(font), to: target, job: job).map { Output(file: $0.file, stem: s.stem, ext: $0.ext) }
    }
    if target == "woff2" {
      let font = s.format == "woff" ? try convert(s, to: "ttf", job: job)[0].file : s.url, out = job.temp("woff2")
      try Rust.run("woff2", font, out, name: name, job)
      return [Output(file: out, stem: s.stem, ext: "woff2")]
    }
    let input = [UInt8](try Data(contentsOf: s.url))
    let damaged = Failure("\(s.url.lastPathComponent) is a damaged or unsupported font.")
    func u16(_ at: Int) throws -> Int { guard at + 2 <= input.count else { throw damaged }; return Int(input[at]) << 8 | Int(input[at + 1]) }
    func u32(_ at: Int) throws -> Int { try u16(at) << 16 | u16(at + 2) }
    func slice(_ at: Int, _ n: Int) throws -> Data { guard at >= 0, n >= 0, at + n <= input.count else { throw damaged }; return Data(input[at..<(at + n)]) }

    struct Table { var tag: Data, checksum: Int, data: Data }
    var tables: [Table] = []
    let flavor: Int
    if s.format == "woff" {
      guard try u32(0) == 0x774F_4646 else { throw damaged }
      flavor = try u32(4)
      for i in 0..<(try u16(12)) {
        let e = 44 + i * 20
        let packed = try slice(u32(e + 4), u32(e + 8)), size = try u32(e + 12)
        guard size <= 64 << 20 else { throw damaged }
        var data = packed
        if packed.count < size {
          guard packed.count > 6, let raw = Deflate.unpack(packed.dropFirst(2).dropLast(4), size: size) else { throw damaged }
          data = raw
        }
        tables.append(Table(tag: try slice(e, 4), checksum: try u32(e + 16), data: data))
      }
    } else {
      flavor = try u32(0)
      if flavor == 0x7474_6366 { throw Failure("Font collections (TTC) aren't supported.") }
      for i in 0..<(try u16(4)) {
        let e = 12 + i * 16
        tables.append(Table(tag: try slice(e, 4), checksum: try u32(e + 4), data: try slice(u32(e + 8), u32(e + 12))))
      }
    }
    guard !tables.isEmpty else { throw damaged }
    func padded(_ n: Int) -> Int { (n + 3) & ~3 }
    func be16(_ d: inout Data, _ v: Int) { d.append(UInt8(v >> 8 & 255)); d.append(UInt8(v & 255)) }

    let n = tables.count
    let plainSize = 12 + 16 * n + tables.reduce(0) { $0 + padded($1.data.count) }
    var head = Data(), body = Data()
    var ext = "woff"
    if target == "woff" {
      var entries = Data()
      let start = 44 + 20 * n
      for t in tables {
        var stored = t.data
        if let packed = Deflate.pack(t.data), packed.count + 6 < t.data.count {
          stored = Data([0x78, 0x9C]) + packed
          stored.appendBE32(Checksum.adler32(t.data))
        }
        entries.append(t.tag)
        for v in [start + body.count, stored.count, t.data.count, t.checksum] { entries.appendBE32(UInt32(v)) }
        body.append(stored)
        body.append(Data(count: padded(stored.count) - stored.count))
      }
      for v in [0x774F_4646, flavor, start + body.count] { head.appendBE32(UInt32(v)) }
      be16(&head, n); be16(&head, 0)
      head.appendBE32(UInt32(plainSize)); be16(&head, 1); be16(&head, 0)
      head.append(Data(count: 20))
      head.append(entries)
    } else {
      ext = flavor == 0x4F54_544F ? "otf" : "ttf"
      head.appendBE32(UInt32(flavor))
      let power = Int(log2(Double(n))), range = (1 << power) * 16
      for v in [n, range, power, n * 16 - range] { be16(&head, v) }
      for t in tables {
        head.append(t.tag)
        for v in [t.checksum, 12 + 16 * n + body.count, t.data.count] { head.appendBE32(UInt32(v)) }
        body.append(t.data)
        body.append(Data(count: padded(t.data.count) - t.data.count))
      }
    }
    let out = job.temp(ext)
    try (head + body).write(to: out)
    return [Output(file: out, stem: s.stem, ext: ext)]
  }
}

enum Models {
  static func convert(_ s: Source, to target: String, job: Job) throws -> [Output] {
    var url = s.url
    if s.format == "glb" || s.format == "gltf" {
      url = job.temp("obj")
      try Rust.run("obj", s.url, url, name: s.url.lastPathComponent, job)
      if target == "obj" { return [Output(file: url, stem: s.stem, ext: "obj")] }
    }
    let asset = MDLAsset(url: url)
    guard asset.count > 0, asset.childObjects(of: MDLMesh.self).count > 0 else {
      throw Failure("\(s.url.lastPathComponent) has no 3D shapes Mold can read.")
    }
    let out = job.temp(target)
    do { try asset.export(to: out) } catch { throw Failure("macOS couldn't write this model as \(target.uppercased()).") }
    return [Output(file: out, stem: s.stem, ext: target)]
  }
}

enum Subtitles {
  struct Cue { var start: Int, end: Int, text: String }

  static func convert(_ s: Source, to target: String, job: Job) throws -> [Output] {
    let text = try TextFile.read(s.url)
    let cues = s.format == "ass" ? ass(text) : timed(text, sbv: s.format == "sbv")
    guard !cues.isEmpty else { throw Failure("\(s.url.lastPathComponent) has no subtitles in it.") }
    let result: String
    switch target {
    case "srt": result = cues.enumerated().map { "\($0 + 1)\n\(stamp($1.start, ",")) --> \(stamp($1.end, ","))\n\($1.text)\n" }.joined(separator: "\n")
    case "vtt": result = "WEBVTT\n\n" + cues.map { "\(stamp($0.start, ".")) --> \(stamp($0.end, "."))\n\($0.text)\n" }.joined(separator: "\n")
    default: result = cues.map { $0.text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression) }.joined(separator: "\n") + "\n"
    }
    let out = job.temp(target)
    try result.write(to: out, atomically: true, encoding: .utf8)
    return [Output(file: out, stem: s.stem, ext: target)]
  }

  private static func timed(_ text: String, sbv: Bool) -> [Cue] {
    let lines = text.components(separatedBy: "\n")
    var cues: [Cue] = [], i = 0
    while i < lines.count {
      let parts = lines[i].components(separatedBy: sbv ? "," : "-->")
      i += 1
      guard parts.count == 2, let start = time(parts[0]),
        let end = time(parts[1].split(separator: " ").first.map(String.init) ?? "") else { continue }
      var body: [String] = []
      while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).isEmpty { body.append(lines[i]); i += 1 }
      cues.append(Cue(start: start, end: end, text: body.joined(separator: "\n")))
    }
    return cues
  }

  private static func ass(_ text: String) -> [Cue] {
    text.components(separatedBy: "\n").compactMap { line in
      guard line.hasPrefix("Dialogue:") else { return nil }
      let f = line.dropFirst(9).split(separator: ",", maxSplits: 9, omittingEmptySubsequences: false).map(String.init)
      guard f.count == 10, let start = time(f[1]), let end = time(f[2]) else { return nil }
      let body = f[9].replacingOccurrences(of: "\\{[^}]*\\}", with: "", options: .regularExpression)
        .replacingOccurrences(of: "\\N", with: "\n").replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\h", with: " ")
      return Cue(start: start, end: end, text: body)
    }.sorted { $0.start < $1.start }
  }

  private static func time(_ s: String) -> Int? {
    let parts = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(separator: ":").map { Double($0) }
    guard (2...3).contains(parts.count), !parts.contains(nil) else { return nil }
    return Int((parts.reduce(0) { $0 * 60 + $1! } * 1000).rounded())
  }

  private static func stamp(_ ms: Int, _ point: String) -> String {
    String(format: "%02d:%02d:%02d%@%03d", ms / 3_600_000, ms / 60000 % 60, ms / 1000 % 60, point, ms % 1000)
  }
}

enum TextFile {
  /// Reads text in whatever encoding it uses, with plain "\n" line ends.
  static func read(_ url: URL) throws -> String {
    let data = try Data(contentsOf: url)
    var text = String(data: data, encoding: .utf8)
    if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { text = String(data: data, encoding: .utf16) }
    if text == nil {
      var found: NSString?
      NSString.stringEncoding(for: data, encodingOptions: nil, convertedString: &found, usedLossyConversion: nil)
      text = found as String?
    }
    guard var text else { throw Failure("\(url.lastPathComponent) isn't readable text.") }
    if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
    return text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
  }
}
