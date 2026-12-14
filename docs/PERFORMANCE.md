# Performance

Budget (ARCHITECTURE.md §8): under 1% of one core on average while idle with the popover closed, under 60 MB footprint, no busy loops.

## 30-minute idle audit (2026-12-14)

**Setup.** Release build from `scripts/build-dmg.sh` (0.1.0), copied to a scratch folder and launched by `scripts/measure-cpu.sh <app> 1800`. Apple Silicon (arm64), macOS 26.6.2, plugged in, so battery saver was off (the worst case). The popover and the main window stayed closed. Default settings: security checks on, temperatures off, update check off. 20 s warm-up, then 1,800 s measured.

| Measure | Result | Budget |
|---|---|---|
| CPU time over 1,800 s | 12.06 s | — |
| Average CPU (of one core) | **0.67%** | < 1% |
| Memory footprint (`phys_footprint`) at the end | **24 MB** | < 60 MB |
| `top` CPU and power sample at 25 min, 60 s interval | 0.0% CPU, power 0.0 | — |
| Idle wakeups (`IDLEW`) in that minute | 10 | — |

**How to read it.** Most of the 12 s is the periodic work: a process sample every 30 s (idle sampling mode), the free-space refresh every 60 s, a history write every 15 minutes, and two security checks (every 10 minutes; signature results are cached, so later checks only `lstat`). The one-minute `top` window shows the floor between those jobs: about 10 wakeups a minute and no measurable CPU.

**Note.** The audited build predates turning on the hardened runtime (F-02 in `docs/audits/final.md`). That changes code-signing flags, not what the app does.

**Not measured.** On battery with battery saver on (intervals ×3, sensors paused; expected lower). With the popover open (3 s sampling while visible; costs more by design, only while looking). With temperatures on (one helper run every 15 s while visible only). An Intel Mac.

## Reproduce
```sh
scripts/build-dmg.sh
cp -R dist/build/Build/Products/Release/StorageHub.app /tmp/perf/
scripts/measure-cpu.sh /tmp/perf/StorageHub.app 1800
top -l 2 -s 60 -pid "$(pgrep -f /tmp/perf/StorageHub.app)" -stats pid,command,cpu,idlew,mem,power
```
