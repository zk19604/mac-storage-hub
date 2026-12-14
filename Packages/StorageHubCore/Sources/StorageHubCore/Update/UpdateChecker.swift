import Foundation

public struct HTTPResponse: Sendable, Equatable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data
    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status; self.headers = headers; self.body = body
    }

    /// Header lookup is case-insensitive, as HTTP requires.
    public func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

/// The only network boundary in the app (opt-in update check).
public protocol HTTPClient: Sendable {
    /// Must stop reading after `maxBytes` and throw.
    func get(_ url: URL, headers: [String: String], maxBytes: Int) async throws -> HTTPResponse
}

/// Semantic version 2.0 subset: `[v]MAJOR.MINOR[.PATCH][-PRERELEASE][+BUILD]`, ASCII only.
public struct SemanticVersion: Comparable, Sendable, CustomStringConvertible {
    public var major: Int, minor: Int, patch: Int
    public var prerelease: [String]

    public init?(_ string: String) {
        guard string.utf8.count <= 64, string.allSatisfy(\.isASCII) else { return nil }
        var s = Substring(string)
        if s.first == "v" || s.first == "V" { s = s.dropFirst() }
        if let plus = s.firstIndex(of: "+") {
            let build = s[s.index(after: plus)...]
            guard !build.isEmpty, build.split(separator: ".", omittingEmptySubsequences: false).allSatisfy(Self.isIdentifier) else { return nil }
            s = s[..<plus]
        }
        var pre: [String] = []
        if let dash = s.firstIndex(of: "-") {
            let parts = s[s.index(after: dash)...].split(separator: ".", omittingEmptySubsequences: false)
            guard !parts.isEmpty, parts.allSatisfy(Self.isIdentifier) else { return nil }
            pre = parts.map(String.init)
            s = s[..<dash]
        }
        let core = s.split(separator: ".", omittingEmptySubsequences: false)
        guard (2...3).contains(core.count) else { return nil }
        var numbers: [Int] = []
        for part in core {
            guard !part.isEmpty, part.count <= 9, part.allSatisfy({ $0 >= "0" && $0 <= "9" }), let n = Int(part) else { return nil }
            numbers.append(n)
        }
        major = numbers[0]; minor = numbers[1]; patch = numbers.count == 3 ? numbers[2] : 0
        prerelease = pre
    }

    private static func isIdentifier(_ s: Substring) -> Bool {
        !s.isEmpty && s.count <= 32 && s.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
    }

    public var isPrerelease: Bool { !prerelease.isEmpty }
    public var description: String { "\(major).\(minor).\(patch)" + (prerelease.isEmpty ? "" : "-" + prerelease.joined(separator: ".")) }

    public static func == (a: SemanticVersion, b: SemanticVersion) -> Bool {
        (a.major, a.minor, a.patch) == (b.major, b.minor, b.patch) && a.prerelease == b.prerelease
    }

    public static func < (a: SemanticVersion, b: SemanticVersion) -> Bool {
        if (a.major, a.minor, a.patch) != (b.major, b.minor, b.patch) { return (a.major, a.minor, a.patch) < (b.major, b.minor, b.patch) }
        // A release ranks above its prereleases.
        if a.prerelease.isEmpty || b.prerelease.isEmpty { return !a.prerelease.isEmpty && b.prerelease.isEmpty }
        for (x, y) in zip(a.prerelease, b.prerelease) where x != y {
            switch (Int(x), Int(y)) {
            case let (i?, j?): return i < j
            case (.some, nil): return true
            case (nil, .some): return false
            default: return x < y
            }
        }
        return a.prerelease.count < b.prerelease.count
    }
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

    /// `owner/name` with GitHub's character rules.
    public static func isValidRepository(_ repo: String) -> Bool {
        let parts = repo.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, repo.allSatisfy(\.isASCII) else { return false }
        let owner = parts[0], name = parts[1]
        let ownerOK = (1...39).contains(owner.count) && owner.first != "-" && owner.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
        let nameOK = (1...100).contains(name.count) && name != "." && name != ".." && name.first != "-"
            && name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." }
        return ownerOK && nameOK
    }

    public static func requestURL(repository: String) -> URL? {
        guard isValidRepository(repository) else { return nil }
        return URL(string: "https://api.github.com/repos/\(repository)/releases?per_page=20")
    }

