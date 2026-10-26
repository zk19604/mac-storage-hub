import Foundation

public protocol WallClock: Sendable {
    var now: Date { get }
}

public struct SystemWallClock: WallClock {
    public init() {}
    public var now: Date { Date() }
}

/// Which apps are running right now, so cleaning can skip caches that are in use.
public protocol RunningProcessProvider: Sendable {
    func runningBundleIdentifiers() -> Set<String>
    func runningNames() -> Set<String>
}

public struct NoRunningProcesses: RunningProcessProvider {
    public init() {}
    public func runningBundleIdentifiers() -> Set<String> { [] }
    public func runningNames() -> Set<String> { [] }
}
