import Foundation

public enum PersistenceScope: String, Codable, Sendable, CaseIterable {
    case userAgents, globalAgents, globalDaemons

    public var label: String {
        switch self {
        case .userAgents: "~/Library/LaunchAgents"
        case .globalAgents: "/Library/LaunchAgents"
        case .globalDaemons: "/Library/LaunchDaemons"
        }
    }
}

public struct LaunchItem: Codable, Sendable, Equatable, Hashable {
    public var plistPath: String
    public var scope: PersistenceScope
    public var label: String?
    /// Program or ProgramArguments[0], verbatim (launchd does not expand `~`).
    public var program: String?
    /// SHA-256 of the plist bytes.
    public var contentHash: String
    public var parseError: String?

    public init(plistPath: String, scope: PersistenceScope, label: String?, program: String?, contentHash: String, parseError: String? = nil) {
        self.plistPath = plistPath; self.scope = scope; self.label = label; self.program = program
        self.contentHash = contentHash; self.parseError = parseError
    }

    public var programIsAbsolute: Bool { program?.hasPrefix("/") ?? false }
}

public struct PersistenceScan: Sendable, Equatable {
    public var items: [LaunchItem]
    public var unreadable: Int
}

public struct PersistenceScanner: Sendable {
    public static let maxItemsPerDirectory = 2000
    public let directories: [(URL, PersistenceScope)]

    public init(directories: [(URL, PersistenceScope)]) { self.directories = directories }

    public static func standard(home: URL) -> PersistenceScanner {
        PersistenceScanner(directories: [])
    }

    public func scan() -> PersistenceScan { PersistenceScan(items: [], unreadable: 0) }
}

public struct BaselineEntry: Codable, Sendable, Equatable {
    public var contentHash: String
    public var program: String?
    public init(contentHash: String, program: String?) { self.contentHash = contentHash; self.program = program }
}

public struct PersistenceBaseline: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1
    public static let maxItems = 10_000
    public var schemaVersion: Int
    public var acceptedAt: Date
    public var items: [String: BaselineEntry]

    public init(acceptedAt: Date, items: [LaunchItem]) {
        schemaVersion = Self.currentSchemaVersion; self.acceptedAt = acceptedAt; self.items = [:]
    }
}

public struct PersistenceChange: Sendable, Equatable {
    public enum Kind: String, Sendable { case added, modified, removed }
    public var kind: Kind
    public var item: LaunchItem
}

public enum PersistenceDiff {
    public static func diff(baseline: PersistenceBaseline, current: [LaunchItem]) -> [PersistenceChange] { [] }
}

/// Baseline and allowlist on disk. Tampered or oversized files are rejected; the caller then
/// treats nothing as trusted and asks for a fresh review.
public actor SecurityStore {
    public enum LoadState<T: Sendable>: Sendable {
        case missing, loaded(T), corrupt
    }
    public static let maxBytes = 2 << 20

    public init(storage: PrivateDirectoryStorage) {}

    public func baseline() -> LoadState<PersistenceBaseline> { .missing }
    public func saveBaseline(_ baseline: PersistenceBaseline) throws {}
    public func allowlist() -> LoadState<TrustAllowlist> { .missing }
    public func saveAllowlist(_ allowlist: TrustAllowlist) throws {}
    public func reset() throws {}
}
