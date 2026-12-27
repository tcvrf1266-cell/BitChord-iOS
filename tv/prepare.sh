#!/bin/bash
# The complete source of our TV app: the official commit in upstream.txt with our patches on top,
# and the test cases every device shares.
#   tv/prepare.sh <new folder>
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
dest=${1:?usage: tv/prepare.sh <new folder>}
commit=$(cat "$here/upstream.txt")
[ -e "$dest" ] && { echo "$dest already exists" >&2; exit 1; }
git init -q "$dest"
git -C "$dest" fetch -q --depth 1 https://github.com/TeamBitChord/BitChord.git "$commit"
git -C "$dest" checkout -q --detach FETCH_HEAD
for patch in "$here"/patches/*.patch; do
  echo "applying $(basename "$patch")"
  git -C "$dest" apply --index "$patch"
done
mkdir -p "$dest/tv/src/test/resources"
cp "$here/../BitChordKit/Tests/SourcesTests/Fixtures/same_recording.json" "$dest/tv/src/test/resources/"
