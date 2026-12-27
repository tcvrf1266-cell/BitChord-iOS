#!/bin/bash
# Puts ONNX Runtime 1.24.2 in Vendor/onnxruntime (see the manifest there for why it isn't a
# remote package any more): the Objective-C bindings from microsoft/onnxruntime's v1.24.2 tag,
# checked against the tree the Swift package carried, and the iOS xcframework from Microsoft's
# NuGet package of the same version. Safe to run again; does nothing once both are there.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=1.24.2
BINDINGS_TREE=4f2470ea4b95f32b759534719040b7a5bd35c7bb
DEST=Vendor/onnxruntime
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

if [ ! -d "$DEST/objectivec" ]; then
  git clone -q --depth 1 --branch "v$VERSION" --filter=blob:none --sparse \
    https://github.com/microsoft/onnxruntime "$WORK/ort"
  git -C "$WORK/ort" sparse-checkout set objectivec
  tree=$(git -C "$WORK/ort" rev-parse HEAD:objectivec)
  if [ "$tree" != "$BINDINGS_TREE" ]; then
    echo "objectivec at v$VERSION is $tree, expected $BINDINGS_TREE" >&2
    exit 1
  fi
  cp -R "$WORK/ort/objectivec" "$DEST/objectivec"
fi

if [ ! -d "$DEST/onnxruntime.xcframework" ]; then
  NUPKG="$WORK/ort.nupkg"
  curl -fsSL -o "$NUPKG" \
    "https://api.nuget.org/v3-flatcontainer/microsoft.ml.onnxruntime/$VERSION/microsoft.ml.onnxruntime.$VERSION.nupkg"
  echo "NuGet package: $(shasum -a 256 "$NUPKG" | cut -d' ' -f1)"
  unzip -Z1 "$NUPKG" | grep -iE '^runtimes/(ios|apple)' | head -20 || true
  # Shipped either as a zipped xcframework or as the xcframework's own folder.
  inner=$(unzip -Z1 "$NUPKG" | grep -iE '^runtimes/ios[^/]*/native/[^/]*onnxruntime[^/]*\.xcframework\.zip$' | head -1 || true)
  mkdir -p "$WORK/x"
  if [ -n "$inner" ]; then
    unzip -q "$NUPKG" "$inner" -d "$WORK/x"
    unzip -q "$WORK/x/$inner" -d "$WORK/x/fw"
  else
    unzip -q "$NUPKG" 'runtimes/ios*/native/*' -d "$WORK/x/fw"
  fi
  fw=$(find "$WORK/x/fw" -type d -name '*.xcframework' -prune | head -1)
  [ -n "$fw" ] || { echo "no xcframework in the NuGet package" >&2; exit 1; }
  cp -R "$fw" "$DEST/onnxruntime.xcframework"
  find "$DEST/onnxruntime.xcframework" -maxdepth 2 | head -20
fi
