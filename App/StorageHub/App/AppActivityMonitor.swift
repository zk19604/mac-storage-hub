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

    let trackingSince: Date
    private let lock = NSLock()
    private let defaults: UserDefaults
    private let processAccess: LibprocAccess
    private let clock: WallClock
    private var apps: [AppActivity] = []
    /// Keyed by bundle id. Updated when an app stops being frontmost: that is when it was last used.
    private var history: ActivityHistory
    private var observers: [NSObjectProtocol] = []

    @MainActor
    init(defaults: UserDefaults = .standard, processAccess: LibprocAccess = DarwinLibprocAccess(), clock: WallClock = SystemWallClock()) {
        self.clock = clock
        self.processAccess = processAccess
        self.defaults = defaults
        let now = clock.now
        if let saved = defaults.object(forKey: Key.trackingSince) as? Date, saved.timeIntervalSince1970.isFinite, saved <= now {
            trackingSince = saved
        } else {
            trackingSince = now
            defaults.set(now, forKey: Key.trackingSince)
        }
        let stored = defaults.dictionary(forKey: Key.lastUsed) as? [String: Date] ?? [:]
        history = ActivityHistory(saved: stored, now: now)
        history.activate(NSWorkspace.shared.frontmostApplication?.bundleIdentifier, at: now)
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
        let now = clock.now
        lock.withLock { history.activate(bundleID, at: now) }
        defaults.set(lock.withLock { history.lastUsed }, forKey: Key.lastUsed)
        refresh()
    }

    @MainActor
    func refresh() {
        let running = NSWorkspace.shared.runningApplications
        let used = lock.withLock { history.lastUsed }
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
        await MainActor.run {
            guard let running = self.matching(app) else { return false }
            // A refusal still means an attempt occurred; poll before offering escalation.
            _ = running.terminate()
            return true
        }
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
        guard let app = NSRunningApplication(processIdentifier: identity.pid), !app.isTerminated,
              let usage = processAccess.usage(identity.pid) else { return nil }
        let observed = AppIdentity(pid: app.processIdentifier, bundleID: app.bundleIdentifier,
            launchDate: app.launchDate, name: app.localizedName ?? "", processKey: ProcessKey(pid: identity.pid, startTime: usage.startTime),
            bundlePath: app.bundleURL?.path)
        return identity.matches(observed) ? app : nil
    }
}
