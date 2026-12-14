import Foundation

public enum ThermalLevel: Int, Codable, Sendable, Comparable, CaseIterable {
    case nominal = 0, fair = 1, serious = 2, critical = 3

    public init(_ state: ProcessInfo.ThermalState) {
        switch state {
        case .nominal: self = .nominal
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        @unknown default: self = .serious
        }
    }

    public static func < (a: ThermalLevel, b: ThermalLevel) -> Bool { a.rawValue < b.rawValue }

    public var word: String {
        switch self {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        }
    }

    public var meaning: String {
        switch self {
        case .nominal: "Running normally."
        case .fair: "Slightly warm. Fans may be audible; performance is unaffected."
        case .serious: "Hot. macOS is slowing things down to cool off."
        case .critical: "Very hot. macOS is throttling heavily; save your work and close heavy apps."
        }
    }
}

public struct ThermalEvent: Codable, Sendable, Equatable {
    public var date: Date
    public var level: ThermalLevel
    public init(date: Date, level: ThermalLevel) { self.date = date; self.level = level }
}

/// Bounded record of thermal state changes. Summaries feed the daily snapshot.
public struct ThermalLog: Sendable {
    public static let capacity = 2000
    public private(set) var events: [ThermalEvent] = []

    public init() {}

    /// Keeps transitions only, in time order. Older or repeated levels are dropped.
    public mutating func append(_ event: ThermalEvent) {
        if let last = events.last {
            guard event.date >= last.date, event.level != last.level else { return }
        }
        events.append(event)
        if events.count > Self.capacity { events.removeFirst(events.count - Self.capacity) }
    }

    public func summary(for day: DayKey, calendar: Calendar, now: Date) -> ThermalSummary {
        guard let start = calendar.date(from: DateComponents(year: day.year, month: day.month, day: day.day)),
              let nextDay = calendar.date(byAdding: .day, value: 1, to: start) else {
            return ThermalSummary(maxLevel: 0, elevatedSeconds: 0, eventCount: 0)
        }
        let end = min(nextDay, max(start, now))
        // The level in force when the day began, then each change inside it.
        var level = events.last { $0.date < start }?.level ?? .nominal
        var cursor = start, maxLevel = level, elevated: TimeInterval = 0, count = 0
        for event in events where event.date >= start && event.date < end {
            if level >= .serious { elevated += event.date.timeIntervalSince(cursor) }
            level = event.level
            cursor = event.date
            maxLevel = max(maxLevel, level)
            count += 1
        }
        if level >= .serious { elevated += end.timeIntervalSince(cursor) }
        return ThermalSummary(maxLevel: maxLevel.rawValue, elevatedSeconds: Int(max(0, elevated)), eventCount: count)
    }
}
