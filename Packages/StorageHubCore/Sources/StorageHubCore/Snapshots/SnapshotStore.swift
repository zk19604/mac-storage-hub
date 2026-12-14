import Foundation

public protocol SnapshotStore: Sendable {
    func snapshot(for day: DayKey) async -> DailySnapshot?
    /// Inclusive range, oldest first. Missing days are absent, never invented.
    func snapshots(from start: DayKey, through end: DayKey) async -> [DailySnapshot]
    func save(_ snapshot: DailySnapshot, today: DayKey) async throws
    /// Read-modify-write of one day under a cross-process lock, so two instances never lose updates.
    func update(_ day: DayKey, today: DayKey, _ transform: @Sendable (DailySnapshot?) -> DailySnapshot) async throws -> DailySnapshot
    func reset() async throws
}

/// One JSON file per day under Application Support/StorageHub/history. See ADR 038.
public actor FileSnapshotStore: SnapshotStore {
    public static let maxFileBytes = 256 * 1024
    public static let retentionDays = 400
    private static let prefix = "day-", suffix = ".json"

    public private(set) var skippedFiles = 0
    private let storage: PrivateDirectoryStorage
    private let retention: Int

    public init(storage: PrivateDirectoryStorage, retentionDays: Int = FileSnapshotStore.retentionDays) {
        self.storage = storage
        retention = max(1, min(retentionDays, 4000))
    }

    public static func fileName(for day: DayKey) -> String { prefix + day.description + suffix }

    static func day(fromFileName name: String) -> DayKey? {
        guard name.hasPrefix(prefix), name.hasSuffix(suffix) else { return nil }
        return DayKey(String(name.dropFirst(prefix.count).dropLast(suffix.count)))
    }

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d
    }()
    private static let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys]; return e
    }()

    private func load(_ day: DayKey) -> DailySnapshot? {
        let data: Data
        do { data = try storage.read(Self.fileName(for: day), maxBytes: Self.maxFileBytes) } catch {
            if case PrivateDirectoryError.io(let code) = error, code == ENOENT { return nil }
            skippedFiles += 1
            return nil
        }
        // A record whose content names another day is not trusted (copied or tampered).
        guard let snapshot = try? Self.decoder.decode(DailySnapshot.self, from: data), snapshot.day == day else {
            skippedFiles += 1
            return nil
        }
        return snapshot
    }

    public func snapshot(for day: DayKey) async -> DailySnapshot? { load(day) }

    public func snapshots(from start: DayKey, through end: DayKey) async -> [DailySnapshot] {
        guard start <= end, let names = try? storage.list() else { return [] }
        // List first, so the number of reads is bounded by files present, not by the range.
        let days = names.compactMap(Self.day(fromFileName:)).filter { $0 >= start && $0 <= end }.sorted().suffix(retention)
        return days.compactMap(load)
    }

    public func save(_ snapshot: DailySnapshot, today: DayKey) async throws {
        try write(snapshot)
        prune(today: today, written: snapshot.day)
    }

    public func update(_ day: DayKey, today: DayKey, _ transform: @Sendable (DailySnapshot?) -> DailySnapshot) async throws -> DailySnapshot {
        let result = try storage.withExclusiveLock { () throws -> DailySnapshot in
            var next = transform(load(day)).sanitized()
            next.day = day
            try write(next)
            return next
        }
        prune(today: today, written: day)
        return result
    }

    private func write(_ snapshot: DailySnapshot) throws {
        let clean = snapshot.sanitized()
        var data = try Self.encoder.encode(clean)
        if data.count > Self.maxFileBytes {
            var smaller = clean
            smaller.topApps = []
            smaller.reclaimableByCategory = [:]
            data = try Self.encoder.encode(smaller)
            guard data.count <= Self.maxFileBytes else { throw PrivateDirectoryError.tooLarge }
        }
        try storage.write(Self.fileName(for: clean.day), data)
    }

    /// Only our own `day-*.json` names are ever removed. The cutoff is anchored to the newest record
    /// that existed before this write, not just the wall clock, so one write under a clock set years
    /// ahead cannot erase real history (ADR 038).
    private func prune(today: DayKey, written: DayKey) {
        guard let names = try? storage.list() else { return }
        let days = names.compactMap(Self.day(fromFileName:))
        let newestPrior = days.filter { $0 != written }.max()
        let anchor = newestPrior.map { min(today, $0.adding(days: 1)) } ?? today
        let cutoff = anchor.adding(days: -retention)
        for day in days where day < cutoff {
            try? storage.remove(Self.fileName(for: day))
        }
    }

    public func reset() async throws {
        for name in try storage.list() where Self.day(fromFileName: name) != nil {
            try storage.remove(name)
        }
    }
}

/// What the app gathers each pass. Plain values so the recorder is testable without the system.
public struct SnapshotInputs: Sendable {
    public var freeBytes: Int64?
    public var totalBytes: Int64?
    public var reclaimableByCategory: [String: Int64]
    public var safeReclaimableBytes: Int64?
    public var memory: MemoryStats?
    /// Pressure transitions to warning/critical observed since the previous call.
    public var newPressureEvents: Int
    public var cleanEntries: [CleanLogEntry]
    public var thermal: ThermalSummary?
    public var security: SecuritySummary?

