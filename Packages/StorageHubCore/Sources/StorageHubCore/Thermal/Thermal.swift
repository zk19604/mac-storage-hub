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

    public mutating func append(_ event: ThermalEvent) {}

    public func summary(for day: DayKey, calendar: Calendar, now: Date) -> ThermalSummary {
        ThermalSummary(maxLevel: 0, elevatedSeconds: 0, eventCount: 0)
    }
}
