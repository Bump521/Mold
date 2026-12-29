import AVFoundation
import Foundation
import ImageIO

/// Finds FFmpeg once and remembers which encoders it has.
enum Tools {
  static let ffmpeg: String? = {
    var places: [String] = []
    if let override = ProcessInfo.processInfo.environment["MOLD_FFMPEG"] { places = [override] } else {
      places = [Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/ffmpeg").path, "/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"]
    }
    return places.first {
      FileManager.default.isExecutableFile(atPath: $0) && FileManager.default.isExecutableFile(atPath: probe(for: $0))
    }
  }()
  static func probe(for ffmpeg: String) -> String { (ffmpeg as NSString).deletingLastPathComponent + "/ffprobe" }

  private static let encoders: Set<String> = {
    guard let ffmpeg else { return [] }
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: ffmpeg)
    process.arguments = ["-hide_banner", "-encoders"]
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    process.standardInput = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return [] }
    let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    return Set(text.split(separator: "\n").compactMap { $0.split(separator: " ").dropFirst().first.map(String.init) })
  }()

  static func has(_ name: String) -> Bool { name == "ffmpeg" ? !encoders.isEmpty : encoders.contains(name) }
  static func pick(_ names: String...) -> String? { names.first(where: has) }
}

enum Media {
  static let nativeInputs: Set<String> = ["mp4", "mov", "m4v", "3gp", "m4a", "mp3", "wav", "aiff", "caf", "flac", "aac", "ac3", "au", "snd"]
  /// Extra audio formats the Rust helper decodes when FFmpeg is missing.
  static let rustInputs: Set<String> = ["ogg", "mka"]
  private static let nativeOutputs: Set<String> = ["m4a", "alac", "wav", "aiff", "caf", "flac", "mp4", "mp4-hevc", "mov", "m4v", "gif"]
  private static let needs: [String: String] = ["mp3": "libmp3lame", "opus": "libopus", "wma": "wmav2", "webm": "libvpx-vp9", "wmv": "wmv2", "prores": "prores_ks"]

  static func canWrite(_ target: String) -> Bool {
    if nativeOutputs.contains(target) || (target == "mp3" && Rust.available) { return true }
    return Tools.has("ffmpeg") && (needs[target].map(Tools.has) ?? true)
  }

  static func convert(_ s: Source, to target: String, job: Job) throws -> [Output] {
    let out = job.temp(Formats.ext(target))
    if Tools.has("ffmpeg") { try encode(s, target, out, job) }
    else if s.group == .video, Source.group(of: target) == .audio || target == "alac", nativeInputs.contains(s.format),
      (try? job.wait({ try await AVURLAsset(url: s.url).loadTracks(withMediaType: .audio).isEmpty })) == true {
      try job.check()
      throw Failure("\(s.name) has no audio in it.")
    }
    else if target == "gif" { try nativeGIF(s, out, job) }
    else if Source.group(of: target) == .video || target == "mp4-hevc" { try nativeVideo(s, target, out, job) }
    else { try nativeAudio(s, target, out, job) }
    let stem = target == "mp4-hevc" ? s.stem + " HEVC" : target == "prores" ? s.stem + " ProRes" : s.stem
    return [Output(file: out, stem: stem, ext: Formats.ext(target))]
  }

  // MARK: FFmpeg

  struct Info {
    var video: String?, audio: String?, subtitles: [String] = []
    var pixels = "", tag = "", duration = 0.0, rate = 0, bits = 0, channels = 0
    var width = 0, height = 0, frames = 0.0, audioBits = 0, cover = false  // as seen, per second, per second
  }

  static func probe(_ s: Source, _ job: Job) throws -> Info {
    let unreadable = Failure("\(s.name) is damaged or in a format Mold can't read.")
    let data: Data
    do {
      data = try job.run(Tools.probe(for: Tools.ffmpeg!), ["-v", "error", "-protocol_whitelist", "file", "-show_streams", "-show_format", "-of", "json", "file:" + s.url.path])
    } catch is Job.ToolError { throw unreadable }
    guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let streams = json["streams"] as? [[String: Any]] else { throw unreadable }
    var info = Info()
    info.duration = Double((json["format"] as? [String: Any])?["duration"] as? String ?? "") ?? 0
    for stream in streams {
      let codec = stream["codec_name"] as? String ?? "unknown"
      switch stream["codec_type"] as? String {
      case "video":
        // Cover art counts as a video stream; skip it.
        if (stream["disposition"] as? [String: Any])?["attached_pic"] as? Int == 1 { info.cover = true; continue }
        if info.video != nil { continue }
        info.video = codec
        info.pixels = stream["pix_fmt"] as? String ?? ""
        info.tag = stream["codec_tag_string"] as? String ?? ""
        (info.width, info.height) = seen(stream)
        info.frames = ratio(stream["avg_frame_rate"]) ?? ratio(stream["r_frame_rate"]) ?? 0
      case "audio" where info.audio == nil:
        info.audio = codec
        info.rate = Int(stream["sample_rate"] as? String ?? "") ?? 0
        info.channels = stream["channels"] as? Int ?? 0
        info.audioBits = Int(stream["bit_rate"] as? String ?? "") ?? 0
        info.bits = Int(stream["bits_per_raw_sample"] as? String ?? "") ?? stream["bits_per_sample"] as? Int ?? 0
      case "subtitle": info.subtitles.append(codec)
      default: break
      }
    }
    return info
  }

