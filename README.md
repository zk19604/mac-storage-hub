# StorageHub (working name)

A native macOS menu bar app that keeps your Mac tidy and healthy: safe disk cleanup, memory/process insight, thermal state, a daily greeting, and a weekly report with optional bring-your-own-key AI summaries.

> Status: Phases 0-2 are built: menu bar shell, storage scan and cleanup, project-artifact scanner, clean log, and the apps and memory monitor with quit suggestions. History DB, health checks and AI are not started.

## Highlights
- Preview-first, Trash-first cleanup with a full log ("you reclaimed 14 GB").
- Finds stale `node_modules`, build folders, caches, Docker and Xcode leftovers.
- Per-app memory/CPU/uptime with "should I quit this?" suggestions.
- Heuristic watchdog for suspicious processes and new persistence items (not antivirus).
- Thermal state, optional sensor temps.
- Morning greeting and weekly report; AI is optional and never executes anything.
- No telemetry. Secrets live in the Keychain.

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
| `docs/DISTRIBUTION.md` | Ad-hoc signing, DMG, Gatekeeper |
| `docs/DECISIONS.md` | Decision log |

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
```
The bundle id is the single `APP_BUNDLE_ID` setting in `project.yml`. `xcodebuild` needs full Xcode; with only Command Line Tools, use the two scripts above. `scripts/test-core.sh` adds the Swift Testing framework paths that Command Line Tools need.

## What it does today
- **Menu bar**: free space in the title, a popover with a storage bar, reclaimable (safe) size, Quick clean, Open StorageHub, Settings, Quit. Disk space refreshes every 60 s.
- **Scan**: Xcode, JavaScript, Python, Docker, Homebrew/Cargo/Gradle/CocoaPods/Go, per-app `~/Library/Caches`, Trash, plus report-only items (Time Machine snapshots, iOS backups, macOS installers, Docker volumes).
- **Project artifacts**: walks your project folders for `node_modules`, `.next`, `.turbo`, `.nuxt`, `dist`/`build`, `target`, virtualenvs, `__pycache__`, `Pods`, and flags projects untouched for 14/30/60/90 days.
- **Clean**: plan, preview with exact paths and sizes, explicit confirm, then Trash (default) or permanent delete (opt-in in Settings, with an extra confirmation). Dry run available. Every action is logged to `~/Library/Application Support/StorageHub/clean-log.jsonl`.
- **Apps & Memory**: per-app memory (the same `phys_footprint` figure as Activity Monitor's Memory column), CPU, uptime and time since last used, with helper processes rolled up under their app (Chrome, Slack, VS Code). System memory breakdown, memory pressure, swap, and a one-hour chart. The popover shows RAM used, the top three apps with Quit, and how much quitting suggested apps would free. Suggestions are a heuristic (memory, idle time, uptime, CPU, plus a runaway-CPU flag) and never act on their own. Quit is graceful; force quit is only offered after 10 s, behind a confirmation. Quits are logged to `action-log.jsonl`. Sampling is every 3 s while visible, every 60 s otherwise (configurable), slower on battery or in Low Power Mode, and can be turned off in the background.

## Permissions
Everything runs at user level; no sandbox, no admin prompts.
The Apps monitor needs no permission. macOS doesn't let a user-level app read the memory of root and other users' processes, so uninspectable and vanished processes are skipped and counted; system totals remain independent.
**Full Disk Access is optional.** Without it the app works, but protected locations (the Trash, iOS backups, some app caches) show "Needs Full Disk Access". Grant it in System Settings > Privacy & Security > Full Disk Access. The onboarding screen links there and detects whether it has been granted.


Phase 2 verification and remaining manual acceptance checks are recorded in [the security audit](docs/audits/phase2.md). Unit tests use fake process, activity, time and scheduling boundaries; live kernel assertions are an explicit diagnostic: `swift run --package-path scripts/ProcessDiagnostics`. No suggestion or history record can execute a quit. Unknown last-use data produces no suggestion.
