import Foundation

/// Audio and video at another size, through FFmpeg.
enum MediaSize {
  private static let videos: Set<String> = ["mp4", "m4v", "mov", "mkv", "webm", "avi", "wmv", "mpg", "flv", "ts"]
  private static let lossless: Set<String> = ["wav", "flac", "aiff", "caf", "au", "snd", "w64", "ape", "wv", "tta"]
  private static let lossy: Set<String> = ["mp3", "m4a", "aac", "ogg", "opus", "wma", "ac3"]

  static func measure(_ s: Source, _ bytes: Int) -> Measure? {
    if lossless.contains(s.format) { return Measure(bytes: bytes, canLimitBytes: false, canScale: false) }
    guard Tools.has("ffmpeg"), let info = try? Media.probe(s, Job(options: Options(), onProgress: { _ in })) else { return nil }
    if s.group == .video {
      guard videos.contains(s.format), info.width > 0, info.height > 0 else { return nil }
      let codec = codec(s, info), small = Self.codec(s, info, limited: true), limited = info.duration > 0 && info.frames > 0
      return Measure(
        bytes: bytes, width: info.width, height: info.height, canLimitBytes: limited, canScale: true,
        smallestBytes: limited ? min(bytes, smallest(s, info, small)) : 0, longestSide: max(codec.longest, info.width, info.height))
    }
    guard lossy.contains(s.format), info.audio != nil else { return nil }
    guard info.duration > 0, let sound = Sound(s, info) else { return Measure(bytes: bytes, canLimitBytes: false, canScale: false) }
    return Measure(bytes: bytes, canLimitBytes: true, canScale: false, smallestBytes: min(bytes, sound.smallest(info.duration)))
  }

  /// nil when the file already has this size.
  static func resize(_ s: Source, _ size: Size, _ job: Job) throws -> URL? {
    if lossless.contains(s.format) {
      if case .bytes = size { throw Failure("\(s.name) is lossless, so its size can't be limited. Convert it to MP3 first.") }
      throw Failure("\(s.name) has no size in pixels.")
    }
    guard Tools.has("ffmpeg") else { throw Failure("Mold needs FFmpeg, a free tool, to resize \(s.name).") }
    let info = try Media.probe(s, job)
    guard (s.group == .video ? videos : lossy).contains(s.format) else {
      throw Failure("Mold can't change the size of \(s.name). Convert it to \(s.group == .video ? "MP4" : "MP3") first.")
    }
    if s.group == .video, info.width == 0 || info.height == 0 { throw Failure("\(s.name) has no video in it.") }
    if s.group == .audio, info.audio == nil { throw Failure("\(s.name) has no audio in it.") }
    if case .bytes(let limit) = size {
      guard info.duration > 0, s.group == .audio || info.frames > 0 else { throw Failure("Mold can't tell how long \(s.name) is. Convert it to another format first.") }
      return try s.group == .video ? limitVideo(s, info, limit, job) : limitAudio(s, info, limit, job)
    }
    guard s.group == .video else { throw Failure("\(s.name) has no size in pixels. Choose a file size instead.") }
    return try scale(s, info, size, job)
  }

  // MARK: FFmpeg

  /// Runs FFmpeg. `part` is the share of the whole job that this run covers.
  private static func run(_ s: Source, _ info: Media.Info, _ arguments: [String], part: ClosedRange<Double>, _ job: Job) throws {
    let start = ["-hide_banner", "-nostdin", "-y", "-loglevel", "error", "-progress", "pipe:1", "-nostats", "-protocol_whitelist", "file,pipe", "-i", "file:" + s.url.path]
    do {
      try job.run(Tools.ffmpeg!, start + arguments) { line in
        guard info.duration > 0, line.hasPrefix("out_time_us="), let t = Double(line.dropFirst(12)) else { return }
        job.progress(part.lowerBound + (part.upperBound - part.lowerBound) * min(max(t / 1e6 / info.duration, 0), 1))
      }
    } catch let error as Job.ToolError {
      if error.text.contains("No space left") { throw Failure.noSpace }
      throw Failure("\(s.name) couldn't be resized. Check that the file opens, or choose another size.")
    }
  }

