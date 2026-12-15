#!/bin/bash
# Builds tailscale/golink at a pinned commit as a universal (arm64 + x86_64)
# macOS binary and copies it, with its license, to Hop/Resources.
#
# Patches in scripts/golink-patches/ are applied on top of the pinned commit.
#
# Skips the build when the binary already exists and was built from the
# same commit and patches (recorded in Hop/Resources/golink.commit).
#
# To bump golink: change GOLINK_COMMIT below and rebuild.
set -euo pipefail

GOLINK_REPO="https://github.com/tailscale/golink.git"
GOLINK_COMMIT="78bdb874445a45131d69395860f91a4502d0bd20"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DIR="${GOLINK_OUT_DIR:-$ROOT/Hop/Resources}"
OUT="$OUT_DIR/golink"
STAMP="$OUT_DIR/golink.commit"
LICENSE_OUT="$OUT_DIR/golink-LICENSE"
WORK="${GOLINK_WORK_DIR:-$ROOT/.build/golink-src}"
PATCHES=("$ROOT"/scripts/golink-patches/*.patch)
BUILD_ID="$GOLINK_COMMIT $(cat "${PATCHES[@]}" | shasum -a 256 | cut -c1-16)"

if [[ -x "$OUT" && -f "$LICENSE_OUT" && -f "$STAMP" && "$(cat "$STAMP")" == "$BUILD_ID" && "${1:-}" != "--force" ]]; then
  echo "golink $GOLINK_COMMIT already built at $OUT"
  exit 0
fi

# Xcode build phases run with a minimal PATH; find Go in common locations.
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin:/usr/local/go/bin"
command -v go >/dev/null || { echo "error: Go toolchain not found (brew install go)" >&2; exit 1; }
# golink often requires a newer Go than is installed; let Go fetch the
# exact toolchain golink's go.mod asks for.
export GOTOOLCHAIN=auto

if [[ ! -d "$WORK/.git" ]]; then
  rm -rf "$WORK"
  git clone --quiet "$GOLINK_REPO" "$WORK"
fi
git -C "$WORK" fetch --quiet origin "$GOLINK_COMMIT" 2>/dev/null || git -C "$WORK" fetch --quiet origin
git -C "$WORK" checkout --quiet --force --detach "$GOLINK_COMMIT"
for patch in "${PATCHES[@]}"; do
  echo "Applying $(basename "$patch")"
  git -C "$WORK" apply "$patch"
done

mkdir -p "$OUT_DIR" "$WORK/bin"
for arch in arm64 amd64; do
  echo "Building golink for darwin/$arch…"
  (cd "$WORK" && CGO_ENABLED=0 GOOS=darwin GOARCH=$arch \
    go build -trimpath -ldflags="-s -w" -o "bin/golink-$arch" ./cmd/golink)
done

lipo -create -output "$OUT" "$WORK/bin/golink-arm64" "$WORK/bin/golink-amd64"
chmod 755 "$OUT"
cp "$WORK/LICENSE" "$LICENSE_OUT"
echo "$BUILD_ID" > "$STAMP"
lipo -info "$OUT"
