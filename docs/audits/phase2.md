# Phase 2 — Apps and memory audit

Status: hostile source review and adversarial regression stage complete; automated build/test checks pass. Interactive acceptance and long-duration performance remain unverified. This work preserves an inherited implementation before red-first gap tests (ADR 032). No cleanup or real app termination is used in tests. No network or dependency is added.

| ID | Severity | File:line | What's wrong | Concrete exploit or failure scenario | Fix status |
|---|---|---|---|---|---|
| P2-01 | high | `Packages/StorageHubCore/Sources/StorageHubCore/Processes/LibprocSampler.swift:57` | Unbounded C-string decode and stale path bytes | Nonterminated or invalid UTF-8 bytes read past the returned path | Fixed: strict bounded byte decode; fake boundary regressions |
| P2-02 | high | `Packages/StorageHubCore/Sources/StorageHubCore/Processes/QuitCoordinator.swift:128` | Missing exact process start identity and Core confirmation | Recycled PID or token-only call targets another app or bypasses confirmation | Fixed: sampled key, exact adapter checks, explicit confirmation, one-use token |
| P2-03 | high | `Packages/StorageHubCore/Sources/StorageHubCore/Processes/ActionLog.swift:51` | Path-based, unbounded, nonprivate writes; ignored errors | Log symlink overwrites a file; disk-full loses evidence of a quit | Fixed: injected hardened storage, durable intents, completion errors surfaced |
| P2-04 | medium | `Packages/StorageHubCore/Sources/StorageHubCore/Processes/QuitCoordinator.swift:93` | Actor reentrancy permits duplicate requests | Two calls suspend in termination then send multiple requests/tokens | Fixed: PID reserved before first await; bounded pending tokens; duplicate-action regressions pass |
| P2-05 | medium | `Packages/StorageHubCore/Sources/StorageHubCore/Processes/ProcessNumbers.swift:4` | Unchecked sums, multiplication, Double-to-integer conversion | UInt64.max counters trap the app; nonfinite stats poison history | Fixed numeric saturation; seeded overflow and maximum-history regressions pass |
| P2-06 | medium | `Packages/StorageHubCore/Sources/StorageHubCore/Processes/QuitAdvisor.swift:141` | Protection trusted name/id alone; missing activity inferred as unused | Spoofed Finder becomes protected; an app used before tracking is suggested | Fixed: exact canonical id/path pairs; missing last-used data fails closed |
| P2-07 | medium | `Packages/StorageHubCore/Sources/StorageHubCore/Processes/ProcessMonitor.swift:224` | High average CPU is not sustained CPU | One large spike followed by idle time produces a false 5-minute runaway claim | Fixed: sustained interval tracking, instance reset and five-minute boundary tests; unknown initial CPU excluded |
| P2-08 | medium | `Packages/StorageHubCore/Sources/StorageHubCore/Processes/SamplingLoop.swift:15` | Long-lived strong self during sleep; scheduling is not fakeable | Repeated visibility changes retain loop owners or publish a cancelled sample | Fixed: Core scheduler, injected sleeper, revision fencing, no-observer/churn/deallocation tests |
| P2-09 | medium | `App/StorageHub/MainWindow/AppsMemoryView.swift:210` | Raw process/app labels in text, alerts and menus | Bidi/control names spoof rows/confirmation; 10k names dominate layout | Fixed: bounded escaped plain-text presentation; raw identities unchanged; UI compiled, visual review unverified |
| P2-10 | medium | `Packages/StorageHubCore/Sources/StorageHubCore/Processes/ProcessMonitor.swift:99` | Buckets bounded but group/icon dictionaries can grow | Short-lived unique apps churn thousands of historical groups/icons | Fixed: Core group/bucket caps, 128 icons with live-path pruning, 512 activity IDs |
| P2-11 | medium | `Packages/StorageHubCore/Sources/StorageHubCore/Processes/LibprocSampler.swift:43` | Metadata race and conditional cache eviction | PID recycles between rusage and path lookup, or equal-size churn retains old identities | Fixed: recheck start stamp before caching; replace cache per sample |
| P2-12 | low | `Packages/StorageHubCore/Sources/StorageHubCore/Processes/SystemMemory.swift:161` | Dispatch handler cycle and unreleased host right | Recreated monitor retains pressure observer and Mach rights | Fixed: weak handler; host right released |
| P2-13 | low | `Packages/StorageHubCore/Sources/StorageHubCore/Processes/SamplingMode.swift:48` | Invalid intervals/durations unguarded | Edited settings or invalid numeric values cause hot polling or conversion trap | Fixed: finite bounded intervals and safe duration conversion; negative/nonfinite tests pass |
| P2-14 | medium | `Packages/StorageHubCore/Sources/StorageHubCore/Cleaner/CleanLog.swift:80` | Unbounded simultaneous parent/log descriptor opens | Concurrent full-suite writers intermittently return EIO | Fixed: serialize per-process operations, preserve interprocess flock; exact kernel cause unverified |
| P2-15 | low | `Packages/StorageHubCore/Sources/StorageHubCore/Processes/ActivityHistory.swift:26` | Last-used state only pruned at startup | Long-running monitor accumulates unbounded bundle IDs/future timestamps | Fixed: pure bounded ActivityHistory, injected clock, prune on each event; churn/future-date tests pass |

