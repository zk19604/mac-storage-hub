import Foundation

public enum InsightSeverity: Int, Codable, Sendable, Comparable {
    case info = 0, notice = 1, warning = 2
    public static func < (a: InsightSeverity, b: InsightSeverity) -> Bool { a.rawValue < b.rawValue }
}

/// JSON-serializable so the AI layer can later add its own, validated, alongside these.
public struct Insight: Codable, Sendable, Equatable, Identifiable {
    /// Stable rule id plus subject, e.g. `category_growth:javascript`.
    public var id: String
    public var severity: InsightSeverity
    public var title: String
    public var detail: String
    public var targetID: String?

    public init(id: String, severity: InsightSeverity, title: String, detail: String, targetID: String? = nil) {
        self.id = id; self.severity = severity; self.title = title; self.detail = detail; self.targetID = targetID
    }
}

public struct DayValue: Codable, Sendable, Equatable, Identifiable {
    public var day: DayKey
    public var value: Int64
    public var id: DayKey { day }
    public init(day: DayKey, value: Int64) { self.day = day; self.value = value }
}

public struct CategoryChange: Codable, Sendable, Equatable, Identifiable {
    public var category: String
    public var start: Int64
    public var end: Int64
    public var id: String { category }
    public init(category: String, start: Int64, end: Int64) { self.category = category; self.start = start; self.end = end }
}

public struct AppWeek: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var avgBytes: Int64
    public var days: Int
    public init(id: String, name: String, avgBytes: Int64, days: Int) {
        self.id = id; self.name = name; self.avgBytes = avgBytes; self.days = days
    }
}

public struct ReportSummary: Codable, Sendable, Equatable {
    public var freeStart: Int64?
    public var freeEnd: Int64?
    public var bytesReclaimed: Int64
    public var previousBytesReclaimed: Int64
    public var cleanCount: Int
    public var avgMemoryBytes: Int64?
    public var peakMemoryBytes: Int64?
    public var pressureEvents: Int
    public var daysRecorded: Int

    public init(freeStart: Int64? = nil, freeEnd: Int64? = nil, bytesReclaimed: Int64 = 0, previousBytesReclaimed: Int64 = 0,
                cleanCount: Int = 0, avgMemoryBytes: Int64? = nil, peakMemoryBytes: Int64? = nil,
                pressureEvents: Int = 0, daysRecorded: Int = 0) {
        self.freeStart = freeStart; self.freeEnd = freeEnd; self.bytesReclaimed = bytesReclaimed
        self.previousBytesReclaimed = previousBytesReclaimed; self.cleanCount = cleanCount
        self.avgMemoryBytes = avgMemoryBytes; self.peakMemoryBytes = peakMemoryBytes
        self.pressureEvents = pressureEvents; self.daysRecorded = daysRecorded
    }
}

public struct WeeklyReport: Codable, Sendable, Equatable {
    public var start: DayKey
    public var end: DayKey
    public var summary: ReportSummary
    public var freeSpace: [DayValue]
    public var reclaimed: [DayValue]
    public var memoryAvg: [DayValue]
    public var memoryPeak: [DayValue]
    public var categories: [CategoryChange]
    public var topApps: [AppWeek]
    public var thermalElevatedDays: Int
    public var securityFindings: Int
    public var insights: [Insight]
}

public struct ReportThresholds: Sendable, Equatable {
    public var freeDropBytes: Int64 = 5_000_000_000
    public var categoryGrowthBytes: Int64 = 2_000_000_000
    public var safeReclaimableBytes: Int64 = 5_000_000_000
    public var longRunningDays = 5
    public var longRunningBytes: Int64 = 1_000_000_000
    public var pressureEvents = 3
    public init() {}
}

/// Seam for later providers (AI). Their output is validated by the caller like any other.
public protocol InsightProvider: Sendable {
    func insights(for report: WeeklyReport) -> [Insight]
}

public enum ReportComposer {
    public static let maxInsights = 20

    public static func period(endingOn end: DayKey) -> (start: DayKey, end: DayKey) { (end, end) }

    public static func compose(current: [DailySnapshot], previous: [DailySnapshot], endingOn end: DayKey,
                               thresholds: ReportThresholds = .init()) -> WeeklyReport {
        WeeklyReport(start: end, end: end, summary: .init(), freeSpace: [], reclaimed: [], memoryAvg: [], memoryPeak: [],
                     categories: [], topApps: [], thermalElevatedDays: 0, securityFindings: 0, insights: [])
    }
}

public struct GreetingInputs: Sendable {
    public var now: Date
    public var freeBytes: Int64?
    public var yesterdayFreeBytes: Int64?
    public var topAppName: String?
    public var topAppBytes: UInt64?
    public var safeReclaimableBytes: Int64?
    /// Nil or nominal hides the line.
    public var thermalLevel: Int?

    public init(now: Date, freeBytes: Int64? = nil, yesterdayFreeBytes: Int64? = nil, topAppName: String? = nil,
                topAppBytes: UInt64? = nil, safeReclaimableBytes: Int64? = nil, thermalLevel: Int? = nil) {
        self.now = now; self.freeBytes = freeBytes; self.yesterdayFreeBytes = yesterdayFreeBytes
        self.topAppName = topAppName; self.topAppBytes = topAppBytes; self.safeReclaimableBytes = safeReclaimableBytes
        self.thermalLevel = thermalLevel
    }
}

public struct GreetingContent: Sendable, Equatable {
    public var salutation: String
    public var lines: [String]
    public var hasSafeReclaimable: Bool
}

public enum GreetingComposer {
    public static func compose(_ inputs: GreetingInputs, calendar: Calendar) -> GreetingContent {
        GreetingContent(salutation: "", lines: [], hasSafeReclaimable: false)
    }
}
