# Changelog

All notable changes. Versions follow semantic versioning; `scripts/bump-version.sh` adds a section here.

## Unreleased
### Added
- Projects page finds your projects automatically (Node, Rust, Python, Swift/Xcode, Go, Ruby, Java, PHP, Deno, CocoaPods, Git), shows the ones already tracked with their reclaimable build output, and lets you add the others one by one or all at once.

### Fixed
- Projects you add now appear on the Clean page (they were only listed under Projects › Clean up), grouped by the project you added rather than its subfolders.

## 0.1.0 - 2026-12-14
First shareable build (ad-hoc signed, not notarized).

### Added
- Storage: scan, preview with exact paths and sizes, Trash-first cleanup, dry run, clean log; project artifacts (`node_modules`, build output, virtualenvs) with staleness.
- Apps & Memory: per-app memory and CPU with helpers rolled up, memory pressure, one-hour chart, quit suggestions (heuristic, never automatic), graceful quit with confirmed force quit.
- History: daily JSON snapshots, daily greeting on first unlock, weekly report with charts and insights.
- Health: thermal state; experimental sensor temperatures via an isolated, sandboxed helper; heuristic security checks for startup items and running programs (alert-only).
- Battery saver (automatic, always, off), six-tab Settings, Reset all data, Copy diagnostics (redacted), opt-in update check against GitHub Releases (off by default).
- Grid-sheet visual design in light and dark; app icon.
- Release tooling: `scripts/build-dmg.sh`, `scripts/bump-version.sh`, shell tests.

### Security
- Per-phase audits in `docs/audits/`, final whole-project audit in `docs/audits/final.md`.
