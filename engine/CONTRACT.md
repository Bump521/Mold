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

public enum Event: Sendable {
  case started(source: URL)
  case progress(source: URL, fraction: Double)          // 0...1; only for long jobs
  case finished(source: URL, outputs: [URL])            // one or more files, or one folder
  case failed(source: URL, message: String)             // message can be shown to a person. For `combine`, source is the file to blame
  case done(succeeded: Int, failed: Int)                // always last, unless cancelled
}

public enum Mold {
  /// Formats that EVERY given file can become. Fast (reads a few bytes per
  /// file) but may do disk work: call it off the main thread.
  public static func targets(for files: [URL]) -> [Target]

  /// Whether the files can become one PDF: two or more, each a PDF or able to become one.
  /// Costs the same as `targets`.
  public static func canCombine(_ files: [URL]) -> Bool

  /// Starts at once. Stop iterating (or cancel the task) to cancel the work.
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
  `photo 2.png` when the name is taken.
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

- Archive targets (`zip`, `tar.gz`, ...) with ordinary files or folders: all
  inputs go into ONE archive. The events use the first file as `source`.
- Archive targets with archive inputs: each archive is repacked separately.
- `pdf` with `combine` and two or more files: one PDF, "<first file's name> combined.pdf".
  See below. With one file, `combine` changes nothing.
- Everything else: one result per input.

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
