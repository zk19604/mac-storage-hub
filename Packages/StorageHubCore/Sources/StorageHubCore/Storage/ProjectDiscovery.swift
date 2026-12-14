import Foundation

public enum ProjectKind: String, Sendable, CaseIterable { case node, rust, python, swift, xcode, go, ruby, java, php, deno, cocoapods, git }

public struct DiscoveredProject: Identifiable, Sendable, Equatable {
    public var id: String { url.path }
    public let url: URL
    public let kinds: [ProjectKind]
    public let lastActivity: Date
    public let isTracked: Bool
    public var name: String { url.lastPathComponent }
    public var displayName: String { name }
    public func isActive(now: Date, staleDays: Int) -> Bool { false }
}

public struct ProjectDiscoveryConfig: Sendable {
    public var trackedRoots: [URL]; public var skipProtected: Bool; public var maxDepth: Int
    public var maxProjects: Int; public var maxDirectories: Int
    public init(trackedRoots: [URL], skipProtected: Bool, maxDepth: Int = 6, maxProjects: Int = 500, maxDirectories: Int = 20_000) {
        self.trackedRoots = trackedRoots; self.skipProtected = skipProtected; self.maxDepth = maxDepth
        self.maxProjects = maxProjects; self.maxDirectories = maxDirectories
    }
}

public struct ProjectDiscoveryResult: Sendable {
    public var projects: [DiscoveredProject] = []
    public var skippedProtected: [URL] = []
    public var truncated = false
    public var tracked: [DiscoveredProject] { projects.filter(\.isTracked) }
    public var suggestions: [DiscoveredProject] { projects.filter { !$0.isTracked } }
}

public actor ProjectDiscovery {
    public init(fs: FileSystem, clock: WallClock = SystemWallClock(), home: URL) {}
    public func discover(_ config: ProjectDiscoveryConfig) -> ProjectDiscoveryResult { ProjectDiscoveryResult() }
}
