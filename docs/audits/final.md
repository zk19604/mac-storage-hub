# Final audit — whole project (Phases 1–4, 6)

Status: `scripts/test-core.sh` (370 tests in 42 suites), `scripts/typecheck-app.sh`, `tests/scripts/test-scripts.sh` (34 checks) and `xcodebuild` Debug pass. `scripts/build-dmg.sh` produced `dist/StorageHub-0.1.0.dmg`, verified its signature after mounting, and printed its SHA-256. A 30-minute idle measurement of the Release build is in `docs/PERFORMANCE.md`. No dependencies beyond Apple frameworks.

Per-phase detail: `phase1-hardening.md`, `phase2.md`, `phase3.md`, `phase4.md`. This file covers the threat model and the cross-cutting re-audit.

## Threat model

**Assets.** (1) The user's files: deletion is the one thing that can really hurt. (2) Running apps and unsaved work (quit and force quit). (3) Privacy: paths, app usage history, names in diagnostics. (4) The user's trust in security findings. (5) The integrity of StorageHub's own state (history, baseline, allowlist, logs). (6) The release artifact.

**Trust boundaries.**
- User ↔ app: every destructive action needs an explicit click on a preview that lists exact paths.
- App ↔ file system: everything under the home folder is untrusted input (names, symlinks, sizes, plist contents).
- App ↔ child processes: `docker`, `brew`, `xcrun`, `tmutil`, `spctl`, the sensor helper. Their output is untrusted.
- App ↔ other processes: names, paths and signatures of running processes are attacker-controlled; NSDistributedNotification (unlock) is spoofable.
- App ↔ network: only the opt-in update check to api.github.com.
- Build ↔ release: scripts, CI, the DMG.

**Attackers considered.** A malicious or buggy app running as the user (can write files, name processes, post notifications, plant symlinks); a malicious LaunchAgent; a compromised or spoofed network response; a tampered download; the user's own mistakes. Out of scope: root or kernel compromise, physical access, a malicious Apple update.

| STRIDE | Threat | Where | Mitigation | Residual |
|---|---|---|---|---|
| Spoofing | Process names a system daemon (`launchd` in `/tmp`) | Threats | Masquerade + location + signature signals; high severity | Heuristic only |
| Spoofing | Fake `com.apple.screenIsUnlocked` floods | Scheduler | Treated as a hint; policies cap ≤ 1 greeting/day, 1 h monotonic gap, 2 s debounce | — |
| Spoofing | A same-path binary swap after trust | Threats | Trust = path + code identity/team; cache keyed by dev/inode/size/mtime/ctime | Same-path replacement after process start (P4-10) |
| Spoofing | Update response points at a foreign download | Update | Only `https://github.com/<repo>/releases/…` for the configured repo is ever shown/opened | Wrong version number at worst |
| Tampering | Symlink/hardlink swaps under a cleanup path | Cleaner, PathSafety, SafeRemoval | Component-wise no-follow descriptors, PathSafety on resolved paths, re-validation before act | TOCTOU window closed by descriptor-relative ops (Phase 1.5) |
| Tampering | Poisoned scan cache, history, clean log, baseline, allowlist | Storage, Snapshots, Threats | Size caps, tolerant decode with clamping, day/name cross-checks; plans re-derive paths from the registry; corrupt baseline = "review again", corrupt allowlist = trust nothing | Same-user malware can rewrite our files (documented) |
| Tampering | Persistence plist flipped between view and accept | Threats | "Accept change" applies only if the content hash matches the finding shown | — |
| Tampering | DYLD injection / debugger attach into StorageHub | Release | Hardened runtime on app and helper (F-02) | Ad-hoc identity changes per build |
| Repudiation | "Did StorageHub delete that?" | Cleaner, QuitCoordinator | Append-only 0600 clean log and action log, written before/after each action, line-atomic | Reset all data removes the logs on request |
| Information disclosure | Diagnostics pasted into a public issue | Diagnostics | Redactor removes home/user/full name, emails, key shapes, long tokens, every path; 16 KiB cap; property test (500 seeded cases) | Over-redaction |
| Information disclosure | Network request leaks identity | Update | Generic `User-Agent`, no cookies/cache (ephemeral), off by default | GitHub sees the IP when enabled |
| Information disclosure | os.Logger messages | Log | Interpolations private by default; only fixed strings marked public | — |
| Denial of service | Huge/deep/cyclic plists, FIFOs, `/dev/zero` | Threats | 1 MiB cap, depth/object pre-scan, cycle detection, O_NONBLOCK, regular files only | — |
| Denial of service | Hung signature checks, slow helper | Threats, Sensors | 5 s timeouts, ≤ 4 in flight, helper 3 s timeout + 3-strike kill switch | — |
| Denial of service | 10k findings / processes / projects | Threats, Storage | Caps: 400 processes, 500 findings, 2,000 items per LaunchAgents folder; 1,000-project scan tested | — |
| Elevation of privilege | Command injection via names/paths | ProcessRunner | `posix_spawn` with argv arrays, absolute executables resolved from fixed directories, sanitized environment, process-group kill on timeout | — |
| Elevation of privilege | Helper binary replaced in the bundle | Sensors | Only `Contents/MacOS` is trusted; output parsed defensively; helper sandboxed `no-write` | Same-user attacker can replace the whole app |

