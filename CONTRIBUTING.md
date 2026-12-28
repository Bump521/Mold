# Contributing to Mold

Bug reports, format requests and pull requests are welcome.

## Before you start

For anything bigger than a small fix, open an issue first so we can agree on the approach.

## Build and test

You need a Mac with Apple silicon, macOS 26, Xcode 26 or later, and [Rust](https://rustup.rs).

```sh
engine/build.sh                    # the engine and its Rust helper
app/script/build.sh                # app/dist/Mold.app
swift test --package-path engine
swift test --package-path app
```

Some media tests use FFmpeg from Homebrew.

## Where things are

- `app/Sources/MoldWheel` is the wheel: geometry, motion, drawing and input
- `app/Sources/Mold` is everything that touches the system: the menu bar, file dialogs, shortcuts, permissions and notifications
- `engine/` converts files. [engine/CONTRACT.md](engine/CONTRACT.md) describes what the app can rely on

## Pull requests

- Keep each one to a single change, and add a test when behavior changes.
- The wheel uses neutral greys. The only color is the green while converting.
- Call the kinds of file what the wheel calls them: Image, Document, Data, Audio, Video, Archive, Font, 3D and Subtitle.
- An error message says what went wrong and what to do about it, in one or two short, plain sentences.
- If you change `engine/rust/Cargo.lock`, run `python3 script/third-party-notices.py` and commit the result.

Contributions are released under the [MIT license](LICENSE).
