import Foundation

public struct KernelUsage: Sendable {
    public let startTime: UInt64
    public let footprint: UInt64
    public let userTicks: UInt64
    public let systemTicks: UInt64
    public init(startTime: UInt64, footprint: UInt64, userTicks: UInt64 = 0, systemTicks: UInt64 = 0) {
        self.startTime = startTime; self.footprint = footprint
        self.userTicks = userTicks; self.systemTicks = systemTicks
    }
}

public struct KernelIdentity: Sendable {
    public let parentPID: Int32
    public let uid: UInt32
    public let startDate: Date
    public let pathBytes: [UInt8]
    public init(parentPID: Int32 = 1, uid: UInt32 = 501, startDate: Date, pathBytes: [UInt8]) {
        self.parentPID = parentPID; self.uid = uid; self.startDate = startDate; self.pathBytes = pathBytes
    }
}

/// All libproc calls live behind this boundary. Nil includes exited and inaccessible processes.
public protocol LibprocAccess: Sendable {
    func pids() -> [Int32]
    func usage(_ pid: Int32) -> KernelUsage?
    func identity(_ pid: Int32) -> KernelIdentity?
}

import Darwin

/// Owns bounded, reused C buffers. Serialized by LibprocSampler; also safe for identity checks.
public final class DarwinLibprocAccess: LibprocAccess, @unchecked Sendable {
    private let lock = NSLock()
    private var pidBuffer = [pid_t](repeating: 0, count: 65_536)
    private var pathBuffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
    public init() {}

    public func pids() -> [Int32] {
        lock.withLock {
            let filled = pidBuffer.withUnsafeMutableBufferPointer {
                proc_listallpids($0.baseAddress, Int32($0.count * MemoryLayout<pid_t>.size))
            }
            return Array(pidBuffer.prefix(max(0, min(Int(filled), pidBuffer.count))))
        }
    }

    public func usage(_ pid: Int32) -> KernelUsage? {
        var info = rusage_info_current()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_CURRENT, $0)
            }
        }
        guard status == 0 else { return nil }
        return KernelUsage(startTime: info.ri_proc_start_abstime, footprint: info.ri_phys_footprint,
                           userTicks: info.ri_user_time, systemTicks: info.ri_system_time)
    }

    public func identity(_ pid: Int32) -> KernelIdentity? {
        lock.withLock { () -> KernelIdentity? in
            var bsd = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, size) == size else { return nil }
            // Poison stale bytes; no decoding reads beyond the returned extent.
            _ = pathBuffer.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 255) }
            let length = pathBuffer.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
            guard length > 0, Int(length) < pathBuffer.count else { return nil }
            // Darwin's result excludes the trailing NUL. Include that byte, bounded by our buffer.
            let bytes = Array(pathBuffer.prefix(Int(length) + 1))
            return KernelIdentity(parentPID: Int32(clamping: bsd.pbi_ppid), uid: bsd.pbi_uid,
                                  startDate: Date(timeIntervalSince1970: Double(bsd.pbi_start_tvsec) + Double(bsd.pbi_start_tvusec) / 1_000_000),
                                  pathBytes: bytes)
        }
    }
}
