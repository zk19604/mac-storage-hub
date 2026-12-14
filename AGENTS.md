# AGENTS.md

Guidance for AI coding agents (Claude Code, Codex, others) working in this repo. `CLAUDE.md` holds the hard rules; this file defines roles, boundaries, and handoffs. If they conflict, the stricter rule wins.

## Ground rules for every agent
1. Read `CLAUDE.md`, `ARCHITECTURE.md`, and the doc for your area before editing.
2. Stay inside your module's folder unless the task explicitly crosses a boundary.
3. Never weaken a safety rule to make a test or feature pass. Raise it instead.
4. Never run cleanup, `rm`, `docker prune`, `brew cleanup`, or `tmutil` against the real machine. Use temp-dir fixtures and fake `ProcessRunner`.
5. No new dependency without asking the user.
6. Update docs in the same change as behavior changes.
7. Report what was and wasn't verified. "Builds" is not "works".

## Module ownership map

| Area | Path | Notes |
|---|---|---|
| Storage scanning | `Packages/StorageHubCore/Sources/StorageHubCore/Storage` | Target registry, size calc, stale-project finder |
| Cleaning | `.../Cleaner` | Preview, trash/delete, log. Highest-risk code: needs tests for every path |
| Processes | `.../Processes` | libproc sampling, grouping, quit heuristic |
| Threat heuristics | `.../Threats` | Signature checks, persistence diff. Alert-only |
| Thermal | `.../Thermal` | Public `thermalState` log; parses (never runs private code for) sensor output |
| Sensors (private API) | `Packages/StorageHubSensors` | Isolated, optional, fail-soft |
| Snapshots | `.../Snapshots` | JSON per day via `PrivateDirectoryStorage` (ADR 038) |
| Scheduler | `.../Scheduler` | Wake/unlock, greeting and weekly-report logic |
| Insights | `.../Insights` | Template report and greeting (LLM providers not built) |
| Power, Update, Diagnostics | `.../Power`, `.../Update`, `.../Diagnostics` | Battery saver; the only network call (opt-in); redaction |
| App UI | `App/StorageHub` | SwiftUI only; no business logic. Visual tokens only from `Design/Theme.swift` |
| Release | `scripts/`, `tests/scripts`, `.github/workflows` | Shell scripts with `set -euo pipefail`, every expansion quoted (tested) |

## Suggested agent roles

### Core engineer
Implements logic in `StorageHubCore` with protocol-backed boundaries and unit tests. Does not touch SwiftUI.

### UI engineer
Implements views in `App/StorageHub` against Core's public API and `DESIGN.md`. No file-system or process calls in views; go through Core.

### Safety reviewer
Reviews every change touching `Cleaner`, the target registry, or anything that removes/terminates. Checklist:
- Is there a preview with exact paths and sizes?
- Trash-first? Is permanent delete an explicit opt-in?
- Is each action logged with bytes reclaimed?
- Can a symlink or path traversal escape the target root? (Resolve and verify containment.)
- Are Docker volumes still opt-in per volume?
- Does a "not installed" tool degrade gracefully?

### Privacy reviewer
Reviews anything in `Insights` that builds an LLM payload. Checklist:
- Payload contains only aggregates and category/target IDs.
- Usernames, home path, project names, and file names are redacted.
- "What gets sent" preview matches the actual payload byte-for-byte.
- Keys only in Keychain; never logged.
- LLM output is parsed as JSON, validated against known target IDs, unknown IDs dropped.

### Test engineer
Builds fixtures (fake home directories, fake process lists, fake `ProcessRunner` outputs) and owns the test pyramid in `docs/ARCHITECTURE.md` section 9.

### Docs keeper
Keeps `ARCHITECTURE.md`, `DESIGN.md`, `docs/*` in sync; appends to `docs/DECISIONS.md`.

## Handoffs
- Core -> UI: Core exposes `@Observable` view models or async streams in its public API. UI never reaches into internals.
- Anyone -> Safety/Privacy reviewer: mark the change "needs safety review" / "needs privacy review" in the PR or message.
- Cross-module API changes: update the API sketch in `ARCHITECTURE.md` first, then implement.

## Definition of done
- Behavior matches the relevant doc (or the doc is updated).
- Unit tests for new Core logic; fakes used for system boundaries.
- No new warnings; strict concurrency clean.
- Safety/privacy checklist passed where applicable.
- Nothing destructive was run on the real machine.

## Things agents must not do
- Add telemetry or any network call not initiated by the user (the only network use is the optional, user-keyed LLM call and optional update checks later).
- Add auto-kill or auto-delete behavior.
- Hardcode LLM model lists (model name is a user-entered string).
- Commit `.env`, keys, or personal paths.
