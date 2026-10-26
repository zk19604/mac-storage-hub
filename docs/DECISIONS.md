# DECISIONS.md

Short ADR log. Newest at the bottom. Format: context, decision, consequences.

## 001 - Native Swift/SwiftUI
Context: needs libproc/IOKit/Security access and tiny footprint. Decision: Swift + SwiftUI, macOS 14+. Consequence: no cross-platform; best fit for system APIs.

## 002 - Sandbox off, no helper daemon in v1
Context: must read caches, Docker data, project folders. Decision: sandbox off, user-level only. Consequence: no Mac App Store; some root-only cleanups deferred.

## 003 - Heuristic watchdog, not antivirus
Decision: alert-only signals (signing, location, persistence diff), labeled as heuristics. Consequence: no auto-remediation; docs point to Objective-See tools.

## 004 - Private sensor APIs isolated
Decision: separate `StorageHubSensors` package, runtime-probed, fail-soft. Consequence: may break across macOS updates without affecting the app.

## 005 - AI is advisory and validated
Decision: BYO key, aggregated redacted payload, JSON output mapped to registry IDs, no execution. Consequence: safe against bad or injected output.

## 006 - GRDB for history
Decision: SQLite via GRDB over SwiftData for explicit migrations. Revisit if friction appears.

## 007 - Ad-hoc signed DMG distribution
Decision: GitHub Releases, Gatekeeper bypass documented. Revisit notarization if audience grows.
