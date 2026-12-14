import Foundation

public protocol SnapshotStore: Sendable {
    func snapshot(for day: DayKey) async -> DailySnapshot?
    /// Inclusive range, oldest first. Missing days are absent, never invented.
    func snapshots(from start: DayKey, through end: DayKey) async -> [DailySnapshot]
    func save(_ snapshot: DailySnapshot, today: DayKey) async throws
    func reset() async throws
}

/// One JSON file per day under Application Support/StorageHub/history.
public actor FileSnapshotStore: SnapshotStore {
    public static let maxFileBytes = 256 * 1024
    public static let retentionDays = 400

    public private(set) var skippedFiles = 0

    public init(storage: PrivateDirectoryStorage, retentionDays: Int = FileSnapshotStore.retentionDays) {}

    public static func fileName(for day: DayKey) -> String { "" }

    public func snapshot(for day: DayKey) async -> DailySnapshot? { nil }
    public func snapshots(from start: DayKey, through end: DayKey) async -> [DailySnapshot] { [] }
    public func save(_ snapshot: DailySnapshot, today: DayKey) async throws {}
    public func reset() async throws {}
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
    public init(store: SnapshotStore, clock: WallClock, calendar: Calendar, minimumInterval: TimeInterval = 3600) {}

    /// Returns the record written, or nil when skipped (rate limit) or failed.
    @discardableResult
    public func record(_ inputs: SnapshotInputs, force: Bool = false) async -> DailySnapshot? { nil }
}
