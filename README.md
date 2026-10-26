# StorageHub (working name)

A native macOS menu bar app that keeps your Mac tidy and healthy: safe disk cleanup, memory/process insight, thermal state, a daily greeting, and a weekly report with optional bring-your-own-key AI summaries.

> Status: planning. No code yet. This repo currently holds the architecture, design, and project skeleton.

## Highlights
- Preview-first, Trash-first cleanup with a full log ("you reclaimed 14 GB").
- Finds stale `node_modules`, build folders, caches, Docker and Xcode leftovers.
- Per-app memory/CPU/uptime with "should I quit this?" suggestions.
- Heuristic watchdog for suspicious processes and new persistence items (not antivirus).
- Thermal state, optional sensor temps.
- Morning greeting and weekly report; AI is optional and never executes anything.
- No telemetry. Secrets live in the Keychain.

## Docs
| File | Contents |
|---|---|
| `CLAUDE.md` | Rules and conventions for Claude Code |
| `AGENTS.md` | Agent roles, ownership, handoffs, checklists |
| `ARCHITECTURE.md` | Stack, modules, data, concurrency, testing |
| `DESIGN.md` | UX, screens, copy, accessibility |
| `docs/SAFETY.md` | Deletion rules and review checklist |
| `docs/CLEANUP_TARGETS.md` | Cleanup target registry spec |
| `docs/PRIVACY_AND_AI.md` | LLM data handling and output contract |
| `docs/DISTRIBUTION.md` | Ad-hoc signing, DMG, Gatekeeper |
| `docs/DECISIONS.md` | Decision log |

## Requirements (planned)
macOS 14+, Xcode 15+, Apple Silicon or Intel. No paid developer account needed to run locally.