    public init(freeBytes: Int64? = nil, totalBytes: Int64? = nil, reclaimableByCategory: [String: Int64] = [:],
                safeReclaimableBytes: Int64? = nil, memory: MemoryStats? = nil, newPressureEvents: Int = 0,
                cleanEntries: [CleanLogEntry] = [], thermal: ThermalSummary? = nil, security: SecuritySummary? = nil) {
        self.freeBytes = freeBytes; self.totalBytes = totalBytes; self.reclaimableByCategory = reclaimableByCategory
        self.safeReclaimableBytes = safeReclaimableBytes; self.memory = memory; self.newPressureEvents = newPressureEvents
        self.cleanEntries = cleanEntries; self.thermal = thermal; self.security = security
    }
}

/// Keeps one record per local day, written at most once an hour.
public actor SnapshotRecorder {
    private let store: SnapshotStore
    private let clock: WallClock
    private let calendar: Calendar
    private let minimumInterval: TimeInterval
    private var pendingPressure = 0
    /// Wall time of our last write; a clock that moves backwards is treated as "due".
    private var lastWrite: (day: DayKey, at: Date)?

    public init(store: SnapshotStore, clock: WallClock, calendar: Calendar, minimumInterval: TimeInterval = 3600) {
        self.store = store
        self.clock = clock
        self.calendar = calendar
        self.minimumInterval = minimumInterval.isFinite ? max(0, minimumInterval) : 3600
    }

    /// Returns the record written, or nil when skipped (rate limit) or failed.
    @discardableResult
    public func record(_ inputs: SnapshotInputs, force: Bool = false) async -> DailySnapshot? {
        pendingPressure = min(100_000, pendingPressure + max(0, min(inputs.newPressureEvents, 100_000)))
        let now = clock.now
        let today = DayKey(date: now, calendar: calendar)
        if !force, let last = lastWrite, last.day == today {
            let elapsed = now.timeIntervalSince(last.at)
            if elapsed >= 0 && elapsed < minimumInterval { return nil }
        }
        // Take the pending count before suspending: a re-entrant call must not merge the same events.
        let pending = pendingPressure, calendar = calendar
        pendingPressure = 0
        let written: DailySnapshot
        do {
            written = try await store.update(today, today: today) { existing in
                var snapshot = existing ?? DailySnapshot(day: today, updatedAt: now)
                Self.merge(inputs, pending: pending, into: &snapshot, today: today, calendar: calendar)
                snapshot.updatedAt = now
                snapshot.schemaVersion = DailySnapshot.currentSchemaVersion
                return snapshot
            }
        } catch {
            pendingPressure = min(100_000, pendingPressure + pending)
            return nil
        }
        lastWrite = (today, now)
        return written
    }

    private static func merge(_ inputs: SnapshotInputs, pending: Int, into s: inout DailySnapshot, today: DayKey, calendar: Calendar) {
        if let free = Bounded.bytes(inputs.freeBytes) { s.freeBytes = free }
        if let total = Bounded.bytes(inputs.totalBytes) { s.totalBytes = total }
        if !inputs.reclaimableByCategory.isEmpty { s.reclaimableByCategory = inputs.reclaimableByCategory }
        if let safe = Bounded.bytes(inputs.safeReclaimableBytes) { s.safeReclaimableBytes = safe }
        s.pressureEvents = min(100_000, s.pressureEvents + pending)
        if let thermal = inputs.thermal { s.thermal = thermal }
        if let security = inputs.security { s.security = security }

        let todays = inputs.cleanEntries.filter { DayKey(date: $0.timestamp, calendar: calendar) == today }
        if !todays.isEmpty || s.cleanCount == 0 {
            let succeeded = todays.filter(\.success)
            s.cleanCount = succeeded.count
            s.bytesReclaimed = Bounded.saturatingSum(succeeded.map(\.bytesReclaimed))
        }

        guard let memory = inputs.memory, memory.avgUsedBytes > 0 else { return }
        let n = Int64(max(0, s.memorySamples))
        func weighted(_ old: Int64?, _ new: Int64) -> Int64 {
            guard let old, n > 0 else { return new }
            // Divide first so the weighted sum cannot overflow.
            return old / (n + 1) * n + new / (n + 1) + ((old % (n + 1)) * n + new % (n + 1)) / (n + 1)
        }
        let avg = Int64(clamping: min(memory.avgUsedBytes, UInt64(Bounded.maxBytes)))
        let peak = Int64(clamping: min(memory.peakUsedBytes, UInt64(Bounded.maxBytes)))
        s.avgMemoryBytes = weighted(s.avgMemoryBytes, avg)
        s.peakMemoryBytes = max(s.peakMemoryBytes ?? 0, peak)
        if memory.totalBytes > 0 { s.totalMemoryBytes = Int64(clamping: min(memory.totalBytes, UInt64(Bounded.maxBytes))) }

        var apps = Dictionary(s.topApps.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for group in memory.topGroups.prefix(DailySnapshot.maxTopApps * 2) {
            let gAvg = Int64(clamping: min(group.avgFootprintBytes, UInt64(Bounded.maxBytes)))
            let gPeak = Int64(clamping: min(group.peakFootprintBytes, UInt64(Bounded.maxBytes)))
            if let existing = apps[group.id] {
                apps[group.id] = AppUsage(id: group.id, name: group.displayName, bundleID: group.bundleID,
                                          avgBytes: weighted(existing.avgBytes, gAvg), peakBytes: max(existing.peakBytes, gPeak))
            } else {
                apps[group.id] = AppUsage(id: group.id, name: group.displayName, bundleID: group.bundleID, avgBytes: gAvg, peakBytes: gPeak)
            }
        }
        s.topApps = Array(apps.values.sorted { ($0.avgBytes, $0.id) > ($1.avgBytes, $1.id) }.prefix(DailySnapshot.maxTopApps))
        s.memorySamples = min(1_000_000, s.memorySamples + 1)
    }
}
