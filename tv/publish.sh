#!/bin/bash
# Signs an APK with our key and adds it to the `tv` release, unless that version is already there.
#   TV_KEYSTORE=<the keystore in base64> TV_KEYSTORE_PASSWORD=... tv/publish.sh <apk>
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
apk=$1; tag=tv; signer=4f1ce155f1ec20393d91246a564dc424cec37d8be7e3dafce022161da2ee3951
[ -n "${TV_KEYSTORE:-}" ] || { echo "::notice::No signing key in the secrets: nothing published."; exit 0; }
tools=$(ls -d "$ANDROID_HOME"/build-tools/* | sort -V | tail -1)
version=$("$tools/aapt2" dump badging "$apk" | sed -nE "s/^package:.* versionName='([^']+)'.*/\1/p")
name="BitChordTV-v$version.apk"
if gh release view "$tag" --json assets --jq '.assets[].name' 2>/dev/null | grep -qx "$name"; then
  echo "::notice::$name is already published."; exit 0
fi
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
(umask 077; printf %s "$TV_KEYSTORE" | base64 -d > "$work/key")
# The first two versions had another key. `signing-lineage` is that key's word for this one: with it
# they update without being uninstalled. Only Android 9 and later can read it, so the APK starts there.
"$tools/apksigner" sign --ks "$work/key" --ks-pass env:TV_KEYSTORE_PASSWORD \
  --lineage "$here/signing-lineage" --rotation-min-sdk-version 28 --min-sdk-version 28 \
  --v1-signing-enabled false --v2-signing-enabled false --v3-signing-enabled true \
  --out "$work/$name" "$apk"
# The wrong key would make an APK that no TV accepts as an update.
"$tools/apksigner" verify --min-sdk-version 28 --print-certs "$work/$name" | grep -q "$signer"
gh release view "$tag" >/dev/null 2>&1 ||
  gh release create "$tag" --latest=false --target "$GITHUB_SHA" --title "BitChord per TV" --notes-file "$here/release-notes.md"
old=$(gh release view "$tag" --json assets --jq '.assets[].name' | grep -E '^BitChord(Plus)?TV-v' || true)
# The app reads its updates from the name with the version; the other name keeps one link to type.
# Up to 1.12.0.13 the app was called "BitChord Plus" and looks for its update under that name.
plus="BitChordPlusTV-v$version.apk"
for copy in BitChordTV.apk "$plus" BitChordPlusTV.apk; do cp "$work/$name" "$work/$copy"; done
gh release upload "$tag" "$work/$name" "$work/BitChordTV.apk" "$work/$plus" "$work/BitChordPlusTV.apk" --clobber
# Its notes link to the source it was built from.
source=$("$here/../scripts/tag-version.sh" "tv-v$version")
sed -E "s#/(tree|blob)/main/#/\1/$source/#g" "$here/release-notes.md" > "$work/notes.md"
gh release edit "$tag" --title "BitChord per TV" --notes-file "$work/notes.md"
for asset in $old; do
  case $asset in "$name"|"$plus") ;; *) gh release delete-asset "$tag" "$asset" --yes ;; esac
done
echo "Published $name" >> "$GITHUB_STEP_SUMMARY"
