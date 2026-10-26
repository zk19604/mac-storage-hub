#!/bin/bash
# Type-checks the SwiftUI app sources against the Core package without Xcode.
# Not a substitute for `xcodebuild`; it only proves the sources compile.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
(cd "$ROOT/Packages/StorageHubCore" && swift build >/dev/null)
MODS="$(cd "$ROOT/Packages/StorageHubCore" && swift build --show-bin-path)/Modules"
swiftc -typecheck -swift-version 5 -strict-concurrency=complete -target arm64-apple-macos14.0 -I "$MODS" \
  $(find "$ROOT/App/StorageHub" -name '*.swift')
