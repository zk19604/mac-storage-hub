# Security checks: what they are and aren't

StorageHub's Health page runs **heuristics, not antivirus**. It is a second opinion that can point at things worth a look. It never kills, unloads, deletes or edits anything on its own.

## What it checks
- **Startup items.** On first use you review everything in `~/Library/LaunchAgents`, `/Library/LaunchAgents` and `/Library/LaunchDaemons`, and accept it as your baseline. After that, added, changed and removed items are reported. "Accept change" adds exactly the contents you saw; if the file changed again since, nothing is accepted.
- **Running programs** (from the Apps & Memory sampler, at most every 10 minutes): where they run from (temporary or hidden folders, randomly named Application Support folders), whether a system process name is used outside system folders, whether the executable was deleted, and code signature (unsigned, ad-hoc, invalid). Heavy CPU or memory only adds weight; on its own it is never a security finding.
- One signal alone is `info`. Severity rises only when signals combine.

## Trust
"Mark trusted" trusts that exact binary at that path (its code hash), or for Developer ID and App Store apps, that path signed by that developer team. A replaced binary is no longer trusted. Trusting a program never hides a new startup item that runs it.

## Limits
- Malware running as you can edit StorageHub's settings and files, or simply quit it. Treat a clean Health page as "nothing obvious", not "safe".
- System locations and Apple-signed system processes are skipped for speed.
- A binary replaced at the same path after a process started is checked as the new file.

## For real protection
- **XProtect** and **Gatekeeper** are built into macOS. Keep macOS updated.
- **KnockKnock** (Objective-See): a thorough one-shot persistence scan.
- **BlockBlock** (Objective-See): real-time alerts when something installs persistence.
