#!/bin/bash
# Compiles the iPhone and iPad app for the Mac into .derived-mac.
#   mac/build.sh <Debug|Release> <processors> <folder for the log>
set -uo pipefail
cd "$(dirname "$0")/.."
configuration=$1 processors=$2 logs=$3
XCODE=$(ls -d /Applications/Xcode_*.app | sed -nE 's#.*/Xcode_([0-9.]+)\.app$#\1#p' | sort -V | tail -1)
export DEVELOPER_DIR="/Applications/Xcode_${XCODE}.app/Contents/Developer"
defaults write com.apple.dt.Xcode IDESkipPackagePluginFingerprintValidatation -bool YES
defaults write com.apple.dt.Xcode IDESkipMacroFingerprintValidation -bool YES
defaults write com.apple.dt.Xcode IDEBuildingContinueBuildingAfterErrors -bool YES
# Xcode offers the Mac only to targets that say so themselves.
grep -q SUPPORTS_MACCATALYST App/BitChord.xcodeproj/project.pbxproj ||
  sed -i '' 's/TARGETED_DEVICE_FAMILY = "1,2";/&SUPPORTS_MACCATALYST = YES;/' App/BitChord.xcodeproj/project.pbxproj
failed=0
xcodebuild build -workspace BitChord.xcworkspace -scheme BitChord -configuration "$configuration" \
  -destination 'generic/platform=macOS,variant=Mac Catalyst' -derivedDataPath .derived-mac \
  -skipPackagePluginValidation -skipMacroValidation \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
  COMPILER_INDEX_STORE_ENABLE=NO ENABLE_TESTABILITY=NO \
  SUPPORTS_MACCATALYST=YES DERIVE_MACCATALYST_PRODUCT_BUNDLE_IDENTIFIER=NO \
  ARCHS="$processors" ONLY_ACTIVE_ARCH=NO \
  DEBUG_INFORMATION_FORMAT=dwarf GCC_GENERATE_DEBUGGING_SYMBOLS=NO > "$logs/mac.log" 2>&1 || failed=1
# Every error once, with the file it is in, and what they are about.
grep -E ': (fatal )?error:|^(ld|error|clang): ?' "$logs/mac.log" | sed "s#$PWD/##" | sort -u > "$logs/errors.txt" || true
wc -l < "$logs/errors.txt"; head -150 "$logs/errors.txt"; tail -5 "$logs/mac.log"
exit "$failed"
