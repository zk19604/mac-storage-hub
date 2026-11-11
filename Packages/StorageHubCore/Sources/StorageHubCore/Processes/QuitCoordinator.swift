import Foundation

/// Which app instance an action is meant for. The adapter re-checks bundle id and launch date
/// before acting, so a recycled pid can never get someone else's quit.
public struct AppIdentity: Codable, Sendable, Hashable {
    public let pid: Int32
    public let bundleID: String?
    public let launchDate: Date?
    public let name: String

    public init(pid: Int32, bundleID: String?, launchDate: Date?, name: String) {
        self.pid = pid
        self.bundleID = bundleID
        self.launchDate = launchDate
        self.name = name
    }
}

/// Boundary to `NSRunningApplication`. Each call returns false when the pid no longer matches the identity.
public protocol AppTerminator: Sendable {
    /// Polite request (`terminate()`); the app may ask to save, or refuse.
    func requestTerminate(_ app: AppIdentity) async -> Bool
    func forceTerminate(_ app: AppIdentity) async -> Bool
    func isRunning(_ app: AppIdentity) async -> Bool
}

/// Proof that a graceful quit was tried and timed out. Only `QuitCoordinator` can make one, and
/// `forceQuit` accepts nothing else, so a force quit can't happen without that history and a user
/// passing the token back after confirming.
public struct PendingForceQuit: Sendable, Identifiable, Equatable {
    public let id: UUID
    public let app: AppIdentity
    public let footprintBytes: UInt64

    fileprivate init(app: AppIdentity, footprintBytes: UInt64) {
        id = UUID()
        self.app = app
        self.footprintBytes = footprintBytes
    }
}

public enum QuitOutcome: Sendable, Equatable {
    case quit
    case stillRunning(PendingForceQuit)
    case notRunning
    case failed(String)
}

public actor QuitCoordinator {
    public typealias Sleeper = @Sendable (TimeInterval) async -> Void

    private let terminator: AppTerminator
    private let log: ActionLog
    private let clock: WallClock
    private let gracePeriod: TimeInterval
    private let pollInterval: TimeInterval
    private let sleep: Sleeper
    private var outstanding: Set<UUID> = []

    public init(terminator: AppTerminator, log: ActionLog, clock: WallClock = SystemWallClock(),
                gracePeriod: TimeInterval = 10, pollInterval: TimeInterval = 0.5,
                sleep: @escaping Sleeper = { try? await Task.sleep(for: .seconds($0)) }) {
        self.terminator = terminator
        self.log = log
        self.clock = clock
        self.gracePeriod = gracePeriod
        self.pollInterval = max(0.05, pollInterval)
        self.sleep = sleep
    }

    public static func identity(for group: ProcessGroup) -> AppIdentity? {
        guard group.kind == .app, let pid = group.appPID else { return nil }
        return AppIdentity(pid: pid, bundleID: group.bundleID, launchDate: group.launchDate, name: group.displayName)
    }

    /// Graceful quit, then wait up to the grace period. Never escalates by itself.
    public func quit(_ group: ProcessGroup) async -> QuitOutcome {
        guard let app = Self.identity(for: group) else {
            return .failed("\(group.displayName) isn't an app that can be asked to quit.")
        }
        guard await terminator.requestTerminate(app) else {
            await record(.quit, app, group.footprintBytes, .notRunning, "No longer running, or the pid was reused.")
            return .notRunning
        }
        var waited: TimeInterval = 0
        while waited < gracePeriod {
            await sleep(pollInterval)
            waited += pollInterval
            if !(await terminator.isRunning(app)) {
                await record(.quit, app, group.footprintBytes, .succeeded, nil)
                return .quit
            }
        }
        await record(.quit, app, group.footprintBytes, .stillRunning, "Still running after \(Int(gracePeriod)) s.")
        let pending = PendingForceQuit(app: app, footprintBytes: group.footprintBytes)
        outstanding.insert(pending.id)
        return .stillRunning(pending)
    }

    /// Only after the user confirmed that unsaved work will be lost. Each token works once.
    public func forceQuit(_ pending: PendingForceQuit, confirmed: Bool = false) async -> QuitOutcome {
        guard outstanding.remove(pending.id) != nil else {
            return .failed("That force quit request has expired. Try quitting again.")
        }
        guard await terminator.isRunning(pending.app) else {
            await record(.forceQuit, pending.app, pending.footprintBytes, .notRunning, "Had already quit.")
            return .notRunning
        }
        guard await terminator.forceTerminate(pending.app) else {
            await record(.forceQuit, pending.app, pending.footprintBytes, .failed, "Force quit was refused.")
            return .failed("macOS refused to force quit \(pending.app.name).")
        }
        await record(.forceQuit, pending.app, pending.footprintBytes, .succeeded, nil)
        return .quit
    }

    /// Drop a token when the user cancels the confirmation.
    public func discard(_ pending: PendingForceQuit) {
        outstanding.remove(pending.id)
    }

    private func record(_ kind: ActionKind, _ app: AppIdentity, _ bytes: UInt64, _ outcome: ActionOutcome,
                        _ detail: String?) async {
        // A failed log write must not block the action itself; there's nowhere better to report it.
        try? await log.append(ActionLogEntry(
            timestamp: clock.now, kind: kind, name: app.name, bundleID: app.bundleID, pid: app.pid,
            footprintBytes: bytes, outcome: outcome, detail: detail))
    }
}
