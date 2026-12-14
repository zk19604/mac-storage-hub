#!/bin/bash
# Builds a Release StorageHub.app, signs it (ad-hoc by default), verifies it, and packs a DMG.
# Usage: scripts/build-dmg.sh
# Environment:
#   SIGN_IDENTITY   codesign identity; "-" (ad-hoc) by default. See docs/DISTRIBUTION.md for a self-signed one.
#   UNIVERSAL=1     build arm64 + x86_64.
#   REQUIRE_CLEAN=1 refuse to build with uncommitted changes.
# Output: dist/StorageHub-<version>.dmg and its SHA-256.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
die() { printf 'build-dmg: %s\n' "$1" >&2; exit 1; }

VERSION="$(sed -nE 's/^[[:space:]]*MARKETING_VERSION:[[:space:]]*"?([0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?)"?.*/\1/p' "$ROOT/project.yml" | head -n 1)"
[[ -n "$VERSION" ]] || die "no MARKETING_VERSION in project.yml (set one with scripts/bump-version.sh)"

if [[ "${REQUIRE_CLEAN:-0}" == "1" ]] && [[ -n "$(git -C "$ROOT" status --porcelain)" ]]; then
  die "the working tree has uncommitted changes; commit them or unset REQUIRE_CLEAN"
fi

command -v xcodegen >/dev/null 2>&1 || die "xcodegen not found (brew install xcodegen)"
command -v xcodebuild >/dev/null 2>&1 || die "xcodebuild not found (install Xcode)"

SIGN_IDENTITY="${SIGN_IDENTITY:--}"
DIST="$ROOT/dist"
BUILD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/storagehub-build.XXXXXX")"
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/storagehub-dmg.XXXXXX")"
trap 'rm -rf "$BUILD_DIR" "$STAGE"' EXIT

ARCHS="arm64"
[[ "${UNIVERSAL:-0}" == "1" ]] && ARCHS="arm64 x86_64"

printf '==> Generating project\n'
(cd "$ROOT" && xcodegen -q)

printf '==> Building Release %s (%s)\n' "$VERSION" "$ARCHS"
xcodebuild -project "$ROOT/StorageHub.xcodeproj" -scheme StorageHub -configuration Release \
  -derivedDataPath "$BUILD_DIR" ARCHS="$ARCHS" ONLY_ACTIVE_ARCH=NO \
  CODE_SIGN_IDENTITY="$SIGN_IDENTITY" build >"$BUILD_DIR/build.log" 2>&1 || {
  tail -n 40 "$BUILD_DIR/build.log" >&2
  die "xcodebuild failed"
}

APP="$BUILD_DIR/Build/Products/Release/StorageHub.app"
[[ -d "$APP" ]] || die "StorageHub.app not found after the build"
[[ -x "$APP/Contents/MacOS/storagehub-sensors" ]] || die "sensor helper missing from the bundle"

printf '==> Signing with identity %s\n' "$SIGN_IDENTITY"
# Inner helper first, then the app (--deep is kept for nested code Xcode may add).
# Hardened runtime on both: blocks DYLD_* injection and debugger attach by other processes.
codesign --force --options runtime --sign "$SIGN_IDENTITY" --timestamp=none "$APP/Contents/MacOS/storagehub-sensors"
codesign --force --deep --options runtime --sign "$SIGN_IDENTITY" --timestamp=none "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
# Capture first: with pipefail, `grep -q` closing the pipe early would fail codesign with SIGPIPE.
SIGN_INFO="$(codesign -dv "$APP" 2>&1)"
[[ "$SIGN_INFO" == *flags=*runtime* ]] || die "hardened runtime flag missing"

printf '==> Checking bundle contents\n'
STRAY="$(find "$APP" \( -name '.git' -o -name '.env*' -o -name '*.log' -o -name '.DS_Store' -o -name '*.p12' -o -name '*.pem' -o -name '*.dSYM' \) -print)"
[[ -z "$STRAY" ]] || die "unexpected files in the bundle: $STRAY"

printf '==> Creating DMG\n'
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
mkdir -p "$DIST"
DMG="$DIST/StorageHub-$VERSION.dmg"
rm -f "$DMG"
hdiutil create -volname "StorageHub $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null

printf '==> Verifying DMG\n'
hdiutil verify "$DMG" >/dev/null
MOUNT="$(mktemp -d "${TMPDIR:-/tmp}/storagehub-mount.XXXXXX")"
hdiutil attach -nobrowse -readonly -mountpoint "$MOUNT" "$DMG" >/dev/null
codesign --verify --deep --strict "$MOUNT/StorageHub.app" || { hdiutil detach "$MOUNT" >/dev/null; die "signature broken inside the DMG"; }
hdiutil detach "$MOUNT" >/dev/null
rmdir "$MOUNT" 2>/dev/null || true

SUM="$(shasum -a 256 "$DMG" | awk '{print $1}')"
printf '%s  %s\n' "$SUM" "$(basename "$DMG")" > "$DMG.sha256"
printf '\nBuilt %s\nSHA-256 %s\n' "$DMG" "$SUM"
