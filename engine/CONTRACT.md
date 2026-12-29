# Mold engine contract (v1)

The engine is a self-contained SwiftPM package in `engine/`, plus one Rust
helper program. `./build.sh` builds both and `./test.sh` runs the tests. There are two ways in, with the same behaviour:

- **`MoldEngine` library** (use this from the app: in-process, no launch cost)
- **`mold-cli` command line tool** (scripts, tests, or a non-Swift caller)

## Using the library

```swift
// Package.swift
dependencies: [.package(path: "engine")]
// target
dependencies: [.product(name: "MoldEngine", package: "engine")]
```

```swift
import MoldEngine

public struct Target: Codable, Hashable, Identifiable, Sendable {
  public let id: String        // "png", "tar.gz", "folder": pass this to convert
  public let title: String     // "PNG", "Extract to folder"
  public let group: Group      // slice of the wheel
}

public enum Group: String, Codable, CaseIterable, Sendable {
  case image, document, data, audio, video, archive, font, model, subtitle
}

public struct Options: Codable, Sendable {
  public var quality: Double   // 0...1, default 0.85. Lossy images, audio and video
  public var combine: Bool     // default false. With target "pdf": merge everything into one PDF
}

public enum Event: Sendable {
  case started(source: URL)
  case progress(source: URL, fraction: Double)          // 0...1; only for long jobs
  case finished(source: URL, outputs: [URL])            // one or more files, or one folder
  case failed(source: URL, message: String)             // message can be shown to a person
  case done(succeeded: Int, failed: Int)                // always last, unless cancelled
}

public enum Mold {
  /// Formats that EVERY given file can become. Fast (reads a few bytes per
  /// file) but may do disk work: call it off the main thread.
  public static func targets(for files: [URL]) -> [Target]

  /// Starts at once. Stop iterating (or cancel the task) to cancel the work.
  public static func convert(_ files: [URL], to target: String, into folder: URL,
                             options: Options = Options()) -> AsyncStream<Event>
}
```

## Bringing files to a size

```swift
public enum Size { case bytes(Int), width(Int), height(Int), percent(Double) }

extension Mold {
  /// nil when the file can't be brought to a size. Call it off the main thread.
  public static func measure(_ file: URL) -> Measure?
  /// The same for many files, several at a time.
  public static func measure(_ files: [URL]) -> [Measure?]
  /// Saves a copy in the file's own format. Same events and guarantees as `convert`.
  public static func resize(_ files: [URL], to size: Size, into folder: URL, options: Options = Options()) -> AsyncStream<Event>
}
```

`Measure` has the file's `bytes`, `width` and `height`, whether `canLimitBytes` and `canScale` hold for it,
`smallestBytes` and `longestSide`. Check both flags: lossless audio has a measure with both of them false.

| Files | Limit the bytes | Width, height, percent |
| --- | --- | --- |
| JPEG, HEIC, AVIF, JPEG 2000 | yes: lower quality first, then fewer pixels | yes |
| PNG, GIF, TIFF, BMP, TGA, OpenEXR, WebP, JPEG XL | yes: fewer pixels | yes |
| PDF | yes: its pictures are saved again as JPEG with fewer pixels | no |
| MP4, M4V, MOV, MKV, WebM, AVI, WMV, MPEG-2, FLV, MPEG-TS | yes, with FFmpeg | yes, with FFmpeg |
| MP3, M4A and AAC, OGG and Opus, WMA, AC-3 | yes, with FFmpeg | no |
| WAV, FLAC, AIFF, CAF, Apple Lossless and other lossless audio | no | no |

`measure` returns nil for everything else: ICO, ICNS, PSD, SVG and raw photos, animated WebP and JPEG XL,
documents, data, archives, folders, fonts, 3D and subtitles.
Without FFmpeg it also returns nil for video and for audio that isn't lossless.

- Proportions are always kept. A given width decides the height, and the other way round.
- Width and height are as seen, after a photo's rotation. The rotation is then in the pixels.
- Video needs even numbers, so a width of 1081 gives 1080. The file name still says 1081. At least 16 pixels.
- `bytes` is a limit for each file, never a total. A file already under it is copied unchanged, and so is
  a file that already has the given width or height.
