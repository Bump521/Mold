#!/bin/sh
# Runs the engine tests with Apple's Command Line Tools (no Xcode needed).
cd "$(dirname "$0")"
# The program that runs the tests isn't near the helper, so it has to be told where that is.
export MOLD_RUST="${MOLD_RUST:-$PWD/rust/target/release/mold-rust}"
D="$(xcode-select -p)/Library/Developer"
exec swift test -Xswiftc "-F$D/Frameworks" -Xlinker "-F$D/Frameworks" -Xlinker -rpath -Xlinker "$D/Frameworks" -Xlinker -rpath -Xlinker "$D/usr/lib" "$@"
