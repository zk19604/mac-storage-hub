import Darwin
import Dispatch
import Foundation

public enum MemoryPressure: String, Codable, Sendable, CaseIterable, Comparable {
    case normal, warning, critical

    public var label: String { rawValue }

    /// `kern.memorystatus_vm_pressure_level` values: 1 normal, 2 warn, 4 critical.
    public init(kernelLevel: Int32) {
        switch kernelLevel {
        case 4...: self = .critical
        case 2, 3: self = .warning
        default: self = .normal
        }
    }

    public static func < (a: Self, b: Self) -> Bool {
        (allCases.firstIndex(of: a) ?? 0) < (allCases.firstIndex(of: b) ?? 0)
    }
}

/// System-wide memory, split the way Activity Monitor splits it. The five parts sum to `totalBytes`.
public struct SystemMemorySnapshot: Codable, Sendable, Equatable {
    public var totalBytes: UInt64
    public var appBytes: UInt64
    public var wiredBytes: UInt64
    public var compressedBytes: UInt64
    /// File-backed and purgeable pages macOS can drop instantly. Not "used".
    public var cachedFilesBytes: UInt64
    public var freeBytes: UInt64
    public var swapUsedBytes: UInt64
    public var swapTotalBytes: UInt64
    public var pressure: MemoryPressure

    public init(totalBytes: UInt64, appBytes: UInt64, wiredBytes: UInt64, compressedBytes: UInt64,
                cachedFilesBytes: UInt64, freeBytes: UInt64, swapUsedBytes: UInt64 = 0, swapTotalBytes: UInt64 = 0,
                pressure: MemoryPressure = .normal) {
        self.totalBytes = totalBytes
        self.appBytes = appBytes
        self.wiredBytes = wiredBytes
        self.compressedBytes = compressedBytes
        self.cachedFilesBytes = cachedFilesBytes
        self.freeBytes = freeBytes
        self.swapUsedBytes = swapUsedBytes
        self.swapTotalBytes = swapTotalBytes
        self.pressure = pressure
    }

    /// Activity Monitor's "Memory Used": app + ProcessNumbers.add(wired, compressed).
    public var usedBytes: UInt64 { min(totalBytes, ProcessNumbers.add(ProcessNumbers.add(appBytes, wiredBytes), compressedBytes)) }

    public var usedFraction: Double {
        totalBytes > 0 ? min(1, Double(usedBytes) / Double(totalBytes)) : 0
    }

    /// Builds the breakdown from raw VM page counts. Free is derived as the remainder so the
    /// bar always adds up, even though the kernel's counters are sampled non-atomically.
    public static func from(counts: VMPageCounts, pageSize: UInt64, totalBytes: UInt64,
                            swapUsed: UInt64 = 0, swapTotal: UInt64 = 0,
                            pressure: MemoryPressure = .normal) -> SystemMemorySnapshot {
        let anonymous = counts.internalPages > counts.purgeablePages ? counts.internalPages - counts.purgeablePages : 0
        var app = ProcessNumbers.multiply(anonymous, pageSize)
        let wired = ProcessNumbers.multiply(counts.wiredPages, pageSize)
        let compressed = ProcessNumbers.multiply(counts.compressorPages, pageSize)
        var cached = ProcessNumbers.multiply(ProcessNumbers.add(counts.externalPages, counts.purgeablePages), pageSize)
        // Clamp so a racy read can never produce a used figure above physical memory.
        let fixed = min(totalBytes, ProcessNumbers.add(wired, compressed))
        app = min(app, totalBytes - fixed)
        cached = min(cached, totalBytes - fixed - app)
        let free = totalBytes - fixed - app - cached
        return SystemMemorySnapshot(totalBytes: totalBytes, appBytes: app, wiredBytes: min(wired, totalBytes),
                                    compressedBytes: fixed - min(wired, totalBytes), cachedFilesBytes: cached,
                                    freeBytes: free, swapUsedBytes: swapUsed, swapTotalBytes: swapTotal,
                                    pressure: pressure)
    }
}

