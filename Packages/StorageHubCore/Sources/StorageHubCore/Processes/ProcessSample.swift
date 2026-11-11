import Foundation

/// Identifies one process for its whole life. PIDs are recycled, so a pid alone can name two
/// different processes across samples; pairing it with the start time cannot.
public struct ProcessKey: Hashable, Codable, Sendable {
    public let pid: Int32
    /// Opaque start stamp (Mach absolute time at launch for the real sampler). Only compared for equality.
    public let startTime: UInt64

    public init(pid: Int32, startTime: UInt64) {
        self.pid = pid
        self.startTime = startTime
    }
}

/// One process as read from the kernel, before any grouping or rate math.
public struct RawProcess: Sendable, Equatable {
    public let key: ProcessKey
    public let parentPID: Int32
    public let uid: UInt32
    /// Executable path; nil when the kernel won't say.
    public let path: String?
    public let name: String
    /// `ri_phys_footprint`: the number Activity Monitor shows as "Memory".
    public let footprintBytes: UInt64
    /// User + system CPU time, already converted to nanoseconds.
    public let cpuTimeNanos: UInt64
    public let startDate: Date

    public var pid: Int32 { key.pid }

    public init(key: ProcessKey, parentPID: Int32 = 1, uid: UInt32 = 501, path: String?, name: String,
                footprintBytes: UInt64, cpuTimeNanos: UInt64, startDate: Date) {
        self.key = key
        self.parentPID = parentPID
        self.uid = uid
        self.path = path
        self.name = name
        self.footprintBytes = footprintBytes
        self.cpuTimeNanos = cpuTimeNanos
        self.startDate = startDate
    }
}

public struct ProcessSample: Sendable {
    public let date: Date
    /// Monotonic nanoseconds, used for CPU deltas so wall-clock changes can't skew them.
    public let monotonicNanos: UInt64
    public let processes: [RawProcess]
    /// Processes we weren't allowed to inspect (EPERM, usually root-owned). Skipped, only counted.
    public let inaccessibleCount: Int

    public init(date: Date, monotonicNanos: UInt64, processes: [RawProcess], inaccessibleCount: Int = 0) {
        self.date = date
        self.monotonicNanos = monotonicNanos
        self.processes = processes
        self.inaccessibleCount = inaccessibleCount
    }
}

/// Boundary to the kernel's process table, so tests can feed fixed process lists.
public protocol ProcessSampler: Sendable {
    func sample() -> ProcessSample
}

/// Converts Mach absolute-time ticks to nanoseconds. On Apple Silicon one tick is 125/3 ns,
/// so treating `ri_user_time` as nanoseconds would under-report CPU about 40x.
public struct MachTimebase: Sendable, Equatable {
    public let numer: UInt32
    public let denom: UInt32

    public init(numer: UInt32, denom: UInt32) {
        self.numer = numer
        self.denom = max(1, denom)
    }

    public static func current() -> MachTimebase {
        var info = mach_timebase_info_data_t()
        guard mach_timebase_info(&info) == KERN_SUCCESS else { return MachTimebase(numer: 1, denom: 1) }
        return MachTimebase(numer: info.numer, denom: info.denom)
    }

    public func nanoseconds(_ ticks: UInt64) -> UInt64 {
        if numer == denom { return ticks }
        // Full-width multiply so long-lived processes can't overflow before the divide.
        let product = ticks.multipliedFullWidth(by: UInt64(numer))
        guard product.high < UInt64(denom) else { return .max }
        return UInt64(denom).dividingFullWidth(product).quotient
    }
}
