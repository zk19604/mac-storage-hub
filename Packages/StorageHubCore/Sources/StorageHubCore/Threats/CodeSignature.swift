import Foundation

public enum SignatureKind: String, Codable, Sendable {
    case apple, appStore, developerID, otherCertificate, adHoc, unsigned, invalid, unknown

    public var label: String {
        switch self {
        case .apple: "Apple"
        case .appStore: "App Store"
        case .developerID: "Developer ID"
        case .otherCertificate: "Signed (other certificate)"
        case .adHoc: "Ad-hoc signed"
        case .unsigned: "Unsigned"
        case .invalid: "Invalid signature"
        case .unknown: "Not checked"
        }
    }
}

public struct SignatureInfo: Codable, Sendable, Equatable {
    public var kind: SignatureKind
    public var teamID: String?
    /// Hex cdhash for signed code; for unsigned files, a SHA-256 of the content when small enough.
    public var codeIdentity: String?
    public var identifier: String?

    public init(kind: SignatureKind, teamID: String? = nil, codeIdentity: String? = nil, identifier: String? = nil) {
        self.kind = kind; self.teamID = teamID; self.codeIdentity = codeIdentity; self.identifier = identifier
    }

    public static let unknown = SignatureInfo(kind: .unknown)
}

/// Synchronous system check; may be slow. Wrapped by `CachedSignatureEvaluator` for timeouts and caching.
public protocol SignatureBackend: Sendable {
    func evaluate(path: String) -> SignatureInfo
}

public struct FileStamp: Hashable, Sendable {
    public var device: UInt64, inode: UInt64, size: Int64, mtime: Int64
    public init(device: UInt64, inode: UInt64, size: Int64, mtime: Int64) {
        self.device = device; self.inode = inode; self.size = size; self.mtime = mtime
    }
}

public protocol CodeSignatureEvaluator: Sendable {
    func evaluate(path: String) async -> SignatureInfo
}

/// Caches by path + (device, inode, size, mtime); enforces a timeout and a size limit; never blocks the caller beyond the timeout.
public actor CachedSignatureEvaluator: CodeSignatureEvaluator {
    public static let maxEntries = 2000

    public init(backend: SignatureBackend, timeout: TimeInterval = 5, maxFileBytes: Int64 = 1 << 30,
                stamp: @escaping @Sendable (String) -> FileStamp? = CachedSignatureEvaluator.lstatStamp) {}

    public func evaluate(path: String) async -> SignatureInfo { .unknown }
    public var cacheCount: Int { 0 }

    public static func lstatStamp(_ path: String) -> FileStamp? { nil }
}

/// Optional Gatekeeper opinion via `spctl --assess`. Paths are passed after `--`.
public enum GatekeeperAssessment {
    public static func command(for path: String) -> CommandSpec { CommandSpec("spctl") }
    public static func accepted(_ result: CommandResult) -> Bool? { nil }
}
