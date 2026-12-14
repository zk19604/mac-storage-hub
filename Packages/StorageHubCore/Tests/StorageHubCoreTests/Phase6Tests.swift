import Foundation
import Testing
@testable import StorageHubCore

// MARK: - Battery saver

struct BatterySaverTests {
    let plugged = PowerConditions(uiVisible: false)
    let battery = PowerConditions(uiVisible: false, onBattery: true)
    let lowPower = PowerConditions(uiVisible: false, lowPowerMode: true)

    @Test func modeSelection() {
        #expect(PollingSchedule.isSaving(.on, conditions: plugged))
        #expect(!PollingSchedule.isSaving(.off, conditions: lowPower))
        #expect(!PollingSchedule.isSaving(.off, conditions: battery))
        #expect(PollingSchedule.isSaving(.auto, conditions: lowPower))
        #expect(PollingSchedule.isSaving(.auto, conditions: lowPower, slowOnBattery: false))
        #expect(PollingSchedule.isSaving(.auto, conditions: battery))
        #expect(!PollingSchedule.isSaving(.auto, conditions: battery, slowOnBattery: false))
        #expect(!PollingSchedule.isSaving(.auto, conditions: plugged))
    }

    @Test func everyIntervalLengthensOrPauses() {
        for task in PollingTask.allCases {
            let normal = PollingSchedule.interval(task, saving: false)
            let saving = PollingSchedule.interval(task, saving: true)
            #expect(normal != nil, "\(task)")
            if let normal, let saving { #expect(saving >= normal * PollingSchedule.saverFactor, "\(task)") }
        }
        // Optional work pauses entirely.
        #expect(PollingSchedule.interval(.sensorRefresh, saving: true) == nil)
    }

    @Test func samplingPolicyHonoursOverride() {
        var policy = SamplingPolicy()
        policy.batterySaver = .on
        #expect(policy.mode(for: plugged) == .batterySaver)
        #expect(policy.mode(for: PowerConditions(uiVisible: true)) == .active)
        policy.batterySaver = .off
        #expect(policy.mode(for: lowPower) == .background)
        #expect(policy.mode(for: battery) == .background)
        policy.batterySaver = .auto
        #expect(policy.mode(for: lowPower) == .batterySaver)
        #expect(policy.interval(for: .batterySaver)! > policy.interval(for: .background)!)
    }
}

// MARK: - Update checker

final class FakeHTTPClient: HTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    var response: HTTPResponse
    var error: Error?
    private(set) var requests: [(URL, [String: String], Int)] = []
    init(_ response: HTTPResponse) { self.response = response }
    func get(_ url: URL, headers: [String: String], maxBytes: Int) async throws -> HTTPResponse {
        try lock.withLock {
            requests.append((url, headers, maxBytes))
            if let error { throw error }
            return response
        }
    }
}

private func release(_ tag: String?, prerelease: Bool = false, draft: Bool = false, url: String? = nil) -> [String: Any] {
    var r: [String: Any] = ["prerelease": prerelease, "draft": draft]
    if let tag { r["tag_name"] = tag; r["html_url"] = url ?? "https://github.com/zk19604/mac-storage-hub/releases/tag/\(tag)" }
    return r
}

private func body(_ releases: [[String: Any]]) -> Data { try! JSONSerialization.data(withJSONObject: releases) }

struct UpdateCheckerTests {
    let repo = "zk19604/mac-storage-hub"

    func checker(_ client: HTTPClient, current: String = "0.1.0", pre: Bool = false) -> UpdateChecker {
        UpdateChecker(repository: repo, currentVersion: current, client: client, includePrereleases: pre, clock: FixedWallClock(t0))
    }

