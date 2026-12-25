# SAFETY.md

Deleting the wrong thing is the biggest risk. These rules are enforced in `Cleaner`, not left to the UI.

## Risk tiers
| Tier | Meaning | Examples | Behavior |
|---|---|---|---|
| Safe | Regenerable | caches, DerivedData, build output, package-manager caches | Can be bulk-selected via "Clean safe stuff" (still previewed) |
| Review | Possibly valuable or costly to rebuild | Docker images, old simulators, large downloads, stale `node_modules` | Unchecked by default; user ticks deliberately |
| Never automatic | May hold user data | Documents, Docker volumes, anything outside registered targets | Not selectable in bulk; volumes only individually, with warning |

## Non-negotiable rules
1. **Preview first, always.** Exact paths and sizes, grouped by tier. `execute` accepts only a `CleanPreview`.
2. **Trash by default** (`FileManager.trashItem`). Permanent delete is a per-run explicit option with a second confirmation.
3. **Containment check.** Every path is canonicalized (resolving symlinks and `..`) and must sit inside its target's declared root. Mismatch -> skip and log.
4. **Registry only.** Nothing outside registered targets or user-configured project roots is ever removable. AI output cannot add targets.
5. **Docker volumes** are never included unless the user ticks each volume.
6. **Log everything.** Per-run record: timestamp, target, paths count, bytes reclaimed, mode (trash/delete), errors.
7. **Running-process guard.** Don't clean a cache while its owning app/tool is mid-operation where detectable (e.g. warn if Xcode is running for DerivedData).
8. **No silent retries with escalation.** A failed delete is reported, not retried harder.
9. **Stale detection is advisory.** Staleness never auto-selects; `Review` tier.
10. **Alert-only for security findings.** No auto-kill, no auto-delete.

## How PathSafety enforces this (`Cleaner/PathSafety.swift`)
Every path goes through `PathSafety.validate` at plan time and again at execute time, and the second result must equal the first (a path swapped for a symlink in between is skipped).
Refused: empty or relative paths; anything outside the home folder and the explicit allowlist (`/`, `/System`, `/Library`, `/Applications`, `/usr`, `/bin`, `/private`, ...); the home folder; every top-level folder under home (`~/Documents`, `~/Library`, `~/.ssh`, ...); direct children of `~/Library`; protected subtrees (`Keychains`, `Mobile Documents`, `CloudStorage`, `Mail`, `Messages`, `Safari`, `MobileSync`); and any symlink whose resolved target lands outside the allowed roots or on a protected folder. Comparison is case-insensitive because APFS usually is.
"Contents of a folder" actions validate each child, so `~/.Trash` can be emptied without making `~/.Trash` itself deletable.

## Quitting apps (Phase 2)
Quitting is the other destructive action: unsaved work can be lost. Enforced in `QuitCoordinator`, not the UI.
1. **Graceful first.** Quit sends `NSRunningApplication.terminate()`; the app may ask to save or refuse.
2. **Force quit is never automatic.** It is offered only after a graceful quit is still running after 10 s, behind a confirmation that says unsaved work will be lost, with Cancel as the default button. `forceQuit` accepts only the one-time `PendingForceQuit` token that the timed-out `quit` returned.
3. **Right process.** Before every action the adapter re-checks pid, the sampled Mach start stamp, bundle id, bundle path and exact launch date; missing identity or a recycled pid is refused. Core rejects duplicate PID actions before suspension.
4. **Never suggested:** StorageHub itself, the frontmost app, non-GUI processes, session-critical apps (Finder, Dock, loginwindow, WindowServer, SystemUIServer, Control Center, ...), and anything on the user's never-suggest list. Suggestions are a heuristic and never act.
5. **Logged.** Every quit and force quit needs a durable pending record in `action-log.jsonl` before acting. A failed intent blocks the action; completion failure is shown to the user and preserves pending evidence. The private locked storage rejects symlink/hardlink aliases and bounds reads. Force quit also requires `confirmed: true`; a token alone is insufficient.

