import Foundation

public enum TargetCategory: String, Sendable, Codable, CaseIterable {
    case xcode, javascript, python, docker, devtools, system, projectArtifacts

    public var displayName: String {
        switch self {
        case .xcode: "Xcode & Apple dev"
        case .javascript: "JavaScript"
        case .python: "Python"
        case .docker: "Docker"
        case .devtools: "Other dev tools"
        case .system: "System"
        case .projectArtifacts: "Project artifacts"
        }
    }
}

public enum RiskTier: String, Sendable, Codable, Comparable {
    /// Regenerable cache; pre-selected.
    case safe
    /// Might matter; the user must opt in.
    case review
    /// Report only. Never cleaned by the app.
    case manual

    private var order: Int { switch self { case .safe: 0; case .review: 1; case .manual: 2 } }
    public static func < (lhs: RiskTier, rhs: RiskTier) -> Bool { lhs.order < rhs.order }
}

public enum DockerResource: String, Sendable, Codable {
    case images = "Images"
    case containers = "Containers"
    case buildCache = "Build Cache"
    case volumes = "Local Volumes"
}

/// How to turn a command's stdout into a measurement.
public enum OutputParser: Sendable, Hashable {
    case firstLinePath
    case dockerReclaimable(DockerResource)
    case localSnapshots
    case simctlUnavailableDevices(devicesRoot: URL)
    case simctlRuntimes(unusedForDays: Int)
}

public enum Detection: Sendable {
    case paths([URL])
    /// Direct children of `directory` whose names match, e.g. `Install macOS*.app`.
    case matching(directory: URL, prefix: String, suffix: String)
    /// Run a tool and parse its output. `fallbackPaths` are measured when the tool is missing or fails.
    case command(CommandSpec, parser: OutputParser, fallbackPaths: [URL])
}

public enum DeleteScope: Sendable, Equatable {
    /// Remove what's inside each path and keep the folder (e.g. DerivedData itself stays).
    case contents
    case itself
}

public enum CleanAction: Sendable {
    case deletePaths(DeleteScope, forcePermanent: Bool = false)
    /// Prefer the tool's own cleanup. If it isn't installed, optionally fall back to deleting the measured paths.
    case command(CommandSpec, fallbackDeletesPaths: Bool)
    /// Reserved for actions that don't fit the above; resolved by the Cleaner's handler table.
    case custom(String)
    /// Report-only target.
    case none
}

public struct CleanupTarget: Identifiable, Sendable {
    /// Stable snake_case contract with the history DB and the AI layer. Never rename without a migration.
    public let id: String
    public let name: String
    public let category: TargetCategory
    public let risk: RiskTier
    /// Plain English: what this is and what happens if it's removed.
    public let explanation: String
    public let detection: Detection
    public let cleanAction: CleanAction
    public let requiresFullDiskAccess: Bool
    /// Warn (not block) if this process is running, e.g. "Xcode" for DerivedData.
    public let runningGuard: String?

    public init(
        id: String, name: String, category: TargetCategory, risk: RiskTier, explanation: String,
        detection: Detection, cleanAction: CleanAction,
        requiresFullDiskAccess: Bool = false, runningGuard: String? = nil
    ) {
        self.id = id
        self.name = name
        self.category = category
        self.risk = risk
        self.explanation = explanation
        self.detection = detection
        self.cleanAction = cleanAction
        self.requiresFullDiskAccess = requiresFullDiskAccess
        self.runningGuard = runningGuard
    }
}

// MARK: - Scan results

public enum TargetState: Sendable, Codable, Equatable {
    case ok
    /// Tool or path isn't there. A quiet state, not an error.
    case notFound(String)
    case needsFullDiskAccess
    /// The tool exists but can't answer right now (e.g. "Docker not running").
    case unavailable(String)
    case failed(String)
}

public struct TargetScan: Sendable, Codable, Identifiable, Equatable {
    public let id: String
    public var bytes: Int64
    public var state: TargetState
    /// The concrete paths measured. A clean of this target acts on these.
    public var resolvedPaths: [URL]
    public var detail: String?
    public var scannedAt: Date

    public init(id: String, bytes: Int64 = 0, state: TargetState = .ok, resolvedPaths: [URL] = [],
                detail: String? = nil, scannedAt: Date = Date()) {
        self.id = id
        self.bytes = bytes
        self.state = state
        self.resolvedPaths = resolvedPaths
        self.detail = detail
        self.scannedAt = scannedAt
    }
}