/// The subset of `vm_statistics64` the breakdown needs, so the math is testable without the kernel.
public struct VMPageCounts: Sendable, Equatable {
    public var internalPages: UInt64
    public var purgeablePages: UInt64
    public var externalPages: UInt64
    public var wiredPages: UInt64
    public var compressorPages: UInt64

    public init(internalPages: UInt64, purgeablePages: UInt64, externalPages: UInt64, wiredPages: UInt64,
                compressorPages: UInt64) {
        self.internalPages = internalPages
        self.purgeablePages = purgeablePages
        self.externalPages = externalPages
        self.wiredPages = wiredPages
        self.compressorPages = compressorPages
    }
}

public protocol SystemMemoryReader: Sendable {
    func read() -> SystemMemorySnapshot?
}

/// Reads `hw.memsize`, `host_statistics64(HOST_VM_INFO64)`, `vm.swapusage` and the kernel's pressure level.
public final class HostSystemMemory: SystemMemoryReader, @unchecked Sendable {
    // mach_host_self() hands out a new send right per call; take one and keep it.
    private let host = mach_host_self()
    private let totalBytes: UInt64
    private let pageSize: UInt64

    public init() {
        var size: UInt64 = 0
        var length = MemoryLayout<UInt64>.size
        sysctlbyname("hw.memsize", &size, &length, nil, 0)
        totalBytes = size
        var page: vm_size_t = 0
        pageSize = host_page_size(host, &page) == KERN_SUCCESS ? UInt64(page) : UInt64(getpagesize())
    }

    deinit { mach_port_deallocate(mach_task_self_, host) }

    public func read() -> SystemMemorySnapshot? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS, totalBytes > 0 else { return nil }

        var swap = xsw_usage()
        var swapLength = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &swapLength, nil, 0) != 0 { swap = xsw_usage() }

        let counts = VMPageCounts(
            internalPages: UInt64(stats.internal_page_count), purgeablePages: UInt64(stats.purgeable_count),
            externalPages: UInt64(stats.external_page_count), wiredPages: UInt64(stats.wire_count),
            compressorPages: UInt64(stats.compressor_page_count))
        return .from(counts: counts, pageSize: pageSize, totalBytes: totalBytes,
                     swapUsed: swap.xsu_used, swapTotal: swap.xsu_total, pressure: Self.currentPressure())
    }

    /// The level right now. The dispatch source below only reports transitions.
    public static func currentPressure() -> MemoryPressure {
        var level: Int32 = 0
        var length = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &length, nil, 0) == 0 else { return .normal }
        return MemoryPressure(kernelLevel: level)
    }
}


/// Event-source boundary so lifetime and transitions are tested without a real dispatch source.
public protocol MemoryPressureEvents: AnyObject, Sendable {
    var pressure: MemoryPressure { get }
    func setHandler(_ handler: @escaping @Sendable () -> Void)
    func activate()
    func cancel()
}

/// Pushes pressure transitions without increasing polling frequency.
public final class MemoryPressureObserver: @unchecked Sendable {
    private let events: MemoryPressureEvents
    public init(queue: DispatchQueue = .global(qos: .utility), events: MemoryPressureEvents? = nil,
                onChange: @escaping @Sendable (MemoryPressure) -> Void) {
        self.events = events ?? DispatchMemoryPressureEvents(queue: queue)
        self.events.setHandler { [weak self] in
            guard let self else { return }
            onChange(self.events.pressure)
        }
        self.events.activate()
    }
    deinit { events.cancel() }
}

private final class DispatchMemoryPressureEvents: MemoryPressureEvents, @unchecked Sendable {
    private let source: DispatchSourceMemoryPressure
    init(queue: DispatchQueue) {
        source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: queue)
    }
    var pressure: MemoryPressure {
        let flags = source.data
        return flags.contains(.critical) ? .critical : flags.contains(.warning) ? .warning : .normal
    }
    func setHandler(_ handler: @escaping @Sendable () -> Void) { source.setEventHandler(handler: handler) }
    func activate() { source.activate() }
    func cancel() { source.cancel() }
}
