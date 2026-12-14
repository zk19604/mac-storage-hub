import CryptoKit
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

    /// Background Task Management items (SMAppService, login items) are not enumerable without root
    /// and are not covered; see docs/SECURITY_CHECKS.md.
    public static func standard(home: URL) -> PersistenceScanner {
        PersistenceScanner(directories: [
            (home.appendingPathComponent("Library/LaunchAgents"), .userAgents),
            (URL(fileURLWithPath: "/Library/LaunchAgents"), .globalAgents),
            (URL(fileURLWithPath: "/Library/LaunchDaemons"), .globalDaemons),
        ])
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public func scan() -> PersistenceScan {
        var items: [LaunchItem] = [], unreadable = 0
        for (directory, scope) in directories {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
                if FileManager.default.fileExists(atPath: directory.path) { unreadable += 1 }
                continue
            }
            for name in names.sorted().prefix(Self.maxItemsPerDirectory) where name.hasSuffix(".plist") && name.utf8.count <= 255 {
                items.append(Self.item(directory.appendingPathComponent(name), scope: scope))
            }
        }
        return PersistenceScan(items: items, unreadable: unreadable)
    }

    static func item(_ url: URL, scope: PersistenceScope) -> LaunchItem {
        switch BoundedPlistReader.readBytes(url) {
        case .failure(let error):
            // A symlinked plist is still persistence: hash its destination string, never read through it.
            let destination = (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) ?? ""
            return LaunchItem(plistPath: url.path, scope: scope, label: nil, program: nil,
                              contentHash: sha256(Data(("unreadable:\(error):" + destination).utf8)),
                              parseError: destination.isEmpty ? "Unreadable (\(error))" : "Symbolic link, not followed")
        case .success(let data):
            let hash = sha256(data)
            guard case .success(let value) = BoundedPlistReader.parse(data), let dict = value.dict else {
                return LaunchItem(plistPath: url.path, scope: scope, label: nil, program: nil, contentHash: hash,
                                  parseError: "Not a valid property list")
            }
            let program = dict["Program"]?.string ?? dict["ProgramArguments"]?.array?.first?.string
            return LaunchItem(plistPath: url.path, scope: scope, label: dict["Label"]?.string.map { Bounded.string($0, 512) },
                              program: program.map { Bounded.string($0, 4096) }, contentHash: hash)
        }
    }
}

public struct BaselineEntry: Codable, Sendable, Equatable {
    public var contentHash: String
    public var program: String?
    public var label: String?
    public init(contentHash: String, program: String?, label: String? = nil) {
        self.contentHash = contentHash; self.program = program; self.label = label
    }
}

public struct PersistenceBaseline: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1
    public static let maxItems = 10_000
    public var schemaVersion: Int
    public var acceptedAt: Date
    public var items: [String: BaselineEntry]

    public init(acceptedAt: Date, items: [LaunchItem]) {
        schemaVersion = Self.currentSchemaVersion
        self.acceptedAt = acceptedAt
        var map: [String: BaselineEntry] = [:]
        for item in items.prefix(Self.maxItems) { map[item.plistPath] = BaselineEntry(contentHash: item.contentHash, program: item.program, label: item.label) }
        self.items = map
    }
}

public struct PersistenceChange: Sendable, Equatable {
    public enum Kind: String, Sendable { case added, modified, removed }
    public var kind: Kind
    public var item: LaunchItem
}

public enum PersistenceDiff {
    public static func diff(baseline: PersistenceBaseline, current: [LaunchItem]) -> [PersistenceChange] {
        var changes: [PersistenceChange] = []
        var seen = Set<String>()
        for item in current where seen.insert(item.plistPath).inserted {
            if let known = baseline.items[item.plistPath] {
                if known.contentHash != item.contentHash { changes.append(.init(kind: .modified, item: item)) }
            } else {
                changes.append(.init(kind: .added, item: item))
            }
        }
        for (path, entry) in baseline.items where !seen.contains(path) {
            changes.append(.init(kind: .removed, item: LaunchItem(plistPath: path, scope: scope(for: path), label: entry.label,
                                                                  program: entry.program, contentHash: entry.contentHash)))
        }
        return changes.sorted { $0.item.plistPath < $1.item.plistPath }
    }

    static func scope(for path: String) -> PersistenceScope {
        if path.hasPrefix("/Library/LaunchDaemons/") { return .globalDaemons }
        if path.hasPrefix("/Library/LaunchAgents/") { return .globalAgents }
        return .userAgents
    }
}

/// Baseline and allowlist on disk. Tampered or oversized files are rejected; the caller then
/// treats nothing as trusted and asks for a fresh review.
public actor SecurityStore {
    public enum LoadState<T: Sendable>: Sendable {
        case missing, loaded(T), corrupt
    }
    public static let maxBytes = 2 << 20
    static let baselineName = "persistence-baseline.json", allowlistName = "allowlist.json"
    private let storage: PrivateDirectoryStorage

    public init(storage: PrivateDirectoryStorage) { self.storage = storage }

    private func load<T: Decodable & Sendable>(_ name: String, _ type: T.Type, valid: (T) -> Bool) -> LoadState<T> {
        let data: Data
        do { data = try storage.read(name, maxBytes: Self.maxBytes) } catch {
            if case PrivateDirectoryError.io(let code) = error, code == ENOENT { return .missing }
            return .corrupt
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let value = try? decoder.decode(T.self, from: data), valid(value) else { return .corrupt }
        return .loaded(value)
    }

    private func save<T: Encodable>(_ value: T, _ name: String) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(value)
        guard data.count <= Self.maxBytes else { throw PrivateDirectoryError.tooLarge }
        try storage.write(name, data)
    }

    public func baseline() -> LoadState<PersistenceBaseline> {
        load(Self.baselineName, PersistenceBaseline.self) { b in
            b.items.count <= PersistenceBaseline.maxItems && b.items.keys.allSatisfy { $0.hasPrefix("/") && $0.utf8.count < 4096 }
        }
    }

    public func saveBaseline(_ baseline: PersistenceBaseline) throws { try save(baseline, Self.baselineName) }

    public func allowlist() -> LoadState<TrustAllowlist> {
        load(Self.allowlistName, TrustAllowlist.self) { list in
            list.entries.count <= TrustAllowlist.maxEntries && list.entries.allSatisfy { $0.path.hasPrefix("/") && $0.path.utf8.count < 4096 }
        }
    }

    public func saveAllowlist(_ allowlist: TrustAllowlist) throws { try save(allowlist, Self.allowlistName) }

    public func reset() throws {
        for name in [Self.baselineName, Self.allowlistName] { try storage.remove(name) }
    }
}
