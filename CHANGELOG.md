# Changelog

All notable changes. Versions follow semantic versioning; `scripts/bump-version.sh` adds a section here.

## Unreleased

## 0.2.0 - 2026-12-25
### Added
- Projects page finds your projects automatically (Node, Rust, Python, Swift/Xcode, Go, Ruby, Java, PHP, Deno, CocoaPods, Git), shows the ones already tracked with their reclaimable build output, and lets you add the others one by one or all at once.
- Cleanup for Hugging Face models, Chrome's on-device AI model, VS Code and Cursor caches, downloaded aerial wallpapers, simulator runtimes unused for 30 days, and installers left in Downloads.

### Fixed
- The scan now finds per-app caches in `~/Library/Caches` in release builds (an optimizer bug dropped all of them), measures very large folders fully instead of showing them as "Needs Full Disk Access", and keeps going when Docker hangs ("Docker isn't responding").
- Projects found automatically are scanned too, not only folders added by hand (Settings › Project folders to turn off). A large project no longer hides the projects next to it, folders with more than 10,000 items are no longer skipped, and permanent deletion of very large folders no longer stops part way.
- New cleanup targets: Chrome profile caches, Chrome components and models, the npx cache, Docker's disk image (reported) and leftover aerial wallpaper downloads. Overlapping project folders no longer list the same item twice, and adding a folder during a scan rescans afterwards.
- Installers in Downloads can be moved to the Trash (they were always refused). Homebrew's cache links are skipped instead of failing. Simulator runtimes that finish deleting in the background report the space freed instead of 0.
- History opens at the newest entry. The cleanup summary offers Full Disk Access when the Trash can't be emptied from the app.
- The selected size now matches what the preview cleans. npm, pip, uv, Yarn and Homebrew caches move to the Trash instead of showing as blocked; items StorageHub can't clean show the command to run instead of being counted.
- Per-app caches from the last scan show up right after launch instead of only after a rescan.
- Build folders of projects kept in Desktop, Documents or Downloads can be cleaned. They were counted as selected, then the preview said "Nothing to clean". Anything blocked now shows in the preview with the reason.
- Empty Trash is in the sidebar with the Trash's size. It opens the usual preview and confirmation.
- "Needs Full Disk Access" clears by itself once access is granted, instead of staying until the next scan.
- StorageHub appears in the Dock and Cmd-Tab while one of its windows is open.
- The popover's name and tabs no longer wrap or shorten to "…".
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
