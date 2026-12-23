#!/bin/sh
# Runs the engine tests with Apple's Command Line Tools (no Xcode needed).
cd "$(dirname "$0")"
D="$(xcode-select -p)/Library/Developer"
exec swift test -Xswiftc "-F$D/Frameworks" -Xlinker "-F$D/Frameworks" -Xlinker -rpath -Xlinker "$D/Frameworks" -Xlinker -rpath -Xlinker "$D/usr/lib" "$@"
