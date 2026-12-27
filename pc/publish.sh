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
  gh release create "$tag" --latest=false --target "$GITHUB_SHA" --title "BitChord per Windows" --notes-file "$here/release-notes.md"
gh release upload "$tag" "$file" --clobber
"$here/../scripts/only-file.sh" "$tag" "$name"
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
version=${name#BitChordPC-}; version=${version%%-*}
# Its notes link to the source it was built from.
source=$("$here/../scripts/tag-version.sh" "pc-v$version")
sed -E "s#/(tree|blob)/main/#/\1/$source/#g" "$here/release-notes.md" > "$work/notes.md"
gh release edit "$tag" --title "BitChord per Windows" --notes-file "$work/notes.md"
echo "Published $name" >> "$GITHUB_STEP_SUMMARY"