  /// The later a try is, the less of the progress is left for it.
  private static func part(_ attempt: Int) -> ClosedRange<Double> { (1 - pow(0.1, Double(attempt)))...(1 - pow(0.1, Double(attempt + 1))) }

  // MARK: Video

  private struct Codec {
    let name: String, tenBit: Bool
    /// Bits for each pixel of each frame below which the picture falls apart.
    let need: Double
    let longest: Int
  }

  /// The file's own kind of video when Mold can write it, else the usual one for the container.
  private static func codec(_ s: Source, _ i: Media.Info, limited: Bool = false) -> Codec {
    let ten = i.pixels.contains("p10") || i.pixels.contains("p12") || i.pixels.contains("p010")
    switch s.format {
    case "webm": return Codec(name: "vp9", tenBit: ten, need: 0.035, longest: 8192)
    case "avi": return Codec(name: "mpeg4", tenBit: false, need: 0.1, longest: 4096)
    case "wmv": return Codec(name: "wmv2", tenBit: false, need: 0.1, longest: 4096)
    case "mpg": return Codec(name: "mpeg2video", tenBit: false, need: 0.12, longest: 4094)
    // ProRes has no low rates, so a limit turns it into HEVC.
    case "mov" where i.video == "prores" && !limited: return Codec(name: "prores", tenBit: true, need: 0.05, longest: 8192)
    case "flv": return Codec(name: "h264", tenBit: false, need: 0.05, longest: Tools.has("libx264") ? 8192 : 4096)
    default:
      if ten || i.video == "hevc" || i.video == "av1" { return Codec(name: "hevc", tenBit: ten, need: 0.035, longest: 8192) }
      return Codec(name: "h264", tenBit: false, need: 0.05, longest: Tools.has("libx264") ? 8192 : 4096)
    }
  }

  /// Bits for each pixel of each frame that this video needs. Quiet pictures, such as screen recordings, need far fewer.
  private static func need(_ s: Source, _ i: Media.Info, _ codec: Codec) -> Double {
    guard ["h264", "hevc", "vp9"].contains(codec.name) else { return codec.need }
    let bits = Double(s.bytes ?? 0) * 8 / i.duration - Double(i.audio == nil ? 0 : i.audioBits > 0 ? i.audioBits : 128_000)
    return min(codec.need, max(0.004, bits / (Double(i.width) * Double(i.height) * i.frames) * 0.6))
  }

  private static func even(_ x: Double) -> Int { max(2, Int((x / 2).rounded()) * 2) }

