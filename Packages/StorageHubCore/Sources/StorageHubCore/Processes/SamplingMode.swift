import Foundation

public enum SamplingMode: String, Codable, Sendable, CaseIterable {
    /// The popover or main window is on screen.
    case active
    /// Nothing visible; still feeds the rolling window and suggestions.
    case background
    /// Low Power Mode, or on battery with battery saver enabled.
    case batterySaver
    /// Background monitoring turned off and nothing visible: no timer at all.
    case paused
}

/// Inputs the app layer gathers; kept as plain values so mode selection is a pure, tested function.
public struct PowerConditions: Sendable, Equatable {
    public var uiVisible: Bool
    public var lowPowerMode: Bool
    public var onBattery: Bool

    public init(uiVisible: Bool, lowPowerMode: Bool = false, onBattery: Bool = false) {
        self.uiVisible = uiVisible
        self.lowPowerMode = lowPowerMode
        self.onBattery = onBattery
    }
}

public struct SamplingPolicy: Sendable, Equatable {
    public var activeInterval: TimeInterval = 3
    public var backgroundInterval: TimeInterval = 60
    public var batterySaverInterval: TimeInterval = 180
    /// Slow down on battery even without Low Power Mode.
    public var saveBatteryWhenUnplugged = true
    /// When off, sampling only happens while the UI is visible.
    public var monitorInBackground = true
    /// Battery saver override (Phase 6).
    public var batterySaver: BatterySaverSetting = .auto

    public init() {}

    /// Visible UI always gets the active cadence: the user is looking, and it stops the moment they aren't.
    public func mode(for conditions: PowerConditions) -> SamplingMode {
        if conditions.uiVisible { return .active }
        if !monitorInBackground { return .paused }
        if PollingSchedule.isSaving(batterySaver, conditions: conditions, slowOnBattery: saveBatteryWhenUnplugged) { return .batterySaver }
        return .background
    }

    /// Nil means don't schedule anything.
    public func interval(for mode: SamplingMode) -> TimeInterval? {
        func bounded(_ value: TimeInterval, fallback: TimeInterval) -> TimeInterval {
            value.isFinite ? min(3600, max(1, value)) : fallback
        }
        switch mode {
        case .active: return bounded(activeInterval, fallback: 3)
        case .background: return bounded(backgroundInterval, fallback: 60)
        case .batterySaver: return max(bounded(batterySaverInterval, fallback: 180), bounded(backgroundInterval, fallback: 60))
        case .paused: return nil
        }
    }

    /// Timer slack the OS may use to coalesce wakeups. Generous in the background, tight while visible.
    public func tolerance(for mode: SamplingMode) -> TimeInterval {
        guard let interval = interval(for: mode) else { return 0 }
        return mode == .active ? interval * 0.1 : interval * 0.25
    }
}

/// App-layer adapter supplies power state without putting IOKit or ProcessInfo in scheduling logic.
public protocol PowerStateProvider: Sendable {
    var isOnBattery: Bool { get }
    var isLowPowerMode: Bool { get }
}
