# Mold engine

Converts files on this Mac, with no network access. How to call it:
[CONTRACT.md](CONTRACT.md).

Swift drives Apple's own frameworks for images, PDF, text, audio and video.
A small Rust helper covers formats macOS doesn't know. FFmpeg, when installed,
adds the wide range of video and audio formats.

| Kind | Reads | Writes |
| --- | --- | --- |
| Image | JPEG, PNG, HEIC, WebP, AVIF, TIFF, GIF, BMP, JPEG 2000, JPEG XL, ICO, ICNS, PSD, TGA, EXR, SVG, camera RAW | the same except SVG and RAW (WebP and JPEG XL are lossless), PDF, text (OCR) |
| Document | PDF, Word, OpenDocument, RTF, HTML, Markdown, EPUB, text, web archive; PowerPoint text | PDF, Word, OpenDocument, RTF, HTML, Markdown, EPUB, text; PDF pages as images |
| Data | JSON, CSV, TSV, XLSX, XLS, XLSB, ODS, YAML, TOML, XML, plist, JSON Lines, SQLite, MessagePack, CBOR | all but XLS, XLSB, ODS and SQLite; also HTML, Markdown and PDF tables |
| Audio | MP3, M4A, WAV, FLAC, AIFF, CAF, OGG; more with FFmpeg | MP3, M4A, Apple Lossless, WAV, FLAC, AIFF, CAF; OGG, Opus, WMA, AC-3 with FFmpeg |
| Video | MP4, MOV, M4V; nearly everything with FFmpeg | MP4, HEVC, MOV, M4V, GIF, audio only; MKV, WebM, AVI, ProRes, WMV, MPEG-2, FLV, TS with FFmpeg |
| Archive | ZIP, 7z, TAR (gz, bz2, xz, zst), RAR, ISO, CAB, CPIO, XAR, LHA, CBZ, CBR | ZIP, 7z, TAR (gz, bz2, xz, zst), CBZ, ISO, CPIO |
| Font | TTF, OTF, WOFF, WOFF2 | the same |
| 3D | USD, OBJ, STL, PLY, Alembic, GLB, glTF | USD, OBJ, STL, PLY, Alembic |
| Subtitle | SRT, WebVTT, ASS, SBV | SRT, WebVTT, text |

## Known limits

- Not supported: Pages, Numbers, Keynote, MOBI, CAD files, PowerPoint output,
  locked or copy-protected files.
- Document conversions keep text, headings, lists, links and tables. Exact
  layout and fonts are lost, and images survive only from Word to HTML.
- PowerPoint gives its text only, not its slides.
- 3D conversions carry shapes, not always materials.
- Without FFmpeg, audio files lose their title and artist tags.
- YAML and TOML comments are dropped. Dates in TOML become text.
- PDF to Word recovers the text, not the page design.
- Combining PDFs ends their digital signatures, and a list field with several
  choices loses them.

## Licences

`mold-rust` has other people's code built in. Two parts carry conditions beyond
a copyright notice, so check both before publishing the program:

- The LAME MP3 encoder, through `mp3lame-encoder` and `mp3lame-sys`: LGPL
- The Symphonia audio decoders: MPL 2.0

The remaining crates use permissive licences such as MIT, Apache 2.0, BSD and
Zlib, most of which ask for their notices to be included. Exact versions are in
`rust/Cargo.lock`.
