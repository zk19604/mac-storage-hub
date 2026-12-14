# Phase 4 — Thermal, sensors and security heuristics audit

Status: red tests, implementation, hostile review and adversarial stage complete. `scripts/test-core.sh` (348 tests), `scripts/typecheck-app.sh` and `xcodebuild` Debug pass. The sensor helper was built and run once on this Mac (Apple Silicon): `--list` returned CPU die, battery and gas-gauge temperatures, and no fans. Intel/SMC fan reading, Gatekeeper prompts and long-running checks on a real machine are **not verified**. No network, no new dependencies.

Scope: `Thermal/*`, `Threats/*`, `Packages/StorageHubSensors`, app `HealthModel`, `HealthView`, popover Health tab, menu bar badge.

Everything in this phase **alerts only**. No code path kills, unloads, deletes or edits anything. Quit goes through the Phase 2 coordinator after a confirmation dialog; Reveal and Open plist only show Finder.

| ID | Severity | File:line | What's wrong | Concrete exploit or failure scenario | Fix status |
|---|---|---|---|---|---|
| P4-01 | high | `Packages/StorageHubCore/Sources/StorageHubCore/Threats/Findings.swift:300` | Trusting a program suppressed every persistence change that ran it | The user trusts `/usr/bin/python3` once; malware adds `~/Library/LaunchAgents/com.update.plist` with `ProgramArguments: [/usr/bin/python3, -c, <payload>]` and is never reported | Fixed: trust removes only the program's path and signature signals; the new or changed item is always reported. Regression `trustedProgramDoesNotHideNewPersistence` |
| P4-02 | medium | `Packages/StorageHubCore/Sources/StorageHubCore/Threats/Findings.swift:241` | Interpreter launch items scored like any Apple-signed program | A new agent running `/bin/sh -c 'curl … \| sh'` showed as a weak `info` finding | Fixed: new `scriptInterpreter` signal (weight 2) for shells, script runtimes, `osascript`, `curl`/`wget`, `env`, `open`; a new interpreter item is at least medium. Regression `interpreterLaunchItemsEscalate` |
| P4-03 | medium | `Packages/StorageHubCore/Sources/StorageHubCore/Threats/CodeSignature.swift:116` | Signature cache key ignored ctime | Rewrite a cached Developer ID binary in place at the same size and restore its mtime with `touch -t`: the cached "Developer ID" verdict is reused | Fixed: `FileStamp` includes ctime, which user code cannot set. Regression `inPlaceRewriteWithRestoredMtimeIsReevaluated` |
| P4-04 | medium | `Packages/StorageHubCore/Sources/StorageHubCore/Threats/CodeSignature.swift:81` | Timed-out signature checks kept running without limit | A hung network volume or FUSE mount holding many binaries: each check leaves a blocked GCD thread, and repeated checks exhaust the pool | Fixed: at most 4 backend calls in flight, timed-out ones included; over the cap the answer is `unknown` immediately. Regression `hungSignatureChecksAreCapped` |
| P4-05 | medium | `Packages/StorageHubCore/Sources/StorageHubCore/Threats/Findings.swift:286` | Process finding ID was derived from the path only | The user dismisses a finding for `~/bin/tool`; a different binary later dropped at the same path stays silenced | Fixed: the ID includes the code identity (cdhash or content hash). Regression `processFindingIDsTrackCodeIdentity` |
| P4-06 | medium | `Packages/StorageHubCore/Sources/StorageHubCore/Threats/SecurityMonitor.swift:111` | "Mark trusted" on a launch item had no safe meaning (it trusted the program, see P4-01) | Swap the plist contents between the moment the finding is shown and the click: the new contents are accepted | Fixed: on a launch item the action becomes "Accept change". It updates the baseline only if the item's current content hash matches the finding the user saw; otherwise nothing changes. Regression `trustingPersistenceAcceptsOnlyTheSeenContents` |
| P4-07 | low | `App/StorageHub/App/HealthModel.swift:135` | Dismissed and seen finding IDs live in UserDefaults | Same-user malware runs `defaults write` to pre-dismiss its own finding ID | Accepted: code running as the user can already edit the allowlist and baseline files, or unload the app. Documented in docs/SECURITY_CHECKS.md: this is a second opinion, not tamper-proof protection |
| P4-08 | low | `Packages/StorageHubSensors/Sources/storagehub-sensors/main.swift:14` | The helper uses private IOKit/HID/SMC interfaces | A macOS update changes a struct layout or symbol; the helper crashes or returns nonsense | Contained: separate process, no-write sandbox profile applied before any read (it exits if the profile can't be applied), 3 s timeout, output parsed by `SensorOutputParser` with range checks, kill switch after 3 failures, off by default (ADR 042) |
| P4-09 | low | `Packages/StorageHubCore/Sources/StorageHubCore/Platform/ProcessRunner.swift:61` | The runner now trusts an extra absolute directory for the helper | If the directory list came from user input, any binary there could be run | Defended: only `Bundle.main` `Contents/MacOS` is passed; paths must be absolute without `..`; only names inside it resolve; the child PATH is unchanged |
| P4-10 | info | `Packages/StorageHubCore/Sources/StorageHubCore/Threats/SecurityMonitor.swift:84` | A process's binary can be swapped after it started | The real process ran a malicious binary, now deleted and replaced by an Apple-signed copy at the same path; the signature check sees the copy | Partly defended: a deleted executable is flagged (`deletedExecutable`). A same-path replacement is not detectable without per-process cdhash APIs (`csops`, private). Accepted and documented |

## Attacks tried that did not break it
- Plist in LaunchAgents that is a FIFO, a symlink to `/dev/zero`, or a self-referencing symlink: scan completes in < 2 s; items are reported as unreadable; nothing is read through a link.
- 100,000-character program path and label: title ≤ 300, evidence ≤ 700, explanation ≤ 1,000 characters.
- Process named `launchd` running unsigned from `/tmp`: high severity, Quit offered (with confirmation).
- Plist contents flipped B → A → C → B between scans: returning to the baseline contents raises nothing; B and C each get one stable ID.
- Sensor helper killed (exit 137), timed out, 200 KB of `{`, values `1e308`, `-500`, fan `1e9`, control characters in names: provider returns nil or drops the bad values; names escaped; timeout ≤ 5 s.
- 10,000 baseline items removed at once: findings capped at 500.
- Invalid UTF-8 in a plist string, a "billion laughs" entity DTD, 5,000-deep nested arrays: no hang (< 3 s), labels ≤ 512 characters.
- Process whose executable was deleted: flagged with `deletedExecutable` and `tempLocation`.
- System binaries (`/sbin`, `/System`) and relative paths are not signature-checked at all.
- Trusted ad-hoc binary swapped for another ad-hoc or unsigned binary: trust lost. An ad-hoc binary claiming a trusted team ID: not trusted.
- Allowlist file over 2 MiB: never yields a partial trust list.
- Cyclic binary plist (an array containing itself): rejected before Foundation parses it.

## Not verified (needs a real Mac session)
```
xcodegen && xcodebuild -scheme StorageHub -configuration Debug build
open <DerivedData>/Build/Products/Debug/StorageHub.app
```
1. Health → "Review startup items": the list matches `ls ~/Library/LaunchAgents /Library/LaunchAgents /Library/LaunchDaemons`. Accept it.
2. `cp` any harmless plist into `~/Library/LaunchAgents` (do not `launchctl load` it), then press "Check now": a "New launch item" finding appears, and the menu bar icon switches to the warning glyph until Health is opened. Remove the file afterwards.
3. Settings → Advanced → "Show temperatures (experimental)": Health shows CPU and battery temperatures; Diagnostics lists the raw sensors.
4. `sudo pmset -a lowpowermode 1` or heavy load: thermal state changes are reflected within seconds (macOS rarely reports anything above nominal on Apple Silicon).
5. Intel Mac: fan RPM via SMC (no Intel hardware was available).
