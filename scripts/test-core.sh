#!/bin/bash
# Runs the Core package tests, in Debug and then in Release. The app ships as Release, and some bugs only
# exist there (ADR 050: an optimizer miscompile hid every per-app cache). SKIP_RELEASE_TESTS=1 skips the
# second pass. With only Command Line Tools installed (no Xcode), SwiftPM can't find Swift Testing on its
# own, so point it at the CLT frameworks.
set -euo pipefail
cd "$(dirname "$0")/../Packages/StorageHubCore"
CLT=/Library/Developer/CommandLineTools/Library/Developer
run() {
  if xcodebuild -version >/dev/null 2>&1 || [ ! -d "$CLT/Frameworks/Testing.framework" ]; then
    swift test "$@"
  else
    swift test \
      -Xswiftc -F"$CLT/Frameworks" -Xlinker -F"$CLT/Frameworks" \
      -Xlinker -rpath -Xlinker "$CLT/Frameworks" -Xlinker -rpath -Xlinker "$CLT/usr/lib" "$@"
  fi
}
run "$@"
if [ -z "${SKIP_RELEASE_TESTS:-}" ]; then
  run -c release -Xswiftc -enable-testing "$@"
fi
