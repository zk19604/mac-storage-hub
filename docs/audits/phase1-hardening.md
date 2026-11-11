# Phase 1.5 scanner and cleaner audit

Scope: Phase 1 Core storage/cleaner/platform code and storage app flows. Source references below are relative to `Packages/StorageHubCore/Sources/StorageHubCore` unless prefixed with `App/`. Pre-existing, uncommitted Phase 2 work was preserved and excluded from these commits. This is a code/fixture audit, not a guarantee against every filesystem or kernel failure.

## Findings and disposition

| ID | Severity | File:line | What's wrong | Concrete exploit or failure scenario | Fix status |
|---|---|---|---|---|---|
| P01 | critical | Cleaner/Cleaner.swift:74 | Scan-cache paths supplied deletion authority | Substitute Documents subfolders in a cached target | Fixed: registry-derived paths, fresh app scans; cache targets never reconstruct registry entries |
| P02 | high | Cleaner/Cleaner.swift:189 | Replay and actor reentrancy | Concurrent execute calls run the same command twice | Fixed: issue and consume one-use plan identity before suspension; reject unknown/modified plans |
| P03 | high | Cleaner/PathSafety.swift:54 | Traversal, NUL, long paths and linked parents | A missing leaf hides a symlink parent; lexical ambiguity redirects removal | Fixed: reject malformed raw paths and linked components, Unicode-normalized/case-insensitive comparisons |
| P04 | high | Platform/ProcessRunner.swift:56 | Inherited PATH, shell startup and environment | A hostile executable earlier in PATH or loader/cache variable changes execution | Fixed: explicit installation directories, no shell lookup, minimal environment and argument arrays |
| P05 | high | Platform/ProcessRunner.swift:99 | Unlimited output and incomplete timeout cleanup | Output exhausts memory; child holds a pipe after parent exits | Fixed: 1 MiB retained raw bytes per stream, nonblocking draining, process-group spawn/kill, finite deadline |
| P06 | high | Storage/OutputParsing.swift:67 | Unsafe floating-point size conversion | NaN/infinity/huge/negative Docker sizes crash or overflow display totals | Fixed: reject invalid values and estimates over 1 PiB; parser input capped at 1 MiB |
| P07 | medium | Cleaner/CleanLog.swift:80 | Public permissions, aliases and overlapping appends | Link alias redirects log writes; concurrent instances interleave records | Fixed: anchored no-follow open, owner/single-link regular-file checks, 0600, flock, fsync; JSON encoding escapes controls |
| P08 | high | Cleaner/Cleaner.swift:137 | Re-enumerating unpreviewed bulk children | Add a file after preview and have it deleted | Fixed: record exact children in plan, render each path, remove only that set |
| P09 | critical | Platform/SafeRemoval.swift:30 | Check/use race before path-based deletion | Swap a cache parent for a Documents symlink after final validation | Fixed: openat/O_NOFOLLOW parent traversal, fstatat/unlinkat recursion, directory inode checks; Trash stages via held descriptors |
| P10 | high | Storage/ProjectArtifactScanner.swift:117 | Home/root/linked project scopes and unbounded walks | Scan unrelated trees or exhaust resources with deep/wide fixtures | Fixed: injected home, reject broad/linked roots, bound depth/entries/hits/concurrency; skip unreadable directories |
| P11 | critical | App/StorageHub/App/AppModel.swift:244 | Cache reconstructs dynamic registry targets | A forged dynamic-cache ID carries arbitrary resolvedPaths into preview | Fixed: cache stays display-only; rebuild registry and rediscover selected artifacts before preview; Core checks live providers at execution |
| P12 | high | Cleaner/Cleaner.swift:203 | Swallowed log failure and omitted refusals | Disk full permits deletion without durable evidence; blocked items disappear from history | Fixed: fsynced pending intent before action, stop if intent fails, UUID-linked completions, report write failures, log refusals/cancellation |
| P13 | medium | Storage/StorageScanner.swift:214 | Unlimited/cache numeric input and non-private writes | Huge JSON grows memory; negative/overflow totals trap UI; link parent redirects writes | Fixed: injected storage, 16 MiB cap, counts/totals validation, 0600 temp + fsync + descriptor-relative rename |
| P14 | medium | Storage/Targets/Targets+System.swift:53 | Case-sensitive exclusions and spoofed cache labels | COM.APPLE.* or newline/bidi labels evade exclusions or spoof preview | Fixed: normalized case-insensitive exclusions; reject control/bidi names; escape display text |
| P15 | high | Platform/ProcessRunner.swift:76 | Tool configuration can redirect cleanup outside preview | A tool reads a config naming a protected cache location | Fixed by restriction: live tool cleanup is blocked in preview and runCleanup; read-only measurement retained; fake command contracts still tested |
| P16 | medium | Storage/OutputParsing.swift:37 | Regex end-anchor accepts newline and long IDs | Simulator identifier ends with newline or becomes an oversized path component | Fixed: bounded ASCII identifier predicate, deduplication; malformed JSON skipped |
| P17 | medium | App/StorageHub/MainWindow/PreviewSheet.swift:20 | Permanent confirmation survives a new plan | Empty Trash/new preview inherits an earlier acknowledgement | Fixed: reset acknowledgement on plan identity change; destructive label includes item count and size |
| P18 | medium | Platform/DisplayText.swift:5 | Untrusted labels/control/bidi text rendered directly | Project name or tool error visually spoofs a different action | Fixed: visible escapes, doubled backslashes and bounded plain text; original URLs remain operation inputs |
| P19 | high | Cleaner/PathSafety.swift:39 | Broad extra allowlist and protected descendants | Allowlist `/` authorizes system removal; environment override points into Documents | Fixed: reject broad/system roots; protect user-data and credential descendants; overrides pass PathSafety |
| P20 | medium | Platform/SafeSizing.swift:13 | Path-based sizing races and unbounded identity growth | Swap a parent to a link during sizing; large hardlink/deep tree consumes memory | Fixed: bounded descriptor-relative sizing, no-follow parents/entries, hardlink identity deduplication |
| R01 | medium | Platform/SafeRemoval.swift:300 | Cross-volume Trash cannot use the staging rename | External-volume project cleanup cannot reach Trash | Accepted availability restriction: fail closed, never switch to permanent deletion; requires a future same-volume staging design |
| R02 | medium | Platform/ProcessRunner.swift:56 | Installed tools are executable code, not sandboxed | A compromised binary in an explicitly trusted installation directory can ignore measurement arguments or detach its process group | Accepted trust boundary: inherited PATH is ignored, system directories searched first; known installation directories and their installation symlinks are trusted. No claim of containing malicious code already installed there |
| R03 | low | Platform/DisplayText.swift:5 | Extremely long escaped text is shortened | A path with many formatting scalars exceeds display budget | Accepted presentation limit: visible ellipsis; underlying URL retained, logs encode original values; normal bulk paths are rendered individually |
| R04 | medium | Platform/SafeRemoval.swift:300 | Crash during Trash staging may leave an orphan | Process exits after anchored rename but before Trash completion | Accepted recoverability risk: real staging is durable in Application Support, never auto-cleaned by this code, with pending audit evidence; restore failures report the exact recovery path. Real crash recovery still needs manual validation |