## Findings (this stage)

| ID | Severity | File:line | What's wrong | Concrete exploit or failure scenario | Fix status |
|---|---|---|---|---|---|
| F-01 | medium | `Packages/StorageHubCore/Sources/StorageHubCore/Processes/QuitAdvisor.swift:118` | Quit-suggestion reason embedded the raw app display name | An app named with a right-to-left override, newlines and 20,000 characters produced an unbounded, visually spoofed suggestion; every UI site escaped it, but Core relied on that | Fixed: escaped and bounded to 120 characters in Core. Regression `FinalRedTeamTests.hostileAppNameStaysInertEndToEnd` |
| F-02 | medium | `scripts/build-dmg.sh:51` | App and helper were signed without the hardened runtime | Another process running as the user launches StorageHub with `DYLD_INSERT_LIBRARIES` and runs code inside it, inheriting its Full Disk Access | Fixed: `ENABLE_HARDENED_RUNTIME: YES` for both targets; `codesign --options runtime`; the script fails if the flag is missing. Verified: the DMG build shows `flags=0x10002(adhoc,runtime)` on both binaries, launches, and the helper still reads temperatures. The first version of the flag check failed on a good signature (`grep -q` + `pipefail` → SIGPIPE); fixed by capturing the output first |
| F-03 | low | `scripts/typecheck-app.sh:11` | Unquoted `$(find …)` word-split the source list | A clone under `~/My Projects/` failed to type-check | Fixed: NUL-delimited array; found by the new script tests |
| F-04 | low | `.github/workflows/ci.yml:28` | `brew install xcodegen` is not version-pinned | A compromised Homebrew formula runs in CI | Accepted: CI has a read-only token, no secrets, never publishes; checkout is pinned by commit SHA; releases are built locally |
| F-05 | low | `Packages/StorageHubCore/Sources/StorageHubCore/Platform/DataReset.swift:35` | Reset unlinks a symlink at a StorageHub folder name without PathSafety | — (an unlink of a link only removes the link) | By design: unlinking never touches the target; regression `symlinkedFoldersAreNotFollowed` |
| F-06 | info | `App/StorageHub/App/UpdateModel.swift:77` | Opens a URL taken from a network response | A spoofed response tries to open `file://` or a foreign host | Defended: re-validated with `isAllowedReleaseURL` right before `open`; 11 hostile URL shapes tested |
| F-07 | info | distribution | DMG is ad-hoc signed, not notarized | Users must use Open Anyway; grants may reset per build | Accepted (no paid account); README guide; optional self-signed identity in docs/DISTRIBUTION.md |

Open critical or high findings: **none**.

## Cross-cutting re-audit

**Everything that deletes or moves files.** `grep removeItem|trashItem|unlink|rmdir|rm`:
- `Cleaner.swift:408-409` → `FileSystem.trashItem/removeItem` → `LocalFileSystem` (staged no-follow trash; `SafeRemoval` descriptor-relative removal). Every call is preceded by `PathSafety.validate` and re-validation inside the executor (Phase 1.5).
- `DataReset.swift:35,43`: own folders only, through `PathSafety` (F-05).
- `PrivateDirectory.swift:100,139`, `StorageScanner.swift:241`: temp files and records inside StorageHub's own 0700 folder, descriptor-relative.
- No `Process`/shell `rm` anywhere. Docker volumes are never in any command (registry has them report-only).

**Everything that executes processes.** Only `LocalProcessRunner` (`posix_spawn`, argv array, `/dev/null` stdin, sanitized environment, own process group, `SIGKILL` to the group on timeout, output caps). Callers: storage targets (`docker`, `brew`, `xcrun simctl`, `tmutil` listing only), `spctl --assess` (timeout 20 s), the sensor helper (3 s). Quits go through `NSRunningApplication.terminate/forceTerminate` in `AppActivityMonitor` via `QuitCoordinator` (identity-bound, logged, force needs confirmation).

