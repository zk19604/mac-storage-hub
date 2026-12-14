import Foundation

/// A local calendar day, `YYYY-MM-DD`. File names are built only from this type.
public struct DayKey: Hashable, Comparable, Codable, Sendable, CustomStringConvertible {
    public let year: Int
    public let month: Int
    public let day: Int

    public init?(year: Int, month: Int, day: Int) { return nil }
    public init?(_ string: String) { return nil }
    public init(date: Date, calendar: Calendar) { year = 1970; month = 1; day = 1 }

    public var description: String { "" }
    public var ordinal: Int { 0 }
    public func adding(days: Int) -> DayKey { self }
    public func days(to other: DayKey) -> Int { 0 }
    /// 1 = Sunday ... 7 = Saturday.
    public var weekday: Int { 1 }

    public static func < (lhs: DayKey, rhs: DayKey) -> Bool { false }

    public init(from decoder: Decoder) throws {
        throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "stub"))
    }
    public func encode(to encoder: Encoder) throws {}
}

public struct AppUsage: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var bundleID: String?
    public var avgBytes: Int64
    public var peakBytes: Int64

    public init(id: String, name: String, bundleID: String?, avgBytes: Int64, peakBytes: Int64) {
        self.id = id; self.name = name; self.bundleID = bundleID; self.avgBytes = avgBytes; self.peakBytes = peakBytes
    }
}

/// Filled by Phase 4. Optional so older records stay readable.
public struct ThermalSummary: Codable, Sendable, Equatable {
    /// 0 nominal, 1 fair, 2 serious, 3 critical.
    public var maxLevel: Int
    public var elevatedSeconds: Int
    public var eventCount: Int

    public init(maxLevel: Int, elevatedSeconds: Int, eventCount: Int) {
        self.maxLevel = maxLevel; self.elevatedSeconds = elevatedSeconds; self.eventCount = eventCount
    }
}

public struct SecuritySummary: Codable, Sendable, Equatable {
    public var newFindings: Int
    /// 0 info, 1 low, 2 medium, 3 high.
    public var highestSeverity: Int

    public init(newFindings: Int, highestSeverity: Int) {
        self.newFindings = newFindings; self.highestSeverity = highestSeverity
    }
}

/// One record per local day. Every field is optional or defaulted so old and newer files decode.
public struct DailySnapshot: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1
    public static let maxTopApps = 10
    public static let maxCategories = 32

    public var schemaVersion: Int
    public var day: DayKey
    public var updatedAt: Date
    public var freeBytes: Int64?
    public var totalBytes: Int64?
    /// Category raw value -> reclaimable bytes from the last scan.
    public var reclaimableByCategory: [String: Int64]
    public var safeReclaimableBytes: Int64?
    public var bytesReclaimed: Int64
    public var cleanCount: Int
    public var avgMemoryBytes: Int64?
    public var peakMemoryBytes: Int64?
    public var totalMemoryBytes: Int64?
    /// How many memory samples the averages are built from, so later merges weight correctly.
    public var memorySamples: Int
    public var pressureEvents: Int
    public var topApps: [AppUsage]
    public var thermal: ThermalSummary?
    public var security: SecuritySummary?

    public init(day: DayKey, updatedAt: Date) {
        schemaVersion = Self.currentSchemaVersion
        self.day = day
        self.updatedAt = updatedAt
        reclaimableByCategory = [:]
        bytesReclaimed = 0
        cleanCount = 0
        memorySamples = 0
        pressureEvents = 0
        topApps = []
    }
}