  /// "30000/1001" or "4:3".
  private static func ratio(_ value: Any?) -> Double? {
    let parts = (value as? String ?? "").split(whereSeparator: { $0 == "/" || $0 == ":" }).compactMap { Double($0) }
    return parts.count == 2 && parts[0] > 0 && parts[1] > 0 ? parts[0] / parts[1] : nil
  }

  /// The size on screen: after rotation, and with square pixels.
  private static func seen(_ stream: [String: Any]) -> (Int, Int) {
    let w = stream["width"] as? Int ?? 0, h = stream["height"] as? Int ?? 0
    let wide = Int((Double(w) * (ratio(stream["sample_aspect_ratio"]) ?? 1)).rounded())
    let turn = (stream["side_data_list"] as? [[String: Any]])?.compactMap { ($0["rotation"] as? NSNumber)?.intValue }.first ?? 0
    return turn % 180 == 0 ? (wide, h) : (h, wide)
  }

  private static func encode(_ s: Source, _ target: String, _ out: URL, _ job: Job) throws {
    let info = try probe(s, job)
    let q = job.options.quality
    let wantsVideo = target == "mp4-hevc" || target == "prores" || Source.group(of: target) == .video || target == "gif"
    if wantsVideo, info.video == nil { throw Failure("\(s.name) has no video in it.") }
    if !wantsVideo, info.audio == nil { throw Failure("\(s.name) has no audio in it.") }

    var a = ["-hide_banner", "-nostdin", "-y", "-loglevel", "error", "-progress", "pipe:1", "-nostats", "-protocol_whitelist", "file,pipe", "-i", "file:" + s.url.path]
    if target == "gif" {
      a += ["-an", "-filter_complex", "[0:V:0]fps=12,scale='min(640,iw)':-2:flags=lanczos,split[x][y];[x]palettegen=stats_mode=diff[p];[y][p]paletteuse=dither=bayer:bayer_scale=4", "-loop", "0"]
    } else if wantsVideo {
      a += ["-map", "0:V:0", "-map", "0:a?", "-map_metadata", "0"] + videoArguments(info, target, q) + audioForVideo(info, target, q)
      a += subtitleArguments(info, target)
      if ["mp4", "m4v", "mov", "mp4-hevc"].contains(target) { a += ["-movflags", "+faststart"] }
      if target == "m4v" { a += ["-f", "mp4"] }
    } else {
      a += ["-map", "0:a:0", "-map_metadata", "0"]
      if ["mp3", "m4a", "alac", "flac"].contains(target), s.group == .audio { a += ["-map", "0:v?", "-c:v", "copy", "-disposition:v", "attached_pic"] } else { a.append("-vn") }
      a += audioArguments(info, target, q)
    }
    a.append("file:" + out.path)

    let follow: (String) -> Void = { line in
      if info.duration > 0, line.hasPrefix("out_time_us="), let t = Double(line.dropFirst(12)) { job.progress(t / 1e6 / info.duration) }
    }
    do { try job.run(Tools.ffmpeg!, a, onLine: follow) } catch let error as Job.ToolError {
      // Unusual cover art can stop an audio file from being written.
      if !wantsVideo, let i = a.firstIndex(of: "0:v?") {
        a.replaceSubrange((i - 1)...(i + 4), with: ["-vn"])
        do { try job.run(Tools.ffmpeg!, a, onLine: follow); return } catch is Job.ToolError {}
      }
      if error.text.contains("No space left") { throw Failure.noSpace }
      throw Failure("\(s.name) couldn't be converted. Check that the file opens, or try another format.")
    }
  }

