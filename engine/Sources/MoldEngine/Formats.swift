import Foundation
import ImageIO

enum Formats {
  static let all: [String: Target] = Dictionary(uniqueKeysWithValues: table.map { ($0.0, Target(id: $0.0, title: $0.1, group: $0.2)) })
  static func target(_ id: String) -> Target? { all[id] }

  private static let table: [(String, String, Group)] = [
    ("jpg", "JPEG", .image), ("png", "PNG", .image), ("heic", "HEIC", .image), ("webp", "WebP", .image),
    ("avif", "AVIF", .image), ("tiff", "TIFF", .image), ("gif", "GIF", .image), ("bmp", "BMP", .image),
    ("jp2", "JPEG 2000", .image), ("ico", "ICO", .image), ("icns", "ICNS", .image), ("psd", "PSD", .image),
    ("tga", "TGA", .image), ("exr", "OpenEXR", .image), ("jxl", "JPEG XL", .image),
    ("pdf", "PDF", .document), ("docx", "Word", .document), ("doc", "Word 97", .document),
    ("odt", "OpenDocument", .document), ("rtf", "RTF", .document), ("html", "HTML", .document),
    ("md", "Markdown", .document), ("epub", "EPUB", .document), ("txt", "Text", .document),
    ("json", "JSON", .data), ("csv", "CSV", .data), ("tsv", "TSV", .data), ("xlsx", "Excel", .data),
    ("yaml", "YAML", .data), ("toml", "TOML", .data), ("xml", "XML", .data), ("plist", "Property list", .data),
    ("ndjson", "JSON Lines", .data), ("msgpack", "MessagePack", .data), ("cbor", "CBOR", .data),
    ("mp3", "MP3", .audio), ("m4a", "M4A (AAC)", .audio), ("alac", "Apple Lossless", .audio), ("wav", "WAV", .audio),
    ("flac", "FLAC", .audio), ("aiff", "AIFF", .audio), ("ogg", "OGG", .audio), ("opus", "Opus", .audio),
    ("caf", "CAF", .audio), ("wma", "WMA", .audio), ("ac3", "AC-3", .audio),
    ("mp4", "MP4", .video), ("mp4-hevc", "MP4 (HEVC)", .video), ("mov", "MOV", .video), ("mkv", "MKV", .video),
    ("webm", "WebM", .video), ("avi", "AVI", .video), ("m4v", "M4V", .video), ("prores", "ProRes", .video),
    ("wmv", "WMV", .video), ("mpg", "MPEG-2", .video), ("flv", "FLV", .video), ("ts", "MPEG-TS", .video),
    ("folder", "Extract", .archive), ("zip", "ZIP", .archive), ("7z", "7-Zip", .archive), ("tar", "TAR", .archive),
    ("tar.gz", "TAR.GZ", .archive), ("tar.bz2", "TAR.BZ2", .archive), ("tar.xz", "TAR.XZ", .archive), ("tar.zst", "TAR.ZST", .archive),
    ("cbz", "Comic (CBZ)", .archive), ("iso", "ISO", .archive), ("cpio", "CPIO", .archive),
    ("ttf", "TrueType / OpenType", .font), ("woff", "WOFF", .font), ("woff2", "WOFF2", .font),
    ("usdc", "USD", .model), ("usda", "USD (text)", .model), ("obj", "OBJ", .model), ("stl", "STL", .model),
    ("ply", "PLY", .model), ("abc", "Alembic", .model),
    ("srt", "SRT", .subtitle), ("vtt", "WebVTT", .subtitle),
  ]

  static let archiveOutputs: Set<String> = ["folder", "zip", "7z", "tar", "tar.gz", "tar.bz2", "tar.xz", "tar.zst", "cbz", "iso", "cpio"]
  /// Extension on disk when it differs from the id.
  static func ext(_ id: String) -> String {
    ["mp4-hevc": "mp4", "prores": "mov", "alac": "m4a", "folder": ""][id] ?? id
  }

