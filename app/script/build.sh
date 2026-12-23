#!/bin/bash
# Builds app/dist/Mold.app. Usage: script/build.sh [debug|release] (default release)
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG="${1:-release}"
swift build -c "$CONFIG" --product Mold
BIN="$(swift build -c "$CONFIG" --show-bin-path)"
APP=dist/Mold.app
# Always signing with the same certificate keeps the Accessibility permission through updates.
# It is self-signed, lives in the login keychain and is used only for Mold.
IDENTITY="Mold Signing"
if ! security find-identity -p codesigning | grep -q "\"$IDENTITY\""; then
  echo "warning: no \"$IDENTITY\" certificate; macOS will ask for the Accessibility permission again" >&2
  IDENTITY=-
fi
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/Mold" "$APP/Contents/MacOS/Mold"
cp Config/Info.plist "$APP/Contents/Info.plist"
find "$BIN" -maxdepth 1 -name '*.bundle' -exec cp -R {} "$APP/Contents/Resources/" \;
# The icon. Open Config/Mold.icon in Icon Composer to change it. Compiling it needs Xcode.
xcrun --find actool >/dev/null 2>&1 || export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcrun actool Config/Mold.icon --compile "$APP/Contents/Resources" --app-icon Mold --platform macosx \
  --target-device mac --minimum-deployment-target 26.0 --output-partial-info-plist /dev/null --errors --warnings >/dev/null
[ -f "$APP/Contents/Resources/Assets.car" ] || { echo "error: the icon was not compiled" >&2; exit 1; }
# The engine's Rust helper. Without it Mold still works but offers fewer formats.
HELPER=../engine/rust/target/release/mold-rust
if [ -x "$HELPER" ]; then
  mkdir -p "$APP/Contents/Helpers"
  cp "$HELPER" "$APP/Contents/Helpers/mold-rust"
  codesign --force --sign "$IDENTITY" "$APP/Contents/Helpers/mold-rust"
else
  echo "warning: no Rust helper; run engine/build.sh first to include its formats" >&2
fi
for FILE in ../LICENSE ../THIRD-PARTY-NOTICES.txt; do
  if [ -f "$FILE" ]; then cp "$FILE" "$APP/Contents/Resources/"; fi
done
codesign --force --sign "$IDENTITY" "$APP"
echo "$PWD/$APP"
