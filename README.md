# StorageHub (working name)

[![ci](https://github.com/zk19604/mac-storage-hub/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/zk19604/mac-storage-hub/actions/workflows/ci.yml)

**Website:** [mac-os-storage-hub.vercel.app](https://mac-os-storage-hub.vercel.app/)

A native macOS menu bar app that keeps your Mac tidy and healthy: safe disk cleanup, memory and process insight, thermal state, heuristic security checks, a daily greeting and a weekly report. Light and dark appearance, styled after a printed technical sheet.

> Status: Phases 0–4 and 6 are built (storage, projects, apps and memory, history and reports, thermal and security heuristics, polish and release tooling). The optional AI layer described in `docs/PRIVACY_AND_AI.md` is not built: reports use templates only.

## Screenshots
| | |
|---|---|
| ![Overview, light](docs/screenshots/overview-light.png) | ![Overview, dark](docs/screenshots/overview-dark.png) |
| **Overview**: free space, what can be reclaimed, by category | Same screen in dark mode |
| ![Apps & Memory, dark](docs/screenshots/apps-dark.png) | ![Health, light](docs/screenshots/health-light.png) |
| **Apps & Memory**: per-app memory, CPU, uptime, last used | **Health**: thermal state and security heuristics |

## Install (from a DMG)
StorageHub is **not notarized** (no paid Apple developer account), so macOS blocks it on first launch. That is expected.

1. Download `StorageHub-<version>.dmg` from GitHub Releases. Optionally check it: `shasum -a 256 StorageHub-<version>.dmg` and compare with the `.sha256` file on the release.
2. Open the DMG and drag **StorageHub** onto **Applications**.
3. Open StorageHub from Applications. macOS says it "can't be opened" or "Apple could not verify…". Click **Done** (not Move to Trash).
4. Open **System Settings → Privacy & Security**, scroll down to the message about StorageHub, and click **Open Anyway**. Confirm with your password or Touch ID.
5. StorageHub appears in the menu bar (a drive icon). It has no Dock icon.

Right-click → Open no longer bypasses Gatekeeper on recent macOS. If the Open Anyway button doesn't appear, use the Terminal fallback (it only removes the download quarantine flag from this one app):
```bash
xattr -dr com.apple.quarantine /Applications/StorageHub.app
```

After an update (a new DMG), macOS may ask again, and Full Disk Access or the login item may need to be re-approved, because ad-hoc signatures change with every build. See `docs/DISTRIBUTION.md`.

**Uninstall:** Settings → General → Reset all data (optional, removes StorageHub's own history, logs, caches and settings), quit StorageHub, then drag it from Applications to the Trash.

## Highlights
- Preview-first, Trash-first cleanup with a full log ("you reclaimed 14 GB").
- Finds stale `node_modules`, build folders, caches, Docker and Xcode leftovers.
- Per-app memory/CPU/uptime with "should I quit this?" suggestions.
- Heuristic watchdog for suspicious processes and new persistence items (not antivirus).
- Thermal state, optional sensor temperatures (experimental, isolated helper).
- Morning greeting and weekly report, built locally.
- Battery saver that slows everything down on battery or in Low Power Mode.
- No telemetry. The only network call is an opt-in update check against GitHub Releases (off by default).

## Docs
| File | Contents |
|---|---|
| `CLAUDE.md` | Rules and conventions for Claude Code |
| `AGENTS.md` | Agent roles, ownership, handoffs, checklists |
| `ARCHITECTURE.md` | Stack, modules, data, concurrency, testing |
| `DESIGN.md` | UX, screens, copy, accessibility |
| `docs/SAFETY.md` | Deletion rules and review checklist |
| `docs/CLEANUP_TARGETS.md` | Cleanup target registry spec |
| `docs/PRIVACY_AND_AI.md` | LLM data handling and output contract |
| `docs/DISTRIBUTION.md` | Ad-hoc signing, DMG, Gatekeeper, releases |
| `docs/SECURITY_CHECKS.md` | What the security heuristics do and don't do |
| `docs/PERFORMANCE.md` | Measured idle cost |
| `docs/QA.md` | Manual QA matrix |
| `docs/audits/` | Per-phase and final security audits |
| `docs/DECISIONS.md` | Decision log |
| `CHANGELOG.md` | Release notes |
| `THIRD_PARTY.md` | Credits |

## Requirements
macOS 14+, Xcode 15+ (for the app), Apple Silicon or Intel. No paid developer account needed: the app is ad-hoc signed.

## Build, test, run
```bash
brew install xcodegen                       # once
xcodegen                                    # generates StorageHub.xcodeproj from project.yml
xcodebuild -scheme StorageHub -configuration Debug build
open "$(xcodebuild -scheme StorageHub -showBuildSettings | awk '/ BUILT_PRODUCTS_DIR/{print $3}')/StorageHub.app"

scripts/test-core.sh                        # unit tests for StorageHubCore (Swift Testing)
scripts/typecheck-app.sh                    # compiles the SwiftUI sources without Xcode (not a substitute for xcodebuild)
scripts/measure-cpu.sh path/to/StorageHub.app 600              # average CPU + footprint, popover closed
scripts/measure-cpu.sh path/to/StorageHub.app 300 --open-apps  # same with Apps & Memory open (Debug builds)
tests/scripts/test-scripts.sh               # shell tests for the release scripts

scripts/bump-version.sh 0.2.0               # sets MARKETING_VERSION, bumps the build, opens a CHANGELOG section
scripts/build-dmg.sh                        # Release build, ad-hoc sign, verify, dist/StorageHub-<v>.dmg + SHA-256
UNIVERSAL=1 REQUIRE_CLEAN=1 scripts/build-dmg.sh   # arm64 + x86_64, refuses a dirty tree
```
The bundle id is the single `APP_BUNDLE_ID` setting in `project.yml`. `xcodebuild` needs full Xcode; with only Command Line Tools, use the two scripts above. `scripts/test-core.sh` adds the Swift Testing framework paths that Command Line Tools need.

## What it does today
- **Menu bar**: free space in the title; a popover with three tabs (Storage, Apps, Health). The icon changes to a warning glyph when there are new medium or high security findings you haven't opened. Disk space refreshes every 60 s (3 min in battery saver).
- **Scan**: Xcode, JavaScript, Python, Docker, Homebrew/Cargo/Gradle/CocoaPods/Go, per-app `~/Library/Caches`, VS Code and Cursor caches, Hugging Face models, Chrome's on-device AI model, aerial wallpapers, unused simulator runtimes, installers left in Downloads, Trash, plus report-only items (Time Machine snapshots, iOS backups, macOS installers, Docker volumes).
- **Projects**: finds project folders on its own (Git, Node, Swift, Python, Rust and more), shows the ones you track and offers to add the others. Their build output appears on the Clean page grouped by project.
- **Project artifacts**: walks your project folders for `node_modules`, `.next`, `.turbo`, `.nuxt`, `dist`/`build`, `target`, virtualenvs, `__pycache__`, `Pods`, and flags projects untouched for 14/30/60/90 days.
- **Clean**: plan, preview with exact paths and sizes, explicit confirm, then Trash (default) or permanent delete (opt-in in Settings, with an extra confirmation). Dry run available. Every action is logged to `~/Library/Application Support/StorageHub/clean-log.jsonl`.
- **Apps & Memory**: per-app memory (the same `phys_footprint` figure as Activity Monitor's Memory column), CPU, uptime and time since last used, with helper processes rolled up under their app (Chrome, Slack, VS Code). System memory breakdown, memory pressure, swap, and a one-hour chart. The popover shows RAM used, the top three apps with Quit, and how much quitting suggested apps would free. Suggestions are a heuristic (memory, idle time, uptime, CPU, plus a runaway-CPU flag) and never act on their own. Quit is graceful; force quit is only offered after 10 s, behind a confirmation. Quits are logged to `action-log.jsonl`. Sampling is every 3 s while visible, every 60 s otherwise (configurable), slower on battery or in Low Power Mode, and can be turned off in the background.
- **History and reports**: one small JSON record per day (free space, reclaimable by category, memory, thermal and security summaries). A daily greeting on the first unlock after the hour you choose, and a weekly report with charts and plain-language insights. Kept for 90, 180 or 400 days.
- **Health**: thermal state from macOS; optional CPU/GPU/battery temperatures and fans from an isolated helper (off by default). Security heuristics: startup items compared to a baseline you review, and running programs checked for unusual locations, masquerading names, deleted executables and code-signature problems. Alerts only; Quit asks first. See `docs/SECURITY_CHECKS.md`.
- **Settings**: General (appearance, battery saver, reset all data), Storage, Apps, Notifications, Security, Advanced (temperatures, retention, update check, Copy diagnostics with paths, names and keys removed).

## Permissions
Everything runs at user level; no sandbox, no admin prompts.
The Apps monitor needs no permission. macOS doesn't let a user-level app read the memory of root and other users' processes, so uninspectable and vanished processes are skipped and counted; system totals remain independent.
**Full Disk Access is optional.** Without it the app works, but protected locations (the Trash, iOS backups, some app caches) show "Needs Full Disk Access". Grant it in System Settings > Privacy & Security > Full Disk Access. The onboarding screen links there and detects whether it has been granted.

Phase 2 verification and remaining manual acceptance checks are recorded in [the security audit](docs/audits/phase2.md). Unit tests use fake process, activity, time and scheduling boundaries; live kernel assertions are an explicit diagnostic: `swift run --package-path scripts/ProcessDiagnostics`. No suggestion or history record can execute a quit. Unknown last-use data produces no suggestion.

## Website
The landing page lives in `frontend/` (plain HTML, CSS and JS) and is deployed at [mac-os-storage-hub.vercel.app](https://mac-os-storage-hub.vercel.app/). See `frontend/README.md`.