## Review checklist (Safety reviewer)
- [ ] Preview shows exact paths and sizes
- [ ] Default is Trash; permanent delete is opt-in with confirm
- [ ] Containment verified incl. symlink escape test
- [ ] Logged with bytes reclaimed
- [ ] Docker volumes opt-in per volume
- [ ] Tool missing / FDA missing degrades gracefully
- [ ] Tests use temp-dir fixtures, never the real home
- [ ] Cancel is the default focus in destructive dialogs
- [ ] Force quit only via a `PendingForceQuit` token after a timed-out graceful quit
- [ ] Quit actions re-verify the app identity and are logged

## Required test cases
Symlink pointing outside root; path with `..`; target root missing; permission denied mid-run; huge tree cancel; tool exits non-zero; duplicate paths across targets (counted once); path that changed between preview and execute (re-verify, skip if different).

## Phase 1.5 input boundaries
Raw paths containing traversal components, NUL bytes, components over 255 UTF-8 bytes, or paths of 4096 UTF-8 bytes or more are refused. Symlink parents below an allowed root are refused even when they point to another cache. Comparisons normalize Unicode before case-insensitive containment checks. Scan-cache paths never authorize removal. Plans belong to one Cleaner and can execute once; dry runs do not consume them.

Tools run without inherited PATH, cache overrides, shell startup files, dynamic-loader settings or credentials. Search directories are `/usr/bin`, `/bin`, `/usr/sbin`, `/sbin`, `/opt/homebrew/bin`, `/usr/local/bin`, and the configured home's `.cargo/bin`, `.bun/bin`, `.local/bin`, in that order. Symlinked installations in those locations are trusted as part of the installation. Tools outside them are unavailable. Stdout/stderr each retain at most 1 MiB; deadlines kill the process group.

### Hardened execution limits and deliberate restrictions
- Home user-data/credential subtrees (`Documents`, `Desktop`, `Downloads`, `Pictures`, `Movies`, `Music`, `.ssh`, `.gnupg`) are protected below their roots too. Broad/system extra allowlists are ignored. One exception (ADR 052): a recognised build folder (`node_modules`, `.next`, `.venv`, `target`, ...) inside a tracked or discovered project in `Desktop`, `Documents` or `Downloads`. It is review tier, never pre-selected, and re-checked at execute time. Nothing else there is removable, and the exception does not apply to the other folders.
- Removal and sizing open parent components without following links. Permanent removal uses descriptor-relative recursion; mount crossings are refused. Trash first stages via an anchored rename into a private durable staging folder; cross-volume moves fail closed. If restoration after a failed Trash move cannot reclaim the original name, the error gives the preserved staging path for manual recovery.
- Bulk contents previews bind exact child paths; children added later are left alone. Every plan is checked against the live registry again. The app rescans before preview and never reconstructs dynamic targets from disk-cache paths.
- Live tool-backed cleaning is disabled (ADR 029). Tool-backed measurements still run. There is no fallback to a more destructive method.
- Directory listings cap at 10,000 entries; artifact walks cap at 10,000 directories and 10,000 hits, 64 configured roots, depth 32, and 16 concurrent size jobs. Each size traversal caps at 100,000 entries/depth 32; permanent removal caps at 100,000 entries/depth 127. Limits or permission failures can leave partial results; users must rescan. Docker size estimates above 1 PiB or non-finite/negative values are rejected.
- Scan caches and audit reads cap at 16 MiB. Cache numeric totals must be nonnegative and fit Int64. Cache writes are 0600 temporary-file + fsync + anchored rename. Audit appends lock across instances, reject hardlink/symlink aliases (including parents), use 0600, and fsync. No cleanup action starts without a durable pending record; incomplete completions remain visible and report an error.
- Logs contain local paths for accountability. No audit/cache content is sent over the network. See the phase audit for verification limits.

## Tool cleanup fallback (ADR 048)
Tool commands still never run for cleanup, except the two exact `simctl` specs in `ToolCleanupPolicy`. Where a target allows it, the fallback trashes the contents of the registry's own cache folder, validated through PathSafety at plan and execution time and listed in the preview. Nothing the app cannot clean is counted as selected.

## Downloads exception (ADR 049)
`~/Downloads` stays protected except for a non-hidden `.dmg`, `.pkg`, `.mpkg`, `.xip` or `.app` directly inside it. Nested items, other file types and symlinks are refused. Symlinks inside a cache folder are skipped by the plan rather than failed.
