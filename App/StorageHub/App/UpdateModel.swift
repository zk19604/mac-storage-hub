import AppKit
import Foundation
import Observation
import StorageHubCore

/// URLSession client that stops reading at `maxBytes`. Ephemeral session: no cookies, no cache on disk.
struct URLSessionHTTPClient: HTTPClient {
    enum Failure: Error { case tooLarge, notHTTP }

    func get(_ url: URL, headers: [String: String], maxBytes: Int) async throws -> HTTPResponse {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw Failure.notHTTP }
        if http.expectedContentLength > Int64(maxBytes) { throw Failure.tooLarge }
        var body = Data()
        for try await byte in bytes {
            body.append(byte)
            if body.count > maxBytes { throw Failure.tooLarge }
        }
        var fields: [String: String] = [:]
        for (key, value) in http.allHeaderFields { if let k = key as? String, let v = value as? String { fields[k] = v } }
        return HTTPResponse(status: http.statusCode, headers: fields, body: body)
    }
}

/// Opt-in, user-visible update check. Shows a banner with a github.com link; never downloads or installs.
@MainActor
@Observable
final class UpdateModel {
    private(set) var result: UpdateCheckResult?
    private(set) var isChecking = false
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let checker: UpdateChecker

    static var currentVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0" }
    static var repository: String { Bundle.main.object(forInfoDictionaryKey: "StorageHubUpdateRepository") as? String ?? "" }

    init(settings: AppSettings) {
        self.settings = settings
        checker = UpdateChecker(repository: Self.repository, currentVersion: Self.currentVersion, client: URLSessionHTTPClient())
    }

    var availableUpdate: (version: String, url: URL)? {
        if case .available(let version, let url) = result { return (version, url) }
        return nil
    }

    /// Weekly, only when the user turned it on.
    func checkIfDue() async {
        guard UpdateCheckPolicy.isDue(enabled: settings.updateChecksEnabled, lastCheck: settings.lastUpdateCheck, now: Date()) else { return }
        await checkNow()
    }

    func checkNow() async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        settings.lastUpdateCheck = Date()
        let outcome = await checker.check()
        result = outcome
        if case .failed(let why) = outcome {
            Log.update.error("Update check failed: \(why, privacy: .public)")
            RecentErrors.record("Update check failed: \(why)")
        }
    }

    func openRelease() {
        guard let update = availableUpdate, UpdateChecker.isAllowedReleaseURL(update.url, repository: Self.repository) else { return }
        NSWorkspace.shared.open(update.url)
    }
}
