#!/bin/sh
# Builds the whole engine: the Rust helper, then the Swift package.
# Uses the private toolchain in engine/.rust when there is one, else cargo
# from PATH.
set -e
cd "$(dirname "$0")"

if [ -x .rust/cargo/bin/cargo ]; then
  export RUSTUP_HOME="$PWD/.rust/rustup" CARGO_HOME="$PWD/.rust/cargo"
  PATH="$CARGO_HOME/bin:$PATH"
  export PATH
elif ! command -v cargo >/dev/null 2>&1; then
  echo "Mold's helper needs Rust, and cargo wasn't found." >&2
  echo "Install it from https://rustup.rs, open a new terminal and run this again." >&2
  exit 1
fi

# Keep this Mac's user name and folders out of the finished program. When two
# prefixes match, the later one wins, so the more specific one goes last.
sep="$(printf '\037')"
extra="--remap-path-prefix=$HOME=/home$sep--remap-path-prefix=$PWD=/mold"
export CARGO_ENCODED_RUSTFLAGS="${CARGO_ENCODED_RUSTFLAGS:+$CARGO_ENCODED_RUSTFLAGS$sep}$extra"
# The C flags are read as shell words, because folder names can hold spaces.
export CC_SHELL_ESCAPED_FLAGS=1
export CFLAGS="${CFLAGS:+$CFLAGS }'-ffile-prefix-map=$HOME=/home' '-ffile-prefix-map=$PWD=/mold'"

cargo build --release --locked --manifest-path rust/Cargo.toml
helper="rust/target/release/mold-rust"
if strings -a "$helper" | grep -qF "$HOME/"; then
  echo "$helper still contains a path from this Mac. Don't publish it." >&2
  exit 1
fi

swift build -c release
echo "Helper to ship in Mold.app/Contents/Helpers: engine/$helper"