**Everything that parses untrusted data.**
| Parser | Input | Limits |
|---|---|---|
| `BoundedPlistReader` | LaunchAgent plists | 1 MiB, depth 32, 50k objects, 16 KiB strings, no-follow, regular file |
| `SensorOutputParser` | helper stdout | 64 KiB, 256 sensors, value ranges, names escaped ≤ 64 |
| `UpdateChecker` | GitHub JSON | 1 MiB (client stops reading), ≤ 100 releases, strict semver ≤ 64 chars |
| `OutputParsing` | docker/brew/simctl output | byte caps from Phase 1.5, per-row validation |
| `DailySnapshot` | history JSON | 256 KiB, lossy arrays ≤ 64, every field clamped |
| `CleanLog`, `ActionLog` | JSONL | size caps, per-line decode, truncated line tolerated |
| `ScanSnapshot` | scan cache | size cap; paths re-derived from the registry before any plan |
| `SecurityStore` | baseline/allowlist | 2 MiB, corrupt ⇒ untrusted |
| `AppSettings.load` | UserDefaults JSON | 4 KiB |

**Everything that writes to disk.** `PrivateDirectoryStorage` (history, security), `ScanCacheStore`, `CleanLog`/`ActionLog`: all under `~/Library/Application Support/StorageHub`, 0600 files in 0700 folders, atomic temp + fsync + rename or `O_APPEND` line writes, no-follow. UserDefaults for settings. Moves to the Trash via `FileManager.trashItem`. Nothing else: no writes to `~/Library/Logs` (os.Logger only), no temp files outside our folder. The sensor helper runs with the `no-write` sandbox profile.

**Everything on the network.** One call site: `URLSessionHTTPClient.get` from `UpdateModel`, reached only by the user's "Check now" or the weekly opt-in check (off by default). No telemetry, no analytics, no crash reporter.

**Secrets.** `git grep` for key patterns: only the redactor's own regex. `.gitignore` covers `.env`, `.env.*`, `*.dmg`, `*.app`, `dist/`, `build/`, `xcuserdata/`. The app stores no secrets (the AI layer and its Keychain use are not built).

**Entitlements, Info.plist, permissions.** No entitlements file, no sandbox (by design), no usage-description strings, no Apple Events. Info.plist: `LSUIElement`, version keys, `StorageHubUpdateRepository`. Runtime permission asks: notifications (only if the user picks the notification greeting style or the report notification) and Full Disk Access (optional, explained, never required).

**Supply chain.** Zero third-party packages (`Package.swift` files list none). CI pins `actions/checkout` by commit SHA with `permissions: contents: read` and `persist-credentials: false`. Releases carry a `.sha256` file.

**Release script and DMG.** `build-dmg.sh` refuses stray `.git`, `.env*`, `*.log`, `.DS_Store`, keys and dSYMs inside the bundle, verifies the signature before and after packaging, and the DMG holds exactly `StorageHub.app` and the `Applications` link (checked by mounting `dist/StorageHub-0.1.0.dmg`).

## Final red team (all phases)
All per-phase adversarial suites ran together in the 370-test run. Cross-feature attacks added in `FinalRedTeamTests`:
- Hostile app name through suggestion → history → report → greeting: broke F-01, now fixed.
- Poisoned scan cache claiming a cache resolved to `~/Documents`: plan never mentions it, file survives a real run.
- Poisoned clean log (`Int64.max` sizes, garbage lines, NULs) into history and the report: bounded.
- A clean cancelled part-way (the closest a unit test gets to `kill -9`): every trashed item is logged, nothing logged that didn't happen. Line-atomic logs and truncated-line recovery are covered in Phase 1.5.
- Fresh account with no tools installed (Docker, Xcode, uv, Homebrew): every target answers, none fail.
- Sensor helper disabled, network down: both return "nothing" without errors.
- 1,000 project folders with `node_modules`: all found, well under 30 s.
- Multi-day clock jumps during recording: covered by Phase 3 (`clockJumpsNeitherCrashNorStall`, `clockForwardTenYearsDoesNotDestroyHistory`).

## Not verified (needs you, on a real Mac)
See `docs/QA.md` for the full matrix. Highest value:
1. Install from the DMG on a second Mac (or a fresh user account) following only the README.
2. Full Disk Access and the login item after installing a second build over the first (ad-hoc and self-signed).
3. Notification delivery for the greeting and report on an ad-hoc build.
4. Intel Mac: SMC fan reading, universal build (`UNIVERSAL=1`).