  static let aliases: [String: String] = [
    "jpeg": "jpg", "jpe": "jpg", "jfif": "jpg", "heif": "heic", "hif": "heic", "tif": "tiff", "apng": "png", "dib": "bmp",
    "j2k": "jp2", "jpx": "jp2", "jpf": "jp2", "htm": "html", "xhtml": "html", "markdown": "md", "mdown": "md", "mkd": "md", "text": "txt", "log": "txt",
    "yml": "yaml", "jsonl": "ndjson", "geojson": "json", "ipynb": "json", "webmanifest": "json", "tab": "tsv", "xlsm": "xlsx", "docm": "docx", "dotx": "docx", "pptm": "pptx", "ppsx": "pptx",
    "aif": "aiff", "aifc": "aiff", "oga": "ogg", "m4b": "m4a", "m4r": "m4a", "qt": "mov", "mpeg": "mpg", "vob": "mpg", "m2v": "mpg", "mts": "ts", "m2ts": "ts",
    "tgz": "tar.gz", "tbz": "tar.bz2", "tbz2": "tar.bz2", "txz": "tar.xz", "tzst": "tar.zst", "xlt": "xls", "mpk": "msgpack", "otf": "ttf", "usd": "usdc", "lzh": "lha", "db": "sqlite", "sqlite3": "sqlite", "ssa": "ass",
  ]

  static let images: Set<String> = [
    "jpg", "png", "heic", "webp", "avif", "tiff", "gif", "bmp", "jp2", "ico", "icns", "psd", "tga", "exr", "svg", "jxl", "cur", "hdr", "pbm", "pgm", "ppm", "pnm", "dcm", "sgi", "pict", "pct", "dds", "ktx", "heics", "avci", "mpo", "pvr",
    "dng", "cr2", "cr3", "crw", "nef", "nrw", "arw", "sr2", "srf", "raf", "orf", "rw2", "rwl", "raw", "pef", "srw", "3fr", "fff", "iiq", "erf", "mos", "dcr",
  ]
  static let richDocs: Set<String> = ["txt", "md", "html", "rtf", "rtfd", "doc", "docx", "odt", "webarchive", "epub"]
  static let data: Set<String> = ["json", "ndjson", "csv", "tsv", "xlsx", "yaml", "toml", "xml", "plist", "sqlite", "xls", "xlsb", "ods", "msgpack", "cbor"]
  static let audio: Set<String> = [
    "mp3", "m4a", "wav", "flac", "aiff", "ogg", "opus", "caf", "wma", "ac3", "aac", "au", "snd", "amr", "eac3", "dts", "ape", "wv", "mka", "mp2", "tta", "mpc", "ra", "w64", "aa3", "oma", "voc", "spx",
  ]
  static let video: Set<String> = [
    "mp4", "mov", "mkv", "webm", "avi", "m4v", "wmv", "mpg", "flv", "ts", "3gp", "3g2", "ogv", "asf", "rm", "rmvb", "divx", "f4v", "mxf", "dv", "y4m", "nut",
  ]
  static let archives: Set<String> = ["zip", "7z", "tar", "tar.gz", "tar.bz2", "tar.xz", "cbz", "cbr", "iso", "cpio", "rar", "cab", "xar", "lha", "jar", "ar", "deb", "pkg", "ipa", "apk", "war", "gz", "bz2", "tar.zst", "zst"]
  static let models: Set<String> = ["usdc", "usda", "usdz", "obj", "stl", "ply", "abc", "glb", "gltf"]
  static let subtitles: Set<String> = ["srt", "vtt", "ass", "sbv"]
}

/// An input file and what it really is.
struct Source {
  let url: URL
  let format: String  // "" when unknown
  let isFolder: Bool
  let group: Group?
  /// What messages call the file. A long name is cut in the middle, to leave room for the reason.
  private(set) var name: String

  /// A file made on the way, which goes by the name of the one it came from.
  init(_ url: URL, madeFrom original: Source) {
    self.init(url)
    name = original.name
  }

  init(_ url: URL) {
    self.url = url
    let full = url.lastPathComponent
    name = full.count > 40 ? "\(full.prefix(24))…\(full.suffix(15))" : full
    var isDir: ObjCBool = false
    FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
    let name = url.lastPathComponent.lowercased()
    var format = url.pathExtension.lowercased()
    for double in ["tar.gz", "tar.bz2", "tar.xz", "tar.zst"] where name.hasSuffix("." + double) { format = double }
    format = Formats.aliases[format] ?? format

    if isDir.boolValue {
      isFolder = format != "rtfd"
      group = isFolder ? nil : .document
      self.format = isFolder ? "" : format
      return
    }
    isFolder = false
    let head = Source.head(url)
    let sniffed = Source.sniff(head)
    var found = Source.group(of: format)
    if let sniffed {
      // A wrong extension on an image or PDF is common; the bytes win.
      let mislabelled = found == .image && Source.group(of: sniffed) == .image && ["jpg", "png", "gif", "webp", "heic", "avif"].contains(format)
      if found == nil || mislabelled || sniffed == "pdf" { format = sniffed }
    } else if found == nil, Source.looksLikeText(head) {
      format = "txt"
    }
    // .ts is also TypeScript.
    if format == "ts", head.first != 0x47, Source.looksLikeText(head) { format = "txt" }
    found = Source.group(of: format)
    self.format = found == nil && format != "pdf" && format != "pptx" ? "" : format
    group = found
  }

