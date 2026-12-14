# CLAUDE.md

Project guide for Claude Code. Read this first, then `ARCHITECTURE.md`, `DESIGN.md`, `docs/SAFETY.md`.

## What this is
**StorageHub** (working name) is a native macOS menu bar app (Swift + SwiftUI, macOS 14+) that:
1. Scans and safely cleans disk space (dev caches, stale `node_modules`, Docker, Xcode, system caches).
2. Monitors per-app memory/CPU/uptime and suggests apps to quit.
3. Flags suspicious processes and new persistence items (heuristics only, not antivirus).
4. Shows thermal state (and optional sensor temps via an isolated module).
5. Greets once per day on first unlock; sends a weekly report (template by default, optional BYO-key AI).

Personal tool first, shareable ad-hoc-signed DMG later. No paid developer account.

## Status
Phases 0-4 and 6 are built: storage scan and clean, apps and memory, history (JSON per day), greeting and weekly report, thermal and security heuristics (alert-only), sensor helper, battery saver, settings tabs, opt-in update check, diagnostics, reset all data, DMG tooling, grid-sheet UI in light and dark. Not built: the optional AI layer (`docs/PRIVACY_AND_AI.md`). Final audit: `docs/audits/final.md`.

## Hard rules (non-negotiable)
- **Deletion safety is the product.** Every delete goes: scan -> preview (exact paths + sizes) -> user confirm -> Trash by default -> log. See `docs/SAFETY.md`. Never add a code path that deletes without a preview and a log entry.
- **Never delete Docker volumes** unless the user ticks that volume individually.
- **The AI layer never executes anything.** It returns JSON that maps to existing target IDs; our code validates and decides. See `docs/PRIVACY_AND_AI.md`.
- **Suspicious-process features alert only.** Never auto-kill or auto-delete. Label as heuristics in UI and docs.
- **No sandbox, no root helper in v1.** Everything runs at user level.
- **Secrets only in Keychain.** Never in files, UserDefaults, logs, or the repo. `.env` is gitignored.
- **Private-API code (SMC/HID sensors) lives only in `Packages/StorageHubSensors`** and must fail soft: if it breaks, the app keeps working.
- **The app must stay light.** Slow polling when the popover is closed, battery-saver mode, no busy loops. An optimizer that burns resources defeats its purpose.

## Conventions
- Swift 5.10+/6 language mode where practical; strict concurrency. Long work runs on actors, never the main thread.
- Core logic lives in the `StorageHubCore` Swift package (UI-free, unit-testable). The app target is thin SwiftUI.
- Protocols at every system boundary (`FileSystem`, `ProcessRunner`, `LLMProvider`, `Clock`) so tests use fakes. Tests must never touch the real home directory.
- Cleanup targets are data in a registry (id, path, risk tier, clean method), not scattered `if` statements. Adding a target must not require touching the Cleaner.
- Shelling out (docker, brew, xcrun, tmutil) goes through `ProcessRunner`; always handle "not installed" and non-zero exit.
- Match surrounding code style and comment density. Comments explain why, not what.
- Naming: types `UpperCamelCase`, target IDs `snake_case` strings (e.g. `docker_build_cache`) - these IDs are a stable contract with the AI layer and the history DB; renaming one needs a migration.

## Working agreements
- Ask before adding a dependency. Approved by default: GRDB (SQLite), Swift Charts (system). Sparkle is deferred.
- Update the relevant doc in the same change as any behavior or architecture change.
- Record notable decisions in `docs/DECISIONS.md` (short ADR entries).
- Do not run destructive commands against the user's real machine while developing; use fixtures in a temp directory.
- Keep scope tight: storage and processes first, use them for a while, then decide on the rest.

## Where things live
See the tree in `ARCHITECTURE.md` section 3. Agent roles and boundaries are in `AGENTS.md`.

## Common commands
- `xcodegen && xcodebuild -scheme StorageHub -configuration Debug build` (needs full Xcode)
- `scripts/test-core.sh` runs `swift test` on StorageHubCore (works with Command Line Tools only)
- `scripts/typecheck-app.sh` type-checks the app sources without Xcode
- `scripts/measure-cpu.sh <StorageHub.app> [seconds] [--open-apps]` measures the app's average CPU and footprint
- `scripts/build-dmg.sh` builds, signs (ad-hoc by default), verifies and packs `dist/StorageHub-<version>.dmg`
- `scripts/bump-version.sh <x.y.z>` and `tests/scripts/test-scripts.sh`