| P2-16 | medium | `Packages/StorageHubCore/Sources/StorageHubCore/Processes/QuitAdvisor.swift:85` | Saved activity from a previous launch can authorize a new instance | Newly launched memory-heavy app inherits days of idle time from its old instance | Fixed: last used must be at or after current launch; permanent regression |
| P2-17 | low | `Packages/StorageHubCore/Sources/StorageHubCore/Processes/AppGrouper.swift:61` | New nonoptional field breaks old snapshots | Phase 3 cannot decode snapshots lacking continuity evidence | Fixed: missing field defaults to zero; old JSON regression |
| P2-18 | medium | `Packages/StorageHubCore/Sources/StorageHubCore/Processes/ActionLog.swift:52` | Oversized fields encoded before storage limit | Caller-controlled giant label allocates huge JSON | Fixed: field bounds before encoding; oversized/corrupt/giant audit regressions |
| P2-19 | low | `App/StorageHub/App/AppActivityMonitor.swift:101` | A graceful refusal was reported as no longer running | App declines termination and UI clears the action without waiting | Fixed: identity-matched attempt always enters polling; real save-dialog behavior unverified |
| P2-R1 | medium | `App/StorageHub/App/AppActivityMonitor.swift:116` | No public atomic identity-compare-and-terminate API | Kernel could recycle a PID in the final instructions between recheck and terminate | Accepted residual OS limitation: exact key/id/path/date checked immediately before synchronous NSRunningApplication action; no await in between; never automatic |
| P2-R2 | low | `Packages/StorageHubCore/Sources/StorageHubCore/Processes/AppGrouper.swift:173` | Path attribution cannot identify framework-owned XPC helpers | Safari WebContent lives outside Safari.app, so its memory is not rolled up | Accepted: public APIs only; shown as background instead of guessed attribution |
| P2-R3 | low | `Packages/StorageHubCore/Sources/StorageHubCore/Processes/ProcessMonitor.swift:224` | Observations cannot prove behavior between samples | App briefly becomes frontmost or CPU drops between background samples | Accepted: heuristic only, explicit user action, no execution from suggestions; missing evidence fails closed |

## Review coverage

Inputs include libproc bytes/counters, running-app metadata, UserDefaults, paths and audit JSONL. Process paths are lexical grouping hints, never filesystem mutation authority. Core performs no shell execution or network call. The existing fixed-buffer system-memory adapter uses the SDK struct size and rejects failed reads. Log writes use locked, no-follow descriptors and fsync; app activity preferences are local convenience state, never termination authority.

## Executed attacks and evidence

`Phase2GapTests` adds 15 gap tests. `Phase2AdversarialTests` adds 37 tests, including more than ten independent attack ideas beyond the phase list. Inputs are faked process/activity/time/power values, injected sleepers/event sources and temporary log fixtures. Structured loops use seed `0x5eed2026` (LCG) for 500 malformed paths, 500 valid Unicode paths, 1,000 garbage-byte arrays, 1,000 extreme page-count combinations and 500 malformed audit JSON records. PID churn simulates 100 samples of 1,000 recycled process instances rather than spawning on the user's Mac.

The first red gap run reached assertion failures for confirmation, durable intents, invalid paths, unknown activity, spoofed system identity, thresholds and invalid numbers. Later adversarial red runs exposed missing scheduler/lifecycle behavior, incomplete identity comparisons, unbounded activity, nonfinite CPU, legacy Codable decoding, oversized audit fields, previous-launch activity and the five-minute CPU boundary (75% instead of 90%). These cases remain permanent regressions; no security assertion was removed or weakened. Inherited tests contradicting the spec were corrected in a separate commit (ADR 032).