    @Test func versionParsingAndOrdering() throws {
        func v(_ s: String) throws -> SemanticVersion { try #require(SemanticVersion(s), "\(s)") }
        #expect(try v("1.10.0") > v("1.9.0"))
        #expect(try v("v1.2.3") == v("1.2.3"))
        #expect(try v("1.2") == v("1.2.0"))
        #expect(try v("1.2.3-beta.1") < v("1.2.3"))
        #expect(try v("1.2.3-beta.2") > v("1.2.3-beta.1"))
        #expect(try v("1.2.3-beta.11") > v("1.2.3-beta.2"))
        #expect(try v("1.2.3-alpha") < v("1.2.3-beta"))
        #expect(try v("1.2.3-rc.1").isPrerelease)
        #expect(try v("1.2.3+build.5") == v("1.2.3"))
        for bad in ["", "v", "garbage", "1.2.3.4", "1..2", "-1.0.0", "1.0.0-", "99999999999999999999.0.0", "1.0.0-a..b", "１.０.０",
                    String(repeating: "1.", count: 5000) + "1"] {
            #expect(SemanticVersion(bad) == nil, "\(bad.prefix(20))")
        }
    }

    @Test func repositoryAndURLValidation() {
        #expect(UpdateChecker.requestURL(repository: repo)?.absoluteString == "https://api.github.com/repos/zk19604/mac-storage-hub/releases?per_page=20")
        for bad in ["", "x", "a/b/c", "../x", "a b/c", "evil.com/x", "o/r?x=1", "o/r#f", "-o/r", "o/" + String(repeating: "r", count: 200)] {
            #expect(!UpdateChecker.isValidRepository(bad), "\(bad)")
            #expect(UpdateChecker.requestURL(repository: bad) == nil)
        }
        let ok = ["https://github.com/zk19604/mac-storage-hub/releases/tag/v0.2.0", "https://github.com/ZK19604/Mac-Storage-Hub/releases/tag/v1"]
        for s in ok { #expect(UpdateChecker.isAllowedReleaseURL(URL(string: s)!, repository: repo), "\(s)") }
        let rejected = ["http://github.com/zk19604/mac-storage-hub/releases/tag/v1",
                        "https://github.com.evil.com/zk19604/mac-storage-hub/releases/tag/v1",
                        "https://evil.com/zk19604/mac-storage-hub/releases/tag/v1",
                        "https://github.com/other/mac-storage-hub/releases/tag/v1",
                        "https://github.com/zk19604/mac-storage-hub-evil/releases/tag/v1",
                        "https://user:pw@github.com/zk19604/mac-storage-hub/releases/tag/v1",
                        "https://github.com:8443/zk19604/mac-storage-hub/releases/tag/v1",
                        "https://github.com/zk19604/mac-storage-hub/releases/../../evil",
                        "https://github.com/zk19604/mac-storage-hub/archive/main.zip",
                        "https://objects.githubusercontent.com/zk19604/mac-storage-hub/releases/x.dmg",
                        "file:///zk19604/mac-storage-hub/releases/tag/v1"]
        for s in rejected { #expect(!UpdateChecker.isAllowedReleaseURL(URL(string: s)!, repository: repo), "\(s)") }
    }

    @Test func findsNewestStableRelease() async throws {
        let client = FakeHTTPClient(HTTPResponse(status: 200, body: body([
            release("v0.3.0-beta.1", prerelease: true), release("v0.2.0"), release("v0.1.5"), release("v9.0.0", draft: true)])))
        #expect(await checker(client).check() == .available(version: "0.2.0", url: URL(string: "https://github.com/zk19604/mac-storage-hub/releases/tag/v0.2.0")!))
        #expect(await checker(client, pre: true).check() == .available(version: "0.3.0-beta.1", url: URL(string: "https://github.com/zk19604/mac-storage-hub/releases/tag/v0.3.0-beta.1")!))
        #expect(await checker(client, current: "0.2.0").check() == .upToDate)
        #expect(await checker(client, current: "1.0.0").check() == .upToDate)
        let first = try #require(client.requests.first)
        let (url, headers, maxBytes) = first
        #expect(url.host == "api.github.com")
        #expect(maxBytes <= UpdateChecker.maxBodyBytes)
        #expect(headers["User-Agent"] == "StorageHub")
        #expect(!headers.values.contains { $0.contains("@") })
    }

    @Test func hostileResponsesNeverYieldForeignURLs() async {
        let hostile = FakeHTTPClient(HTTPResponse(status: 200, body: body([release("v5.0.0", url: "https://evil.example/download.dmg")])))
        if case .available = await checker(hostile).check() { Issue.record("foreign URL accepted") }
        for data in [Data("not json".utf8), Data("{}".utf8), Data("[1,2,3]".utf8), body([release(nil)]), body([["tag_name": 5]]),
                     Data(repeating: 0x5B, count: 100_000)] {
            let result = await checker(FakeHTTPClient(HTTPResponse(status: 200, body: data))).check()
            if case .available = result { Issue.record("malformed body produced an update") }
        }
        let giant = FakeHTTPClient(HTTPResponse(status: 200, body: Data(repeating: 0x20, count: UpdateChecker.maxBodyBytes + 1)))
        if case .failed = await checker(giant).check() {} else { Issue.record("oversized body not rejected") }
        let broken = FakeHTTPClient(HTTPResponse(status: 500))
        if case .failed = await checker(broken).check() {} else { Issue.record("500 not reported") }
        let offline = FakeHTTPClient(HTTPResponse(status: 200)); offline.error = URLError(.notConnectedToInternet)
        if case .failed = await checker(offline).check() {} else { Issue.record("offline not reported") }
    }

    @Test func rateLimitIsReported() async {
        let reset = t0.addingTimeInterval(1800)
        let limited = FakeHTTPClient(HTTPResponse(status: 403, headers: ["x-ratelimit-remaining": "0", "x-ratelimit-reset": String(Int(reset.timeIntervalSince1970))]))
        #expect(await checker(limited).check() == .rateLimited(until: reset))
        let retry = FakeHTTPClient(HTTPResponse(status: 429, headers: ["Retry-After": "60"]))
        #expect(await checker(retry).check() == .rateLimited(until: t0.addingTimeInterval(60)))
        let nonsense = FakeHTTPClient(HTTPResponse(status: 429, headers: ["Retry-After": "-5e300"]))
        if case .rateLimited = await checker(nonsense).check() {} else { Issue.record("429 not rate limited") }
    }

    @Test func unconfiguredRepositoryMakesNoRequest() async {
        let client = FakeHTTPClient(HTTPResponse(status: 200))
        #expect(await UpdateChecker(repository: "", currentVersion: "0.1.0", client: client).check() == .notConfigured)
        #expect(await UpdateChecker(repository: "../x", currentVersion: "0.1.0", client: client).check() == .notConfigured)
        #expect(client.requests.isEmpty)
    }

    @Test func weeklyPolicy() {
        #expect(!UpdateCheckPolicy.isDue(enabled: false, lastCheck: nil, now: t0))
        #expect(UpdateCheckPolicy.isDue(enabled: true, lastCheck: nil, now: t0))
        #expect(!UpdateCheckPolicy.isDue(enabled: true, lastCheck: t0.addingTimeInterval(-6 * 86_400), now: t0))
        #expect(UpdateCheckPolicy.isDue(enabled: true, lastCheck: t0.addingTimeInterval(-7 * 86_400), now: t0))
        // A clock that went backwards can't suppress checks forever.
        #expect(UpdateCheckPolicy.isDue(enabled: true, lastCheck: t0.addingTimeInterval(30 * 86_400), now: t0))
    }
}

// MARK: - Diagnostics redaction

struct DiagnosticsTests {
    @Test func redactionPropertyTest() {
        var rng = SeededRandom(seed: 6)
        func pick(_ chars: String, _ range: ClosedRange<Int>) -> String {
            let a = Array(chars)
            return String((0..<Int.random(in: range, using: &rng)).map { _ in a[Int(rng.next() % UInt64(a.count))] })
        }
        let lower = "abcdefghijklmnopqrstuvwxyz", alnum = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"
        for _ in 0..<500 {
            let user = pick(lower, 5...10) + pick("0123456789", 1...3)
            let full = pick(lower, 4...8).capitalized + " " + pick(lower, 4...10).capitalized
            let home = ["/Users/", "/Volumes/Data/Users/", "/private/var/home/"].randomElement(using: &rng)! + user
            let email = pick(lower, 3...10) + "." + pick(lower, 2...6) + "@" + pick(lower, 3...8) + ".com"
            let keys = ["sk-ant-api03-" + pick(alnum + "-_", 40...90), "sk-" + pick(alnum, 40...48), "ghp_" + pick(alnum, 36...36),
                        "AKIA" + pick("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567", 16...16), pick("0123456789abcdef", 40...64),
                        "xoxb-" + pick("0123456789", 10...12) + "-" + pick(alnum, 24...24)]
            let key = keys.randomElement(using: &rng)!
            let secretPath = "/opt/\(pick(lower, 4...8))/\(user)-notes.txt"
            let input = DiagnosticsInput(
                appVersion: "0.1.0", build: "1", osVersion: "macOS 15.1", architecture: "arm64",
                flags: ["projectRoot": "\(home)/Code/\(pick(lower, 3...9))", "api": key, "owner": full],
                permissions: ["fullDiskAccess": "denied", "notes": "checked \(home)/Library/Mail"],
                recentErrors: ["Couldn't read \(home)/Documents/\(pick(alnum, 3...12)).pdf: denied",
                               "Contact \(email) about key \(key)", "\(user) logged in as \(full.uppercased())",
                               "file \(secretPath)", "~/.ssh/id_ed25519 missing", "Key=\(key);"])
            let out = DiagnosticsReport.render(input, context: RedactionContext(home: home, userName: user, fullName: full))
            let lowered = out.lowercased()
            for secret in [home, user, full, email, key, secretPath, "/Users/", "~/", ".ssh/id"] {
                #expect(!lowered.contains(secret.lowercased()), "leaked \(secret.prefix(16))")
            }
            #expect(out.contains("0.1.0") && out.contains("macOS 15.1") && out.contains("fullDiskAccess"))
            #expect(out.utf8.count <= 16_384)
        }
    }

    @Test func reportIsBounded() {
        let errors = (0..<10_000).map { "error \($0) " + String(repeating: "x", count: 1000) }
        let out = DiagnosticsReport.render(DiagnosticsInput(appVersion: "1", build: "1", osVersion: "x", architecture: "arm64", recentErrors: errors),
                                           context: RedactionContext(home: "/Users/someone1", userName: "someone1"))
        #expect(out.utf8.count <= 16_384)
        #expect(out.contains("error 0"))
    }
}

// MARK: - Reset all data

struct DataResetTests {
    let bundle = "com.storagehub.app"

    @Test func removesOnlyStorageHubFolders() throws {
        let home = try TempDir()
        let mine = [try home.file("Library/Application Support/StorageHub/history/day-2026-05-01.json", bytes: 10),
                    try home.file("Library/Caches/\(bundle)/x", bytes: 10),
                    try home.file("Library/Logs/StorageHub/a.log", bytes: 10),
                    try home.file("Library/HTTPStorages/\(bundle)/c", bytes: 10)]
        let others = [try home.file("Library/Application Support/StorageHubOther/keep", bytes: 1),
                      try home.file("Library/Application Support/Other/keep", bytes: 1),
                      try home.file("Library/Caches/com.other.app/keep", bytes: 1),
                      try home.file("Documents/keep.txt", bytes: 1)]
        let targets = DataReset.targets(home: home.url, bundleID: bundle).map(\.path)
        #expect(Set(targets) == Set(["Library/Application Support/StorageHub", "Library/Caches/\(bundle)", "Library/Logs/StorageHub",
                                     "Library/HTTPStorages/\(bundle)"].map { home.path($0).path }))
        let outcomes = DataReset.run(home: home.url, bundleID: bundle, fs: LocalFileSystem())
        #expect(outcomes.allSatisfy { $0.error == nil })
        for url in mine { #expect(!FileManager.default.fileExists(atPath: url.path)) }
        for url in others { #expect(FileManager.default.fileExists(atPath: url.path)) }
    }

    @Test func symlinkedFoldersAreNotFollowed() throws {
        let home = try TempDir()
        let precious = try home.file("Documents/precious.txt", bytes: 5)
        try home.dir("Library/Caches")
        try home.symlink("Library/Caches/\(bundle)", to: home.path("Documents"))
        try home.dir("Library/Application Support")
        try home.symlink("Library/Application Support/StorageHub", to: home.path("Documents"))
        _ = DataReset.run(home: home.url, bundleID: bundle, fs: LocalFileSystem())
        #expect(FileManager.default.fileExists(atPath: precious.path))
    }

    @Test func hostileBundleIDsProduceNoTargets() throws {
        let home = try TempDir()
        for bad in ["", ".", "..", "../Documents", "a/b", "com.x/../../..", String(repeating: "a", count: 300), "com.x\u{0}"] {
            let targets = DataReset.targets(home: home.url, bundleID: bad)
            #expect(targets.allSatisfy { $0.path.hasSuffix("/StorageHub") }, "\(bad.prefix(10))")
        }
    }
}
