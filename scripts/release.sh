#!/bin/bash
# Releases Hop: bumps the version, builds and checks the zip, publishes a
# GitHub release, and points the Homebrew cask in Kaven-Raj/homebrew-hop at it.
#
# Usage: scripts/release.sh <version> [notes] [--dry-run]
#   scripts/release.sh 0.2.2 "Adds an app icon."
#   scripts/release.sh 0.2.2 --dry-run   # build and check the zip only; publishes nothing
#
# The notes become the first line of the release notes, above the install steps.
set -euo pipefail

REPO="Kaven-Raj/hop"
TAP_REPO="Kaven-Raj/homebrew-hop"
CASK="Casks/hop.rb"

VERSION=""; NOTES=""; DRY_RUN=false
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=true ;;
    *) if [[ -z "$VERSION" ]]; then VERSION="$arg"; else NOTES="$arg"; fi ;;
  esac
done
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "usage: $0 <version like 1.2.3> [notes] [--dry-run]" >&2; exit 64; }

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PLIST="$ROOT/Hop/Info.plist"
ZIP="$ROOT/dist/Hop-$VERSION.zip"
fail() { echo "error: $*" >&2; exit 1; }
plist() { /usr/libexec/PlistBuddy -c "$1" "$PLIST"; }
cd "$ROOT"

# --- Checks before changing anything ---------------------------------------
CURRENT="$(plist 'Print CFBundleShortVersionString')"
BUILD="$(plist 'Print CFBundleVersion')"
[[ "$(printf '%s\n%s\n' "$CURRENT" "$VERSION" | sort -V | tail -1)" == "$VERSION" && "$VERSION" != "$CURRENT" ]] \
  || fail "$VERSION isn't newer than the current version, $CURRENT"
[[ -z "$(git status --porcelain --untracked-files=no)" ]] || fail "commit or stash your changes first"
if ! $DRY_RUN; then
  [[ "$(git branch --show-current)" == main ]] || fail "not on main"
  git fetch -q origin
  [[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || fail "main isn't in sync with origin/main"
  ! git rev-parse -q --verify "refs/tags/v$VERSION" >/dev/null || fail "tag v$VERSION already exists"
  ! gh release view "v$VERSION" -R "$REPO" >/dev/null 2>&1 || fail "release v$VERSION already exists"
fi

# --- Bump the version and build ---------------------------------------------
echo "==> $CURRENT (build $BUILD) -> $VERSION (build $((BUILD + 1)))"
if $DRY_RUN; then trap 'git checkout -q -- "$PLIST"' EXIT; fi
plist "Set CFBundleShortVersionString $VERSION"
plist "Set CFBundleVersion $((BUILD + 1))"
if ! $DRY_RUN; then
  git commit -q -m "Bump to $VERSION" -- "$PLIST"
  # If anything below fails before the push, undo this with: git reset --hard HEAD~1
fi

"$ROOT/scripts/package.sh"

# --- Check the zip ---------------------------------------------------------
echo "==> Checking the zip"
CHECK="$(mktemp -d)"
trap 'rm -rf "$CHECK"; if $DRY_RUN; then git checkout -q -- "$PLIST"; fi' EXIT
ditto -x -k "$ZIP" "$CHECK"
APP="$CHECK/Hop.app"
[[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")" == "$VERSION" ]] \
  || fail "the zipped app isn't version $VERSION"
codesign --verify --deep --strict "$APP" || fail "the zipped app's signature doesn't verify"
[[ "$(lipo -archs "$APP/Contents/MacOS/Hop")" == *x86_64* && "$(lipo -archs "$APP/Contents/MacOS/Hop")" == *arm64* ]] \
  || fail "the zipped app isn't universal"
for file in golink golink-LICENSE hop-forwarder setup.sh teardown.sh LICENSE AppIcon.icns; do
  [[ -e "$APP/Contents/Resources/$file" ]] || fail "the zipped app is missing $file"
done
SHA="$(shasum -a 256 "$ZIP" | cut -d' ' -f1)"
echo "    version $VERSION, universal, signed, all resources present"

if $DRY_RUN; then
  echo
  echo "Dry run done: $ZIP ($SHA). Nothing was committed or published."
  exit 0
fi

# --- Publish -----------------------------------------------------------------
echo "==> Pushing main and creating the v$VERSION release"
git push -q origin main
BODY="Install with \`brew install --cask kaven-raj/hop/hop\`, or download the zip and drag Hop to Applications. If macOS won't open it the first time, go to System Settings → Privacy & Security and click Open Anyway."
[[ -n "$NOTES" ]] && BODY="$NOTES"$'\n\n'"$BODY"
gh release create "v$VERSION" "$ZIP" -R "$REPO" --target "$(git rev-parse HEAD)" \
  --title "Hop $VERSION" --notes "$BODY"
git fetch -q --tags origin

DOWNLOADED="$CHECK/download.zip"
curl -fsSL -o "$DOWNLOADED" "https://github.com/$REPO/releases/download/v$VERSION/Hop-$VERSION.zip"
[[ "$(shasum -a 256 "$DOWNLOADED" | cut -d' ' -f1)" == "$SHA" ]] || fail "the uploaded zip doesn't match the local one"

echo "==> Updating the cask in $TAP_REPO"
TAP="$CHECK/tap"
gh repo clone "$TAP_REPO" "$TAP" -- -q
sed -i '' -E -e "s/^  version \".*\"/  version \"$VERSION\"/" -e "s/^  sha256 \".*\"/  sha256 \"$SHA\"/" "$TAP/$CASK"
grep -q "version \"$VERSION\"" "$TAP/$CASK" && grep -q "sha256 \"$SHA\"" "$TAP/$CASK" || fail "couldn't update $CASK"
ruby -c "$TAP/$CASK" >/dev/null
git -C "$TAP" commit -q -m "Update Hop to $VERSION" -- "$CASK"
git -C "$TAP" push -q

echo
echo "Released Hop $VERSION: https://github.com/$REPO/releases/tag/v$VERSION"
echo "Upgrade with: brew upgrade --cask hop"
