#!/bin/bash
# Type-checks the SwiftUI app sources against the Core package without Xcode.
# Not a substitute for `xcodebuild`; it only proves the sources compile.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
(cd "$ROOT/Packages/StorageHubCore" && swift build >/dev/null)
BIN="$(cd "$ROOT/Packages/StorageHubCore" && swift build --show-bin-path)"
# Older SwiftPM puts .swiftmodule files under Modules/, newer ones (Swift 6.x) directly in the bin dir.
MODS="$BIN/Modules"; [ -d "$MODS" ] || MODS="$BIN"
# Read the file list into an array so a repository path with spaces still works.
SOURCES=()
while IFS= read -r -d '' file; do SOURCES+=("$file"); done < <(find "$ROOT/App/StorageHub" -name '*.swift' -print0)
swiftc -typecheck -swift-version 5 -strict-concurrency=complete -target arm64-apple-macos14.0 -I "$MODS" "${SOURCES[@]}"
