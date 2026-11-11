# ARCHITECTURE.md

## 1. Goals and non-goals
**Goals:** safe disk cleanup, light system monitoring, daily greeting, weekly report, optional BYO-key AI summaries, tiny resource footprint.
**Non-goals (v1):** Mac App Store distribution, root/privileged helper, antivirus claims, auto-updates, cloud sync, any telemetry.

## 2. Key decisions
| Decision | Choice | Why |
|---|---|---|
| Language/UI | Swift + SwiftUI, `MenuBarExtra`, Swift Charts | Native, low memory; needs low-level APIs Electron/Tauri handle poorly |
| Min OS | macOS 14 | `MenuBarExtra` (13+) plus `@Observable` and newer SwiftUI |
| Sandbox | OFF | Must read `~/Library/Caches`, Docker data, project dirs; rules out the App Store |
| Privilege | User-level only | No helper daemon in v1; revisit for `/Library/Updates` |
| Storage | SQLite via GRDB | Snapshot history, migrations, simple queries |
| Secrets | Keychain | Never plain files |
| Login item | `SMAppService.mainApp` | Modern API |
| Notifications | `UNUserNotificationCenter` | Standard |
| Private APIs | Isolated package | Breakage must not take down the app |

## 3. Repository layout
```
mac-storage-hub/
├── CLAUDE.md  AGENTS.md  ARCHITECTURE.md  DESIGN.md  README.md
├── docs/
│   ├── SAFETY.md             deletion rules, risk tiers, review checklist
│   ├── CLEANUP_TARGETS.md    target registry spec (every target, path, tier, method)
│   ├── PRIVACY_AND_AI.md     LLM payload, redaction, structured output contract
│   ├── DISTRIBUTION.md       ad-hoc signing, DMG, Gatekeeper guide
│   └── DECISIONS.md          ADR log
├── App/
│   └── StorageHub/           Xcode app target (thin SwiftUI)
│       ├── App/              @main, app lifecycle, dependency wiring
│       ├── MenuBar/          MenuBarExtra popover views
│       ├── MainWindow/       Overview, Clean, Project artifacts, History, preview sheet
│       ├── Greeting/         floating morning panel
│       ├── Report/           weekly report window + charts
│       ├── Settings/         preferences, project roots, AI config
│       ├── Onboarding/       FDA explainer, optional AI step
│       └── Resources/        assets, Info.plist, entitlements
├── Packages/
│   ├── StorageHubCore/       UI-free logic (Swift package)
│   │   ├── Sources/StorageHubCore/
│   │   │   ├── Platform/     protocols: FileSystem, ProcessRunner, Clock, Keychain
│   │   │   ├── Storage/      StorageScanner actor, target registry, size cache, stale finder
│   │   │   ├── Cleaner/      preview, trash/delete executor, clean log
│   │   │   ├── Processes/    libproc sampler, system memory, grouping, ProcessMonitor, QuitAdvisor, QuitCoordinator, ActionLog
│   │   │   ├── Threats/      signature checks, persistence baseline + diff
│   │   │   ├── Thermal/      ThermalMonitor (public API)
│   │   │   ├── Snapshots/    SnapshotStore (GRDB), migrations, models
│   │   │   ├── Scheduler/    wake/unlock listeners, greeting + weekly rules
│   │   │   └── Insights/     TemplateReport, LLMProvider(s), redaction, recommendations
│   │   └── Tests/StorageHubCoreTests/   unit tests + Fixtures/
│   └── StorageHubSensors/    OPTIONAL private-API temps/fans (isolated, fail-soft)
├── project.yml               XcodeGen spec (the .xcodeproj is generated, not committed)
├── scripts/                  test-core, typecheck-app, measure-cpu; later sign, make-dmg (shell)
└── .gitignore
```

## 4. Component model
```
 SwiftUI App (MenuBarExtra, Greeting, Report, Settings, Onboarding)
        │  observes @Observable view models / async streams
        ▼
 StorageHubCore
  ├─ StorageScanner (actor) ── TargetRegistry ── SizeCache
  ├─ Cleaner ───────────────── Preview → Trash|Delete → CleanLog
  ├─ ProcessMonitor ────────── LibprocSampler + HostSystemMemory → AppGrouper → rolling window
  ├─ QuitAdvisor / QuitCoordinator ── suggestions (pure) → terminate → ActionLog
  ├─ ThreatHeuristics ──────── signing check, persistence diff vs baseline
  ├─ ThermalMonitor ────────── ProcessInfo.thermalState
  ├─ SnapshotStore (SQLite) ── daily snapshots, clean log, baselines
  ├─ Scheduler ─────────────── wake/unlock → greeting; wake/7d → weekly report
  └─ Insights ──────────────── TemplateReport | LLMProvider → validated recommendations
        │ optional
        ▼
 StorageHubSensors (private IOKit/HID) ── returns nil on any failure
```
Dependency direction: App -> Core -> Platform protocols. Core never imports SwiftUI. Sensors is imported by the app only through a small protocol (`SensorProvider`) that Core defines; absence is normal.

