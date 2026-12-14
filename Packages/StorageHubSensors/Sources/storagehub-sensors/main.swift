import Darwin
import Foundation
import IOKit

// storagehub-sensors --read | --list
// Prints one JSON object on stdout and exits. Every reader is best-effort and returns nothing on
// failure. Approach informed by the open-source Stats app (MIT); no code copied. See THIRD_PARTY.md.

// MARK: - No write access

/// The no-write sandbox profile denies every file write. If it can't be applied, refuse to run.
func dropWriteAccess() -> Bool {
    typealias SandboxInit = @convention(c) (UnsafePointer<CChar>, UInt64, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "sandbox_init") else { return false }
    let sandboxInit = unsafeBitCast(symbol, to: SandboxInit.self)
    var error: UnsafeMutablePointer<CChar>?
    // SANDBOX_NAMED = 1, kSBXProfileNoWrite = "no-write"
    return sandboxInit("no-write", 1, &error) == 0
}

struct Sensor: Encodable { var name: String; var kind: String; var value: Double }

// MARK: - Battery (public IORegistry)

func batteryCelsius() -> Double? {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
    guard service != 0 else { return nil }
    defer { IOObjectRelease(service) }
    guard let value = IORegistryEntryCreateCFProperty(service, "Temperature" as CFString, kCFAllocatorDefault, 0)?
        .takeRetainedValue() as? NSNumber else { return nil }
    // Reported in hundredths of a degree Celsius.
    let celsius = value.doubleValue / 100
    return (-20...100).contains(celsius) ? celsius : nil
}

// MARK: - Apple Silicon temperatures (private IOHIDEventSystemClient)

func hidTemperatures() -> [Sensor] {
    guard let iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY) else { return [] }
    typealias Create = @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
    typealias SetMatching = @convention(c) (AnyObject, CFDictionary) -> Int32
    typealias CopyServices = @convention(c) (AnyObject) -> Unmanaged<CFArray>?
    typealias CopyProperty = @convention(c) (AnyObject, CFString) -> Unmanaged<AnyObject>?
    typealias CopyEvent = @convention(c) (AnyObject, Int64, Int32, Int64) -> Unmanaged<AnyObject>?
    typealias FloatValue = @convention(c) (AnyObject, Int32) -> Double
    func load<T>(_ name: String, _: T.Type) -> T? { dlsym(iokit, name).map { unsafeBitCast($0, to: T.self) } }
    guard let create = load("IOHIDEventSystemClientCreate", Create.self),
          let setMatching = load("IOHIDEventSystemClientSetMatching", SetMatching.self),
          let copyServices = load("IOHIDEventSystemClientCopyServices", CopyServices.self),
          let copyProperty = load("IOHIDServiceClientCopyProperty", CopyProperty.self),
          let copyEvent = load("IOHIDServiceClientCopyEvent", CopyEvent.self),
          let floatValue = load("IOHIDEventGetFloatValue", FloatValue.self),
          let client = create(kCFAllocatorDefault)?.takeRetainedValue() else { return [] }
    let temperatureType: Int64 = 15 // kIOHIDEventTypeTemperature
    _ = setMatching(client, ["PrimaryUsagePage": 0xFF00, "PrimaryUsage": 5] as CFDictionary)
    guard let services = copyServices(client)?.takeRetainedValue() as? [AnyObject] else { return [] }
    var sensors: [Sensor] = []
    for service in services.prefix(256) {
        guard let name = copyProperty(service, "Product" as CFString)?.takeRetainedValue() as? String,
              let event = copyEvent(service, temperatureType, 0, 0)?.takeRetainedValue() else { continue }
        let value = floatValue(event, Int32(temperatureType << 16))
        guard value.isFinite, (-20...150).contains(value) else { continue }
        sensors.append(Sensor(name: String(name.prefix(64)), kind: kindFor(name), value: value))
    }
    return sensors
}

/// Sensor names differ per chip; this mapping is a heuristic.
func kindFor(_ name: String) -> String {
    let n = name.lowercased()
    if n.contains("gpu") { return "gpu" }
    if n.contains("battery") || n.contains("gas gauge") { return "battery" }
    if n.contains("pacc") || n.contains("eacc") || n.contains("tdie") || n.contains("cpu") || n.contains("soc") { return "cpu" }
    return "other"
}

// MARK: - Fans (private AppleSMC user client)

final class SMC {
    private var connection: io_connect_t = 0

