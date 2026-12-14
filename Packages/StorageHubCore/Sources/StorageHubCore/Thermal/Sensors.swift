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

    private struct Wire: Decodable {
        var cpuCelsius: Double?
        var gpuCelsius: Double?
        var batteryCelsius: Double?
        var fanRPM: [Double]?
        var sensors: LossySensors?
    }

    private struct LossySensors: Decodable {
        var items: [RawSensor] = []
        private struct Skip: Decodable { init(from decoder: Decoder) {} }
        init(from decoder: Decoder) throws {
            var c = try decoder.unkeyedContainer()
            while !c.isAtEnd, items.count < SensorOutputParser.maxSensors {
                if let s = try? c.decode(RawSensor.self) { items.append(s) } else if (try? c.decode(Skip.self)) == nil { break }
            }
        }
    }

    static func celsius(_ v: Double?) -> Double? {
        guard let v, v.isFinite, (-20...150).contains(v) else { return nil }
        return v
    }

    static func rpm(_ v: Double) -> Bool { v.isFinite && (0...20_000).contains(v) }

    public static func parse(_ output: String) -> SensorReading? {
        guard !output.isEmpty, output.utf8.count <= maxBytes,
              let wire = try? JSONDecoder().decode(Wire.self, from: Data(output.utf8)) else { return nil }
        let sensors = (wire.sensors?.items ?? []).compactMap { s -> RawSensor? in
            let valid = s.kind == .fan ? rpm(s.value) : celsius(s.value) != nil
            guard valid else { return nil }
            return RawSensor(name: Bounded.string(DisplayText.escaped(s.name), 64), kind: s.kind, value: s.value)
        }
        return SensorReading(cpuCelsius: celsius(wire.cpuCelsius), gpuCelsius: celsius(wire.gpuCelsius),
                             batteryCelsius: celsius(wire.batteryCelsius),
                             fanRPM: Array((wire.fanRPM ?? []).filter(rpm).prefix(8)), sensors: sensors)
    }
}

/// Runs the bundled `storagehub-sensors` helper with a short timeout through the ProcessRunner.
public struct HelperSensorProvider: SensorProvider {
    public let helperPath: String
    private let runner: ProcessRunner
    private let timeout: TimeInterval

    public init(helperPath: String, runner: ProcessRunner, timeout: TimeInterval = 3) {
        self.helperPath = helperPath; self.runner = runner; self.timeout = timeout
    }

    public func read() async -> SensorReading? { await run("--read") }

    /// Every sensor the helper can see, with raw values, for the diagnostics view.
    public func diagnostics() async -> SensorReading? { await run("--list") }

    private func run(_ mode: String) async -> SensorReading? {
        let result = await runner.run(CommandSpec(helperPath, [mode], timeout: min(5, max(0.5, timeout))))
        guard result.succeeded else { return nil }
        return SensorOutputParser.parse(result.stdout)
    }
}