No known symlink/traversal deletion escape remains in the audited live filesystem paths. Tool-owned cleanup is disabled rather than accepted as a path-containment risk. Other capabilities run at the user's privilege level; neither the filesystem adapters nor process runner are a security sandbox against arbitrary code with the same UID or root.

## Workflow and verification evidence

- Initial red commit `14ef686`: 147 tests compiled, ten assertions failed for concrete defects (path input/parent links, cache injection, replay, log mode, output cap, negative Docker sizes). Existing passing tests were retained.
- Green commit `54b5849`: all 147 tests passed; app typecheck and Debug xcodebuild completed.
- Adversarial tests committed separately in `ad1a5ac`. An uncommitted property test initially compared URL object identity, which also distinguishes directory markers; it was corrected to compare canonical path strings. The correction and concurrent-test actor capture are explained in that commit. No product expectation was weakened.
- Additional red runs demonstrated bulk-child deletion, omitted refusal logs, case/control exclusion bypass, disk-full deletion, display spoofing, newline/oversized simulator identifiers, and broad allowlist/implausible size acceptance before their fixes.
- Deterministic race injection swaps the cache parent **after final validation**, immediately before each filesystem operation. Both Trash and permanent removal refuse; the protected fixture hash/content survives.
- Final verification runs `scripts/test-core.sh`, `scripts/typecheck-app.sh`, and `xcodebuild -scheme StorageHub -configuration Debug build`. The final suite has 182 tests in 19 suites. All commands also ran before each commit.
- No third-party dependencies added. No real cleanup tool, user-data removal, network test, Docker prune, brew cleanup or tmutil execution was used. Test filesystem changes stay in disposable fixtures; injected Trash never touches the real Trash. Existing Phase 2 live sampler tests run read-only process sampling as part of the existing suite.
- Environment linker warning persists: `/opt/boost169/lib` search directory absent. This predates the changes. No new Swift concurrency warnings in the final run; this does not certify the unrelated, uncommitted Phase 2 work.

