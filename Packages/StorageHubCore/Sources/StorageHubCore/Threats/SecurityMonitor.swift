import Foundation

/// One row of the first-run baseline review: the item plus what we can tell about its program.
public struct ReviewItem: Sendable, Equatable, Identifiable {
    public var item: LaunchItem
    public var signature: SignatureInfo?
    public var programExists: Bool
    /// What this item would raise if it were new; lets the review screen point at suspicious entries.
    public var preliminary: Finding?
    public var id: String { item.plistPath }
}

public struct SecurityReport: Sendable, Equatable {
    public var findings: [Finding]
    public var checkedProcesses: Int
    public var persistenceItems: Int
    public var unreadableDirectories: Int
    public var date: Date
}

public enum BaselineStatus: Sendable, Equatable {
    /// First run (or after reset/corruption): nothing is trusted until the user reviews.
    case needsReview(corrupt: Bool)
    case active(acceptedAt: Date, items: Int)
}

/// Orchestrates alert-only checks. It reads files and code signatures; it never deletes, kills,
/// unloads or modifies anything (ADR 043).
public actor SecurityMonitor {
    public static let maxProcessesPerCheck = 400
    public static let maxFindings = 500

    private let store: SecurityStore
    private let scanner: PersistenceScanner
    private let evaluator: CodeSignatureEvaluator
    private let home: String
    private let exists: @Sendable (String) -> Bool
    private let clock: WallClock

    public init(store: SecurityStore, scanner: PersistenceScanner, evaluator: CodeSignatureEvaluator, home: String,
                clock: WallClock = SystemWallClock(),
                exists: @escaping @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) {
        self.store = store; self.scanner = scanner; self.evaluator = evaluator; self.home = home
        self.exists = exists; self.clock = clock
    }

    public func status() async -> BaselineStatus {
        switch await store.baseline() {
        case .missing: .needsReview(corrupt: false)
        case .corrupt: .needsReview(corrupt: true)
        case .loaded(let b): .active(acceptedAt: b.acceptedAt, items: b.items.count)
        }
    }

    private func allowlist() async -> TrustAllowlist {
        // A tampered allowlist trusts nothing.
        if case .loaded(let list) = await store.allowlist() { return list }
        return TrustAllowlist()
    }

    private func signature(for program: String?) async -> (SignatureInfo?, Bool) {
        guard let program, program.hasPrefix("/") else { return (nil, false) }
        let present = exists(program)
        return (present ? await evaluator.evaluate(path: program) : nil, present)
    }

    public func reviewItems() async -> [ReviewItem] {
        let allow = await allowlist()
        var rows: [ReviewItem] = []
        for item in scanner.scan().items {
            let (signature, present) = await signature(for: item.program)
            let preliminary = ThreatRules.assess(change: .init(kind: .added, item: item), programSignature: signature,
                                                 programExists: present, home: home, allowlist: allow)
            rows.append(ReviewItem(item: item, signature: signature, programExists: present, preliminary: preliminary))
        }
        return rows.sorted { ($0.preliminary?.severity ?? .info, $1.item.plistPath) > ($1.preliminary?.severity ?? .info, $0.item.plistPath) }
    }

    /// Only the items the user saw on the review screen become the baseline.
    public func acceptBaseline(_ items: [LaunchItem]) async throws {
        try await store.saveBaseline(PersistenceBaseline(acceptedAt: clock.now, items: items))
    }

    public func check(groups: [ProcessGroup]) async -> SecurityReport {
        let allow = await allowlist()
        var findings: [Finding] = []
        var persistenceCount = 0, unreadable = 0
        if case .loaded(let baseline) = await store.baseline() {
            let scan = scanner.scan()
            persistenceCount = scan.items.count
            unreadable = scan.unreadable
            for change in PersistenceDiff.diff(baseline: baseline, current: scan.items).prefix(Self.maxFindings) {
                let (signature, present) = change.kind == .removed ? (nil, false) : await signature(for: change.item.program)
                if let f = ThreatRules.assess(change: change, programSignature: signature, programExists: present,
                                              home: home, allowlist: allow) { findings.append(f) }
            }
        }
        let facts = Self.facts(from: groups)
        for var fact in facts {
            fact.executableExists = exists(fact.path)
            if fact.executableExists { fact.signature = await evaluator.evaluate(path: fact.path) }
            if let f = ThreatRules.assess(process: fact, home: home, allowlist: allow) { findings.append(f) }
        }
        var seen = Set<String>()
        findings = findings.filter { seen.insert($0.id).inserted }
            .sorted { ($0.severity, $1.id) > ($1.severity, $0.id) }
        return SecurityReport(findings: Array(findings.prefix(Self.maxFindings)), checkedProcesses: facts.count,
                              persistenceItems: persistenceCount, unreadableDirectories: unreadable, date: clock.now)
    }

    public func trust(_ finding: Finding) async throws {
        if finding.kind == .persistence { return try await acceptIntoBaseline(finding) }
        guard let path = finding.programPath, path.hasPrefix("/"), let signature = finding.signature,
              let entry = TrustAllowlist.entry(path: path, signature: signature, now: clock.now) else { return }
        var list = await allowlist()
        list.entries.removeAll { $0.path == path }
        list.entries.append(entry)
        list.entries = Array(list.entries.suffix(TrustAllowlist.maxEntries))
        try await store.saveAllowlist(list)
    }

    /// Accepts one launch item into the baseline, but only if its current contents are the ones the
    /// finding was built from (the ID covers the content hash). Swapped since then: nothing changes (P4-06).
    private func acceptIntoBaseline(_ finding: Finding) async throws {
        guard case .loaded(var baseline) = await store.baseline() else { return }
        let current = scanner.scan().items.first { $0.plistPath == finding.subjectPath }
        if let current {
            let kind: PersistenceChange.Kind = baseline.items[current.plistPath] == nil ? .added : .modified
            guard ThreatRules.persistenceID(kind, current) == finding.id else { return }
            baseline.items[current.plistPath] = BaselineEntry(contentHash: current.contentHash, program: current.program, label: current.label)
        } else {
            // A removed item: accepting the removal drops it from the baseline.
            guard let entry = baseline.items[finding.subjectPath],
                  ThreatRules.persistenceID(.removed, LaunchItem(plistPath: finding.subjectPath, scope: .userAgents, label: entry.label,
                                                                  program: entry.program, contentHash: entry.contentHash)) == finding.id
            else { return }
            baseline.items.removeValue(forKey: finding.subjectPath)
        }
        try await store.saveBaseline(baseline)
    }

    public func reset() async throws { try await store.reset() }

    /// System-owned executables are skipped (signature checks there cost time and find nothing);
    /// one fact per path. Sustained CPU is a group measure, attributed to the group's busiest process.
    static func facts(from groups: [ProcessGroup]) -> [ProcessFacts] {
        var seen = Set<String>(), facts: [ProcessFacts] = []
        for group in groups {
            let busiest = group.processes.max { $0.cpuPercent < $1.cpuPercent }?.key
            for process in group.processes {
                guard let path = process.path, path.hasPrefix("/"), !path.hasPrefix("/System/"), !path.hasPrefix("/usr/"),
                      !path.hasPrefix("/bin/"), !path.hasPrefix("/sbin/"), !path.hasPrefix("/Library/Apple/"),
                      seen.insert(path).inserted else { continue }
                facts.append(ProcessFacts(pid: process.pid, name: process.name, path: path, footprintBytes: process.footprintBytes,
                                          sustainedHighCPUSeconds: process.key == busiest ? group.stats.sustainedHighCPUSeconds : 0))
                if facts.count >= maxProcessesPerCheck { return facts }
            }
        }
        return facts
    }
}
