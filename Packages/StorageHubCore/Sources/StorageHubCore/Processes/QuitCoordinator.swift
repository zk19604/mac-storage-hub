import Foundation

/// Which app instance an action is meant for. The adapter re-checks bundle id and launch date
/// before acting, so a recycled pid can never get someone else's quit.
public struct AppIdentity: Codable, Sendable, Hashable {
    public let pid: Int32
    public let bundleID: String?
    public let launchDate: Date?
    public let name: String
    public let processKey: ProcessKey?
    public let bundlePath: String?

    public init(pid: Int32, bundleID: String?, launchDate: Date?, name: String, processKey: ProcessKey? = nil, bundlePath: String? = nil) {
        self.processKey = processKey; self.bundlePath = bundlePath
        self.pid = pid
        self.bundleID = bundleID
        self.launchDate = launchDate
        self.name = name
    }
}

/// Boundary to `NSRunningApplication`. Each call returns false when the pid no longer matches the identity.
public protocol AppTerminator: Sendable {
    /// Returns true when identity matched and a polite request was attempted, even if the app refused.
    /// False means identity was unavailable; no request was sent.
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
    private var outstanding: [UUID: PendingForceQuit] = [:]
    private var inFlight = Set<Int32>()
    private let selfBundleID: String?

    public init(terminator: AppTerminator, log: ActionLog, clock: WallClock = SystemWallClock(),
                gracePeriod: TimeInterval = 10, pollInterval: TimeInterval = 0.5, selfBundleID: String? = "com.storagehub.app",
                sleep: @escaping Sleeper = { try? await Task.sleep(for: .seconds($0)) }) {
        self.terminator = terminator
        self.log = log
        self.clock = clock
        self.selfBundleID = selfBundleID
        self.gracePeriod = gracePeriod.isFinite ? min(60, max(0, gracePeriod)) : 10
        self.pollInterval = pollInterval.isFinite ? min(10, max(0.05, pollInterval)) : 0.5
        self.sleep = sleep
    }

    public static func identity(for group: ProcessGroup) -> AppIdentity? {
        guard group.kind == .app, let pid = group.appPID, pid > 0,
              let key = group.processes.first(where: { $0.pid == pid })?.key, key.startTime > 0,
              let id = group.bundleID, !id.isEmpty, id.utf8.count <= 255,
              let launch = group.launchDate, ProcessNumbers.validDate(launch),
              let path = group.bundlePath, ProcessPath.valid(path) else { return nil }
        return AppIdentity(pid: pid, bundleID: id, launchDate: launch, name: group.displayName,
                           processKey: key, bundlePath: path)
    }

    public func quit(_ group: ProcessGroup) async -> QuitOutcome {
        guard let app = Self.identity(for: group), app.bundleID != selfBundleID,
              !ProtectedApps.contains(bundleID: app.bundleID, path: app.bundlePath) else {
            return .failed("The app identity is unavailable or protected. Refresh and try again.")
        }
        guard inFlight.insert(app.pid).inserted else { return .failed("A quit request is already in progress.") }
        defer { inFlight.remove(app.pid) }
        outstanding = outstanding.filter { $0.value.app.pid != app.pid }
        let actionID = UUID()
        guard await record(.quit, app, group.footprintBytes, .pending, nil, id: actionID) else {
            return .failed("Could not save the quit audit record. No quit request was sent.")
        }
        guard !Task.isCancelled else { return .failed("Quit cancelled before sending.") }
        guard await terminator.requestTerminate(app) else {
            return await finish(.notRunning, kind: .quit, app: app, bytes: group.footprintBytes,
                                status: .notRunning, id: actionID)
        }
        var waited: TimeInterval = 0
        while waited < gracePeriod {
            await sleep(pollInterval)
            guard !Task.isCancelled else {
                return await finish(.failed("Stopped waiting for quit."), kind: .quit, app: app,
                                    bytes: group.footprintBytes, status: .stillRunning, id: actionID)
            }
            waited += pollInterval
            if !(await terminator.isRunning(app)) {
                return await finish(.quit, kind: .quit, app: app, bytes: group.footprintBytes,
                                    status: .succeeded, id: actionID)
            }
        }
        guard await record(.quit, app, group.footprintBytes, .stillRunning, nil, id: actionID) else {
            return .failed("Quit was sent, but its outcome could not be logged. Check the app before retrying.")
        }
        // Bound abandoned confirmations. A new request for a PID invalidates the older token.
        if outstanding.count >= 128 { outstanding.removeAll() }
        let pending = PendingForceQuit(app: app, footprintBytes: group.footprintBytes)
        outstanding[pending.id] = pending
        return .stillRunning(pending)
    }