  private static func scale(_ s: Source, _ info: Media.Info, _ size: Size, _ job: Job) throws -> URL? {
    let codec = codec(s, info), q = job.options.quality
    let exact = try size.fitted(info.width, info.height, longest: codec.longest, s)
    if exact == (info.width, info.height) { return nil }
    // Encoders want even numbers. The side that was asked for goes down to one, and the other side follows it.
    var (w, h) = (max(2, exact.width / 2 * 2), max(2, exact.height / 2 * 2))
    if case .height = size { w = even(Double(h) * Double(info.width) / Double(info.height)) } else { h = even(Double(w) * Double(info.height) / Double(info.width)) }
    guard min(w, h) >= 16 else { throw Failure("A video has to be at least 16 pixels wide and tall. Choose a larger size for \(s.name).") }
    let steps = String(Int((2 + (1 - q) * 20).rounded())), hardware = String(Int(30 + q * 40)), pixels = ["-pix_fmt", codec.tenBit ? "yuv420p10le" : "yuv420p"]
    var v: [String]
    switch codec.name {
    case "vp9": v = pixels + ["-c:v", "libvpx-vp9", "-crf", String(Int(50 - q * 25)), "-b:v", "0", "-row-mt", "1", "-deadline", "good", "-cpu-used", "4"]
    case "prores": v = ["-c:v", "prores_ks", "-profile:v", "3", "-pix_fmt", "yuv422p10le"]
    case "hevc":
      if Tools.has("hevc_videotoolbox"), min(w, h) >= 128 { v = ["-pix_fmt", codec.tenBit ? "p010le" : "yuv420p", "-c:v", "hevc_videotoolbox", "-q:v", hardware, "-allow_sw", "1"] + (codec.tenBit ? ["-profile:v", "main10"] : []) }
      else { v = pixels + ["-c:v", "libx265", "-x265-params", "log-level=error", "-crf", String(Int(36 - q * 14))] }
    case "h264":
      if Tools.has("h264_videotoolbox"), max(w, h) <= 4096, min(w, h) >= 128 { v = pixels + ["-c:v", "h264_videotoolbox", "-q:v", hardware, "-allow_sw", "1"] }
      else { v = pixels + ["-c:v", "libx264", "-crf", String(Int(34 - q * 16)), "-preset", "veryfast"] }
    case "mpeg4": v = pixels + ["-c:v", "mpeg4", "-vtag", "xvid", "-q:v", steps]
    case "mpeg2video": v = pixels + ["-c:v", "mpeg2video", "-q:v", steps] + rate(info, codec, info.frames)
    default: v = pixels + ["-c:v", codec.name, "-q:v", steps]
    }
    let out = job.temp(s.format)
    try run(s, info, streams(s, info) + filter(w, h) + v + Media.audioForVideo(info, s.format, q) + container(s, codec) + ["file:" + out.path], part: 0...1, job)
    guard let now = s.bytes, let made = Source(out).bytes, made > now, w * h < info.width * info.height, codec.name != "prores", info.duration > 0, info.frames > 0 else { return out }
    // A video with a low rate would grow at a set quality, even with fewer pixels. Give it a rate that fits.
    let smaller = Double(w * h) / Double(info.width * info.height), light = job.temp(s.format)
    var plan = plan(s, info, codec, Double(now) * 0.95 * max(smaller, 0.5))
    (plan.width, plan.height, plan.frames) = (w, h, info.frames)
    try encode(s, info, codec, plan, to: light, part: 0...1, job)
    return Source(light).bytes ?? .max < made ? light : out
  }

  private static func filter(_ w: Int, _ h: Int) -> [String] { ["-vf", "scale=\(w):\(h):flags=lanczos,setsar=1"] }
  private static func streams(_ s: Source, _ info: Media.Info) -> [String] {
    ["-map", "0:V:0", "-map", "0:a?", "-map_metadata", "0"] + Media.subtitleArguments(info, s.format)
  }
  private static func container(_ s: Source, _ codec: Codec) -> [String] {
    let apple = ["mp4", "m4v", "mov"].contains(s.format)
    return (apple && codec.name == "hevc" ? ["-tag:v", "hvc1"] : []) + (apple ? ["-movflags", "+faststart"] : []) + (s.format == "m4v" ? ["-f", "mp4"] : [])
  }

  /// MPEG-2 only knows a few frame rates.
  private static func rate(_ info: Media.Info, _ codec: Codec, _ frames: Double) -> [String] {
    if codec.name == "mpeg2video" { return ["-r", [24, 25, 50].first { abs(frames - Double($0)) < 0.01 }.map(String.init) ?? "30000/1001", "-fps_mode", "cfr"] }
    // These need every frame to last equally long, also in the first of two passes.
    if codec.name == "mpeg4" || codec.name == "wmv2" { return ["-r", String(format: "%.5f", frames), "-fps_mode", "cfr"] }
    return frames < info.frames - 0.01 ? ["-r", String(format: "%.5f", frames)] : []
  }

  /// What a video of a certain size is made of. Rates are in bits per second.
  private struct Plan { var width: Int, height: Int, frames: Double, video: Double, audio: Double, copyAudio: Bool }