Attacks that did not break the hardened implementation: duplicate/negative PIDs, reuse during metadata reads, counter wrap/reset, zero elapsed time, PID wraparound, process rename, recycled app identity at graceful and force actions, double quit during suspension, no-confirmation force calls, replayed/cancelled tokens, log disk-full before intent and during completion, log symlink/hardlink aliases, truncated/oversized JSONL, Unicode-equivalent bundles, dot traversal/NUL/oversized path components, UInt64.max sums/page counts/history, invalid dates and intervals, stale scheduling revisions, 100 visibility changes, owner deallocation while sleeping, pressure-observer disposal, and fixed history caps. File names and paths are never executed as commands. Hard links and symlinks only matter to the private audit storage; process grouping itself never authorizes filesystem changes.

## Verification results and limits

- `scripts/test-core.sh`: 231 tests in 20 suites pass (the full suite also runs inherited Phase 1 fixture integration tests). Phase 2 process, activity, clock and scheduler tests use fakes; there is no unit-test network or real app termination.
- `scripts/typecheck-app.sh`: passes with complete strict-concurrency diagnostics. No new Swift warnings were reported.
- `xcodebuild -scheme StorageHub -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/storagehub-phase2-review-build build`: succeeds, ad-hoc signed.
- Existing environment warning: missing `/opt/boost169/lib` linker search path. Xcode also reports AppIntents extraction skipped because the app does not depend on AppIntents. Neither is presented as warning-free verification.
- Explicit live diagnostic `swift run --package-path scripts/ProcessDiagnostics`: passed on this Mac, separate from unit tests. One run reported self footprint 2,769,256 bytes and CPU delta 573,904,375 ns; total RAM 17,179,869,184 bytes. These are diagnostic process values, **not StorageHub performance measurements**. System memory parts summed to total and converted CPU satisfied the thread-CPU lower-bound check. It read kernel counters, printed only self and aggregate data, and terminated no app.
- Performance budget (closed <1% over 10 minutes; open <3%): **not measured**. No claim of Activity Monitor agreement within 10%, real throwaway-app quit behavior, force-save warning behavior, visual layout/accessibility, Intel hardware, Low Power/battery hardware transitions or permission-denied behavior on a second account. These need the manual checks below. Host Mach-right release and app icon-cache pruning were source-reviewed, not profiled for leaks.
- Sampling and pending confirmations are intentionally in-memory; no Phase 3 persistence, threats, thermal or AI work is included. Local last-used preferences already existed and remain bounded convenience state. Logs are private local data; no network is added. Audit file is append-only and completion records are fsynced; UserDefaults remains macOS-managed, non-authoritative preference storage.

## Reproduce and finish manual acceptance

```sh
scripts/test-core.sh
scripts/typecheck-app.sh
xcodegen
xcodebuild -scheme StorageHub -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/storagehub-phase2-review-build build
swift run --package-path scripts/ProcessDiagnostics
open /tmp/storagehub-phase2-review-build/Build/Products/Debug/StorageHub.app
open -a 'Activity Monitor'
```

Compare three regular app groups against Activity Monitor's Memory column within one 3-second sampling interval; record deltas and target approximately 10%. Framework-owned XPC attribution is the documented exception. In Apps & Memory, sort/search/expand helpers, reveal an app, rapidly open/close the popover, switch away from the Apps section and verify the displayed cadence. With background monitoring off and both surfaces hidden, no sampling timer should remain. Test Low Power Mode and unplugging on suitable hardware.

For an explicitly disposable app, launch it yourself (for example `open -na TextEdit`), enter a throwaway unsaved document, then use StorageHub's Quit. Verify its save prompt, the ten-second wait, Force Quit confirmation with Cancel default, cancellation doing nothing, and an explicitly confirmed Force Quit. Do not use an app with real unsaved work. Check `~/Library/Application Support/StorageHub/action-log.jsonl` for pending/completion records with matching UUIDs and 0600 permissions. The automated tests do not perform these real actions.

For the performance budget, quit other StorageHub instances yourself, leave the popover closed for the first command and keep the Apps window visible for the second. These scripts launch their own StorageHub and stop only that launched instance when finished:

```sh
scripts/measure-cpu.sh /tmp/storagehub-phase2-review-build/Build/Products/Debug/StorageHub.app 600
scripts/measure-cpu.sh /tmp/storagehub-phase2-review-build/Build/Products/Debug/StorageHub.app 600 --open-apps
```

Record both outputs and machine/power conditions. `--force-active` is available for cadence diagnosis but does not establish the window-visible rendering budget. No destructive cleanup or real app termination was performed during this phase's automated checks.

