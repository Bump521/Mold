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

public struct FileInfo: Hashable, Sendable {
  public let group: Group?     // nil for a folder, and for a file the engine doesn't know
  public let isFolder: Bool
  public let targets: [Target] // the file's own kind first
}

public struct Request: Hashable, Sendable {
  public var files: [URL]
  public var target: String    // the id of a Target
  public var combine: Bool     // default false. With target "pdf": merge these files into one PDF
}

public enum Event: Sendable {
  case started(source: URL)
  case progress(source: URL, fraction: Double)          // 0...1; only for some jobs
  case finished(source: URL, outputs: [URL])            // one or more files, or one folder
  case failed(source: URL, message: String)             // message can be shown to a person
  case done(succeeded: Int, failed: Int)                // always last, unless cancelled
}

public enum Mold {
  /// What each file is and can become: one answer for each file, in the same order.
  /// Fast (reads a few bytes per file, many files at a time) but does disk work:
  /// call it off the main thread.
  public static func inspect(_ files: [URL]) -> [FileInfo]

  /// Formats that EVERY given file can become. Also for off the main thread.
  public static func targets(for files: [URL]) -> [Target]

  /// Several formats in one conversion. Starts at once. Stop iterating (or cancel
  /// the task) to cancel the work.
  public static func convert(_ requests: [Request], into folder: URL,
                             quality: Double = 0.85) -> AsyncStream<Event>

  /// The same with a single request.
  public static func convert(_ files: [URL], to target: String, into folder: URL,
                             options: Options = Options()) -> AsyncStream<Event>
}
```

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
- A file's own format is not offered as a target.
- `targets` lists the formats of the file's own kind first. The wheel relies on it.
- `targets` only lists what this Mac can do right now, including whether FFmpeg
  was found.

## Several files at once

A request is split into **jobs**. Each job gives one result:

- Archive targets (`zip`, `tar.gz`, ...) with ordinary files or folders: all of
  them go into ONE archive, which is one job.
- Archive targets with archive inputs: each archive is repacked separately.
- `pdf` with `combine`: one merged PDF, which is one job.
- Everything else: one job for each input.

Each request follows these rules by itself, so two requests for `zip` make two
archives. All requests share one queue: the number of jobs that run at the same
time doesn't depend on the number of requests. It is the number of processor
cores, or 2 when any of the files is a video.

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
  input that isn't an archive itself, and for a merged PDF the first input. The
  other files of that job are never named as a `source`.
- When one file of an archive or merged PDF can't be read, the whole job fails.
  The message names the file at fault, which may not be the `source`.
- `source` tells jobs apart only if no file is given twice.
- `progress` never goes down within a job. Many jobs send none: archives never
  do, and neither do most small conversions. It can reach 1 before `finished`.
  For a merged PDF it covers all the pages together.
- `done` counts jobs. It is sent once, after all requests, and not after
  cancelling: then the stream just ends.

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
