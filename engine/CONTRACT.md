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
  public var combine: Bool     // default false. With target "pdf": everything into one PDF, in the order given
}

public struct FileInfo: Hashable, Sendable {
  public let group: Group?     // nil for a folder, and for a file the engine doesn't know
  public let isFolder: Bool
  public let targets: [Target] // the file's own kind first
  public let canCombine: Bool  // it can go into one PDF with other files
  public let measure: Measure? // nil when it can't be brought to a size
}

public struct Request: Hashable, Sendable {
  public var files: [URL]
  public var target: String    // the id of a Target
  public var combine: Bool     // default false. With target "pdf": these files into one PDF, in the order given
  public var size: Size?       // default nil. Brings the files to a size instead, and ignores the target
}

public enum Event: Sendable {
  case started(source: URL)
  case progress(source: URL, fraction: Double)          // 0...1; only for some jobs
  case finished(source: URL, outputs: [URL])            // one or more files, or one folder
  case failed(source: URL, message: String)             // message can be shown to a person. For `combine`, source is the file to blame
  case done(succeeded: Int, failed: Int)                // always last, unless cancelled
}

public enum Mold {
  /// What each file is and can become: one answer for each file, in the same order.
  /// Fast (reads a few bytes per file, many files at a time) but does disk work:
  /// call it off the main thread.
  public static func inspect(_ files: [URL]) -> [FileInfo]

  /// Formats that EVERY given file can become. Also for off the main thread.
  public static func targets(for files: [URL]) -> [Target]

  /// Whether the files can become one PDF: two or more, each a PDF or able to become one.
  /// Costs the same as `targets`.
  public static func canCombine(_ files: [URL]) -> Bool

  /// Several formats in one conversion. Starts at once. Stop iterating (or cancel
  /// the task) to cancel the work.
  public static func convert(_ requests: [Request], into folder: URL,
                             quality: Double = 0.85) -> AsyncStream<Event>

  /// The same with a single request.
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
| PDF | yes: packed tighter first, then its pictures are saved again as JPEG with fewer pixels | no |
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
- `smallestBytes` is 0 for images and for PDFs over 5 MB: only trying can tell. Smaller PDFs are tried while
  measuring. It is never above `bytes`, and equal to it when the file can't get smaller. For audio and video it is an estimate from
  the duration, and a limit under it fails at once.
- `longestSide` is what the format can store, or less when more would take too much memory: 200 million pixels
  for all frames together. A larger size fails with a message.
- A limited video gets fewer pixels, at most 30 frames per second and thinner sound when the limit asks for it.
  ProRes becomes HEVC inside the same MOV.
- A PDF keeps its text, links, chapters, notes, form fields and title. Nothing at all is lost while packing it
  tighter is enough. After that it loses what only the program that made it reads (such as Illustrator's own
  copy of a drawing), then detail in its pictures, then the tags for screen readers. Only when all of that
  isn't enough does macOS draw it again, which also drops attached files and page labels.
  A signature stops being valid. Transparent pictures in it get fewer pixels but stay lossless.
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
  `photo 2.png` when the name is taken, also by another file of the same
  conversion.
- Output appears only when complete. A failed or cancelled job leaves no
  partial file behind.
- One bad file does not stop the others. Files run in parallel, so events for
  different sources interleave.
- No network access.
- A file's own format is not offered as a target. PDFs can still be combined: ask `canCombine`, not `targets`.
- `targets` lists the formats of the file's own kind first. The wheel relies on it.
- `targets` only lists what this Mac can do right now, including whether FFmpeg
  was found.

## Several files at once

A request is split into **jobs**. Each job gives one result:

- Archive targets (`zip`, `tar.gz`, ...) with ordinary files or folders: all of
  them go into ONE archive, which is one job.
- Archive targets with archive inputs: each archive is repacked separately.
- `pdf` with `combine` and two or more files: one PDF, "<first file's name> merged.pdf",
  which is one job. See below. With one file, `combine` changes nothing.
- Everything else: one job for each input. That goes for a request with a size too.

Each request follows these rules by itself, so two requests for `zip` make two
archives. All requests share one queue: the number of jobs that run at the same
time doesn't depend on the number of requests. It is the number of processor
cores, 4 when any request has a size, or 2 when any of the files is a video.

## Counting finished work

- Every job sends `started`, then any number of `progress`, then exactly one
  `finished` or `failed`. A job that is cut off by cancelling sends neither, and
  a job that never began sends nothing at all.
- So finished work is the number of `finished` and `failed` events. Don't count
  outputs or files: ten files in one ZIP are one job.
- The number of jobs in a request with files:
  - `pdf` with `combine`: 1
  - archive targets other than `folder`: the number of inputs whose `group` is
    `archive`, plus 1 if there are any other inputs
  - everything else: the number of files
- `source` is a URL exactly as it was given. For an archive it is the first
  input that isn't an archive itself, and for one PDF the first input. Only
  `failed` for one PDF can name another file of the job: the one to blame.
- When one file of an archive or one PDF can't be read, the whole job fails.
  For an archive the message names the file at fault, which may not be the `source`.
- `source` tells jobs apart only if no file is given twice.
- `progress` never goes down within a job. Many jobs send none: archives never
  do, and neither do most small conversions. It can reach 1 before `finished`.
  For one PDF it covers all the pages together.
- `done` counts jobs. It is sent once, after all requests, and not after
  cancelling: then the stream just ends.

## Combining into one PDF

- Takes any mix of PDFs, pictures, documents, tables and comics, in exactly the
  order of the array. A file that is in the list twice is in the PDF twice.
- `started`, `progress` and `finished` use the first file as `source`. `failed`
  uses the file to blame, or the first one when no file is (a full disk).
- One bad file stops the whole job and nothing is saved. A PDF that needs a
  password counts as bad, and is found before the slow work starts.
- PDF pages keep their size, turn, crop, links and form fields. A field whose
  name an earlier file already uses gets a number ("name 2"), so forms don't
  share their answers.
- A picture's page has the picture's shape and is as large as fits the paper,
  on its side for a wide picture. The paper is the first page of the first PDF,
  or Letter or A4 (by region) without one. All pages of a TIFF are used, and
  only the first frame of an animation.
- Each file gets a bookmark with its name, holding the file's own bookmarks.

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
