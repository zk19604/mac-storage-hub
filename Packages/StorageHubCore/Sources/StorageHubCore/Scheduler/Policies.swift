import Foundation

public struct GreetingSettings: Codable, Sendable, Equatable {
    public var enabled: Bool
    /// Local hour (0-23) before which unlocks never greet.
    public var earliestHour: Int

    public init(enabled: Bool = true, earliestHour: Int = 5) {
        self.enabled = enabled; self.earliestHour = earliestHour
    }
}

public struct GreetingState: Codable, Sendable, Equatable {
    public var lastDay: DayKey?
    /// Continuous (sleep-inclusive) monotonic seconds at the last greeting; guards clock flipping.
    public var lastMonotonic: TimeInterval?

    public init(lastDay: DayKey? = nil, lastMonotonic: TimeInterval? = nil) {
        self.lastDay = lastDay; self.lastMonotonic = lastMonotonic
    }
}

public enum GreetingPolicy {
    /// Minimum real time between greetings, whatever the wall clock says.
    public static let minimumGap: TimeInterval = 3600

    /// Returns the state to persist if a greeting should show now, nil otherwise.
    public static func evaluate(now: Date, monotonic: TimeInterval, state: GreetingState,
                                settings: GreetingSettings, calendar: Calendar) -> GreetingState? {
        nil
    }
}

public struct ReportSettings: Codable, Sendable, Equatable {
    public var enabled: Bool
    /// 1 = Sunday ... 7 = Saturday; nil means every 7 days.
    public var weekday: Int?

    public init(enabled: Bool = true, weekday: Int? = nil) { self.enabled = enabled; self.weekday = weekday }
}

public struct ReportState: Codable, Sendable, Equatable {
    /// Day counting starts from (first launch or last report).
    public var anchorDay: DayKey?

    public init(anchorDay: DayKey? = nil) { self.anchorDay = anchorDay }
}

public enum ReportDecision: Equatable, Sendable {
    case notDue
    case due(endingOn: DayKey)
    /// No anchor yet, or the clock moved before it: start counting again from this day.
    case rebaseline(DayKey)
}

public enum ReportPolicy {
    public static func evaluate(now: Date, state: ReportState, settings: ReportSettings, calendar: Calendar) -> ReportDecision {
        .notDue
    }
}

public enum LockEvent: Sendable, Equatable {
    case unlocked, woke, launched
}

/// Real adapter listens for `com.apple.screenIsUnlocked` (any process can post it, so it is a hint only)
/// and wake notifications. Policies decide; events never show anything on their own.
public protocol LockStateProvider: Sendable {
    func events() -> AsyncStream<LockEvent>
}
