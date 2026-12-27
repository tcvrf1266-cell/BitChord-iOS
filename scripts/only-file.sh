#!/bin/bash
# Leaves one file on a release: every other one goes, copies under another name included.
#   scripts/only-file.sh <release> <file name>
# The apps read their update, version and all, from that file's name. Up to 27 December 2026 the same
# file was there under four names, which left whoever opened the page guessing which one to take.
set -euo pipefail
tag=$1; keep=$2
all=$(gh release view "$tag" --json assets --jq '.assets[].name')
# Never the last one: a release with nothing on it is worse than one with too much.
grep -qxF "$keep" <<< "$all" || { echo "::error::$keep is not on the $tag release."; exit 1; }
{ grep -vxF "$keep" <<< "$all" || true; } | while read -r file; do gh release delete-asset "$tag" "$file" --yes < /dev/null; done