  private static func plan(_ s: Source, _ info: Media.Info, _ codec: Codec, _ bytes: Double) -> Plan {
    // Containers need room too: some for all of it, and some for each piece.
    let total = bytes * 8 / info.duration * (s.format == "ts" ? 0.88 : s.format == "mpg" ? 0.94 : 0.975) - 1500
    var audio = 0.0, copy = false
    if info.audio != nil {
      let least = s.format == "mpg" || s.format == "wmv" ? 48_000.0 : 24_000
      audio = min(160_000, max(least, total * 0.12))
      audio = [24, 32, 48, 64, 96, 128, 160].map { $0 * 1000 }.last { $0 <= audio + 1 } ?? least
      copy = info.audioBits > 0 && Double(info.audioBits) <= audio * 1.15 && Media.audioForVideo(info, s.format, 1).contains("copy")
      if copy { audio = Double(info.audioBits) }
    }
    let video = max(total - audio, 1000)
    var frames = info.frames
    let w = Double(info.width), h = Double(info.height), long = max(w, h), need = need(s, info, codec)
    // Too few bits for this many pixels: fewer frames than 60, then fewer pixels, then fewer frames still.
    func share() -> Double { (video / (need * w * h * frames)).squareRoot() }
    if share() < 1 { while frames > 31 { frames /= 2 } }
    var scale = min(1, share())
    if long * scale < 320, codec.name != "mpeg2video" {
      while frames > 16 { frames /= 2 }
      scale = min(1, share())
    }
    scale = min(1, max(scale, 320 / long))
    return Plan(width: even(w * scale), height: even(h * scale), frames: frames, video: video, audio: audio, copyAudio: copy)
  }

  /// A rough floor: a tiny picture with few frames and thin sound.
  private static func smallest(_ s: Source, _ info: Media.Info, _ codec: Codec) -> Int {
    let w = Double(info.width), h = Double(info.height), scale = min(1, 320 / max(w, h))
    var frames = info.frames
    while frames > (codec.name == "mpeg2video" ? 31 : 16) { frames /= 2 }
    // The smaller the picture, the more each pixel holds.
    let video = min(codec.need * 0.7, need(s, info, codec) * 2) * w * h * scale * scale * frames, audio = info.audio == nil ? 0.0 : s.format == "mpg" || s.format == "wmv" ? 48_000 : 24_000
    return Int(min((video + audio) * info.duration / 8 * 1.1 + 5000, 1e15))
  }

  private static func limitVideo(_ s: Source, _ info: Media.Info, _ limit: Int, _ job: Job) throws -> URL? {
    if (s.bytes ?? 0) <= limit { return nil }
    let codec = codec(s, info, limited: true), least = smallest(s, info, codec)
    if limit < least { throw Failure.tooSmall(s, limit, smallest: least, about: true) }
    var goal = Double(limit) * 0.98, sizes: [Int] = [], over: Double?, best: (file: URL, size: Int, goal: Double)?
    for attempt in 0..<5 {
      let out = job.temp(s.format)
      try encode(s, info, codec, plan(s, info, codec, goal), to: out, part: part(attempt), job)
      let size = Source(out).bytes ?? .max
      sizes.append(size)
      if size <= limit {
        if let last = best, last.size >= size { break }
        best = (out, size, goal)
        // Only worth another try when a higher rate was too much and this one is far too little.
        guard let over, Double(size) < Double(limit) * 0.8, attempt < 3 else { break }
        goal = (goal + over) / 2
      } else {
        try? FileManager.default.removeItem(at: out)
        over = goal
        if let best { goal = (best.goal + goal) / 2 } else { goal *= min(0.97, Double(limit) * 0.96 / Double(size)) }
      }
    }
    if let best { return best.file }
    throw Failure.tooSmall(s, limit, smallest: sizes.min()!)
  }

