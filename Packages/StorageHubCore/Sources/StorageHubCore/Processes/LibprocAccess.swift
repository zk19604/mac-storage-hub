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