- A file that can't get under the limit fails, with a message that says how small it can get.
- `smallestBytes` is 0 for images and PDFs: only trying can tell. For audio and video it is an estimate from
  the duration, and a limit under it fails at once.
- `longestSide` is what the format can store, or less when more would take too much memory: 200 million pixels
  for all frames together. A larger size fails with a message.
- A limited video gets fewer pixels, at most 30 frames per second and thinner sound when the limit asks for it.
  ProRes becomes HEVC inside the same MOV.
- A PDF keeps its text, links, chapters, notes, form fields and title. Attached files, page labels and
  accessibility tags are lost, because macOS doesn't write them. A signature stops being valid.
  Transparent pictures in it get fewer pixels but stay lossless.
- A PDF with a password has a measure, and fails with a message that says what to do.
- The result has the size behind its name: `photo under 25 MB.jpg`, `photo 1080px wide.jpg`,
  `photo 720px tall.jpg`, `photo 50%.jpg`.

## Command line

```
mold-cli targets <files...>
  {"targets":[{"id":"png","title":"PNG","group":"image"}, ...]}

mold-cli convert <files...> --to <id> --out <dir> [--quality 0.85] [--combine]
  {"event":"started","source":"/a/b.heic"}
  {"event":"progress","source":"/a/b.heic","fraction":0.4}
  {"event":"finished","source":"/a/b.heic","outputs":["/out/b.png"]}
  {"event":"failed","source":"/a/c.heic","message":"..."}
  {"event":"done","succeeded":1,"failed":1}

mold-cli measure <files...>
  {"files":[{"source":"/a/b.jpg","resizable":true,"bytes":2400000,"width":4032,"height":3024,
    "canLimitBytes":true,"canScale":true,"smallestBytes":0,"longestSide":16329}, {"source":"/a/c.txt","resizable":false}]}

mold-cli resize <files...> --out <dir> [--quality 0.85] and one of
    --max-bytes N | --width N | --height N | --percent N
  the same events as convert
```

Paths in the JSON are absolute. Exit code: 0 all succeeded, 1 something
failed, 2 bad arguments. SIGINT and SIGTERM cancel cleanly.

## Guarantees

- Sources are only read. Nothing is ever overwritten: `photo.png` becomes
  `photo 2.png` when the name is taken.
- Output appears only when complete. A failed or cancelled job leaves no
  partial file behind.
- One bad file does not stop the others. Files run in parallel, so events for
  different sources interleave.
- No network access.
- A file's own format is not offered as a target.
- `targets` lists the formats of the file's own kind first. The wheel relies on it.
- `targets` only lists what this Mac can do right now, including whether FFmpeg
  was found.

## Several files at once

- Archive targets (`zip`, `tar.gz`, ...) with ordinary files or folders: all
  inputs go into ONE archive. The events use the first file as `source`.
- Archive targets with archive inputs: each archive is repacked separately.
- `pdf` with `combine`: one merged PDF, same event rule.
- Everything else: one result per input.

## Sandbox

Build the app **without** App Sandbox. The engine runs system tools
(`/usr/bin/textutil`, `/usr/bin/bsdtar`) and, when present, FFmpeg. Sandboxed
child processes do not inherit access to files the person picked.

## Helper programs

**`mold-rust`** ships with the app: copy `rust/target/release/mold-rust` to
`Contents/Helpers/mold-rust` and sign it before the app. Lookup order:
`$MOLD_RUST`, `Contents/Helpers/mold-rust`, then Cargo's output folder during
development.

**FFmpeg** is optional and not bundled. Lookup order: `$MOLD_FFMPEG`,
`Contents/Helpers/ffmpeg`, `/opt/homebrew/bin`, `/usr/local/bin`. `ffprobe`
must sit beside it.

When either is missing, the formats that need it disappear from `targets` and
everything else keeps working. Don't hardcode the list of targets.
