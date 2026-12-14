import Foundation

public enum SensorKind: String, Codable, Sendable {
    case cpu, gpu, battery, fan, other
}

public struct RawSensor: Codable, Sendable, Equatable, Identifiable {
    public var name: String
    public var kind: SensorKind
    public var value: Double
    public var id: String { name }
    public init(name: String, kind: SensorKind, value: Double) { self.name = name; self.kind = kind; self.value = value }
}

/// What the optional sensor helper reports. Every field is optional; absence is normal.
public struct SensorReading: Codable, Sendable, Equatable {
    public var cpuCelsius: Double?
    public var gpuCelsius: Double?
    public var batteryCelsius: Double?
    public var fanRPM: [Double]
    public var sensors: [RawSensor]

    public init(cpuCelsius: Double? = nil, gpuCelsius: Double? = nil, batteryCelsius: Double? = nil,
                fanRPM: [Double] = [], sensors: [RawSensor] = []) {
        self.cpuCelsius = cpuCelsius; self.gpuCelsius = gpuCelsius; self.batteryCelsius = batteryCelsius
        self.fanRPM = fanRPM; self.sensors = sensors
    }
}

public protocol SensorProvider: Sendable {
    /// Nil on any failure. Must never throw, hang, or crash the caller.
    func read() async -> SensorReading?
}

public struct NullSensorProvider: SensorProvider {
    public init() {}
    public func read() async -> SensorReading? { nil }
}

/// Validates the helper's stdout. The helper is a separate process precisely so that private-API
/// crashes stay outside the app; its output is untrusted bytes.
public enum SensorOutputParser {
    public static let maxBytes = 64 * 1024
    public static let maxSensors = 256

    public static func parse(_ output: String) -> SensorReading? { nil }
}

/// Runs the bundled `storagehub-sensors` helper with a short timeout through the ProcessRunner.
public struct HelperSensorProvider: SensorProvider {
    public let helperPath: String
    private let runner: ProcessRunner
    private let timeout: TimeInterval

    public init(helperPath: String, runner: ProcessRunner, timeout: TimeInterval = 3) {
        self.helperPath = helperPath; self.runner = runner; self.timeout = timeout
    }

    public func read() async -> SensorReading? { nil }
    public func diagnostics() async -> SensorReading? { nil }
}
