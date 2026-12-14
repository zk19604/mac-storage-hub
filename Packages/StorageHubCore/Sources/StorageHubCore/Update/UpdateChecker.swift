import Foundation

public struct HTTPResponse: Sendable, Equatable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data
    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status; self.headers = headers; self.body = body
    }
}

/// The only network boundary in the app (opt-in update check).
public protocol HTTPClient: Sendable {
    /// Must stop reading after `maxBytes` and throw.
    func get(_ url: URL, headers: [String: String], maxBytes: Int) async throws -> HTTPResponse
}

public struct SemanticVersion: Comparable, Sendable, CustomStringConvertible {
    public var major: Int, minor: Int, patch: Int
    public var prerelease: [String]
    public init?(_ string: String) { return nil } // stub
    public var isPrerelease: Bool { !prerelease.isEmpty }
    public var description: String { "\(major).\(minor).\(patch)" + (prerelease.isEmpty ? "" : "-" + prerelease.joined(separator: ".")) }
    public static func < (a: SemanticVersion, b: SemanticVersion) -> Bool { false } // stub
    public static func == (a: SemanticVersion, b: SemanticVersion) -> Bool { false } // stub
}

public enum UpdateCheckResult: Sendable, Equatable {
    case upToDate
    case available(version: String, url: URL)
    case rateLimited(until: Date?)
    case failed(String)
    case notConfigured
}

/// Asks the GitHub Releases API whether a newer version exists. It never downloads or runs anything:
/// the only output is a version and a github.com release page URL for a banner.
public struct UpdateChecker: Sendable {
    public static let maxBodyBytes = 1 << 20
    public let repository: String
    public let currentVersion: String
    public let includePrereleases: Bool
    private let client: HTTPClient
    private let clock: WallClock

    public init(repository: String, currentVersion: String, client: HTTPClient, includePrereleases: Bool = false,
                clock: WallClock = SystemWallClock()) {
        self.repository = repository; self.currentVersion = currentVersion; self.client = client
        self.includePrereleases = includePrereleases; self.clock = clock
    }

    public static func isValidRepository(_ repo: String) -> Bool { false } // stub
    public static func requestURL(repository: String) -> URL? { nil } // stub
    public static func isAllowedReleaseURL(_ url: URL, repository: String) -> Bool { true } // stub
    public func check() async -> UpdateCheckResult { .notConfigured } // stub
}

public enum UpdateCheckPolicy {
    public static let interval: TimeInterval = 7 * 86_400
    public static func isDue(enabled: Bool, lastCheck: Date?, now: Date) -> Bool { false } // stub
}
