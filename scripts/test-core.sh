#!/bin/bash
# Runs the Core package tests. With only Command Line Tools installed (no Xcode),
# SwiftPM can't find Swift Testing on its own, so point it at the CLT frameworks.
set -euo pipefail
cd "$(dirname "$0")/../Packages/StorageHubCore"
CLT=/Library/Developer/CommandLineTools/Library/Developer
if xcodebuild -version >/dev/null 2>&1 || [ ! -d "$CLT/Frameworks/Testing.framework" ]; then
  exec swift test "$@"
fi
exec swift test \
  -Xswiftc -F"$CLT/Frameworks" -Xlinker -F"$CLT/Frameworks" \
  -Xlinker -rpath -Xlinker "$CLT/Frameworks" -Xlinker -rpath -Xlinker "$CLT/usr/lib" "$@"
