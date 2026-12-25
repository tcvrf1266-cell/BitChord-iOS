#!/bin/bash
# Adds an installer to the `pc` release, unless that version is already there.
#   pc/publish.sh <installer>
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
file=$1; name=$(basename "$file"); tag=pc
if gh release view "$tag" --json assets --jq '.assets[].name' 2>/dev/null | grep -qx "$name"; then
  echo "::notice::$name is already published."; exit 0
fi
gh release view "$tag" >/dev/null 2>&1 ||
  gh release create "$tag" --latest=false --target "$GITHUB_SHA" --title "BitChord Plus PC" --notes-file "$here/release-notes.md"
gh release edit "$tag" --notes-file "$here/release-notes.md"
old=$(gh release view "$tag" --json assets --jq '.assets[].name' | grep '^BitChordPlusPC-.*\.exe$' || true)
# The app reads its updates from the name with the version; the other name keeps one link to share.
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
cp "$file" "$work/BitChordPlusPC.exe"
gh release upload "$tag" "$file" "$work/BitChordPlusPC.exe" --clobber
for asset in $old; do gh release delete-asset "$tag" "$asset" --yes; done
echo "Published $name" >> "$GITHUB_STEP_SUMMARY"
