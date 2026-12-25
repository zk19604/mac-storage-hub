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


## 014 - Process identity is (pid, start time); identity data cached per process
Context: pids are recycled, and per-sample `proc_pidpath` calls are wasteful. Decision: key every process by `ProcessKey(pid, ri_proc_start_abstime)`. The start stamp comes from the same `proc_pid_rusage` call we already make, so a steady-state sample is one syscall per process; `PROC_PIDTBSDINFO` and `proc_pidpath` run once per new key. Consequence: CPU deltas can't span two processes; the inherited ~4 ms/sample claim has not been reproduced in this continuation; performance remains unmeasured.

## 015 - CPU % is percent of one core, from monotonic deltas
Decision: CPU % = CPU-time delta / `CLOCK_UPTIME_RAW` delta, like Activity Monitor (a busy multithreaded app can exceed 100%). A process seen for the first time reads 0% rather than its lifetime average. Rusage ticks are converted with `mach_timebase_info`. Consequence: the runaway threshold (80%) means most of one core.

## 016 - Rolling window uses 1-minute buckets
Context: sampling runs every 3 s while visible and every 60-180 s otherwise. Decision: store per-minute buckets (sum, count, peak) and average the bucket means. Consequence: fixed memory (60 buckets per group), and minutes when the window was open don't outweigh minutes when it wasn't.

## 017 - Memory uses binary units; disk stays decimal
Context: Activity Monitor's "GB" is GiB; Finder's is 10^9. Mixing them made the same Slack read 1.8 GB in Activity Monitor and 1.93 GB here. Decision: `ByteFormat.memory` (binary) for every memory figure and threshold, `ByteFormat.string` (decimal) for disk. Consequence: numbers match the tool each one is compared against.

## 018 - Memory bar adds "Cached files"
Decision: the system bar has five parts (apps, wired, compressed, cached files, free) instead of four, so it sums to physical memory. "Used" is apps + wired + compressed, as in Activity Monitor.

## 019 - "Last used" is when an app stops being frontmost
Context: the brief recorded last-activated times, which would call an app used all day "unused since 9am". Decision: record the time an app loses frontmost status, per bundle id, in UserDefaults (local only, 30-day retention), plus the date tracking began. Idle time before tracking began is a lower bound, shown as "2 days+". Consequence: suggestions work across relaunches of StorageHub; nothing leaves the Mac.

## 020 - Grouping rules beyond "outermost .app"
Decision: (1) a nested bundle that is itself a regular running app (Simulator inside Xcode) gets its own row; (2) executables named like a version (`claude/versions/2.1.310`) take the nearest meaningful folder name; (3) other non-app processes group by executable name under "System & background". XPC services inside system frameworks (Safari WebContent) are not attributed to their app; that needs the private responsibility API, which we avoid.

## 021 - Force quit needs a token from a timed-out graceful quit
Decision: mirror the Cleaner's "execute accepts only a CleanPreview". `QuitCoordinator.forceQuit` accepts only a `PendingForceQuit`, which only `quit` creates after the 10 s grace period; each token works once and is discarded on cancel. The adapter re-checks pid, bundle id and launch date before acting. Quit actions are logged to a separate `action-log.jsonl` (`ActionLog`), not mixed into the clean log. Consequence: no code path can force quit automatically or hit a recycled pid.

