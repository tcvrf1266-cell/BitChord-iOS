#!/bin/zsh
# Build the Release IPAs for testers to sideload, ad-hoc signed with their entitlements so the
# sideloader re-signs them with the tester's own certificate and remaps the shared app group. No
# Apple Developer account is needed here. Two files, the same app:
#   build/BitChord-<version>-<build>-full.ipa  the app with its Lock Screen widget and share
#       extension, for a paid or enterprise certificate (Feather, ESign, Sideloadly with a paid
#       account, TrollStore)
#   build/BitChord-<version>-<build>-lite.ipa  the app alone, for AltStore or SideStore with a free
#       Apple ID: a free account gets 10 App IDs a week and each extension would use one more
#   scripts/make-ipa.sh
# JOBS=n caps parallel compile jobs (default 3); DERIVED picks the derived-data folder, which CI
# keeps between runs so an unchanged module isn't compiled again.
set -euo pipefail
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
cd "$(dirname "$0")/.."

DERIVED=${DERIVED:-.derived-release}
# No index store and no dSYM: neither ships in the IPA, and both cost build time.
xcodebuild build -workspace BitChord.xcworkspace -scheme BitChord -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath "$DERIVED" -jobs "${JOBS:-3}" -quiet \
  -skipPackagePluginValidation -skipMacroValidation ${=XCB_EXTRA:-} \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
  COMPILER_INDEX_STORE_ENABLE=NO DEBUG_INFORMATION_FORMAT=dwarf

APP="$DERIVED/Build/Products/Release-iphoneos/BitChord.app"
[ -d "$APP" ] || { echo "no app at $APP" >&2; exit 1; }
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Info.plist")
BUILD=$(/usr/libexec/PlistBuddy -c "Print CFBundleVersion" "$APP/Info.plist")
# Which CI run made this IPA, for the diagnostic log's first line (TrackLog.buildDescription).
# After the build, so the compiled products and their cache are untouched; before signing.
if [ -n "${BITCHORD_BUILD_STAMP:-}" ]; then
  /usr/libexec/PlistBuddy -c "Delete :BitChordBuildStamp" "$APP/Info.plist" 2>/dev/null || true
  /usr/libexec/PlistBuddy -c "Add :BitChordBuildStamp string $BITCHORD_BUILD_STAMP" "$APP/Info.plist"
fi

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
mkdir -p build
rm -f build/*.ipa(N)

# make_ipa <variant> <with extensions: yes|no>
make_ipa() {
  local variant=$1 extensions=$2
  local root="$STAGE/$variant"
  mkdir -p "$root/Payload"
  cp -R "$APP" "$root/Payload/"
  local staged="$root/Payload/BitChord.app"
  [ "$extensions" = yes ] || rm -rf "$staged/PlugIns"

  # Inside out: embedded frameworks, then each extension with its entitlements, then the app.
  find "$staged" -name "*.framework" -type d -prune | while read -r fw; do
    codesign --force --sign - --timestamp=none "$fw"
  done
  if [ "$extensions" = yes ]; then
    codesign --force --sign - --timestamp=none --entitlements App/Config/BitChordWidget.entitlements \
      "$staged/PlugIns/BitChordWidgetExtension.appex"
    codesign --force --sign - --timestamp=none --entitlements App/Config/BitChordShare.entitlements \
      "$staged/PlugIns/BitChordShareExtension.appex"
  fi
  codesign --force --sign - --timestamp=none --entitlements App/Config/BitChord.entitlements "$staged"

  local out="build/BitChord-$VERSION-$BUILD-$variant.ipa"
  (cd "$root" && zip -qry - Payload) > "$out"
  echo "$out ($(du -h "$out" | cut -f1))"
  scripts/verify-ipa.sh "$out" "$extensions"
}

make_ipa full yes
make_ipa lite no