## 5. Core modules

### 5.1 Storage
- **Target** = `{ id, displayName, category, paths/glob or probe, risk tier, cleanMethod, requiresFDA, requiresTool }`. Defined in the registry (see `docs/CLEANUP_TARGETS.md`).
- **Size calculation** runs on the `StorageScanner` actor using resource-key enumeration (allocated size, not logical). Results cached with mtime-based invalidation; incremental rescans only touch changed roots.
- **Free space:** `volumeAvailableCapacityForImportantUsageKey`.
- **Stale project finder:** walks user-configured project roots, matches artifact folder names (`node_modules`, `.next`, `.turbo`, `target`, `venv`, `.venv`, `build`, `dist`), uses the parent project's last-modified signal (newest non-artifact mtime, plus `.git` activity) and a staleness threshold (default 30 days). Does not descend into matched artifact folders. Skips symlink loops.
- **Tool-backed targets** (docker, brew, uv, pip, xcrun) measure via the tool (`docker system df`) and report "not installed" as an unavailable state, not an error.
- **Full Disk Access detection:** attempt a read of a protected path; surface a tri-state (granted / denied / unknown).

### 5.2 Cleaner
Pipeline: `plan(targets) -> CleanPreview -> confirm -> execute -> CleanLog`.
- `CleanPreview` lists exact paths and sizes, grouped by risk tier; it is the only input `execute` accepts.
- Default action is `FileManager.trashItem`; permanent delete is a per-run explicit option.
- Before acting, each path is canonicalized and verified to sit inside its target's declared root (symlink and `..` safe).
- Tool-backed cleans run through `ProcessRunner` with captured output.
- Results (bytes reclaimed, errors, per-item status) are written to the clean log and feed the weekly report.
- Rules in `docs/SAFETY.md` are enforced here, not in the UI.