  var isArchive: Bool { group == .archive }
  /// The name without its extension, including double ones.
  var stem: String {
    let name = url.lastPathComponent
    for double in [".tar.gz", ".tar.bz2", ".tar.xz", ".tar.zst"] where name.lowercased().hasSuffix(double) {
      return String(name.dropLast(double.count))
    }
    if isFolder { return name }
    let stem = url.deletingPathExtension().lastPathComponent
    return stem.isEmpty ? name : stem
  }

  static func group(of id: String) -> Group? {
    if Formats.images.contains(id) { return .image }
    if Formats.richDocs.contains(id) || id == "pdf" || id == "pptx" { return .document }
    if Formats.data.contains(id) { return .data }
    if Formats.audio.contains(id) { return .audio }
    if Formats.video.contains(id) { return .video }
    if Formats.archives.contains(id) { return .archive }
    if Formats.models.contains(id) { return .model }
    if Formats.subtitles.contains(id) { return .subtitle }
    if id == "ttf" || id == "woff" || id == "woff2" { return .font }
    return nil
  }

  private static func head(_ url: URL) -> [UInt8] {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
    defer { try? handle.close() }
    return [UInt8]((try? handle.read(upToCount: 1024)) ?? Data())
  }

  private static func sniff(_ b: [UInt8]) -> String? {
    func text(_ at: Int, _ s: String) -> Bool { b.count >= at + s.utf8.count && Array(b[at..<(at + s.utf8.count)]) == Array(s.utf8) }
    if text(0, "%PDF") { return "pdf" }
    if b.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
    if b.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpg" }
    if text(0, "GIF8") { return "gif" }
    if b.starts(with: [0x49, 0x49, 0x2A, 0]) || b.starts(with: [0x4D, 0x4D, 0, 0x2A]) { return "tiff" }
    if text(0, "RIFF") { return text(8, "WEBP") ? "webp" : text(8, "WAVE") ? "wav" : text(8, "AVI ") ? "avi" : nil }
    if text(4, "ftyp") {
      for brand in ["heic", "heix", "mif1", "heim"] where text(8, brand) { return "heic" }
      if text(8, "avif") { return "avif" }
      if text(8, "qt  ") { return "mov" }
      return text(8, "M4A") ? "m4a" : "mp4"
    }
    if b.starts(with: [0x1A, 0x45, 0xDF, 0xA3]) { return "mkv" }
    if text(0, "ID3") { return "mp3" }
    if text(0, "fLaC") { return "flac" }
    if text(0, "OggS") { return "ogg" }
    if text(0, "FORM") { return "aiff" }
    if b.starts(with: [0x50, 0x4B, 3, 4]) { return "zip" }
    if b.starts(with: [0x37, 0x7A, 0xBC, 0xAF]) { return "7z" }
    if text(0, "Rar!") { return "rar" }
    if text(0, "wOFF") { return "woff" }
    if text(0, "wOF2") { return "woff2" }
    if text(0, "glTF") { return "glb" }
    if text(0, "OTTO") || b.starts(with: [0, 1, 0, 0, 0]) { return "ttf" }
    if text(0, "SQLite format 3") { return "sqlite" }
    if text(0, "{\\rtf") { return "rtf" }
    return nil
  }

  private static func looksLikeText(_ b: [UInt8]) -> Bool {
    guard !b.isEmpty, !b.contains(0) else { return false }
    // The sample may cut a character in half, so allow a short bad tail.
    return (0...3).contains { String(bytes: b.dropLast($0), encoding: .utf8) != nil }
  }
}

enum Routes {
  /// Inputs only the Rust helper can read.
  private static let helperInputs: Set<String> = ["xls", "xlsb", "ods", "msgpack", "cbor", "woff2", "glb", "gltf", "tar.zst", "zst"]

