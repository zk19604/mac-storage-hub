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

    public static func period(endingOn end: DayKey) -> (start: DayKey, end: DayKey) { (end.adding(days: -6), end) }

    /// Keeps one record per day inside the period (latest update wins), oldest first.
    static func normalize(_ snapshots: [DailySnapshot], start: DayKey, end: DayKey) -> [DailySnapshot] {
        var byDay: [DayKey: DailySnapshot] = [:]
        for s in snapshots.prefix(4000) where s.day >= start && s.day <= end {
            let clean = s.sanitized()
            if let existing = byDay[s.day], existing.updatedAt > clean.updatedAt { continue }
            byDay[s.day] = clean
        }
        return byDay.values.sorted { $0.day < $1.day }
    }

    public static func compose(current: [DailySnapshot], previous: [DailySnapshot], endingOn end: DayKey,
                               thresholds: ReportThresholds = .init()) -> WeeklyReport {
        let (start, _) = period(endingOn: end)
        let days = normalize(current, start: start, end: end)
        let before = normalize(previous, start: start.adding(days: -7), end: start.adding(days: -1))

        let free = days.compactMap { s in s.freeBytes.map { DayValue(day: s.day, value: $0) } }
        let reclaimed = days.map { DayValue(day: $0.day, value: $0.bytesReclaimed) }
        let memAvg = days.compactMap { s in s.avgMemoryBytes.map { DayValue(day: s.day, value: $0) } }
        let memPeak = days.compactMap { s in s.peakMemoryBytes.map { DayValue(day: s.day, value: $0) } }

        // Category change: first and last record that mention the category.
        var firstSeen: [String: Int64] = [:], lastSeen: [String: Int64] = [:]
        for s in days {
            for (key, value) in s.reclaimableByCategory {
                if firstSeen[key] == nil { firstSeen[key] = value }
                lastSeen[key] = value
            }
        }
        let categories = lastSeen.keys.sorted().map { CategoryChange(category: $0, start: firstSeen[$0] ?? 0, end: lastSeen[$0] ?? 0) }

        // Apps: days present and mean of daily averages.
        var appDays: [String: (name: String, total: Int64, days: Int)] = [:]
        for s in days {
            for app in s.topApps {
                var entry = appDays[app.id] ?? (app.name, 0, 0)
                entry.total = Bounded.saturatingSum([entry.total, app.avgBytes])
                entry.days += 1
                appDays[app.id] = entry
            }
        }
        let topApps = appDays.map { AppWeek(id: $0.key, name: $0.value.name, avgBytes: $0.value.total / Int64(max(1, $0.value.days)), days: $0.value.days) }
            .sorted { ($0.avgBytes, $0.id) > ($1.avgBytes, $1.id) }

        let avgValues = memAvg.map(\.value)
        let summary = ReportSummary(
            freeStart: free.first?.value, freeEnd: free.last?.value,
            bytesReclaimed: Bounded.saturatingSum(days.map(\.bytesReclaimed)),
            previousBytesReclaimed: Bounded.saturatingSum(before.map(\.bytesReclaimed)),
            cleanCount: min(1_000_000, days.reduce(0) { $0 + $1.cleanCount }),
            avgMemoryBytes: avgValues.isEmpty ? nil : avgValues.reduce(Int64(0)) { $0 + $1 / Int64(avgValues.count) },
            peakMemoryBytes: memPeak.map(\.value).max(),
            pressureEvents: min(1_000_000, days.reduce(0) { $0 + $1.pressureEvents }),
            daysRecorded: days.count)

        var insights: [Insight] = []
        if free.count >= 2, let first = free.first?.value, let last = free.last?.value, first - last >= thresholds.freeDropBytes {
            insights.append(Insight(id: "free_space_drop", severity: .warning,
                                    title: "Free space fell \(ByteFormat.string(first - last)) this week",
                                    detail: "From \(ByteFormat.string(first)) on \(free.first!.day) to \(ByteFormat.string(last)) on \(free.last!.day)."))
        }
        for change in categories where change.end - change.start >= thresholds.categoryGrowthBytes {
            let label = categoryLabel(change.category)
            insights.append(Insight(id: "category_growth:" + change.category, severity: .notice,
                                    title: "\(label) grew \(ByteFormat.string(change.end - change.start))",
                                    detail: "Reclaimable \(label.lowercased()) went from \(ByteFormat.string(change.start)) to \(ByteFormat.string(change.end))."))
        }
        if let safe = days.last?.safeReclaimableBytes, safe >= thresholds.safeReclaimableBytes {
            insights.append(Insight(id: "safe_reclaimable", severity: .notice,
                                    title: "\(ByteFormat.string(safe)) is safe to clean",
                                    detail: "Caches in the safe tier rebuild themselves. Review them in the preview before anything is removed."))
        }
        for app in topApps where app.days >= thresholds.longRunningDays && app.avgBytes >= thresholds.longRunningBytes {
            let name = Bounded.string(DisplayText.escaped(app.name), 120)
            insights.append(Insight(id: "long_running_app:" + Bounded.string(app.id, 200), severity: .info,
                                    title: "\(name) used \(ByteFormat.string(app.avgBytes)) on average",
                                    detail: "It was among the largest apps on \(app.days) of \(days.count) recorded days."))
        }
        if summary.pressureEvents >= thresholds.pressureEvents {
            insights.append(Insight(id: "memory_pressure", severity: .warning,
                                    title: "Memory pressure rose \(summary.pressureEvents) times",
                                    detail: "Quitting idle apps from Apps & Memory frees memory when this happens."))
        }
        let hotDays = days.filter { ($0.thermal?.maxLevel ?? 0) >= 2 }.count
        if hotDays > 0 {
            let n = hotDays
            insights.append(Insight(id: "thermal_elevated", severity: .notice,
                                    title: "Your Mac ran hot on \(n) \(n == 1 ? "day" : "days")",
                                    detail: "macOS reported a serious or critical thermal state and slowed things down to cool off."))
        }
        let flagged = min(1_000_000, days.reduce(0) { $0 + ($1.security?.newFindings ?? 0) })
        if flagged > 0 {
            let n = flagged
            insights.append(Insight(id: "security_findings", severity: .warning,
                                    title: "\(n) security \(n == 1 ? "finding" : "findings") worth a look",
                                    detail: "Medium or high heuristic findings were raised. Open Health to review them. These are heuristics, not an antivirus verdict."))
        }
        if summary.bytesReclaimed > 0 {
            let previous = summary.previousBytesReclaimed > 0 ? " Last week: \(ByteFormat.string(summary.previousBytesReclaimed))." : ""
            insights.append(Insight(id: "bytes_reclaimed", severity: .info,
                                    title: "\(ByteFormat.string(summary.bytesReclaimed)) reclaimed",
                                    detail: "\(summary.cleanCount) items cleaned. Trashed items free space once the Trash is emptied.\(previous)"))
        }
        if insights.isEmpty {
            insights.append(Insight(id: "nothing_notable", severity: .info, title: "Nothing notable this week",
                                    detail: days.isEmpty ? "No history was recorded. History only accumulates while StorageHub runs."
                                                         : "Free space, caches and memory stayed steady."))
        }
        var seen = Set<String>()
        insights = insights.filter { seen.insert($0.id).inserted }
            .sorted { ($0.severity, $1.id) > ($1.severity, $0.id) }
        let thermalDays = days.filter { ($0.thermal?.maxLevel ?? 0) >= 2 }.count
        let findings = min(1_000_000, days.reduce(0) { $0 + ($1.security?.newFindings ?? 0) })

        return WeeklyReport(start: start, end: end, summary: summary, freeSpace: free, reclaimed: reclaimed, memoryAvg: memAvg,
                            memoryPeak: memPeak, categories: categories, topApps: Array(topApps.prefix(5)),
                            thermalElevatedDays: thermalDays, securityFindings: findings,
                            insights: Array(insights.prefix(maxInsights)).map(sanitize))
    }

    static func categoryLabel(_ raw: String) -> String {
        if let category = TargetCategory(rawValue: raw) { return category.displayName }
        return Bounded.string(DisplayText.escaped(raw), 64)
    }

    static func sanitize(_ insight: Insight) -> Insight {
        var i = insight
        i.title = Bounded.string(DisplayText.escaped(i.title), 300)
        i.detail = Bounded.string(DisplayText.escaped(i.detail), 600)
        return i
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
        let hour = calendar.component(.hour, from: inputs.now)
        let salutation = switch hour {
        case 5..<12: "Good morning."
        case 12..<18: "Good afternoon."
        case 18..<23: "Good evening."
        default: "Hello."
        }
        var lines: [String] = []
        if let free = Bounded.bytes(inputs.freeBytes) {
            var line = "\(ByteFormat.string(free)) free"
            if let yesterday = Bounded.bytes(inputs.yesterdayFreeBytes) {
                let delta = free - yesterday
                if abs(delta) >= 100_000_000 {
                    line += " (\(delta < 0 ? "\u{2212}" : "+")\(ByteFormat.string(abs(delta))) since yesterday)"
                }
            }
            lines.append(line + ".")
        }
        if let name = inputs.topAppName, let bytes = inputs.topAppBytes, bytes > 0, bytes < UInt64(Bounded.maxBytes) {
            let safeName = Bounded.string(DisplayText.escaped(name), 80)
            lines.append("\(safeName) is using \(ByteFormat.memory(bytes)).")
        }
        let safe = Bounded.bytes(inputs.safeReclaimableBytes) ?? 0
        if safe >= 100_000_000 { lines.append("\(ByteFormat.string(safe)) is safe to clean.") }
        if let level = inputs.thermalLevel, level >= 1 {
            lines.append(level >= 2 ? "The Mac is running hot." : "The Mac is running warm.")
        }
        return GreetingContent(salutation: salutation, lines: lines, hasSafeReclaimable: safe >= 100_000_000)
    }
}
