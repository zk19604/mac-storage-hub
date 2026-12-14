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
        switch setting {
        case .on: true
        case .off: false
        case .auto: conditions.lowPowerMode || (conditions.onBattery && slowOnBattery)
        }
    }

    static func base(_ task: PollingTask) -> TimeInterval {
        switch task {
        case .diskRefresh: 60
        case .historyRecord: 15 * 60
        case .securityCheck: 10 * 60
        case .sensorRefresh: 15
        }
    }

    /// Nil means paused. Optional work (temperatures) stops entirely in battery saver.
    public static func interval(_ task: PollingTask, saving: Bool) -> TimeInterval? {
        guard saving else { return base(task) }
        if task == .sensorRefresh { return nil }
        return base(task) * saverFactor
    }
}