## 022 - Active sampling only while the Apps view is really on screen
Decision: `.active` is driven by an occlusion-aware visibility reporter on the popover and on the Apps & Memory section itself, not by "main window open" (Overview or Clean don't need 3 s process samples). Added `.paused` for when background monitoring is turned off. Sleeps carry timer tolerance. Battery state is re-read each pass instead of subscribing to IOKit power notifications; Low Power Mode changes reschedule immediately. Consequence: an unplug takes effect within one background interval.

## 023 - Debug-only perf hook
Decision: Debug builds accept `-perf-open-apps` to open the Apps & Memory window at launch, so `scripts/measure-cpu.sh` can measure the window-open budget unattended. Compiled out of Release.

## 024 - Scan caches cannot authorize removal
Context: JSON scan snapshots are editable and include paths. Decision: target path actions derive from registry detection, plans are held by the Cleaner and consumed before any suspension, and the app refreshes live targets/artifacts before preview. Consequence: cached paths and unknown or replayed plans cannot authorize filesystem actions; a fresh preview is required after execution.

## 025 - Bounded tools without shell startup or environment inheritance
Context: PATH lookup through a login shell executed startup files, unlimited pipe reads exhausted memory, and terminating only a parent left descendants alive. Decision: posix_spawn with a new process group, fixed installation directories, an explicit PATH/LANG/LC_ALL environment, 1 MiB per stream, and a finite deadline. Consequence: nvm/asdf-only tools and custom environment-based configuration are unavailable; missing tools fail softly. Trusted installation directories remain a local trust boundary.

## 026 - Private, locked JSONL audit log
Decision: inject CleanLogStorage; local storage uses no-follow opens, regular-file/single-link/owner checks, 0600 mode, flock across instances, fsync, and a 16 MiB read limit. A partial final line is terminated before append. Consequence: log write failures must be reported; oversized history is unavailable until archived by the user. Logs intentionally contain exact local cleanup paths and never leave the machine.

## 027 - Descriptor-relative deletion and bounded sizing
Context: validating a path and then calling a path-based recursive API leaves a parent-symlink race. Decision: open each parent with O_NOFOLLOW, recurse with fstatat/openat/unlinkat, preserve inode identity for directory removal, and refuse crossing mount boundaries. Sizing uses the same no-follow descriptor traversal, deduplicating hard links. Consequence: unreadable, linked, overly deep or oversized trees produce partial/refused results rather than escalation. Raw filenames that cannot be represented as UTF-8 are refused or skipped.

## 028 - Stage Trash moves and fail closed across volumes
Decision: rename from the held parent descriptor into a random 0700 staging directory in durable Application Support, then call the Trash API on that private path. A failed Trash move restores the original name without overwrite; failed restoration reports the recovery path and preserves the staged data. Consequence: cross-volume staging is refused; external-volume Trash requires a future same-volume staging design. No permanent-delete fallback occurs.

## 029 - Disable unconstrained live tool cleanup
Context: shell-free argument arrays still cannot bind a tool's configuration-driven deletion to a previewed filesystem allowlist. Decision: LocalProcessRunner refuses runCleanup and exposes the reason in previews. Read-only tool measurement remains available; fake runners keep testing command result/error/fallback handling. Consequence: Docker prune, package-manager cleanup and simctl deletion are intentionally unavailable in the live app until constrained adapters have their own security review. This is a safety restriction, not an assertion that those tools are safe.

## 030 - Durable cleanup intents before mutation
Decision: persist and fsync a pending audit entry before each action, then append a completion with the same UUID. History displays the latest entry per UUID. Failure to persist intent prevents that action; failure to persist completion is reported and leaves a pending entry. Consequence: a crash or disk-full event cannot silently erase evidence that an action started. Refusals and cancellation are logged too; dry runs create no log.

## 031 - Escape untrusted UI labels without changing filesystem identities
Decision: display control, formatting and bidi scalars as visible Unicode escapes, double literal backslashes, and bound display strings to 4096 UTF-8 bytes plus an ellipsis. Dynamic cache names containing control/bidi scalars are excluded. Destructive previews reset permanent confirmation for every plan identity. Consequence: filesystem operations use original URLs; very long display text is visibly shortened. Bulk child paths are individually rendered so each remains inspectable.

## 032 - Correct inherited Phase 2 tests before hardening
Context: Phase 2 arrived as uncommitted implementation and tests. The continuation preserves that baseline, then adds red gap tests. Some inherited assertions contradicted the phase spec: name-only protection, inferred idle time without activity, and live process enumeration in unit tests. Decision: canonical system-path fixtures replace name-only protection fixtures; unknown activity must return no suggestion. Live kernel assertions move intact to an explicitly invoked diagnostic executable outside the test target. Consequence: these corrections have their own commit; new security assertions are not weakened to pass.


## 033 - Bind app termination to sampled identity and durable intent
Context: NSRunningApplication launch dates alone leave ambiguity for missing dates and subsecond PID reuse; UI-only confirmation and duplicate guards are bypassable. Decision: carry ProcessKey plus exact bundle id/path/launch date into the adapter, re-read rusage immediately before termination, refuse missing identity, reserve each PID before suspension, and require both a one-use timeout token and explicit force confirmation. Reuse CleanLogStorage for 0600, no-follow, locked, fsynced pending/completion entries. Consequence: a logging failure can prevent quitting; incomplete completions remain visible as pending. macOS offers no atomic compare-identity-and-terminate API, so the final kernel scheduling race remains a documented limitation.

## 034 - Bound monitoring inputs and fail closed on unknown activity
Decision: libproc buffers cap at 65,536 PIDs and 4 × MAXPATHLEN path bytes, UTF-8 decoding is bounded and strict, and identity caches are replaced each sample. Pure grouping rejects malformed paths without filesystem calls. Numeric sums saturate; history defaults to 512 groups and at most 1,441 buckets per group. Unknown activity produces no suggestion. Protection requires a known system bundle id paired with its canonical installation path; display names never establish identity. Consequence: resource limits can omit processes/history under extreme churn; estimates remain advisory and cannot authorize a quit.


## 035 - Bound concurrent audit-file opens
Context: the inherited 50-writer log regression intermittently fails with EIO when run with the full suite; individual-file locks are acquired only after parent descriptors have been opened. Decision: serialize LocalCleanLogStorage operations within one process, retaining per-file flock for other processes. Consequence: concurrent bursts cannot multiply audit traversal descriptors; audit operations remain off the main actor. This shared storage change also protects Phase 2 action logs. The observed failure is reproduced; descriptor pressure is a plausible cause, not a verified kernel diagnosis.


## 036 - Observation demand, sustained CPU and bounded activity
Context: a rolling average does not prove a continuously busy app, and a UI-owned async loop retained its owner while asleep. Decision: an injected Core SamplingLoop uses monotonic configuration revisions, a weak owner and one cancellable sleeper; zero subscribers schedules nothing. Enabled background monitoring is an explicit subscriber. Runaway detection uses continuous interval evidence and resets when the app instance changes, becomes frontmost or falls below threshold. Unknown initial CPU deltas do not dilute the measured average. ActivityHistory bounds event state to 512 IDs/30 days and refuses future dates; last use before the current launch cannot suggest a newly launched app. Consequence: suggestions favor false negatives when observations are incomplete. macOS cannot prove foreground/CPU activity between observations; badges describe sampled evidence only.

## 037 - Preserve additive snapshot decoding
Decision: GroupStats decodes an absent sustainedHighCPUSeconds as zero, so the Phase 3 seam remains readable as continuity evidence is added. Force-quit audit intents and outcomes share an action UUID, while the reader returns the newest outcome per UUID. Action fields are bounded before JSON encoding and malformed/oversized history never creates a quit capability. Consequence: older snapshots remain readable but cannot claim sustained CPU without evidence; invalid logs remain unavailable rather than granting authority.

## 038 - History as one JSON file per day
Context: Phase 3 needs ~400 small records with tolerant schema evolution. SQLite would add migration machinery for a key-value-by-date workload, and GRDB is a dependency. Decision: `history/day-YYYY-MM-DD.json` in a 0700 private folder via `PrivateDirectoryStorage` (descriptor-relative, no-follow, regular single-link owner files, 256 KiB read cap, atomic temp+fsync+rename). File names are built only from a validated `DayKey`. Decoding is tolerant (unknown keys ignored, missing fields default) and every value is clamped; a record naming a different day than its file is rejected. Consequence: no dependency, trivially inspectable history; cross-day queries list the folder first so reads are bounded by files present.

## 039 - Grid-sheet visual language
Context: the user supplied a reference (a printed technical sheet: grey paper, hairline grid cells, mono uppercase captions, a wide heavy display word, one red accent) and asked for light and dark modes. Decision: replace "black and white only" with one signal red, used only for the asterisk mark, warnings/high severity and the destructive confirm, always alongside a glyph or word. Paper `#E6E6E3` / carbon `#0F0F10`; ink, graphite, rule and faint tones; SF Mono labels; SF Pro Expanded Black for the one numeral per screen. Appearance follows the system or a user override (Settings). Consequence: DESIGN.md tokens updated; `App/StorageHub/Design/Theme.swift` is the single source.

## 040 - Retention anchored to existing history; locked updates
Context: pruning from the wall clock let one write under a clock set years ahead delete real history, and concurrent instances lost merged values. Decision: the prune cutoff is `min(today, newest prior record + 1 day) − retention`; day records are updated with read-transform-write under a `flock`ed `.lock` file; the recorder takes its pending counts before any suspension. Consequence: a single wrong clock reading cannot erase history; a clock that stays wrong for days still prunes as if time passed (accepted). Greeting uses sleep-inclusive monotonic time for its 1 h guard, so flipping the clock cannot spam greetings.

## 041 - Greeting and report delivery
Decision: the greeting is a non-activating `NSPanel` (no focus steal, 12 s auto-dismiss, paused while hovered) or, if chosen, a notification with automatic fallback to the panel when authorization is missing or delivery fails (common for ad-hoc builds). "Review & clean" only opens the normal preview. The weekly report notification falls back to a "report ready" panel. `com.apple.screenIsUnlocked` and wake notifications are hints; policies decide.

## 042 - Private sensor APIs in a separate, sandboxed helper
Context: temperatures and fans need private interfaces (IOHIDEventSystemClient, AppleSMC) that can change with any macOS update. Decision: they live only in `Packages/StorageHubSensors`, built as the `storagehub-sensors` command-line tool, which ships in `Contents/MacOS`. It applies the `no-write` sandbox profile before reading anything (and refuses to run if it can't), prints one JSON object, and exits. The app runs it through `ProcessRunner` with a 3 s timeout, only while a surface showing temperatures is visible, validates the output (`SensorOutputParser`: 64 KiB, value ranges, 256 sensors, escaped names), and turns it off for the session after three failures. Off by default ("experimental"). Approach informed by the open-source Stats app; no code copied (THIRD_PARTY.md). Consequence: a crash or hang in private API code cannot take down the app; Core never links IOKit private symbols.

## 043 - Security checks: baseline, alert-only, identity-bound trust
Decision: persistence monitoring compares LaunchAgents/LaunchDaemons against a baseline the user reviewed explicitly (no silent first-run trust; a corrupt baseline means "review again"). Findings are scored heuristics (one signal is always `info`; severity needs combined signals) and the UI says "heuristics, not antivirus". Trust for a process is path + code identity (cdhash or content hash), or path + team ID for Developer ID/App Store code. Trust never hides a new or changed launch item; "Accept change" adds exactly the contents shown. Finding IDs include the code identity or content hash. Actions are Reveal, Open plist, Quit (confirmation, Phase 2 coordinator), Mark trusted/Accept, Dismiss. Nothing is killed, unloaded or deleted. Consequence: some noise on first use; same-user malware can still tamper with our files (documented limitation).

## 044 - Battery saver as one schedule
Decision: `PollingSchedule` owns every non-sampling interval (disk 60 s, history 15 min, security 10 min, sensors 15 s while visible). Battery saver (auto: Low Power Mode, or on battery when the existing "slow down on battery" option is on; or forced on/off) multiplies each by 3 and pauses sensor reads. Process sampling keeps its own `SamplingPolicy`, which now honours the same override. The app runs one slow loop that wakes at the disk interval and runs whatever is due. Consequence: one place to reason about wakeups; visible UI still gets the 3 s active cadence because the user is looking.

## 045 - Opt-in update check is the only network call
Decision: Settings › Advanced › "Check for updates weekly", off by default, plus a manual "Check now". `UpdateChecker` calls `https://api.github.com/repos/<repo>/releases?per_page=20` with a generic `User-Agent: StorageHub` and nothing about the user, through an ephemeral `URLSession` (no cookies, no disk cache) that stops reading at 1 MiB. It only ever surfaces a release page whose URL is `https://github.com/<owner>/<repo>/releases/…` for the configured repository (no credentials, port or dot segments); anything else in the response is ignored. It never downloads or runs anything; no Sparkle. The repository comes from `StorageHubUpdateRepository` in Info.plist; empty means "not configured" and no request. Consequence: a compromised GitHub response can at worst show a wrong version number linking to this repository's own releases.

## 046 - Reset all data and diagnostics
Decision: "Reset all data" shows the exact folders first (`Application Support/StorageHub`, `Logs/StorageHub`, `Caches/<bundle id>`, `HTTPStorages/<bundle id>`), removes each through `PathSafety` + the no-follow removal, unlinks (never follows) a planted symlink at those names, clears the app's defaults domain, then quits so nothing in memory writes back. It is permanent (it is StorageHub's own data) and is not written to the clean log, which it deletes; os.Logger records it. "Copy diagnostics" renders versions, flags, permission states and the last 20 errors through `Redactor` (home, user and full name literals, emails, key shapes, long tokens, any path), capped at 16 KiB, onto the clipboard only. Consequence: reports are safe to paste publicly but less specific about paths.

## 047 - Project auto-discovery
Decision: the Projects page searches the home folder for project folders (a top-level `package.json`, `Cargo.toml`, `pyproject.toml`/`requirements.txt`/`setup.py`/`Pipfile`, `Package.swift`, `*.xcodeproj`/`*.xcworkspace`, `go.mod`, `Gemfile`, `pom.xml`/`build.gradle`, `composer.json`, `deno.json`, `Podfile` or `.git`). It lists tracked projects (inside a folder the artifact scan covers) and suggests the rest with **Add** / **Add all**. The walk is listings only: no sizing, no reads of file contents, no symlinks, not into hidden, `Library`, media, bundle or dependency folders, never home itself as a project, and it stops at a project (monorepo members belong to it). Caps: depth 6, 20,000 folders, 500 projects. Desktop, Documents and Downloads are skipped without Full Disk Access until the user clicks "Search them too", because macOS would otherwise ask for each folder unprompted. Discovery runs when the page opens (at most every 10 minutes) or on "Search again"; never in the background. "Add all" adds a parent folder instead when three or more suggestions share it (never home or Desktop/Documents/Downloads themselves), keeping the 64-folder scan limit. Consequence: adding a project only widens what the artifact scan measures; every clean still goes through the preview.

## 048 - Selected size equals what a clean does
Context: the Clean page counted npm, pip and Homebrew caches as selected, but the live runner refuses tool cleanup (ADR 029), so the preview showed them blocked: 4.06 GB selected, 41.4 MB cleaned. Also, on launch only static targets were loaded, so per-app caches from the cached scan appeared only after a rescan.
Decision: `Cleaner.canClean` decides selectability, and the app counts only selectable targets. When a tool may not run but the registry allows its fallback, the plan trashes the contents of the registry's fixed cache folder (listed path by path) instead of a blocked command; the executor's registry re-check accepts exactly that. Two simctl commands are allowed as exact, argument-free specs (`ToolCleanupPolicy`). New targets cover Hugging Face, Chrome's on-device model, VS Code/Cursor caches, aerial wallpapers, unused simulator runtimes and Downloads installers (CLEANUP_TARGETS.md). Launch rebuilds the live registry before applying the cached scan.
Consequence: "selected" and the preview headline match; npm cache cleaning moves `~/.npm/_cacache` contents to the Trash rather than running npm, which is equivalent for the cache and never follows npm's own configuration.

## 049 - Report what a clean actually did
Context: a real clean estimated 27.05 GB and logged 17.78 GB. Downloads installers were always refused because PathSafety protects all of `~/Downloads`; Homebrew's cache holds symlinks, which PathSafety refuses, so 13 items failed; `simctl runtime delete` finishes in the background, so the re-measure still saw 8.49 GB and logged 0.
Decision: PathSafety allows exactly one thing in Downloads: a non-hidden `.dmg`, `.pkg`, `.mpkg`, `.xip` or `.app` directly inside it (no nesting, no symlinks; those rules run first). Folder-contents plans skip symlinks, which take no space. A tool command's reclaimed bytes are the larger of the re-measured drop and the measured free-space growth around the command, capped at the estimate. The runtime parser ignores runtimes not in the `Ready` state.
Consequence: an encrypted `.dmg` kept in Downloads could be listed; it stays review tier, never pre-selected, listed by name and moved to the Trash, so it can be restored.

## 050 - Scanner fixes from a real 91%-full Mac
Context: on a Mac with 18 GB free the app missed most of what was filling it. (1) In Release builds every `~/Library/Caches/*` target was dropped: Swift 6.4 `-O` miscompiles `name.unicodeScalars.contains(where: characterSet.contains)` to always true, so the bidi/control-name filter rejected every folder (Chrome's 4.4 GB cache, Spotify, Playwright). Debug tests passed. (2) Sizing stopped at 100,000 entries and reported that as a permission error, so big caches and `node_modules` showed "Needs Full Disk Access", could not be selected, and were under-counted; files deleted mid-walk by a running app did the same. (3) A wedged Docker Desktop never answers `docker system df`; the four Docker targets held every scan slot for the 60 s timeout, cancelling did not stop it, and it was labelled "Docker not running". (4) Chrome's on-device model folder had been renamed, and per-profile caches, components, the npx cache, Docker's disk image and aerial partial downloads were not covered. (5) Overlapping project roots listed the same artifact twice.
Decision: CharacterSet predicates use explicit closures; `scripts/test-core.sh` also runs the suite in Release. Sizing has a 3,000,000-entry bound and reports hitting it as `truncated` (a lower bound with a note), never as a permission error; `ENOENT` during the walk is ignored. Tool-backed targets run in their own slots, `docker system df` times out after 20 s and a timeout reads "Docker isn't responding", and `LocalProcessRunner` kills the process group when its task is cancelled. New targets per CLEANUP_TARGETS.md; container paths wait for Full Disk Access or the protected-folders opt-in because reading another app's container can prompt. Artifact hits are de-duplicated by path. A scan requested while one runs is queued instead of dropped.
Consequence: one more full test pass (Release) in `test-core.sh`; scans of very large trees can take longer before they report, but they are cancellable.

## 051 - Scan discovered projects; raise listing and removal bounds
Context: the default project roots are `~/Developer`, `~/Projects`, `~/Code` and `~/dev`. Projects anywhere else were found by discovery but never measured until the user added each one, so on a Mac whose projects live on the Desktop and in home, 5.9 GB of build output (including a 3.4 GB `.next`) never showed. Separately, `listDirectory` threw past 10,000 entries and every caller treated that as "skip this folder"; the artifact walk had one 10,000-entry budget per root, source files included, so a single large project hid every project walked after it; and permanent removal stopped after 100,000 items, leaving a large Trash or `node_modules` half-deleted.
Decision: the project scan covers the user's roots plus every project discovery found (`AppModel.scanRoots`), behind a Settings toggle that defaults on. Scan, preview and the Cleaner's root check use that one list, and the preview runs discovery first if a relaunch left it empty. The root cap is 600 (discovery returns at most 500). `listDirectory` fails closed at 250,000 entries (configurable for tests); the artifact walk allows 2,000,000 entries and 200,000 directories per root; removal allows 10,000,000 items. Depth, device and inode checks are unchanged.
Consequence: scans measure more folders (about 3 s for 20 projects here). Discovery still respects the protected-folders opt-in, so Desktop, Documents and Downloads are only included with Full Disk Access or after the user asked.

## 052 - Project build folders in Desktop, Documents and Downloads; Dock icon while a window is open
Context: discovery and the scan listed projects in `~/Desktop`, but PathSafety refused everything below it and the planner dropped refused artifacts silently. Selecting 6.88 GB of build output opened a preview saying "Zero KB, nothing to clean". Separately, the app was a pure menu bar agent, so an open window was missing from the Dock and Cmd-Tab.
Decision: `PathSafety.validateBuildFolder` allows a recognised build folder name strictly inside a tracked or discovered project in those three folders, with at least one folder between (`~/Desktop/node_modules` stays refused). Only project artifacts use it, at plan and at execute time, together with the existing artifact check (markers, no symlinks, inside a root). Every other target keeps the plain rules. Artifacts that are refused appear in the preview as blocked, with the reason. `DockPresence` switches the activation policy to regular while a titled window is open and back to accessory when the last one closes.
Consequence: build output in personal folders can be moved to the Trash after the usual preview. A hand-made folder named like a build folder (`node_modules`, `.next`) inside a project would be listed too; it is never pre-selected.

## 053 - Direct download link with a fixed asset name
Context: the landing page's "Download the DMG" buttons opened the Releases page, which was empty. A direct link (`releases/latest/download/<name>`) is one click, but the DMG name carries the version, so a link to `StorageHub-0.2.0.dmg` would break on the next release.
Decision: each release also carries a copy of the DMG named `StorageHub.dmg`. The landing page and README link to `releases/latest/download/StorageHub.dmg`. The versioned DMG and its `.sha256` stay, for people who want to verify or keep a specific version.
Consequence: a release missing the `StorageHub.dmg` copy, or published as a draft or pre-release, breaks the download button. DISTRIBUTION.md's checklist covers this.
