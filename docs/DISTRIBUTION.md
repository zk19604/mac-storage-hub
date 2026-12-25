# DISTRIBUTION.md

No paid developer account assumed.

## For yourself
Build and run from Xcode with a free Apple ID, or `scripts/build-dmg.sh` and install from `dist/`.

## Building a release
```bash
scripts/bump-version.sh 0.2.0          # refuses a dirty tree unless --allow-dirty
git commit -am "release: 0.2.0"
REQUIRE_CLEAN=1 scripts/build-dmg.sh   # add UNIVERSAL=1 for arm64 + x86_64
git tag v0.2.0 && git push --tags
```
`build-dmg.sh` runs xcodegen, builds Release, signs the sensor helper and then the app (`codesign --force --deep --sign "${SIGN_IDENTITY:--}"`), verifies with `codesign --verify --deep --strict`, refuses stray files (`.git`, `.env*`, logs, keys, dSYMs) in the bundle, makes an `hdiutil` UDZO DMG with an Applications link, mounts it read-only to re-verify the signature, and writes `dist/StorageHub-<version>.dmg` plus a `.sha256` file.

## Publishing (manual, no secrets in CI)
1. Create a GitHub release for the tag.
2. Upload `StorageHub-<version>.dmg`, `StorageHub-<version>.dmg.sha256`, and a copy of the DMG named `StorageHub.dmg`. The landing page and README link to `releases/latest/download/StorageHub.dmg`, which only resolves if every release carries that exact name. Publish as a full release, not a draft or pre-release, or `latest` skips it.
3. Paste the matching CHANGELOG section and the install steps from the README.

The CI workflow (`.github/workflows/ci.yml`) only builds and tests; it holds no secrets and never publishes.

## Gatekeeper
Unnotarized apps are blocked. User path: System Settings → Privacy & Security → scroll to the blocked app → **Open Anyway**. Right-click → Open no longer works on recent macOS. Terminal fallback: `xattr -dr com.apple.quarantine /Applications/StorageHub.app`.

## Optional: a persistent self-signed certificate
Ad-hoc signatures (`-`) change with every build, so macOS treats each update as a new app for privacy grants. A self-signed code-signing certificate gives every build the same identity:

1. Keychain Access → Certificate Assistant → Create a Certificate… Name: `StorageHub Local Signing`, Identity Type: Self Signed Root, Certificate Type: **Code Signing**.
2. Build with it: `SIGN_IDENTITY="StorageHub Local Signing" scripts/build-dmg.sh`.
3. Check: `codesign -dvv dist/…/StorageHub.app` shows `Authority=StorageHub Local Signing`.

**Not verified:** whether Full Disk Access, the login item and Keychain access survive an update signed with the same self-signed certificate. TCC keys grants on the code's designated requirement, which for a self-signed certificate includes the certificate's hash, so it should persist; this has not been observed on a real update yet. To check: install build A, grant Full Disk Access, install build B signed with the same certificate over it, and see whether Settings → Full Disk Access still shows StorageHub enabled and the onboarding status reads "Access granted". Record the result here.

Gatekeeper still blocks a self-signed app on other Macs; only notarization (paid account) removes the warning.

## Caveats
- Asking users to bypass Gatekeeper is a hard sell beyond friends and developers. For strangers, join the Developer Program and notarize.
- Ad-hoc signing changes identity per build, so Full Disk Access and login-item grants may need re-approval after updates.

## Updates
Manual re-download. The opt-in update check (Settings → Advanced, off by default) only shows a banner linking to the GitHub release page. No Sparkle, no auto-install.

## Release checklist
- [ ] `scripts/test-core.sh`, `scripts/typecheck-app.sh`, `tests/scripts/test-scripts.sh` pass
- [ ] Version bumped, CHANGELOG updated
- [ ] `REQUIRE_CLEAN=1 scripts/build-dmg.sh` succeeded
- [ ] Clean-account install test from the README alone (docs/QA.md)
- [ ] FDA and login-item flows re-tested
- [ ] DMG, checksum and the `StorageHub.dmg` copy uploaded; the landing page download link starts a download
