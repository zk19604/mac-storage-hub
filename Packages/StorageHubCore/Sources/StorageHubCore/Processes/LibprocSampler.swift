import Darwin
import Foundation

public protocol ProcessTimeSource: Sendable {
    var date: Date { get }
    var monotonicNanos: UInt64 { get }
}

public struct SystemProcessTime: ProcessTimeSource {
    public init() {}
    public var date: Date { Date() }
    public var monotonicNanos: UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }
}

/// Sampling is serialized and belongs on the ProcessMonitor actor, never the main thread.
public final class LibprocSampler: ProcessSampler, @unchecked Sendable {
    private let lock = NSLock()
    private let access: LibprocAccess
    private let timebase: MachTimebase
    private let clock: ProcessTimeSource
    private var identities: [ProcessKey: KernelIdentity] = [:]

    public init(timebase: MachTimebase = .current(), access: LibprocAccess = DarwinLibprocAccess(),
                clock: ProcessTimeSource = SystemProcessTime()) {
        self.timebase = timebase; self.access = access; self.clock = clock
    }

    public func sample() -> ProcessSample {
        lock.withLock {
            var processes: [RawProcess] = []
            var skipped = 0
            var next: [ProcessKey: KernelIdentity] = [:]
            var seen = Set<Int32>()
            // The real adapter caps the list too. A malicious adapter cannot grow our history unboundedly.
            for pid in access.pids().prefix(65_536) where pid > 0 && seen.insert(pid).inserted {
                guard let usage = access.usage(pid), usage.startTime > 0 else { skipped += 1; continue }
                let key = ProcessKey(pid: pid, startTime: usage.startTime)
                let cached = identities[key]
                guard let identity = cached ?? access.identity(pid),
                      ProcessNumbers.validDate(identity.startDate),
                      let path = Self.decodePath(identity.pathBytes) else { skipped += 1; continue }
                // A PID may exit/recycle between reading rusage and metadata. Bind them before caching.
                if cached == nil, access.usage(pid)?.startTime != usage.startTime { skipped += 1; continue }
                next[key] = identity
                processes.append(RawProcess(
                    key: key, parentPID: identity.parentPID, uid: identity.uid, path: path,
                    name: (path as NSString).lastPathComponent, footprintBytes: usage.footprint,
                    cpuTimeNanos: timebase.nanoseconds(ProcessNumbers.add(usage.userTicks, usage.systemTicks)),
                    startDate: identity.startDate))
            }
            identities = next
            return ProcessSample(date: clock.date, monotonicNanos: clock.monotonicNanos,
                                 processes: processes, inaccessibleCount: skipped)
        }
    }

    static func decodePath(_ bytes: [UInt8]) -> String? {
        guard bytes.count <= Int(MAXPATHLEN) * 4, let end = bytes.firstIndex(of: 0), end > 0,
              let path = String(bytes: bytes[..<end], encoding: .utf8), ProcessPath.valid(path) else { return nil }
        return path
    }
}
