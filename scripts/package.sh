#!/bin/bash
# Builds a release Hop.app and zips it into dist/ for a GitHub release,
# then prints the version and SHA-256 the Homebrew cask needs.
#
# Usage: scripts/package.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/Hop.app"
DIST="$ROOT/dist"

"$ROOT/scripts/build-app.sh" release

VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")"
ZIP="$DIST/Hop-$VERSION.zip"

mkdir -p "$DIST"
rm -f "$ZIP"
# ditto keeps the bundle's symlinks, permissions and signatures intact.
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

echo
echo "version: $VERSION"
echo "sha256:  $(shasum -a 256 "$ZIP" | cut -d' ' -f1)"
echo "file:    $ZIP"
