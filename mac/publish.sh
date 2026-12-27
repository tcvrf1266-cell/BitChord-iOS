#!/bin/bash
# Puts a disk image on the `mac` release, where the app looks for its updates, and takes the old one off.
#   mac/publish.sh <image>
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
file=$1; name=$(basename "$file"); tag=mac
gh release view "$tag" >/dev/null 2>&1 ||
  gh release create "$tag" --latest=false --target "$GITHUB_SHA" --title "BitChord per Mac" --notes-file "$here/release-notes.md"
gh release upload "$tag" "$file" --clobber
"$here/../scripts/only-file.sh" "$tag" "$name"
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
version=${name#BitChordMac-}
# Its notes link to the source it was built from.
source=$("$here/../scripts/tag-version.sh" "mac-v${version%.dmg}")
sed -E "s#/(tree|blob)/main/#/\1/$source/#g" "$here/release-notes.md" > "$work/notes.md"
gh release edit "$tag" --title "BitChord per Mac" --notes-file "$work/notes.md"
echo "Published $name" >> "$GITHUB_STEP_SUMMARY"