  /// Copies the video untouched when the container allows it: instant and lossless.
  private static func videoArguments(_ i: Info, _ target: String, _ q: Double) -> [String] {
    let codec = i.video!, plain = i.pixels == "yuv420p" || i.pixels == "yuvj420p"
    let copyable: Bool
    switch target {
    case "mp4", "m4v": copyable = codec == "h264" && plain || codec == "hevc"
    case "mov": copyable = codec == "h264" && plain || codec == "hevc" || codec == "prores"
    case "mkv": copyable = !["gif", "rawvideo", "unknown"].contains(codec)
    case "webm": copyable = ["vp8", "vp9", "av1"].contains(codec)
    case "flv": copyable = codec == "h264" && plain
    case "ts": copyable = ["h264", "hevc", "mpeg2video"].contains(codec)
    case "mpg": copyable = codec == "mpeg2video"
    case "wmv": copyable = ["wmv1", "wmv2", "wmv3", "vc1"].contains(codec)
    case "avi": copyable = codec == "mpeg4"
    default: copyable = false
    }
    if copyable { return ["-c:v", "copy"] + (codec == "hevc" && target != "mkv" && target != "ts" ? ["-tag:v", "hvc1"] : []) }
    let even = ["-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2", "-pix_fmt", "yuv420p"]
    let scale5 = String(Int((2 + (1 - q) * 20).rounded()))  // 2 best ... 22
    switch target {
    case "webm": return even + ["-c:v", "libvpx-vp9", "-crf", String(Int(50 - q * 25)), "-b:v", "0", "-row-mt", "1", "-deadline", "good", "-cpu-used", "4"]
    case "avi": return even + ["-c:v", "mpeg4", "-vtag", "xvid", "-q:v", scale5]
    case "wmv": return even + ["-c:v", "wmv2", "-q:v", scale5]
    case "mpg": return even + ["-c:v", "mpeg2video", "-q:v", scale5, "-r", "30000/1001"]
    case "prores": return ["-c:v", "prores_ks", "-profile:v", "3", "-pix_fmt", "yuv422p10le"]
    case "mp4-hevc":
      if Tools.has("hevc_videotoolbox") { return even + ["-c:v", "hevc_videotoolbox", "-q:v", String(Int(30 + q * 40)), "-allow_sw", "1", "-tag:v", "hvc1"] }
      return even + ["-c:v", "libx265", "-crf", String(Int(36 - q * 14)), "-tag:v", "hvc1"]
    default:
      if Tools.has("h264_videotoolbox") { return even + ["-c:v", "h264_videotoolbox", "-q:v", String(Int(30 + q * 40)), "-allow_sw", "1"] }
      return even + ["-c:v", "libx264", "-crf", String(Int(34 - q * 16)), "-preset", "veryfast"]
    }
  }

  static func audioForVideo(_ i: Info, _ target: String, _ q: Double) -> [String] {
    guard let codec = i.audio else { return [] }
    let copyable: Set<String>
    switch target {
    case "mp4", "m4v", "mp4-hevc": copyable = ["aac", "ac3", "eac3", "mp3", "alac"]
    case "mov": copyable = ["aac", "ac3", "mp3", "alac", "pcm_s16le", "pcm_s24le"]
    case "prores": return ["-c:a", "pcm_s16le"]
    case "mkv": return ["-c:a", "copy"]
    case "webm": copyable = ["opus", "vorbis"]
    case "flv": copyable = ["aac", "mp3"]
    case "ts": copyable = ["aac", "ac3", "mp3", "mp2"]
    case "avi": copyable = ["mp3", "ac3"]
    case "mpg": copyable = ["mp2", "ac3"]
    case "wmv": copyable = ["wmav1", "wmav2"]
    default: copyable = []
    }
    if copyable.contains(codec) { return ["-c:a", "copy"] }
    switch target {
    case "webm": return ["-c:a", Tools.pick("libopus") ?? "opus", "-b:a", "128k"]
    case "avi": return ["-c:a", Tools.pick("libmp3lame") ?? "ac3", "-b:a", "192k", "-ac", "2"]
    case "mpg": return ["-c:a", "mp2", "-b:a", "224k", "-ac", "2", "-ar", "48000"]
    case "wmv": return ["-c:a", "wmav2", "-b:a", "192k", "-ac", "2", "-ar", "44100"]
    default: return ["-c:a", Tools.pick("aac_at") ?? "aac", "-b:a", "\(bitrate(q))k"] + (i.rate > 48000 ? ["-ar", "48000"] : [])
    }
  }

