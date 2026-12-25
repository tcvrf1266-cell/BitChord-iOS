#!/bin/bash
# Turns the compiled app into "BitChord Plus" for the Mac, with a name, an identity and a version
# of its own, signs it for this computer only (no paid certificate) and puts it in a disk image.
#   mac/package.sh <BitChord.app> <output folder>   prints the image's path
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
version=$(cat "$here/version")
out=$2; mkdir -p "$out"
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
app="$work/image/BitChord Plus.app"
mkdir "$work/image"; ditto "$1" "$app"
# An extension only runs when a team signed it.
rm -rf "$app/Contents/PlugIns"
info="$app/Contents/Info.plist"
set_() { /usr/libexec/PlistBuddy -c "Set :$1 $2" "$info" 2>/dev/null || /usr/libexec/PlistBuddy -c "Add :$1 $3 $2" "$info"; }
set_ CFBundleIdentifier com.music.bitchord.mac.plus string
set_ CFBundleName "BitChord Plus" string
set_ CFBundleDisplayName "BitChord Plus" string
set_ CFBundleShortVersionString "$version" string
# One window: every one would show the same page of the same player.
set_ UIApplicationSceneManifest:UIApplicationSupportsMultipleScenes false bool
# Names of the app in other languages would win over the one above.
find "$app/Contents/Resources" -name InfoPlist.strings -print -delete >&2
find "$app/Contents" \( -name '*.dylib' -o -name '*.framework' \) -prune -exec codesign --force --sign - {} \; >&2
codesign --force --sign - --entitlements "$here/../App/Config/BitChordMac.entitlements" "$app" >&2
codesign --verify --deep --strict "$app" >&2
lipo -archs "$app/Contents/MacOS/BitChord" >&2
ln -s /Applications "$work/image/Applications"
image="$out/BitChordPlusMac-$version.dmg"
hdiutil create -quiet -ov -volname "BitChord Plus" -srcfolder "$work/image" -format ULFO "$image" >&2
echo "$image"
