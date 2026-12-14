import Foundation

public enum BatterySaverSetting: String, Codable, Sendable, CaseIterable, Identifiable {
    /// On in Low Power Mode, or on battery when "slow down on battery" is enabled.
    case auto
    case on
    case off
    public var id: String { rawValue }
}

/// Periodic work other than process sampling (which has its own `SamplingPolicy`).
public enum PollingTask: String, CaseIterable, Sendable {
    case diskRefresh, historyRecord, securityCheck, sensorRefresh
}

public enum PollingSchedule {
    public static let saverFactor: Double = 3

    public static func isSaving(_ setting: BatterySaverSetting, conditions: PowerConditions, slowOnBattery: Bool = true) -> Bool {
        false // stub
    }

    /// Nil means paused.
    public static func interval(_ task: PollingTask, saving: Bool) -> TimeInterval? {
        nil // stub
    }
}