  static func targets(for s: Source) -> [String] {
    let rust = Rust.available
    let packs = ["zip", "7z", "tar.gz", "tar", "tar.xz", "tar.bz2"] + (rust ? ["tar.zst"] : [])
    if !rust, helperInputs.contains(s.format) { return packs.filter { _ in s.group != .archive } }
    if s.isFolder { return packs + ["iso", "cpio"] }
    let has = Tools.has
    var out: [String]
    switch s.group {
    case .image:
      out = ["jpg", "png", "heic", "webp", "pdf", "avif", "tiff", "gif", "bmp", "jp2", "ico", "icns", "psd", "tga", "exr", "txt"] + (rust ? ["jxl"] : [])
      if s.format == "gif", Images.frameCount(s.url) > 1, has("ffmpeg") { out += ["mp4", "mov", "mkv"] + (has("libvpx-vp9") ? ["webm"] : []) }
      out.append("cbz")
    case .document:
      switch s.format {
      case "pdf": out = ["docx", "txt", "jpg", "png", "html", "rtf", "odt", "epub", "tiff"]
      case "pptx": out = ["txt", "md"]
      default: out = ["pdf", "docx", "html", "txt", "md", "rtf", "odt", "epub", "doc"]
      }
    case .data:
      out = ["json", "csv", "xlsx", "yaml", "xml", "tsv", "toml", "plist", "ndjson", "html", "md", "pdf"] + (rust ? ["msgpack", "cbor"] : [])
      if s.format == "sqlite" { out = ["json", "xlsx", "csv", "tsv", "yaml", "xml", "ndjson"] }
      if ["xlsx", "xls", "xlsb", "ods"].contains(s.format) { out.removeAll { $0 == "toml" || $0 == "plist" } }
    case .audio:
      guard has("ffmpeg") || Media.nativeInputs.contains(s.format) || (rust && Media.rustInputs.contains(s.format)) else { return packs }
      out = ["mp3", "m4a", "wav", "flac", "aiff", "alac", "ogg", "opus", "caf", "wma", "ac3"].filter(Media.canWrite)
    case .video:
      guard has("ffmpeg") || Media.nativeInputs.contains(s.format) else { return packs }
      out = ["mp4", "mov", "gif", "mp3", "m4a", "webm", "mkv", "mp4-hevc", "avi", "m4v", "prores", "wmv", "mpg", "flv", "ts", "wav", "flac", "ogg", "opus"].filter(Media.canWrite)
    case .archive:
      if ["gz", "bz2", "zst"].contains(s.format) { return ["folder"] }
      out = ["folder"]
      if s.format == "cbz" || s.format == "cbr" { out += ["pdf", "cbz"] }
      return (out + packs + ["cpio"]).filter { $0 != s.format }
    case .font: out = ["ttf", "woff"] + (rust ? ["woff2"] : [])
    case .model: out = ["usdc", "obj", "stl", "ply", "usda", "abc"]
    case .subtitle: out = ["srt", "vtt", "txt"]
    case nil: out = []
    }
    return out.filter { $0 != s.format } + packs
  }

  static func canCombine(_ s: Source) -> Bool { canCombine(s, targets(for: s)) }
  static func canCombine(_ s: Source, _ targets: [String]) -> Bool { s.format == "pdf" || targets.contains("pdf") }

  static func convert(_ inputs: [Source], to target: String, job: Job) throws -> [Output] {
    let first = inputs[0]
    if Formats.archiveOutputs.contains(target) { return try Archives.convert(inputs, to: target, job: job) }
    if target == "pdf", inputs.count > 1 { return try Combine.pdf(inputs, job: job) }
    switch first.group {
    case .image:
      if Source.group(of: target) == .video { return try Media.convert(first, to: target, job: job) }
      return try Images.convert(first, to: target, job: job)
    case .document: return try Documents.convert(first, to: target, job: job)
    case .data: return try Tables.convert(first, to: target, job: job)
    case .audio, .video: return try Media.convert(first, to: target, job: job)
    case .archive: return try Archives.comicToPDF(first, job: job)
    case .font: return try Fonts.convert(first, to: target, job: job)
    case .model: return try Models.convert(first, to: target, job: job)
    case .subtitle: return try Subtitles.convert(first, to: target, job: job)
    case nil: throw Failure("Mold doesn't recognize \(first.name).")
    }
  }
}