### 5.3 Processes
Files in `Processes/`. Everything below the app layer is UI-free and tested with fakes.
- **Sampling** (`ProcessSampler`, real impl `LibprocSampler`): `proc_listallpids`, then one `proc_pid_rusage(RUSAGE_INFO_CURRENT)` per process per sample. Memory is `ri_phys_footprint` (Activity Monitor's "Memory" column; never RSS). CPU time is `ri_user_time + ri_system_time`, converted from Mach ticks with `mach_timebase_info` (125/3 ns per tick on Apple Silicon). `proc_pidinfo(PROC_PIDTBSDINFO)` and `proc_pidpath` run once per new process and are cached. All uninspectable, malformed, or vanished processes are skipped and counted. `LibprocAccess` isolates every syscall and `ProcessTimeSource` isolates wall/monotonic time. PID/path buffers and identity caches are capped; newly read metadata is bound to the rusage identity by a second start-stamp check. Buffers are reused across samples.
- **Identity:** processes are keyed by `ProcessKey(pid, startTime)` where `startTime` is `ri_proc_start_abstime`, so a recycled pid is a new process and CPU deltas never span two processes.
- **System memory** (`SystemMemoryReader`, real impl `HostSystemMemory`): `hw.memsize`, `host_statistics64(HOST_VM_INFO64)` split into app / wired / compressed / cached files / free (the five parts sum to total), `vm.swapusage`, and `kern.memorystatus_vm_pressure_level`. `MemoryPressureObserver` wraps `DispatchSource.makeMemoryPressureSource` for immediate transitions; `MemoryPressureEvents` makes transition delivery and observer disposal fakeable.
- **Grouping** (`AppGrouper`, pure): a process belongs to the outermost `.app` in its path, so Chrome/Electron helpers several bundles deep roll up. A nested bundle that is itself a regular running app (Simulator inside Xcode) gets its own row. Everything else groups by executable name (version-named executables like `claude/versions/2.1.3` use the tool folder) and is shown under "System & background". Limitation: XPC services that live in system frameworks (Safari's WebContent) can't be attributed by path; that needs the private responsibility API, which we don't use.
- **Monitor** (`ProcessMonitor` actor): CPU % = CPU-time delta / monotonic wall delta, per key (percent of one core, like Activity Monitor). A rolling window (default 60 min, 1-minute buckets, mean of bucket means) gives per-group average/peak footprint and recent CPU, plus system used memory. Tracks sustained high CPU separately, resetting on low CPU, frontmost activation, gaps and main-process identity changes; the first unknown CPU delta is excluded from rolling CPU averages. Exposes `ProcessSnapshot` and `MemoryStats` (Codable; the Phase 3 persistence seam).
- **Cadence** (`SamplingPolicy`, pure): `.active` 3 s while the popover or the Apps & Memory section is actually on screen (occlusion-aware), `.background` 30-300 s (default 60), `.batterySaver` (Low Power Mode, or on battery when enabled; default 180 s), `.paused` when background monitoring is off. `SamplingLoop` owns one cancellable, injected `SamplingSleeper`, rejects stale configuration revisions and keeps no timer with zero observers. Enabled background collection explicitly subscribes; otherwise only visible surfaces subscribe. Sleeps use timer tolerance so the OS can coalesce wakeups. `PowerStateProvider` isolates IOKit/Low Power Mode inputs.
- **Activity** (`AppActivityProvider`): real adapter `AppActivityMonitor` in the app layer, driven by NSWorkspace notifications (no polling), with pure `ActivityHistory` bookkeeping (512 bundle IDs, 30-day retention, future/invalid dates rejected). "Last used" is the moment an app stops being frontmost, kept per bundle id in UserDefaults for 30 days. Without a recorded last-frontmost event, no quit suggestion is made. Tracking history is local and bounded.
- **Quit suggestions** (`QuitAdvisor`, pure): eligible only if regular GUI app, not frontmost, not StorageHub, not system-protected, not on the user's never-suggest list. Score: memory steps (500 MB / 1 GB / 2 GB), idle steps (2 h / 1 d / 3 d), uptime steps (1 d / 3 d), +1 for low recent CPU. Gates: minimum footprint and idle (user-adjustable), minimum score 3. Separate runaway flag: continuously sampled CPU > 80% for 5+ minutes while not frontmost. All numbers in `QuitAdvisorConfig`. Output includes a reason like "Slack: 1.8 GB, open 6 days, unused for 2 days".
- **Quitting** (`QuitCoordinator` actor, `AppTerminator` protocol, real adapter `AppActivityMonitor`): `NSRunningApplication.terminate()`, then poll up to 10 s. If still running, it returns a `PendingForceQuit` token; `forceQuit` accepts only that token, once, after the user confirms data loss. The adapter re-verifies pid + sampled Mach start stamp + exact bundle id, bundle path and launch date before every action. `forceQuit(token, confirmed:)` defaults to refusal; a timed-out one-use token and explicit confirmation are both required. Duplicate PID actions are refused before suspension. Every action requires a durable pending `ActionLog` record before termination; completion failures are reported and the pending record remains. `ActionLog` reuses the protocol-backed, no-follow, 0600, locked, fsynced audit storage.

### 5.4 Threat heuristics (alert-only)
Signals: unsigned / ad-hoc signed binaries with sustained high CPU/RAM; execution from `/tmp`, hidden folders, or randomized Application Support paths; system-name mimicry; **persistence diff** of `~/Library/LaunchAgents`, `/Library/LaunchAgents`, `/Library/LaunchDaemons`, and login items versus a first-run baseline. Signature checks via `SecStaticCodeCreateWithPath` + `SecStaticCodeCheckValidity`. Output is a `Finding { severity, reason, evidence, suggestedActions: [reveal, quit] }`. Nothing is auto-acted on.

### 5.5 Thermal and sensors
v1 ships `ProcessInfo.thermalState` (+ change notifications). `StorageHubSensors` is a separate package for temps/fan RPM via IOKit/HID; sensor keys vary by chip, so it is probed at runtime, version-guarded, and wrapped so any failure yields `nil`. Reference: exelban/Stats.

### 5.6 Snapshots and history
SQLite (GRDB). Tables (indicative):
- `daily_snapshot(date, free_bytes, total_bytes, avg_ram, peak_ram, thermal_events)`
- `category_size(date, target_id, bytes)`
- `app_usage(date, bundle_id_hash_or_name, avg_footprint, peak_footprint)`
- `clean_log(id, ts, target_id, path_count, bytes_reclaimed, mode, errors)`
- `finding(id, ts, kind, severity, reason, dismissed)`
- `persistence_baseline(path, hash, first_seen)`
- `meta(key, value)` (lastGreetingDate, lastReportDate, schema version)
Migrations are versioned and forward-only. Target IDs are foreign keys by convention, so they are a stable contract.

### 5.7 Scheduler
- Triggers: `NSWorkspace.didWakeNotification`, `com.apple.screenIsUnlocked` (distributed), app launch, login.
- **Greeting rule:** first unlock where `today != lastGreetingDate` and local time >= configured earliest hour (default 5:00). Only then set `lastGreetingDate`.
- **Weekly report rule:** first wake after >= 7 days since `lastReportDate` (or start of week, configurable). Posts a notification; the window renders on open.
- A daily snapshot job runs on first wake/launch of the day if missing.
- All clocks injected for testing.

### 5.8 Insights
- `TemplateReport`: deterministic, rule-based text from snapshot deltas ("`node_modules` grew 6 GB this week"). Always available; the default.
- `LLMProvider` protocol: `func recommend(_ payload: RedactedStats) async throws -> [Recommendation]`. Implementations: Anthropic, OpenAI, Google, Ollama (local, no key). Model name is a free-text user setting.
- Pipeline: build aggregates -> redact -> show "What gets sent" preview (first call and on demand) -> send -> parse JSON -> **validate against registry IDs, drop unknowns** -> present as suggestions. The AI cannot trigger execution; the user still goes through Cleaner preview. Details in `docs/PRIVACY_AND_AI.md`.
- Keys in Keychain via the `Keychain` protocol.

## 6. Concurrency
- `StorageScanner`, `SnapshotStore`, and `ProcessMonitor` are actors (or own their isolation); UI-facing state is `@MainActor @Observable`.
- Long enumerations are cancellable (`Task` cancellation checked in loops).
- No blocking calls on the main actor; `Process` runs are async with timeouts.

## 7. Permissions and entitlements
- Sandbox off; hardened runtime on if feasible with ad-hoc signing.
- Full Disk Access: guided onboarding, re-checked on launch; features degrade per target (`requiresFDA`).
- Notifications: requested contextually, not at launch.
- Network: outbound only for the user-initiated LLM call (and later update checks).

## 8. Performance budget
- Idle (popover closed): < 0.5% CPU average, < 60 MB resident. Phase 2 target with app monitoring on: < 1% average over 10 minutes; Apps window open: < 3%.
- Measure with `scripts/measure-cpu.sh <app> [seconds] [--open-apps]` (CPU-time delta from the kernel); `--open-apps` needs a Debug build. The app also shows its own footprint and 5-minute CPU in Settings and the Apps footer.
- No full-disk scan on launch; scans are user-initiated or scheduled once daily with throttling.
- Battery-saver mode: lengthen intervals, skip background rescans.

## 9. Testing strategy
- **Unit (bulk):** target registry validation, containment checks, preview generation, staleness logic, grouping, quit scoring, greeting/report rules (fake `Clock`), redaction, JSON validation, template text.
- **Integration:** Cleaner against a temp-dir fixture tree (including symlinks, permission errors); `ProcessRunner` fakes for docker/brew/xcrun output and "not installed".
- **Snapshot/UI:** minimal; previews for key views.
- **Manual checklist:** FDA flows, wake/unlock behavior, DMG install on a clean account.
- Safety-critical paths (Cleaner, containment) require tests before merge.

## 10. Failure behavior
| Failure | Behavior |
|---|---|
| Tool not installed | Target shown as unavailable; no error dialog |
| FDA missing | Affected targets flagged; explainer link |
| Sensors module fails | Hide temps; thermal state still shown |
| LLM call fails / bad JSON | Fall back to template report; surface a quiet note |
| Partial delete failure | Log per-item, report reclaimed bytes honestly |
| DB migration error | Keep a backup, start fresh with notice rather than crash |

## 11. Open questions
- GRDB vs SwiftData (default: GRDB for explicit migrations and control).
- Greeting as floating panel vs notification (decide after prototyping; setting for both).
- Stale detection signal weighting (mtime vs git activity).

## Phase 1.5 hardening API
- `CleanPlan` carries an internal one-use token issued by its `Cleaner`. Dry runs do not consume it. Cached scans provide estimates, never path authority.
- `CleanLogStorage` is the injected audit-file boundary. Local storage locks across instances, rejects link aliases, and caps reads at 16 MiB.
- `LocalProcessRunner` uses `posix_spawn` and an isolated process group, no shell or inherited environment, explicit installation directories and capped output. See ADR 025.
- Cleaner accepts injected live registry/project-root providers. Before preview the app rebuilds targets and rescans selected IDs/artifacts; at execution Core verifies current registry membership and manifest/artifact shape.
- `ProcessRunner.runCleanup` is a distinct capability from measurement `run`; LocalProcessRunner disables unconstrained cleanup and previews expose `cleanupUnavailableReason`.
- `SafeRemoval` and `SafeSizing` are LocalFileSystem implementation details, using descriptor-relative no-follow traversal. Trash uses private durable staging (same-volume rename required).
- `ScanCacheStorage` is injectable and enforces bounded reads and atomic 0600 writes. Cleaner persists pending log intents before mutation and reports `CleanReport.loggingError`; latest-per-UUID history preserves interrupted attempts.