  static func subtitleArguments(_ i: Info, _ target: String) -> [String] {
    let text: Set<String> = ["subrip", "ass", "ssa", "mov_text", "webvtt", "text"]
    guard !i.subtitles.isEmpty, i.subtitles.allSatisfy(text.contains) else { return [] }
    switch target {
    case "mp4", "m4v", "mov", "mp4-hevc": return ["-map", "0:s?", "-c:s", "mov_text"]
    case "mkv": return ["-map", "0:s?", "-c:s", "srt"]
    case "webm": return ["-map", "0:s?", "-c:s", "webvtt"]
    default: return []
    }
  }

  private static func bitrate(_ q: Double) -> Int { [96, 128, 160, 192, 256, 320][min(5, Int(q * 5.5))] }

  private static func audioArguments(_ i: Info, _ target: String, _ q: Double) -> [String] {
    let rate = i.rate > 48000 ? ["-ar", "48000"] : []
    let deep = i.bits > 16
    let kbps = "\(bitrate(q))k"
    switch target {
    case "mp3": return ["-c:a", "libmp3lame", "-b:a", kbps, "-id3v2_version", "3"] + rate + (i.channels > 2 ? ["-ac", "2"] : [])
    case "m4a": return i.audio == "aac" ? ["-c:a", "copy"] : ["-c:a", Tools.pick("aac_at") ?? "aac", "-b:a", kbps] + rate
    case "alac": return ["-c:a", "alac"]
    case "flac": return ["-c:a", "flac"]
    case "wav": return ["-c:a", deep ? "pcm_s24le" : "pcm_s16le"]
    case "aiff": return ["-c:a", deep ? "pcm_s24be" : "pcm_s16be", "-write_id3v2", "1"]
    case "caf": return ["-c:a", deep ? "pcm_s24le" : "pcm_s16le"]
    case "opus": return i.audio == "opus" ? ["-c:a", "copy"] : ["-c:a", "libopus", "-b:a", kbps]
    case "ogg":
      if i.audio == "vorbis" || i.audio == "opus" { return ["-c:a", "copy"] }
      if Tools.has("libvorbis") { return ["-c:a", "libvorbis", "-q:a", String(Int(q * 8 + 1))] }
      return ["-c:a", "vorbis", "-strict", "-2", "-ac", "2", "-b:a", kbps]
    case "wma": return ["-c:a", "wmav2", "-b:a", kbps, "-ac", "2"] + rate
    case "ac3": return ["-c:a", "ac3", "-b:a", "448k", "-ar", "48000"]
    default: return []
    }
  }

  // MARK: Without FFmpeg

  private static func nativeVideo(_ s: Source, _ target: String, _ out: URL, _ job: Job) throws {
    let asset = AVURLAsset(url: s.url)
    let type: AVFileType = target == "mov" ? .mov : target == "m4v" ? .m4v : .mp4
    let preset = target == "mp4-hevc" ? AVAssetExportPresetHEVCHighestQuality : AVAssetExportPresetPassthrough
    if (try? export(asset, preset, type, out, job)) != nil { return }
    try job.check()
    try? FileManager.default.removeItem(at: out)
    do { try export(asset, AVAssetExportPresetHighestQuality, type, out, job) } catch {
      try job.check()
      throw Failure("macOS can't read the video in \(s.name). Installing FFmpeg, a free tool, may help.")
    }
  }

  private static func export(_ asset: AVAsset, _ preset: String, _ type: AVFileType, _ out: URL, _ job: Job) throws {
    guard let session = AVAssetExportSession(asset: asset, presetName: preset), session.supportedFileTypes.contains(type) else {
      throw Failure("This file can't be saved in that format. Try another one.")
    }
    session.outputURL = out
    session.outputFileType = type
    session.shouldOptimizeForNetworkUse = true
    let done = DispatchSemaphore(value: 0)
    try job.whileCancellable({ session.cancelExport() }) {
      session.exportAsynchronously { done.signal() }
      while done.wait(timeout: .now() + 0.2) == .timedOut { job.progress(Double(session.progress)) }
    }
    try job.check()
    guard session.status == .completed else { throw session.error ?? Failure("This file couldn't be converted. Try another format.") }
  }