## Attacks that did not break the hardened code

1. Home, arbitrary home top-level folders, root, system locations, relative/empty/tilde paths and trailing slash variants.
2. Case and composed/decomposed Unicode variants, prefix lookalikes, traversal, NUL, oversized components and paths.
3. Leaf and parent symlinks, missing children under linked parents, linked project scopes, and late parent swaps at the removal boundary.
4. Internal directory symlinks and hardlinks: links do not expose target deletion; sizing counts a hardlinked inode once.
5. SHA-256 of the entire disposable fixture before/after dry run; no log or Trash changes.
6. Tampered scan paths, forged plan identity, replay/concurrent execution, and current-registry withdrawal.
7. New siblings after bulk preview, overlapping selections, missing paths, partial failures and cancellation (existing fixtures retained).
8. Malformed/giant tool JSON, traversal simulator IDs, newline IDs, negative/NaN/infinite/overflow/implausible Docker sizes.
9. Shell metacharacters as inert echo arguments; output flood; descendant-held pipes; invalid deadlines and NUL arguments.
10. Minimal child environment and executable outside trusted directories; no login-shell fallback.
11. Newlines/quotes/controls in JSONL, corrupt/truncated lines, simultaneous independent log instances, symlink/hardlink aliases, linked parents, oversized log and injected ENOSPC.
12. Snapshot overflow/negative totals, oversized cache, destination symlink during atomic save, and 0600 permissions.
13. Deep trees, 10,001-entry wide directory, missing scopes and zero concurrency; unsafe scopes fail closed.
14. Case variants of Apple/dedicated-cache exclusions, control/bidi labels and bounded UI strings.
15. Seeded structured path/simulator JSON generation (seed `0x51AFE`, 256 cases), retained as a permanent regression.

## Not verified and manual checks

Not verified: real NSFileManager Trash/Finder behavior, Full Disk Access/TCC prompts, case-insensitive versus case-sensitive APFS volumes, external-volume staging refusal on hardware, crash/power-loss recovery, live third-party tool measurement, DMG distribution or interactive keyboard/VoiceOver behavior. Automated temp fixtures and successful builds do not establish those behaviors.

Build and repeat automated checks from repository root:

```sh
scripts/test-core.sh
scripts/typecheck-app.sh
xcodegen
xcodebuild -scheme StorageHub -configuration Debug build
scripts/test-core.sh --filter HardeningTests
scripts/test-core.sh --filter CleanerTests
```

Optional GUI check in a disposable macOS account, with Dry run enabled first:

```sh
open -a StorageHub
```

In Settings verify both permanent toggles initially off and the Trash-space explanation visible. Preview safe items; verify exact paths, escaped labels, count/size on the destructive button and Cancel behavior. Choose permanent policy and verify the extra acknowledgement resets for each new preview. Command targets must show the disabled-cleanup reason. Use only throwaway project fixtures to check real Trash, cancellation and protected-root refusal.

For an interrupted real Trash action, inspect preserved staging without removing anything:

```sh
ls -la "$HOME/Library/Application Support/StorageHub/Trash Staging"
```

Restore the staged item using Finder after matching it to the pending audit entry; this repository never automatically purges staged data. For log permissions, reveal the configured clean-log path from the app's support directory and run `stat -f '%Lp %N' <log-path>`; expect `600`. Never run prune/delete commands to validate this audit.
