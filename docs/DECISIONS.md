# DECISIONS.md

Short ADR log. Newest at the bottom. Format: context, decision, consequences.

## 001 - Native Swift/SwiftUI
Context: needs libproc/IOKit/Security access and tiny footprint. Decision: Swift + SwiftUI, macOS 14+. Consequence: no cross-platform; best fit for system APIs.

## 002 - Sandbox off, no helper daemon in v1
Context: must read caches, Docker data, project folders. Decision: sandbox off, user-level only. Consequence: no Mac App Store; some root-only cleanups deferred.

## 003 - Heuristic watchdog, not antivirus
Decision: alert-only signals (signing, location, persistence diff), labeled as heuristics. Consequence: no auto-remediation; docs point to Objective-See tools.

## 004 - Private sensor APIs isolated
Decision: separate `StorageHubSensors` package, runtime-probed, fail-soft. Consequence: may break across macOS updates without affecting the app.

## 005 - AI is advisory and validated
Decision: BYO key, aggregated redacted payload, JSON output mapped to registry IDs, no execution. Consequence: safe against bad or injected output.

## 006 - GRDB for history
Decision: SQLite via GRDB over SwiftData for explicit migrations. Revisit if friction appears.

## 007 - Ad-hoc signed DMG distribution
Decision: GitHub Releases, Gatekeeper bypass documented. Revisit notarization if audience grows.

## 008 - XcodeGen project, bundle id `com.storagehub.app`
Context: the repo had no project file or bundle id. Decision: `project.yml` is the source of truth, `*.xcodeproj` is gitignored, and the bundle id is one setting (`APP_BUNDLE_ID`). The id is a placeholder; change it before sharing builds. Consequence: reproducible project from text; needs `brew install xcodegen`.

## 009 - Core logic stays in the StorageHubCore package
Context: a brief asked for `Tidy/Core` inside the app target. Decision: keep the repo's package layout. Consequence: the whole logic layer is unit-tested with `swift test`, which works without full Xcode.

## 010 - Trash stays the default for every tier
Context: a brief asked for permanent delete on the safe tier. Decision: keep SAFETY.md rule 2. Permanent delete is a Settings opt-in per tier plus a confirmation checkbox in the preview. The one exception is emptying the Trash, which is permanent by definition and is its own explicit, previewed target. Consequence: Quick clean frees no space until the Trash is emptied; the results screen says so and offers "Empty Trash".

## 011 - `Category` renamed `TargetCategory`
Context: `Category` is ambiguous with the Objective-C runtime type once AppKit is imported. Decision: rename.

## 012 - Per-app Library caches
Decision: `~/Library/Caches/*` entries are built at scan time as `user_library_caches.<folder>` targets. `com.apple.*` folders, folders owned by apps that are running, and folders with a dedicated target (Homebrew, pip, uv, ...) are excluded. Consequence: Apple's own caches are never offered; revisit if users want them.

## 013 - Project artifacts are never pre-selected
Context: the brief said stale artifacts are shown first but only active ones are "not pre-selected". Decision: all artifacts are review tier and opt-in; "Select all stale" is one click. Artifacts under 512 KB are hidden to avoid one row per tiny `__pycache__`.


## 024 - Scan caches cannot authorize removal
Context: JSON scan snapshots are editable and include paths. Decision: target path actions derive from registry detection, plans are held by the Cleaner and consumed before any suspension, and the app refreshes live targets/artifacts before preview. Consequence: cached paths and unknown or replayed plans cannot authorize filesystem actions; a fresh preview is required after execution.

## 025 - Bounded tools without shell startup or environment inheritance
Context: PATH lookup through a login shell executed startup files, unlimited pipe reads exhausted memory, and terminating only a parent left descendants alive. Decision: posix_spawn with a new process group, fixed installation directories, an explicit PATH/LANG/LC_ALL environment, 1 MiB per stream, and a finite deadline. Consequence: nvm/asdf-only tools and custom environment-based configuration are unavailable; missing tools fail softly. Trusted installation directories remain a local trust boundary.

## 026 - Private, locked JSONL audit log
Decision: inject CleanLogStorage; local storage uses no-follow opens, regular-file/single-link/owner checks, 0600 mode, flock across instances, fsync, and a 16 MiB read limit. A partial final line is terminated before append. Consequence: log write failures must be reported; oversized history is unavailable until archived by the user. Logs intentionally contain exact local cleanup paths and never leave the machine.