    /// Only `https://github.com/<owner>/<name>/releases/...` for this repository, no credentials, port or dot segments.
    public static func isAllowedReleaseURL(_ url: URL, repository: String) -> Bool {
        guard isValidRepository(repository), url.scheme?.lowercased() == "https", url.host?.lowercased() == "github.com",
              url.user == nil, url.password == nil, url.port == nil else { return false }
        let raw = url.absoluteString
        guard !raw.contains("/../"), !raw.contains("/./"), !raw.hasSuffix("/.."), !raw.contains("%2e"), !raw.contains("%2E") else { return false }
        let components = url.path.split(separator: "/").map(String.init)
        let repo = repository.split(separator: "/").map(String.init)
        return components.count >= 3
            && components[0].caseInsensitiveCompare(repo[0]) == .orderedSame
            && components[1].caseInsensitiveCompare(repo[1]) == .orderedSame
            && components[2] == "releases"
    }

    private struct Release: Decodable {
        var tag_name: String?
        var html_url: String?
        var prerelease: Bool?
        var draft: Bool?
    }

    private struct LossyReleases: Decodable {
        var items: [Release] = []
        private struct Skip: Decodable { init(from decoder: Decoder) {} }
        init(from decoder: Decoder) throws {
            var c = try decoder.unkeyedContainer()
            while !c.isAtEnd, items.count < 100 {
                if let r = try? c.decode(Release.self) { items.append(r) } else if (try? c.decode(Skip.self)) == nil { break }
            }
        }
    }

    public func check() async -> UpdateCheckResult {
        guard let url = Self.requestURL(repository: repository), let current = SemanticVersion(currentVersion) else { return .notConfigured }
        let response: HTTPResponse
        do {
            // Generic client name: nothing about the user goes into the request.
            response = try await client.get(url, headers: ["Accept": "application/vnd.github+json", "User-Agent": "StorageHub",
                                                           "X-GitHub-Api-Version": "2022-11-28"], maxBytes: Self.maxBodyBytes)
        } catch {
            return .failed("Couldn't reach GitHub.")
        }
        if response.status == 429 || (response.status == 403 && response.header("x-ratelimit-remaining") == "0") {
            return .rateLimited(until: rateLimitEnd(response))
        }
        guard response.status == 200 else { return .failed("GitHub answered with status \(min(999, max(0, response.status))).") }
        guard response.body.count <= Self.maxBodyBytes else { return .failed("The response was too large.") }
        guard let releases = try? JSONDecoder().decode(LossyReleases.self, from: response.body) else {
            return .failed("The response wasn't understood.")
        }
        var best: (SemanticVersion, URL)?
        for release in releases.items where release.draft != true {
            guard let tag = release.tag_name, let version = SemanticVersion(tag),
                  includePrereleases || (!version.isPrerelease && release.prerelease != true),
                  let link = release.html_url.flatMap(URL.init(string:)), Self.isAllowedReleaseURL(link, repository: repository)
            else { continue }
            if best.map({ version > $0.0 }) ?? true { best = (version, link) }
        }
        guard let (version, link) = best, version > current else { return .upToDate }
        return .available(version: version.description, url: link)
    }

    private func rateLimitEnd(_ response: HTTPResponse) -> Date? {
        let now = clock.now
        if let retry = response.header("retry-after"), let seconds = Double(retry), seconds.isFinite, seconds >= 0 {
            return now.addingTimeInterval(min(seconds, 86_400))
        }
        if let reset = response.header("x-ratelimit-reset"), let epoch = Double(reset), epoch.isFinite {
            let date = Date(timeIntervalSince1970: epoch)
            return date > now && date < now.addingTimeInterval(86_400) ? date : nil
        }
        return nil
    }
}

public enum UpdateCheckPolicy {
    public static let interval: TimeInterval = 7 * 86_400

    public static func isDue(enabled: Bool, lastCheck: Date?, now: Date) -> Bool {
        guard enabled else { return false }
        guard let lastCheck else { return true }
        // A last check "in the future" means the clock moved back; don't let it suppress checks forever.
        if lastCheck > now.addingTimeInterval(86_400) { return true }
        return now.timeIntervalSince(lastCheck) >= interval
    }
}
