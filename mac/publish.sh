#!/bin/bash
# Puts a disk image on the `mac` release, where the app looks for its updates, and takes the old one off.
#   mac/publish.sh <image>
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
file=$1; name=$(basename "$file"); tag=mac
gh release view "$tag" >/dev/null 2>&1 ||
  gh release create "$tag" --latest=false --target "$GITHUB_SHA" --title "BitChord Plus Mac" --notes-file "$here/release-notes.md"
gh release edit "$tag" --notes-file "$here/release-notes.md"
old=$(gh release view "$tag" --json assets --jq '.assets[].name' | grep '^BitChordPlusMac-' | grep -vx "$name" || true)
# The app reads its updates from the name with the version; the other name keeps one link to share.
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
cp "$file" "$work/BitChordPlusMac.dmg"
gh release upload "$tag" "$file" "$work/BitChordPlusMac.dmg" --clobber
for asset in $old; do gh release delete-asset "$tag" "$asset" --yes; done
echo "Published $name" >> "$GITHUB_STEP_SUMMARY"
