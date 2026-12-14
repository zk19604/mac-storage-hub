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
        guard settings.enabled else { return nil }
        let earliest = min(23, max(0, settings.earliestHour))
        guard calendar.component(.hour, from: now) >= earliest else { return nil }
        let today = DayKey(date: now, calendar: calendar)
        guard today != state.lastDay else { return nil }
        // Wall clocks can be flipped; continuous monotonic time cannot. A reboot resets it (now < last),
        // in which case only the day check applies. Non-finite values never establish "enough time passed".
        if let last = state.lastMonotonic, last.isFinite {
            guard monotonic.isFinite else { return nil }
            if monotonic >= last && monotonic - last < minimumGap { return nil }
        }
        return GreetingState(lastDay: today, lastMonotonic: monotonic.isFinite ? monotonic : nil)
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
        let today = DayKey(date: now, calendar: calendar)
        guard let anchor = state.anchorDay else { return .rebaseline(today) }
        let elapsed = anchor.days(to: today)
        // The clock moved before the anchor: start again rather than wait years.
        if elapsed < 0 { return .rebaseline(today) }
        guard settings.enabled, elapsed >= 1 else { return .notDue }
        let yesterday = today.adding(days: -1)
        if let weekday = settings.weekday, (1...7).contains(weekday) {
            return today.weekday == weekday || elapsed >= 7 ? .due(endingOn: yesterday) : .notDue
        }
        return elapsed >= 7 ? .due(endingOn: yesterday) : .notDue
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
