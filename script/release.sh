#!/bin/bash
# Builds .release/Mold.dmg from the last commit, for publishing on GitHub.
# It builds a fresh copy, so nothing uncommitted can end up in a release.
# Needs the "Mold Signing" certificate.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
OUT="$ROOT/.release"
# Xcode's compiler, the one the tests run with, even when the command line tools are selected.
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
[ -z "$(git status --porcelain)" ] || { echo "error: commit or remove your changes first" >&2; exit 1; }

rm -rf "$OUT"
mkdir -p "$OUT/disk"
git clone --quiet "$ROOT" "$OUT/source"
if [ -d engine/.rust ]; then ln -s "$ROOT/engine/.rust" "$OUT/source/engine/.rust"; fi
"$OUT/source/engine/build.sh"
"$OUT/source/app/script/build.sh"
APP="$OUT/disk/Mold.app"
ditto "$OUT/source/app/dist/Mold.app" "$APP"
# The linker's debug notes hold this Mac's folder names. Removing them breaks the signature, so sign again.
strip -Sx "$APP/Contents/MacOS/Mold"
codesign --force --sign "Mold Signing" "$APP"

echo "Checking the app"
codesign --verify --deep --strict "$APP"
for PART in "$APP" "$APP/Contents/Helpers/mold-rust"; do
  SIGNATURE="$(codesign -dvv "$PART" 2>&1)"
  [[ "$SIGNATURE" == *"Authority=Mold Signing"* ]] ||
    { echo "error: $PART isn't signed with Mold Signing" >&2; exit 1; }
done
for FILE in LICENSE THIRD-PARTY-NOTICES.txt; do
  cmp "$FILE" "$APP/Contents/Resources/$FILE"
done
if grep -rqaF -e "$HOME" -e "/Users/$USER" "$APP"; then
  echo "error: the app contains a path from this Mac" >&2
  exit 1
fi

ln -s /Applications "$OUT/disk/Applications"
hdiutil create -quiet -volname Mold -srcfolder "$OUT/disk" -fs HFS+ -format UDZO "$OUT/Mold.dmg"
cd "$OUT"
shasum -a 256 Mold.dmg | tee Mold.dmg.sha256
/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Contents/Info.plist"
