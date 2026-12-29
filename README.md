<div align="center">

<img src="docs/images/icon.png" width="128" alt="Mold app icon">

# Mold

**The file converter that opens around your cursor.**

Control-Option-click anywhere, pick a format, done.<br>
Mold runs entirely on your Mac.

[![Release](https://img.shields.io/github/v/release/Bump521/Mold?label=release&color=2ea44f)](https://github.com/Bump521/Mold/releases/latest)
[![License: MIT](https://img.shields.io/badge/license-MIT-555)](LICENSE)
![macOS 26 or later](https://img.shields.io/badge/macOS-26%20or%20later-555)
![Apple silicon](https://img.shields.io/badge/Apple%20silicon-required-555)

### [Download Mold for Mac](https://github.com/Bump521/Mold/releases/latest/download/Mold.dmg)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/demo-dark.gif">
  <img src="docs/images/demo-light.gif" width="640" alt="A Control-Option-click opens the Mold wheel around the cursor with the selected photo. WebP is picked, green fills the ring while the photo converts, and the ring pops with a few sparks when it is done">
</picture>

</div>

## What it does

- **One wheel.** It opens where your cursor is and closes when you're done.
- **Shows only what works.** Drop in files and Mold lists the formats all of them can become.
- **One file or hundreds.** Pick one format for all of them, or a different one for each file or kind.
- **Shrinks and stretches.** Resize brings photos and PDFs under a file size, and photos to a width or height. With [FFmpeg](#more-video-and-audio-formats) installed it works for video and compressed audio too.
- **Merges PDFs.** Put PDFs, images and documents in order around the wheel, and they become one PDF.
- **Many kinds of file.** Images, documents, data, audio, video, archives, fonts, 3D and subtitles.
- **Leaves your originals alone.** Results are new files, and nothing is ever overwritten.
- **Private.** Conversions happen on your Mac. Mold has no account and no tracking, and it doesn't use the network.
- **Made for macOS.** Built with SwiftUI and Apple's Liquid Glass, in light and dark.

## Install

You need a Mac with **Apple silicon** (M1 or later) and **macOS 26** or later.

1. [Download Mold.dmg](https://github.com/Bump521/Mold/releases/latest/download/Mold.dmg), open it, and drag Mold to Applications.
2. Open Mold. macOS blocks it the first time. Click **Done**, not Move to Trash.
3. Open **System Settings > Privacy & Security**, scroll down to **Security**, and click **Open Anyway** next to the message about Mold. The button is there for about an hour after you try to open the app.
4. The warning appears once more. Choose to open Mold, and enter your Mac password if macOS asks for it.

You do this once. Apple describes the same steps in [Safely open apps on your Mac](https://support.apple.com/102445).

> [!NOTE]
> **Why macOS blocks it:** Mold isn't notarized. Notarization is Apple's automated malware check, and it needs a paid Apple Developer account. Mold is signed with its own certificate instead, which macOS doesn't recognize. If you'd rather not approve it, you can read the code here and [build it yourself](#build-it-yourself).

### Permissions

| macOS asks for | Why | If you say no |
| --- | --- | --- |
| **Accessibility** | To catch Control-Option-click in any app, and stop that click from also reaching the app underneath | Open the wheel with Control-Command-M or the ring in the menu bar |
| **Control of Finder** | To read which files are selected, so the wheel opens with them | Drop, paste or choose files instead |
| **Notifications** | To tell you when files are converted while the wheel is closed | The ring in the menu bar still shows the progress |

To allow the click, turn on Mold in **System Settings > Privacy & Security > Accessibility**.

## Use the wheel

| To | Do this |
| --- | --- |
| Open it | Control-Option-click anywhere, or click the ring in the menu bar and choose **Open Wheel** |
| Add files | Select them in Finder before you open the wheel, drop them on it, or press Command-V to paste or Command-O to choose |
| Pick | Click a slice, press 1 to 8, or move with the arrow keys or Tab and press Return |
| Pick file by file | With several files, turn off **Apply to All** under the wheel or press A |
| Go back | Click the arrow in the hole or press Escape |
| Stop converting | Click the X in the hole, or press Escape or Command-Period |
| Close | Click outside the wheel or press Command-W |

In Finder you can also right-click a file and choose **Services > Convert with Mold**.

When your files are ready, **Show in Finder** and **Copy** give you the results, and **Convert Again** makes another format from the same files. If a file couldn't be converted, **Errors** shows a slice for it. Point at the slice to read the reason, or click **Copy List** to copy them all.

### Several files at once

**Apply to All** is on when you add several files, so one pick converts them all. Turn it off to pick for each file. The text under the wheel says which file it is. Turn it on again, and the next pick is for all the files that are left. **Skip** leaves a file out.

When the files are of different kinds, such as songs and photos, **By Kind** lets you pick once for each kind.

If you made more than one pick, the wheel shows them all before it starts. Click one to change it, then click **Convert**.

### Resize

Pick **Resize**, then a unit, then a number. The text under the wheel shows what you'll get, such as "Shrink to under 25 MB". **Other…** lets you type any number. Photos keep their proportions, and PDFs can only be brought under a file size. Video and compressed audio, such as MP3, need [FFmpeg](#more-video-and-audio-formats).

### Merge PDFs

Add PDFs, images or documents and pick **Merge PDF**. Drag the files around the wheel into the order you want, then click **Merge**.

### While it works

You can close the wheel while Mold works. The ring in the menu bar fills up, and a notification tells you when it's done. If you quit too early, the wheel asks you to quit again.

Results go to Downloads. Pick another folder with **Save To…**. In **Settings** (Command-Comma) you can choose another shortcut and open Mold at login, when only the ring appears.

<div align="center">
<table>
<tr>
<td><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/home-dark.png"><img src="docs/images/home-light.png" width="200" alt="The home wheel: Choose…, Paste, Quality, Settings, Save To…, Last File"></picture></td>
<td><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/formats-dark.png"><img src="docs/images/formats-light.png" width="200" alt="Choices for a photo: JPEG, PNG, WebP, AVIF, Document, Archive, Resize, More"></picture></td>
<td><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/converting-dark.png"><img src="docs/images/converting-light.png" width="200" alt="Green fills the ring while a file converts"></picture></td>
<td><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/done-dark.png"><img src="docs/images/done-light.png" width="200" alt="The finished wheel: Show in Finder, Copy, Convert Again, New Files"></picture></td>
</tr>
<tr align="center"><td>Open</td><td>Pick</td><td>Convert</td><td>Done</td></tr>
<tr>
<td><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/resize-dark.png"><img src="docs/images/resize-light.png" width="200" alt="Resize with the text Shrink to under 25 MB and sizes from 1 MB to 50 MB"></picture></td>
<td><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/merge-dark.png"><img src="docs/images/merge-light.png" width="200" alt="Six pictures and PDFs in numbered order around the wheel, with a Merge slice"></picture></td>
<td><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/several-dark.png"><img src="docs/images/several-light.png" width="200" alt="Formats for the second of five photos, with Apply to All turned off"></picture></td>
<td><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/review-dark.png"><img src="docs/images/review-light.png" width="200" alt="A review of five photos and the format picked for each, with a Convert slice"></picture></td>
</tr>
<tr align="center"><td>Resize</td><td>Merge PDFs</td><td>Pick file by file</td><td>Review</td></tr>
</table>
</div>

## Formats

| Kind | Opens | Saves |
| --- | --- | --- |
| Image | JPEG, PNG, HEIC, WebP, AVIF, TIFF, GIF, BMP, JPEG 2000, JPEG XL, ICO, ICNS, PSD, TGA, EXR, SVG, camera RAW | The same except SVG and RAW, plus PDF and text (OCR) |
| Document | PDF, Word, OpenDocument, RTF, HTML, Markdown, EPUB, text, web archive, PowerPoint (text only) | PDF, Word, OpenDocument, RTF, HTML, Markdown, EPUB, text |
| Data | JSON, CSV, TSV, XLSX, XLS, XLSB, ODS, YAML, TOML, XML, plist, JSON Lines, SQLite, MessagePack, CBOR | The same except XLS, XLSB, ODS and SQLite, plus HTML, Markdown and PDF tables |
| Audio | MP3, M4A, WAV, FLAC, AIFF, CAF, OGG | MP3, M4A, Apple Lossless, WAV, FLAC, AIFF, CAF |
| Video | MP4, MOV, M4V | MP4, HEVC, MOV, M4V, GIF, audio only |
| Archive | ZIP, 7z, TAR, RAR, ISO, CAB, CPIO, XAR, LHA, CBZ, CBR | ZIP, 7z, TAR, CBZ, ISO, CPIO |
| Font | TTF, OTF, WOFF, WOFF2 | The same |
| 3D | USD, OBJ, STL, PLY, Alembic, GLB, glTF | USD, OBJ, STL, PLY, Alembic |
| Subtitle | SRT, WebVTT, ASS, SBV | SRT, WebVTT, text |

Document conversions keep text, headings, lists, links and tables, but not the exact layout. Pages, Numbers, Keynote and copy-protected files aren't supported. The [engine notes](engine/README.md) list the other limits.

### More video and audio formats

MKV, WebM, AVI, OGG, Opus, ProRes, WMV and more, and **Resize** for video and compressed audio, need [FFmpeg](https://ffmpeg.org), a free tool that isn't included in Mold. With [Homebrew](https://brew.sh) installed, run this in Terminal, then quit and reopen Mold:

```sh
brew install ffmpeg
```

Mold finds it by itself and adds them to the wheel.

## Build it yourself

You need Xcode 26 or later and [Rust](https://rustup.rs).

```sh
git clone https://github.com/Bump521/Mold.git
cd Mold
engine/build.sh
app/script/build.sh
open app/dist/Mold.app
```

Your build isn't signed with Mold's certificate, so macOS asks for the Accessibility permission again after each rebuild.

- `app/` is the Mac app: the wheel, its motion and input, and the system parts.
- `engine/` does the conversions, in Swift with a small Rust helper. It also works [from the command line](engine/CONTRACT.md#command-line).

## Help and contributing

Found a bug, or missing a format? [Open an issue](https://github.com/Bump521/Mold/issues/new/choose). To change the code, start with [CONTRIBUTING.md](CONTRIBUTING.md). Report security problems [privately](SECURITY.md).

## License

Mold is released under the [MIT license](LICENSE). It includes open source components under their own licenses, among them the LAME MP3 encoder (LGPL) and the Symphonia audio decoders (MPL 2.0). See [THIRD-PARTY-NOTICES.txt](THIRD-PARTY-NOTICES.txt).