  private static func encode(_ s: Source, _ info: Media.Info, _ codec: Codec, _ p: Plan, to out: URL, part: ClosedRange<Double>, _ job: Job) throws {
    var v = filter(p.width, p.height) + rate(info, codec, p.frames) + ["-pix_fmt", codec.tenBit ? "yuv420p10le" : "yuv420p"]
    let bits = String(Int(p.video)), peak = ["-maxrate", String(Int(p.video * 1.5)), "-bufsize", String(Int(p.video * 3))]
    var twice = true
    switch codec.name {
    case "h264" where Tools.has("libx264"): v += ["-c:v", "libx264", "-preset", "medium", "-b:v", bits]
    case "h264": v += ["-c:v", "h264_videotoolbox", "-allow_sw", "1", "-b:v", bits] + peak; twice = false
    case "hevc" where Tools.has("libx265"): v += ["-c:v", "libx265", "-preset", "fast", "-x265-params", "log-level=error", "-b:v", bits] + peak; twice = false
    case "hevc":
      if codec.tenBit { v += ["-profile:v", "main10", "-pix_fmt", "p010le"] }
      v += ["-c:v", "hevc_videotoolbox", "-allow_sw", "1", "-b:v", bits] + peak; twice = false
    case "vp9": v += ["-c:v", "libvpx-vp9", "-row-mt", "1", "-deadline", "good", "-cpu-used", "4", "-b:v", bits]
    case "mpeg4": v += ["-c:v", "mpeg4", "-vtag", "xvid", "-b:v", bits]
    default: v += ["-c:v", codec.name, "-b:v", bits]
    }
    var a: [String] = []
    if info.audio != nil { a = p.copyAudio ? ["-c:a", "copy"] : sound(s, info, p.audio) }
    var from = part.lowerBound
    if twice {
      let log = ["-passlogfile", job.temp("pass").path], half = from + (part.upperBound - from) * 0.4
      try run(s, info, ["-map", "0:V:0"] + v + ["-pass", "1"] + log + ["-an", "-f", "null", "-"], part: from...half, job)
      v += ["-pass", "2"] + log
      from = half
    }
    try run(s, info, streams(s, info) + v + a + container(s, codec) + ["file:" + out.path], part: from...part.upperBound, job)
  }

  private static func sound(_ s: Source, _ info: Media.Info, _ bits: Double) -> [String] {
    let rate = ["-b:a", String(Int(bits))], few = bits < 64_000 ? ["-ac", "1"] : ["-ac", String(min(2, max(1, info.channels)))]
    switch s.format {
    case "webm": return ["-c:a", Tools.pick("libopus") ?? "opus"] + rate + few
    case "avi": return ["-c:a", Tools.pick("libmp3lame") ?? "ac3"] + rate + few + ["-ar", bits < 32_000 ? "22050" : "44100"]
    case "mpg": return ["-c:a", "mp2"] + rate + few + ["-ar", "48000"]
    case "wmv": return ["-c:a", "wmav2"] + rate + few + ["-ar", "44100"]
    default: return ["-c:a", Tools.pick("aac_at") ?? "aac"] + rate + few + ["-ar", bits < 32_000 ? "22050" : info.rate == 44100 ? "44100" : "48000"]
    }
  }

  // MARK: Audio

  /// How an audio format is made smaller. nil when Mold can't, as with lossless audio inside M4A or OGG.
  private struct Sound {
    let encoder: String
    /// In kilobits per second.
    let least: Double, most: Double
    /// The only rates the encoder knows, when it is strict.
    var steps: [Double] = []
    /// What the container adds.
    var extra = 1.08

