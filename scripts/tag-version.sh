#!/bin/bash
# Marks the commit a published version was built from with a plain git tag, such as tv-v2.0.21.
#   scripts/tag-version.sh <tag>
# Prints what names that source from now on: the tag, or the commit itself where no tag could be
# made. The version is out already when this runs, so it never fails: a missing tag only costs a warning.
# A tag that is there keeps its commit: the version was published from that one.
set -uo pipefail
tag=$1; repo="repos/$GITHUB_REPOSITORY"
if gh api "$repo/git/ref/tags/$tag" >/dev/null 2>&1 ||
  gh api -X POST "$repo/git/refs" -f "ref=refs/tags/$tag" -f "sha=$GITHUB_SHA" >/dev/null 2>&1; then
  echo "$tag"
else
  echo "::warning::No tag $tag on $GITHUB_SHA." >&2
  echo "$GITHUB_SHA"
fi
