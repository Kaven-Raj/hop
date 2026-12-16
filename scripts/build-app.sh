#!/bin/bash
# Builds Hop.app into build/Hop.app: compiles Hop as a universal
# (arm64 + x86_64) binary along with hop-forwarder, bundles golink and the
# setup scripts, and signs everything ad hoc.
#
# Calls swiftc directly rather than SwiftPM, so it works with either Xcode
# or just the Command Line Tools. Package.swift is kept for editor support.
#
# Usage: scripts/build-app.sh [debug|release]   (default: release)
set -euo pipefail

CONFIG="${1:-release}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/Hop.app"
OBJ="$ROOT/.build/app-$CONFIG"
MIN_MACOS="13.0"

case "$CONFIG" in
  release) OPT=(-O) ;;
  debug)   OPT=(-Onone -g -DDEBUG) ;;
  *) echo "usage: $0 [debug|release]" >&2; exit 64 ;;
esac

"$ROOT/scripts/build-golink.sh"

SDK="$(xcrun --sdk macosx --show-sdk-path)"
mkdir -p "$OBJ"
for arch in arm64 x86_64; do
  echo "Building Hop for $arch ($CONFIG)…"
  xcrun swiftc "${OPT[@]}" -parse-as-library -swift-version 5 \
    -target "$arch-apple-macos$MIN_MACOS" -sdk "$SDK" \
    "$ROOT"/Hop/*.swift -o "$OBJ/Hop-$arch"
  echo "Building hop-forwarder for $arch ($CONFIG)…"
  xcrun swiftc "${OPT[@]}" -swift-version 5 \
    -target "$arch-apple-macos$MIN_MACOS" -sdk "$SDK" \
    "$ROOT"/Forwarder/*.swift -o "$OBJ/hop-forwarder-$arch"
done

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
lipo -create -output "$APP/Contents/MacOS/Hop" "$OBJ/Hop-arm64" "$OBJ/Hop-x86_64"
lipo -create -output "$APP/Contents/Resources/hop-forwarder" \
  "$OBJ/hop-forwarder-arm64" "$OBJ/hop-forwarder-x86_64"
cp "$ROOT/Hop/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/Hop/Resources/golink" "$ROOT/Hop/Resources/golink-LICENSE" \
  "$ROOT/Hop/Resources/setup.sh" "$ROOT/Hop/Resources/teardown.sh" "$APP/Contents/Resources/"
cp "$ROOT/LICENSE" "$APP/Contents/Resources/LICENSE"
cp "$ROOT/Hop/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

# Sign the nested binaries first, then the app.
codesign --force --sign - "$APP/Contents/Resources/golink"
codesign --force --sign - "$APP/Contents/Resources/hop-forwarder"
codesign --force --sign - "$APP"

echo "Built $APP"
