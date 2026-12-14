#!/bin/bash
# Sets the marketing version in project.yml, increments the build number and opens a CHANGELOG section.
# Usage: scripts/bump-version.sh [--allow-dirty] <MAJOR.MINOR.PATCH[-PRERELEASE]>
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ALLOW_DIRTY=0
if [[ "${1:-}" == "--allow-dirty" ]]; then ALLOW_DIRTY=1; shift; fi
VERSION="${1:-}"

die() { printf 'bump-version: %s\n' "$1" >&2; exit 1; }

[[ -n "$VERSION" ]] || die "missing version. Usage: scripts/bump-version.sh [--allow-dirty] 1.2.3"
# Strict pattern: the value is written into YAML and Markdown, so nothing else gets through.
[[ "$VERSION" =~ ^[0-9]{1,6}\.[0-9]{1,6}\.[0-9]{1,6}(-[0-9A-Za-z.]{1,32})?$ ]] || die "invalid version '$VERSION' (expected 1.2.3 or 1.2.3-beta.1)"

PROJECT="$ROOT/project.yml"
CHANGELOG="$ROOT/CHANGELOG.md"
[[ -f "$PROJECT" ]] || die "project.yml not found at $PROJECT"

if [[ "$ALLOW_DIRTY" -eq 0 ]] && [[ -n "$(git -C "$ROOT" status --porcelain)" ]]; then
  die "the working tree has uncommitted changes (commit them, or pass --allow-dirty)"
fi

BUILD="$(sed -nE 's/^[[:space:]]*CURRENT_PROJECT_VERSION:[[:space:]]*"?([0-9]+)"?.*/\1/p' "$PROJECT" | head -n 1)"
[[ -n "$BUILD" ]] || die "CURRENT_PROJECT_VERSION not found in project.yml"
grep -qE '^[[:space:]]*MARKETING_VERSION:' "$PROJECT" || die "MARKETING_VERSION not found in project.yml"
NEXT_BUILD=$((BUILD + 1))

TMP="$(mktemp "$ROOT/.project.yml.XXXXXX")"
trap 'rm -f "$TMP"' EXIT
sed -E \
  -e "s/^([[:space:]]*MARKETING_VERSION:[[:space:]]*).*/\1\"$VERSION\"/" \
  -e "s/^([[:space:]]*CURRENT_PROJECT_VERSION:[[:space:]]*).*/\1\"$NEXT_BUILD\"/" \
  "$PROJECT" > "$TMP"
mv "$TMP" "$PROJECT"
trap - EXIT

if [[ -f "$CHANGELOG" ]] && ! grep -qE "^## $VERSION( |$)" "$CHANGELOG"; then
  TODAY="$(date +%Y-%m-%d)"
  TMP="$(mktemp "$ROOT/.changelog.XXXXXX")"
  trap 'rm -f "$TMP"' EXIT
  # The new section goes right under "## Unreleased" (or under the title when there is none).
  awk -v header="## $VERSION - $TODAY" '
    !done && /^## Unreleased/ { print; print ""; print header; done = 1; next }
    { print }
    END { if (!done) { print ""; print header } }
  ' "$CHANGELOG" > "$TMP"
  mv "$TMP" "$CHANGELOG"
  trap - EXIT
fi

printf 'Version %s (build %s). Review project.yml and CHANGELOG.md, then commit.\n' "$VERSION" "$NEXT_BUILD"
