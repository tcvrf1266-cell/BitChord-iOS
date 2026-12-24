#!/bin/zsh
# Compile everything the IPA contains, as fast as a full compile can be: the Debug configuration
# (no optimiser, each file compiled on its own so an unchanged one is reused from the build cache),
# no index store, no debug info, nothing signed or packaged. A pass here means the Release build
# compiles too, short of code behind `#if !DEBUG`.
#   scripts/check-build.sh
# JOBS=n caps parallel compile jobs (default 3); DERIVED picks the derived-data folder.
set -euo pipefail
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
cd "$(dirname "$0")/.."

DERIVED=${DERIVED:-.derived-check}
xcodebuild build -workspace BitChord.xcworkspace -scheme BitChord -configuration Debug \
  -destination 'generic/platform=macOS,variant=Mac Catalyst' -derivedDataPath "$DERIVED" -jobs "${JOBS:-3}" -quiet \
  -skipPackagePluginValidation -skipMacroValidation ${=XCB_EXTRA:-} \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
  COMPILER_INDEX_STORE_ENABLE=NO ENABLE_TESTABILITY=NO \
  SUPPORTS_MACCATALYST=YES DERIVE_MACCATALYST_PRODUCT_BUNDLE_IDENTIFIER=NO ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
  DEBUG_INFORMATION_FORMAT=dwarf GCC_GENERATE_DEBUGGING_SYMBOLS=NO
echo "compile check passed"