  private static func nativeAudio(_ s: Source, _ target: String, _ out: URL, _ job: Job) throws {
    if target == "mp3" {
      let wav = job.temp("wav")
      try nativeAudio(s, "wav", wav, job)
      return try Rust.run("mp3", wav, out, [String(bitrate(job.options.quality))], name: s.name, job)
    }
    if rustInputs.contains(s.format) {
      let wav = job.temp("wav")
      try Rust.run("wav", s.url, wav, name: s.name, job)
      if target == "wav" { return try FileManager.default.moveItem(at: wav, to: out) }
      return try nativeAudio(Source(wav, madeFrom: s), target, out, job)
    }
    do { try systemAudio(s, target, out, job) } catch {
      // macOS stumbles over some valid files, such as certain FLACs.
      try job.check()
      guard Rust.available, !s.url.path.hasPrefix(job.staging.path) else { throw error }
      try? FileManager.default.removeItem(at: out)
      let wav = job.temp("wav")
      guard (try? Rust.run("wav", s.url, wav, name: s.name, job)) != nil else { try job.check(); throw error }
      try systemAudio(Source(wav, madeFrom: s), target, out, job)
    }
  }

  private static func systemAudio(_ s: Source, _ target: String, _ out: URL, _ job: Job) throws {
    guard let input = try? AVAudioFile(forReading: s.url), input.length > 0 else {
      if target == "m4a" { return try export(AVURLAsset(url: s.url), AVAssetExportPresetAppleM4A, .m4a, out, job) }
      throw Failure("macOS can't read the audio in \(s.name). Installing FFmpeg, a free tool, may help.")
    }
    let format = input.processingFormat
    if target == "m4a", format.sampleRate > 48000 || format.channelCount > 2 {
      return try export(AVURLAsset(url: s.url), AVAssetExportPresetAppleM4A, .m4a, out, job)
    }
    let source = input.fileFormat.streamDescription.pointee
    // FLAC and Apple Lossless keep their depth in the flags: 1 is 16-bit, 2 to 4 are 20 to 32.
    let lossless = source.mFormatID == kAudioFormatFLAC || source.mFormatID == kAudioFormatAppleLossless
    let deep = lossless ? source.mFormatFlags > 1 : source.mFormatID == kAudioFormatLinearPCM && source.mBitsPerChannel > 16
    var settings: [String: Any] = [AVSampleRateKey: format.sampleRate, AVNumberOfChannelsKey: format.channelCount]
    switch target {
    case "m4a":
      settings[AVFormatIDKey] = kAudioFormatMPEG4AAC
      settings[AVEncoderBitRatePerChannelKey] = min(160, bitrate(job.options.quality) / 2) * 1000
    case "alac", "flac":
      settings[AVFormatIDKey] = target == "alac" ? kAudioFormatAppleLossless : kAudioFormatFLAC
      settings[AVEncoderBitDepthHintKey] = deep ? 24 : 16
    default:
      settings[AVFormatIDKey] = kAudioFormatLinearPCM
      settings[AVLinearPCMBitDepthKey] = deep ? 24 : 16
      settings[AVLinearPCMIsFloatKey] = false
      settings[AVLinearPCMIsBigEndianKey] = target == "aiff"
      settings[AVLinearPCMIsNonInterleaved] = false
    }
    let output = try AVAudioFile(forWriting: out, settings: settings, commonFormat: format.commonFormat, interleaved: format.isInterleaved)
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65536) else { throw Failure("There isn't enough memory for this file. Close some apps and try again.") }
    // Count frames here: AVAudioFile.framePosition raises an exception for some FLAC files.
    let length = input.length
    var done: AVAudioFramePosition = 0
    while done < length {
      try job.check()
      try input.read(into: buffer)
      if buffer.frameLength == 0 { break }
      try output.write(from: buffer)
      done += AVAudioFramePosition(buffer.frameLength)
      job.progress(Double(done) / Double(length))
    }
  }

  private static func nativeGIF(_ s: Source, _ out: URL, _ job: Job) throws {
    let asset = AVURLAsset(url: s.url)
    let seconds = try job.wait { try await asset.load(.duration).seconds }
    guard seconds.isFinite, seconds > 0 else { throw Failure("\(s.name) has no video in it.") }
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: 640, height: 640)
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 24)
    let count = max(1, Int(seconds * 12))
    guard let gif = CGImageDestinationCreateWithURL(out as CFURL, "com.compuserve.gif" as CFString, count, nil) else { throw Failure("Mold couldn't create the GIF.") }
    CGImageDestinationSetProperties(gif, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
    for i in 0..<count {
      try job.check()
      let time = CMTime(seconds: Double(i) / 12, preferredTimescale: 600)
      let image = try job.wait { try await generator.image(at: time).image }
      CGImageDestinationAddImage(gif, image, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1.0 / 12]] as CFDictionary)
      job.progress(Double(i) / Double(count))
    }
    guard CGImageDestinationFinalize(gif) else { throw Failure("Mold couldn't create the GIF.") }
  }
}
