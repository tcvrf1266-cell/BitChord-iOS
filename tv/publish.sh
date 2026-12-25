#!/bin/bash
# Signs an APK with our key and adds it to the `tv` release, unless that version is already there.
#   TV_KEYSTORE=<the keystore in base64> TV_KEYSTORE_PASSWORD=... tv/publish.sh <apk>
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
apk=$1; tag=tv; signer=576b835d45a47c9438bd3e72cad95d1f4497e17d649c265af6e1c413e3cedda6
[ -n "${TV_KEYSTORE:-}" ] || { echo "::notice::No signing key in the secrets: nothing published."; exit 0; }
tools=$(ls -d "$ANDROID_HOME"/build-tools/* | sort -V | tail -1)
version=$("$tools/aapt2" dump badging "$apk" | sed -nE "s/^package:.* versionName='([^']+)'.*/\1/p")
name="BitChordPlusTV-v$version.apk"
if gh release view "$tag" --json assets --jq '.assets[].name' 2>/dev/null | grep -qx "$name"; then
  echo "::notice::$name is already published."; exit 0
fi
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
(umask 077; printf %s "$TV_KEYSTORE" | base64 -d > "$work/key.jks")
"$tools/apksigner" sign --ks "$work/key.jks" --ks-pass env:TV_KEYSTORE_PASSWORD --out "$work/$name" "$apk"
# The wrong key would make an APK that no TV accepts as an update.
"$tools/apksigner" verify --print-certs "$work/$name" | grep -q "$signer"
gh release view "$tag" >/dev/null 2>&1 ||
  gh release create "$tag" --latest=false --target "$GITHUB_SHA" --title "BitChord Plus TV" --notes-file "$here/release-notes.md"
old=$(gh release view "$tag" --json assets --jq '.assets[].name' | grep '^BitChordPlusTV-v' || true)
# The app reads its updates from the name with the version; the other name keeps one link to type.
cp "$work/$name" "$work/BitChordPlusTV.apk"
gh release upload "$tag" "$work/$name" "$work/BitChordPlusTV.apk" --clobber
for asset in $old; do gh release delete-asset "$tag" "$asset" --yes; done
echo "Published $name" >> "$GITHUB_STEP_SUMMARY"
