import Foundation

enum Archives {
  private static let tar = "/usr/bin/bsdtar"

  static func convert(_ inputs: [Source], to target: String, job: Job) throws -> [Output] {
    let first = inputs[0]
    if first.format == "tar.zst" {
      let result = try convert([Source(unpackZstd(first, job, "tar"), madeFrom: first)], to: target, job: job)
      return result.map { Output(file: $0.file, stem: first.stem, ext: $0.ext) }
    }
    if target == "tar.zst" {
      let tar = try convert(inputs, to: "tar", job: job)[0], out = job.temp("zst")
      try Rust.run("zst", tar.file, out, name: first.name, job)
      return [Output(file: out, stem: tar.stem, ext: "tar.zst")]
    }
    if target == "folder" {
      let folder = try extract(first, job: job)
      return [Output(file: folder, stem: first.stem, ext: "")]
    }
    let out = job.temp("pack")
    var arguments = ["-c", "-f", out.path, "--no-mac-metadata"]
    switch target {
    case "zip", "cbz": arguments += ["--format", "zip"]
    case "7z": arguments += ["--format", "7zip"]
    case "iso": arguments += ["--format", "iso9660"]
    case "cpio": arguments += ["--format", "cpio"]
    case "tar.gz": arguments += ["--format", "pax", "-z"]
    case "tar.bz2": arguments += ["--format", "pax", "-j"]
    case "tar.xz": arguments += ["--format", "pax", "-J"]
    default: arguments += ["--format", "pax"]
    }
    if first.isArchive {
      arguments += ["@" + first.url.path]
    } else {
      var urls = inputs.map(\.url)
      if Set(urls.map { $0.lastPathComponent.lowercased() }).count < urls.count {
        // Same name from different folders: give each copy its own name.
        let folder = try job.tempFolder()
        var taken = Set<String>()
        urls = try inputs.map { s in
          let ext = s.isFolder ? "" : s.url.pathExtension
          let base = s.isFolder ? s.url.lastPathComponent : s.url.deletingPathExtension().lastPathComponent
          var name = s.url.lastPathComponent, n = 2
          while !taken.insert(name.lowercased()).inserted { name = "\(base) \(n)" + (ext.isEmpty ? "" : "." + ext); n += 1 }
          let copy = folder.appendingPathComponent(name)
          try FileManager.default.copyItem(at: s.url, to: copy)
          return copy
        }
      }
      for url in urls {
        let name = url.lastPathComponent
        // bsdtar gives names starting with @ or - a special meaning.
        arguments += ["-C", url.deletingLastPathComponent().path, name.hasPrefix("@") || name.hasPrefix("-") ? "./" + name : name]
      }
    }
    try run(arguments, first, job)
    let stem = inputs.count == 1 ? first.stem : "Archive"
    return [Output(file: out, stem: stem, ext: target)]
  }

  private static func unpackZstd(_ s: Source, _ job: Job, _ ext: String) throws -> URL {
    let out = job.temp(ext)
    try Rust.run("unzst", s.url, out, name: s.name, job)
    return out
  }

  static func extract(_ s: Source, job: Job) throws -> URL {
    let folder = try job.tempFolder()
    if s.format == "zst" {
      try FileManager.default.moveItem(at: unpackZstd(s, job, ""), to: folder.appendingPathComponent(s.stem))
    } else if s.format == "gz" || s.format == "bz2" {
      let data = try job.run(s.format == "gz" ? "/usr/bin/gzip" : "/usr/bin/bzip2", ["-dc", s.url.path])
      try data.write(to: folder.appendingPathComponent(s.stem))
    } else {
      try run(["-x", "-f", s.url.path, "-C", folder.path, "--no-same-owner", "--passphrase", "-"], s, job)  // a dummy password makes locked archives fail instead of asking
    }
    keepQuarantine(from: s.url, on: folder)
    return folder
  }

  private static func run(_ arguments: [String], _ s: Source, _ job: Job) throws {
    do { try job.run(tar, arguments) } catch let error as Job.ToolError {
      let text = error.text.lowercased()
      if text.contains("passphrase") || text.contains("encrypt") { throw Failure("\(s.name) is locked with a password. Extract it first, then convert the files inside.") }
      if text.contains("no space") { throw Failure.noSpace }
      throw Failure(s.isArchive ? "\(s.name) is damaged or isn't an archive Mold can read." : "The archive couldn't be created. Check that all the files can be opened.")
    }
  }

  /// Files from a downloaded archive stay marked as downloaded, so macOS still
  /// checks any app inside before it first runs.
  private static func keepQuarantine(from archive: URL, on folder: URL) {
    let key = "com.apple.quarantine"
    var value = [UInt8](repeating: 0, count: 512)
    let n = getxattr(archive.path, key, &value, value.count, 0, 0)
    guard n > 0 else { return }
    _ = setxattr(folder.path, key, value, n, 0, XATTR_NOFOLLOW)
    for case let file as URL in FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) ?? .init() {
      _ = setxattr(file.path, key, value, n, 0, XATTR_NOFOLLOW)
    }
  }

  static func comicToPDF(_ s: Source, box: CGSize? = nil, job: Job) throws -> [Output] {
    let folder = try extract(s, job: job)
    let files = (FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
      .filter { !$0.lastPathComponent.hasPrefix(".") && !$0.path.contains("/__MACOSX/") }
      .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    let pages = files.map(Source.init).filter { $0.group == .image }
    guard !pages.isEmpty else { throw Failure("\(s.name) has no images in it.") }
    let out = job.temp("pdf")
    try Images.writePDF(pages, to: out, box: box, job: job)
    return [Output(file: out, stem: s.stem, ext: "pdf")]
  }
}
