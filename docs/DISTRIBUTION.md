# DISTRIBUTION.md

No paid developer account assumed.

## For yourself
Build and run from Xcode with a free Apple ID.

## Sharing a DMG
1. Archive a Release build.
2. Ad-hoc sign: `codesign --force --deep --sign - StorageHub.app` (Apple Silicon needs at least ad-hoc).
3. Package with `create-dmg` or `hdiutil` (`scripts/make-dmg.sh`).
4. Publish on GitHub Releases with checksums.

## Gatekeeper
Unsigned/unnotarized apps are blocked. User path: System Settings -> Privacy & Security -> scroll to the blocked app -> **Open Anyway**. The old right-click -> Open trick no longer works on recent macOS. Terminal fallback: `xattr -dr com.apple.quarantine /Applications/StorageHub.app`. Ship a screenshot guide in the release notes.

## Caveats
- Asking users to bypass Gatekeeper is a hard sell beyond friends and developers. For strangers, join the Developer Program ($99/yr) and notarize.
- Open-sourcing the code builds trust.
- Ad-hoc signing changes identity per build, so Full Disk Access / login item grants may need re-approval after updates. Note this in the README.

## Updates
v1: manual re-download. Later: Sparkle.

## Release checklist
- [ ] Version bumped, changelog updated
- [ ] Clean-account install test
- [ ] FDA and login-item flows re-tested
- [ ] Checksums published
- [ ] README Gatekeeper guide current
