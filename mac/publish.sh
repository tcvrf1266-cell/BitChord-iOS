#!/bin/bash
# Puts a disk image on the `mac` release, where the app looks for its updates, and takes the old one off.
#   mac/publish.sh <image>
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
file=$1; name=$(basename "$file"); tag=mac
gh release view "$tag" >/dev/null 2>&1 ||
  gh release create "$tag" --latest=false --target "$GITHUB_SHA" --title "BitChord per Mac" --notes-file "$here/release-notes.md"
old=$(gh release view "$tag" --json assets --jq '.assets[].name' | grep -E '^BitChord(Plus)?Mac-' | grep -vx "$name" | grep -vx "BitChordPlusMac-${name#BitChordMac-}" || true)
# The app reads its updates from the name with the version; the other name keeps one link to share.
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
# Before 2.0 the app was called BitChord Plus: its link stays good, and a copy under the name those
# versions look for tells them of this one.
version=${name#BitChordMac-}
for copy in BitChordMac.dmg BitChordPlusMac.dmg "BitChordPlusMac-$version"; do cp "$file" "$work/$copy"; done
gh release upload "$tag" "$file" "$work"/*.dmg --clobber
for asset in $old; do gh release delete-asset "$tag" "$asset" --yes; done
# Its notes link to the source it was built from.
source=$("$here/../scripts/tag-version.sh" "mac-v${version%.dmg}")
sed -E "s#/(tree|blob)/main/#/\1/$source/#g" "$here/release-notes.md" > "$work/notes.md"
gh release edit "$tag" --title "BitChord per Mac" --notes-file "$work/notes.md"
echo "Published $name" >> "$GITHUB_STEP_SUMMARY"
