#!/bin/bash
# Builds Hop.app into build/Hop.app: compiles the Swift package as a
# universal (arm64 + x86_64) binary, bundles golink, and signs everything ad hoc.
#
# Usage: scripts/build-app.sh [debug|release]   (default: release)
set -euo pipefail

CONFIG="${1:-release}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/Hop.app"

"$ROOT/scripts/build-golink.sh"

# Build each architecture separately and merge with lipo. This works with
# either Xcode or just the Command Line Tools.
BINS=()
for arch in arm64 x86_64; do
  echo "Building Hop for $arch ($CONFIG)…"
  TRIPLE="$arch-apple-macosx13.0"
  swift build --package-path "$ROOT" --scratch-path "$ROOT/.build/$arch" -c "$CONFIG" --triple "$TRIPLE"
  BINS+=("$(swift build --package-path "$ROOT" --scratch-path "$ROOT/.build/$arch" -c "$CONFIG" --triple "$TRIPLE" --show-bin-path)/Hop")
done

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
lipo -create -output "$APP/Contents/MacOS/Hop" "${BINS[@]}"
cp "$ROOT/Hop/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/Hop/Resources/golink" "$APP/Contents/Resources/golink"

# Sign the nested binary first, then the app.
codesign --force --sign - "$APP/Contents/Resources/golink"
codesign --force --sign - "$APP"

echo "Built $APP"
