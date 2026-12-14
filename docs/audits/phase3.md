# Phase 3 — History, greeting and weekly report audit

Status: red tests, implementation, hostile review and adversarial stage complete. `scripts/test-core.sh` (298 tests), `scripts/typecheck-app.sh` and `xcodebuild` Debug pass. Notification delivery, the greeting panel on a real unlock, and multi-day accumulation are **not verified** (they need a real login session over several days). No network, no new dependencies.

Scope: `Platform/PrivateDirectory.swift`, `Snapshots/*`, `Scheduler/Policies.swift`, `Insights/Report.swift`, app `HistoryModel`, `Scheduler`, `Notifier`, `GreetingPanel`, `ReportView`.

| ID | Severity | File:line | What's wrong | Concrete exploit or failure scenario | Fix status |
|---|---|---|---|---|---|
| P3-01 | medium | `Packages/StorageHubCore/Sources/StorageHubCore/Snapshots/SnapshotStore.swift:98` | Retention cutoff came from the wall clock alone | Set the clock ten years ahead; the next hourly write prunes every real history record | Fixed: cutoff anchored to the newest record that existed before the write; regression `clockForwardTenYearsDoesNotDestroyHistory`. A clock left far ahead for more than a day is indistinguishable from real elapsed time (accepted, ADR 040) |
| P3-02 | medium | `Packages/StorageHubCore/Sources/StorageHubCore/Snapshots/SnapshotStore.swift:71` | Read-merge-write without a cross-process lock | Two app instances record in the same hour; one overwrites the other's merged pressure events and averages | Fixed: `update` runs read-transform-write under `flock` on `.lock`; regression `twoInstancesRecordingConcurrentlyLoseNoPressureEvents` |
| P3-03 | medium | `Packages/StorageHubCore/Sources/StorageHubCore/Snapshots/SnapshotStore.swift:167` | Actor re-entrancy: pending pressure count read across an `await` | Concurrent `record` calls on one recorder merge the same events twice or drop them | Fixed: count taken and zeroed before suspension, restored on failure; same regression |
| P3-04 | low | `Packages/StorageHubCore/Sources/StorageHubCore/Platform/PrivateDirectory.swift:55` | Concurrent first `openat(O_CREAT)` of one name returned ENOENT | Lock or temp-file open fails under contention, a record is silently skipped | Fixed: bounded retry (8 attempts, ≤ ~30 ms) on ENOENT only. Observed on APFS under test load; the kernel cause is not verified |
| P3-05 | low | `App/StorageHub/App/Scheduler.swift:81` | Every lock/wake hint gathered memory stats | A process posting `com.apple.screenIsUnlocked` in a loop makes StorageHub do work every 2 s | Fixed: events reuse the 15-minute gated `recordHistoryIfDue`; 2 s debounce; greeting decided by policy |
| P3-06 | info | `Packages/StorageHubCore/Sources/StorageHubCore/Scheduler/Policies.swift:28` | The unlock notification is spoofable by any local process | Fake unlocks try to show greetings repeatedly | Not a bug: treated as a hint. Day check plus a 1 h continuous-time gap (sleep-inclusive `CLOCK_MONOTONIC`) means ≤ 1 greeting/day and ≤ 1/hour under clock flipping; seeded flood test passes |
| P3-07 | low | `Packages/StorageHubCore/Sources/StorageHubCore/Platform/PrivateDirectory.swift:92` | Crash between temp create and rename leaves `.tmp-*` files | Repeated crashes leak small files in the history folder | Accepted: names are never listed or read; size bounded by one record (≤ 256 KiB) per crash. Reset-all-data removes the folder |
| P3-08 | info | `Packages/StorageHubCore/Sources/StorageHubCore/Snapshots/DailySnapshot.swift:217` | History files are user-writable JSON | Tampered NaN/negative/Int64.max/huge arrays | Defended: 256 KiB read cap before decoding, lossy array decode capped at 64, every field clamped (`sanitized`) on decode and encode, records whose content names another day are rejected. 2,000-case seeded mutation test |
| P3-09 | info | `App/StorageHub/App/Notifier.swift:45` | Notification `userInfo` is parsed on click | Crafted payload routes to unexpected UI | Defended: only two enum destinations accepted; content never includes paths; title/body truncated |
| P3-10 | info | `App/StorageHub/Settings/AppSettings.swift:76` | Scheduler state lives in UserDefaults | Edited defaults force a greeting or suppress reports | Accepted: local user can already change settings; values are decoded with a 4 KiB cap and policies clamp every field |

## Attacks tried that did not break it
- History folder replaced by a symlink to `~/Documents`: every operation fails with ELOOP, nothing written there.
- Symlink planted at `day-*.json` pointing at a user file: atomic rename replaces the link; the target is untouched.
- Hard-linked record, FIFO named like a record (no hang: `O_NONBLOCK`), 2 KB file against a 1 KB limit, 256 KiB+1 file: all refused.
- Every history file replaced with seeded garbage: all 60 skipped and counted.
- Folder deleted while running: recreated on next write.
- Disk full on write: error surfaced, previous record intact.
- Clock back one year, forward ten, back again; `Date.distantPast/Future`: no crash, no stall.
- 10,000 fake unlocks with random dates: ≤ 3 greetings over 10,000 s of real time.
- 3,000 random report-policy inputs: never reports a period ending today or later.
- 4,000 hostile snapshots (random 64-bit values, RTL names, 40 categories) compose in < 2 s with bounded output.

## Not verified (needs a real Mac session)
```
xcodegen && xcodebuild -scheme StorageHub -configuration Debug build
open <DerivedData>/Build/Products/Debug/StorageHub.app
```
1. Settings → Advanced → "Simulate first unlock": greeting appears once; pressing it again the same day shows nothing.
2. Lock and unlock the screen after 05:00 on a new day: greeting panel appears top-right, does not take focus, disappears after 12 s unless hovered.
3. Switch Greeting style to Notification: first use asks for permission; if denied, the panel appears instead.
4. Open the Weekly report window after a few days of running.
5. `ls -la ~/Library/Application\ Support/StorageHub/history` shows `drwx------` and `-rw-------` files.