    init?(_ s: Source, _ info: Media.Info) {
      switch (s.format, info.audio ?? "") {
      case ("mp3", "mp3"):
        guard Tools.has("libmp3lame") else { return nil }
        (encoder, least, most) = ("libmp3lame", 16, 320)
        steps = [16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]
      case ("m4a", "aac"), ("aac", "aac"): (encoder, least, most) = (Tools.pick("aac_at") ?? "aac", 16, 320)
      case ("ogg", "vorbis") where Tools.has("libvorbis"): (encoder, least, most) = ("libvorbis", 48, 320)
      case ("ogg", "vorbis"), ("ogg", "opus"), ("opus", _):
        guard Tools.has("libopus") else { return nil }
        (encoder, least, most) = ("libopus", 10, 320)
      case ("wma", "wmav1"), ("wma", "wmav2"): (encoder, least, most, extra) = ("wmav2", 40, 320, 1.25)
      case ("ac3", _):
        (encoder, least, most) = ("ac3", 48, 640)
        steps = [48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384, 448, 512, 576, 640]
      default: return nil
      }
    }

    func smallest(_ duration: Double) -> Int { Int(min(least * 125 * duration * extra + 3000, 1e15)) }

    func arguments(_ kbps: Double, channels: Int) -> [String] {
      let rate = min(max(kbps, least), most), step = steps.last { $0 <= rate + 0.01 } ?? rate, mono = step < (encoder == "libopus" ? 32 : 64)
      var a = ["-c:a", encoder, "-b:a", String(Int(step * 1000)), "-ac", String(mono ? 1 : step < 192 ? min(2, max(1, channels)) : max(1, channels))]
      if encoder == "libopus" { a += ["-vbr", "constrained"] }
      else if encoder != "ac3", step < 32 { a += ["-ar", "22050"] }
      else if mono { a += ["-ar", "44100"] }
      return a
    }
  }

  private static func limitAudio(_ s: Source, _ info: Media.Info, _ limit: Int, _ job: Job) throws -> URL? {
    if (s.bytes ?? 0) <= limit { return nil }
    guard let sound = Sound(s, info) else { throw Failure("\(s.name) is lossless, so its size can't be limited. Convert it to MP3 first.") }
    let least = sound.smallest(info.duration)
    if limit < least { throw Failure.tooSmall(s, limit, smallest: least, about: true) }

    var room = Double(limit), cover: [String] = ["-vn"]
    if info.cover, ["mp3", "m4a"].contains(s.format) {
      // Keep the cover unless it would eat the sound.
      let art = (try? job.run(Tools.ffmpeg!, ["-nostdin", "-loglevel", "error", "-protocol_whitelist", "file,pipe", "-i", "file:" + s.url.path, "-map", "0:v:0", "-c", "copy", "-f", "image2pipe", "pipe:1"]).count) ?? .max
      try job.check()
      if Double(art) < room * 0.15 { room -= Double(art); cover = ["-map", "0:v:0", "-c:v", "copy", "-disposition:v", "attached_pic"] }
    }
    var kbps = (room * 0.985 - 2000) / 125 / info.duration, best: (file: URL, size: Int)?, sizes: [Int] = []
    for attempt in 0..<4 {
      let out = job.temp(s.format)
      do {
        try run(s, info, ["-map", "0:a:0", "-map_metadata", "0"] + cover + sound.arguments(kbps, channels: info.channels) + (s.format == "mp3" ? ["-id3v2_version", "3"] : []) + ["file:" + out.path], part: part(attempt), job)
      } catch let error as Failure {
        // Unusual cover art can stop an audio file from being written.
        guard cover.count > 1 else { throw error }
        cover = ["-vn"]
        continue
      }
      let size = Source(out).bytes ?? .max
      sizes.append(size)
      if size <= limit {
        if size > best?.size ?? 0 { best = (out, size) }
        // Strict encoders are already on the step below.
        if Double(size) >= Double(limit) * 0.88 || !sound.steps.isEmpty || kbps >= sound.most { break }
      } else if best != nil || kbps <= sound.least { break }
      kbps = max(kbps * Double(limit) * 0.96 / Double(size), sound.least)
    }
    if let best { return best.file }
    throw Failure.tooSmall(s, limit, smallest: sizes.min() ?? least)
  }
}