    public func forceQuit(_ pending: PendingForceQuit, confirmed: Bool = false) async -> QuitOutcome {
        guard confirmed else { return .failed("Confirm that unsaved work may be lost before force quitting.") }
        guard outstanding.removeValue(forKey: pending.id) == pending else {
            return .failed("That force quit request has expired. Try quitting again.")
        }
        let app = pending.app
        guard inFlight.insert(app.pid).inserted else { return .failed("A quit request is already in progress.") }
        defer { inFlight.remove(app.pid) }
        let actionID = UUID()
        guard await record(.forceQuit, app, pending.footprintBytes, .pending, nil, id: actionID) else {
            return .failed("Could not save the force quit audit record. No force quit request was sent.")
        }
        guard !Task.isCancelled, await terminator.isRunning(app) else {
            return await finish(.notRunning, kind: .forceQuit, app: app, bytes: pending.footprintBytes,
                                status: .notRunning, id: actionID)
        }
        guard await terminator.forceTerminate(app) else {
            return await finish(.failed("macOS refused the force quit request."), kind: .forceQuit, app: app,
                                bytes: pending.footprintBytes, status: .failed, id: actionID)
        }
        return await finish(.quit, kind: .forceQuit, app: app, bytes: pending.footprintBytes,
                            status: .succeeded, id: actionID)
    }

    public func discard(_ pending: PendingForceQuit) { outstanding.removeValue(forKey: pending.id) }

    private func finish(_ outcome: QuitOutcome, kind: ActionKind, app: AppIdentity, bytes: UInt64,
                        status: ActionOutcome, id: UUID) async -> QuitOutcome {
        guard await record(kind, app, bytes, status, nil, id: id) else {
            return .failed("The request was processed, but its outcome could not be logged. Check the app before retrying.")
        }
        return outcome
    }

    private func record(_ kind: ActionKind, _ app: AppIdentity, _ bytes: UInt64, _ outcome: ActionOutcome,
                        _ detail: String?, id: UUID) async -> Bool {
        do {
            try await log.append(ActionLogEntry(id: id,
                timestamp: clock.now, kind: kind, name: DisplayText.escaped(app.name), bundleID: app.bundleID, pid: app.pid,
                footprintBytes: bytes, outcome: outcome, detail: detail))
            return true
        } catch { return false }
    }
}

extension AppIdentity {
    /// Compare complete observations; missing data never matches.
    public func matches(_ observed: AppIdentity) -> Bool {
        guard pid > 0, let key = processKey, key.pid == pid, key.startTime > 0,
              let bundleID, !bundleID.isEmpty, bundleID.utf8.count <= 255,
              let launchDate, ProcessNumbers.validDate(launchDate),
              let bundlePath, ProcessPath.valid(bundlePath), let observedPath = observed.bundlePath,
              ProcessPath.valid(observedPath) else { return false }
        return observed.pid == pid && observed.processKey == key && observed.bundleID == bundleID &&
            observed.launchDate == launchDate &&
            observedPath.precomposedStringWithCanonicalMapping == bundlePath.precomposedStringWithCanonicalMapping
    }
}
