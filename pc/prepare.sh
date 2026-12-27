#!/bin/bash
# The complete source of our app for the computer: the official commit in upstream.txt, our patches
# on top, then the files of our own in src/ and the test cases every device shares.
#   pc/prepare.sh <new folder>
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
dest=${1:?usage: pc/prepare.sh <new folder>}
commit=$(cat "$here/upstream.txt")
[ -e "$dest" ] && { echo "$dest already exists" >&2; exit 1; }
# Windows would otherwise turn the line endings around, and no patch would apply.
git -c core.autocrlf=false init -q "$dest"
git -C "$dest" config core.autocrlf false
git -C "$dest" fetch -q --depth 1 https://github.com/TeamBitChord/BitChord-PC.git "$commit"
git -C "$dest" checkout -q --detach FETCH_HEAD
for patch in "$here"/patches/*.patch; do
  echo "applying $(basename "$patch")"
  git -C "$dest" apply --index "$patch"
done
cp -R "$here/src/." "$dest/"
cp "$here/../BitChordKit/Tests/SourcesTests/Fixtures/same_recording.json" "$dest/app/src/data/match/"
