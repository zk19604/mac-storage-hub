import Darwin
import Foundation

/// Reads the process table with libproc. One `proc_pid_rusage` call per process per sample;
/// path, uid and start date are looked up once per process and cached by `ProcessKey`.
public final class LibprocSampler: ProcessSampler, @unchecked Sendable {
    private struct Identity {
        let parentPID: Int32
        let uid: UInt32
        let path: String?
        let name: String
        let startDate: Date
    }

    private let lock = NSLock()
    private let access: LibprocAccess?
    private let timebase: MachTimebase
    // Reused across samples so a steady-state tick allocates almost nothing.
    private var pidBuffer: [pid_t] = []
    private var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
    private var identities: [ProcessKey: Identity] = [:]

    public init(timebase: MachTimebase = .current(), access: LibprocAccess? = nil) {
        self.access = access
        self.timebase = timebase
    }

    public func sample() -> ProcessSample {
        lock.withLock {
            if access != nil { return ProcessSample(date: Date(), monotonicNanos: 0, processes: []) }
            return takeSample()
        }
    }

    private func takeSample() -> ProcessSample {
        let pids = listPIDs()
        var processes: [RawProcess] = []
        processes.reserveCapacity(pids.count)
        var inaccessible = 0
        var seen = Set<ProcessKey>(minimumCapacity: pids.count)

        for pid in pids where pid > 0 {
            var info = rusage_info_current()
            let status = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_CURRENT, $0)
                }
            }
            guard status == 0 else {
                // EPERM: someone else's process. ESRCH: exited since we listed it. Neither is an error.
                if errno == EPERM { inaccessible += 1 }
                continue
            }
            let key = ProcessKey(pid: pid, startTime: info.ri_proc_start_abstime)
            seen.insert(key)
            guard let identity = identity(for: key) else { continue }
            processes.append(RawProcess(
                key: key, parentPID: identity.parentPID, uid: identity.uid, path: identity.path, name: identity.name,
                footprintBytes: info.ri_phys_footprint,
                cpuTimeNanos: timebase.nanoseconds(info.ri_user_time &+ info.ri_system_time),
                startDate: identity.startDate))
        }

        // Forget exited processes so the cache tracks the live table instead of growing forever.
        if identities.count > seen.count {
            identities = identities.filter { seen.contains($0.key) }
        }
        return ProcessSample(date: Date(), monotonicNanos: clock_gettime_nsec_np(CLOCK_UPTIME_RAW),
                             processes: processes, inaccessibleCount: inaccessible)
    }

    private func listPIDs() -> ArraySlice<pid_t> {
        let estimate = Int(proc_listallpids(nil, 0))
        guard estimate > 0 else { return [] }
        // Headroom for processes spawned between the two calls.
        let wanted = estimate + 64
        if pidBuffer.count < wanted { pidBuffer = [pid_t](repeating: 0, count: wanted * 2) }
        let filled = pidBuffer.withUnsafeMutableBufferPointer { buffer in
            proc_listallpids(buffer.baseAddress, Int32(buffer.count * MemoryLayout<pid_t>.size))
        }
        return pidBuffer.prefix(max(0, min(Int(filled), pidBuffer.count)))
    }

    private func identity(for key: ProcessKey) -> Identity? {
        if let cached = identities[key] { return cached }
        var bsd = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(key.pid, PROC_PIDTBSDINFO, 0, &bsd, size) == size else { return nil }

        let length = proc_pidpath(key.pid, &pathBuffer, UInt32(pathBuffer.count))
        let path = length > 0 ? String(cString: pathBuffer) : nil
        let shortName = withUnsafeBytes(of: bsd.pbi_name) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        let name = path.map { ($0 as NSString).lastPathComponent } ?? shortName
        let start = Date(timeIntervalSince1970: TimeInterval(bsd.pbi_start_tvsec) + TimeInterval(bsd.pbi_start_tvusec) / 1_000_000)
        let identity = Identity(parentPID: Int32(bsd.pbi_ppid), uid: bsd.pbi_uid, path: path,
                                name: name.isEmpty ? "pid \(key.pid)" : name, startDate: start)
        identities[key] = identity
        return identity
    }
}
