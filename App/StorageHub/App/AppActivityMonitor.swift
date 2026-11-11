import AppKit
import StorageHubCore

/// Adapter over NSWorkspace for the Apps monitor: running apps, last-used times, and quitting.
/// Event-driven (workspace notifications), never polled. Core reads a locked snapshot, so
/// the process sampler never has to hop to the main thread.
final class AppActivityMonitor: AppActivityProvider, AppTerminator, @unchecked Sendable {
    private enum Key {
        static let lastUsed = "appLastUsed"
        static let trackingSince = "appTrackingSince"
    }

    /// Last-used times older than this are forgotten so the stored list can't grow without bound.
    private static let retention: TimeInterval = 30 * 86_400

    let trackingSince: Date
    private let lock = NSLock()
    private let defaults: UserDefaults
    private let processAccess: LibprocAccess
    private var apps: [AppActivity] = []
    /// Keyed by bundle id. Updated when an app stops being frontmost: that is when it was last used.
    private var lastUsed: [String: Date]
    private var frontmostKey: String?
    private var observers: [NSObjectProtocol] = []

    @MainActor
    init(defaults: UserDefaults = .standard, processAccess: LibprocAccess = DarwinLibprocAccess()) {
        self.processAccess = processAccess
        self.defaults = defaults
        let now = Date()
        if let saved = defaults.object(forKey: Key.trackingSince) as? Date {
            trackingSince = saved
        } else {
            trackingSince = now
            defaults.set(now, forKey: Key.trackingSince)
        }
        let stored = defaults.dictionary(forKey: Key.lastUsed) as? [String: Date] ?? [:]
        lastUsed = stored.filter { now.timeIntervalSince($0.value) < Self.retention }
        frontmostKey = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        refresh()

        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil,
                                            queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let id = app?.bundleIdentifier
            MainActor.assumeIsolated { self?.activated(id) }
        })
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
    }

    deinit {
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
    }

    // MARK: - AppActivityProvider

    func runningApps() -> [AppActivity] { lock.withLock { apps } }

    // MARK: - Tracking

    @MainActor
    private func activated(_ bundleID: String?) {
        let now = Date()
        lock.withLock {
            if let previous = frontmostKey { lastUsed[previous] = now }
            if let bundleID { lastUsed[bundleID] = now }
            frontmostKey = bundleID
        }
        defaults.set(lock.withLock { lastUsed }, forKey: Key.lastUsed)
        refresh()
    }

    @MainActor
    func refresh() {
        let running = NSWorkspace.shared.runningApplications
        let used = lock.withLock { lastUsed }
        let snapshot = running.filter { !$0.isTerminated }.map { app in
            AppActivity(
                pid: app.processIdentifier, bundleID: app.bundleIdentifier,
                name: app.localizedName ?? app.bundleURL?.deletingPathExtension().lastPathComponent ?? "pid \(app.processIdentifier)",
                bundlePath: app.bundleURL?.path, launchDate: app.launchDate, isFrontmost: app.isActive,
                policy: Self.policy(app.activationPolicy),
                lastActivated: app.bundleIdentifier.flatMap { used[$0] })
        }
        lock.withLock { apps = snapshot }
    }

    private static func policy(_ policy: NSApplication.ActivationPolicy) -> ActivationPolicy {
        switch policy {
        case .regular: .regular
        case .accessory: .accessory
        default: .prohibited
        }
    }

    // MARK: - AppTerminator

    func requestTerminate(_ app: AppIdentity) async -> Bool {
        await MainActor.run { self.matching(app)?.terminate() ?? false }
    }

    func forceTerminate(_ app: AppIdentity) async -> Bool {
        await MainActor.run { self.matching(app)?.forceTerminate() ?? false }
    }

    func isRunning(_ app: AppIdentity) async -> Bool {
        await MainActor.run { self.matching(app) != nil }
    }

    /// The running app only if it is still the same instance: same pid, bundle id and launch date.
    @MainActor
    private func matching(_ identity: AppIdentity) -> NSRunningApplication? {
        guard let key = identity.processKey, key.pid == identity.pid,
              let expectedID = identity.bundleID, let expectedLaunch = identity.launchDate,
              let app = NSRunningApplication(processIdentifier: identity.pid), !app.isTerminated,
              app.bundleIdentifier == expectedID, app.launchDate == expectedLaunch,
              let path = app.bundleURL?.path, let expectedPath = identity.bundlePath,
              path.precomposedStringWithCanonicalMapping == expectedPath.precomposedStringWithCanonicalMapping,
              processAccess.usage(identity.pid)?.startTime == key.startTime else { return nil }
        return app
    }
}