    init?() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == kIOReturnSuccess else { return nil }
    }

    deinit { IOServiceClose(connection) }

    private static func code(_ key: String) -> UInt32 {
        key.utf8.prefix(4).reduce(0) { $0 << 8 | UInt32($1) }
    }

    /// SMCKeyData_t is 80 bytes: key@0, keyInfo.dataSize@28, keyInfo.dataType@32, data8@42, bytes@48.
    private func call(_ input: [UInt8]) -> [UInt8]? {
        var output = [UInt8](repeating: 0, count: 80)
        var outputSize = 80
        let result = input.withUnsafeBytes { inBuffer in
            output.withUnsafeMutableBytes { outBuffer in
                IOConnectCallStructMethod(connection, 2, inBuffer.baseAddress, 80, outBuffer.baseAddress, &outputSize)
            }
        }
        guard result == kIOReturnSuccess, outputSize == 80, output[40] == 0 else { return nil }
        return output
    }

    private static func put32(_ value: UInt32, into buffer: inout [UInt8], at offset: Int) {
        withUnsafeBytes(of: value) { for (i, b) in $0.enumerated() { buffer[offset + i] = b } }
    }

    private static func get32(_ buffer: [UInt8], at offset: Int) -> UInt32 {
        buffer[offset..<(offset + 4)].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
    }

    func read(_ key: String) -> (type: String, bytes: [UInt8])? {
        var input = [UInt8](repeating: 0, count: 80)
        Self.put32(Self.code(key), into: &input, at: 0)
        input[42] = 9 // kSMCGetKeyInfo
        guard let info = call(input) else { return nil }
        let size = Self.get32(info, at: 28)
        let type = Self.get32(info, at: 32)
        guard size > 0, size <= 32 else { return nil }
        input[42] = 5 // kSMCReadKey
        Self.put32(size, into: &input, at: 28)
        guard let data = call(input) else { return nil }
        let typeName = String(bytes: withUnsafeBytes(of: type.bigEndian) { Array($0) }, encoding: .ascii) ?? ""
        return (typeName, Array(data[48..<(48 + Int(size))]))
    }

    func number(_ key: String) -> Double? {
        guard let (type, bytes) = read(key) else { return nil }
        switch type {
        case "flt " where bytes.count == 4:
            return Double(bytes.withUnsafeBytes { $0.loadUnaligned(as: Float.self) })
        case "fpe2" where bytes.count == 2:
            return Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1])) / 4
        case "ui8 " where bytes.count == 1:
            return Double(bytes[0])
        case "ui16" where bytes.count == 2:
            return Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
        default:
            return nil
        }
    }

    func fans() -> [Double] {
        guard let count = number("FNum"), count.isFinite, count >= 0, count <= 8 else { return [] }
        return (0..<Int(count)).compactMap { i in
            guard let rpm = number("F\(i)Ac"), rpm.isFinite, (0...20_000).contains(rpm) else { return nil }
            return rpm
        }
    }
}

// MARK: - Main

struct Output: Encodable {
    var cpuCelsius: Double?
    var gpuCelsius: Double?
    var batteryCelsius: Double?
    var fanRPM: [Double]
    var sensors: [Sensor]
}

let mode = CommandLine.arguments.dropFirst().first ?? "--read"
guard ["--read", "--list"].contains(mode) else { FileHandle.standardError.write(Data("usage: storagehub-sensors --read|--list\n".utf8)); exit(64) }
guard dropWriteAccess() else { FileHandle.standardError.write(Data("sandbox unavailable\n".utf8)); exit(3) }

let temps = hidTemperatures()
func peak(_ kind: String) -> Double? { temps.filter { $0.kind == kind }.map(\.value).max() }
let fans = SMC()?.fans() ?? []
let battery = batteryCelsius() ?? peak("battery")
var sensors = mode == "--list" ? temps : []
if mode == "--list" {
    sensors += fans.enumerated().map { Sensor(name: "Fan \($0.offset)", kind: "fan", value: $0.element) }
    if let battery { sensors.append(Sensor(name: "AppleSmartBattery", kind: "battery", value: battery)) }
}
let output = Output(cpuCelsius: peak("cpu"), gpuCelsius: peak("gpu"), batteryCelsius: battery, fanRPM: fans, sensors: sensors)
let encoder = JSONEncoder()
encoder.outputFormatting = [.sortedKeys]
FileHandle.standardOutput.write((try? encoder.encode(output)) ?? Data("{}".utf8))
