import Foundation
import Testing
@testable import StorageHubCore

/// Scripted stand-in for NSRunningApplication. Never touches a real process.
final class FakeTerminator: AppTerminator, @unchecked Sendable {
    private let lock = NSLock()
    var acceptsTerminate = true
    var acceptsForce = true
    /// How many `isRunning` checks report true before the app exits. Nil: never exits.
    var exitsAfterChecks: Int?
    private(set) var terminateCalls = 0
    private(set) var forceCalls = 0
    private var checks = 0
    private var forced = false

    func requestTerminate(_ app: AppIdentity) async -> Bool {
        lock.withLock { terminateCalls += 1; return acceptsTerminate }
    }

    func forceTerminate(_ app: AppIdentity) async -> Bool {
        lock.withLock { forceCalls += 1; forced = acceptsForce; return acceptsForce }
    }

    func isRunning(_ app: AppIdentity) async -> Bool {
        lock.withLock {
            if forced { return false }
            checks += 1
            guard let limit = exitsAfterChecks else { return true }
            return checks <= limit
        }
    }
}

struct QuitTestClock: WallClock { var now: Date { t0 } }

func slack(pid: Int32? = 10) -> ProcessGroup {
    ProcessGroup(id: "/applications/slack.app", kind: .app, displayName: "Slack", bundleID: "com.tinyspeck.slackmacgap",
                 bundlePath: "/Applications/Slack.app", appPID: pid, launchDate: t0, footprintBytes: 1_800 * mb,
                 cpuPercent: 0, processes: [entry(pid ?? 10, path: "/Applications/Slack.app/Contents/MacOS/Slack")], startDate: t0, lastFrontmost: nil, isRegularApp: true, isFrontmost: false)
}

private struct Rig {
    let dir: TempDir
    let log: ActionLog
    let terminator = FakeTerminator()
    let coordinator: QuitCoordinator

    init() throws {
        dir = try TempDir()
        log = ActionLog(url: dir.path("action-log.jsonl"))
        coordinator = QuitCoordinator(terminator: terminator, log: log, clock: QuitTestClock(),
                                      gracePeriod: 10, pollInterval: 0.5, sleep: { _ in })
    }
}

struct QuitCoordinatorTests {
    @Test func gracefulQuitSucceedsAndIsLogged() async throws {
        let rig = try Rig()
        rig.terminator.exitsAfterChecks = 2
        #expect(await rig.coordinator.quit(slack()) == .quit)
        #expect(rig.terminator.forceCalls == 0)
        let entries = await rig.log.read()
        #expect(entries.count == 1)
        #expect(entries[0].kind == .quit)
        #expect(entries[0].outcome == .succeeded)
        #expect(entries[0].footprintBytes == 1_800 * mb)
        #expect(entries[0].timestamp == t0)
    }

    @Test func appThatWontQuitOffersForceQuitButNeverDoesItAlone() async throws {
        let rig = try Rig()
        rig.terminator.exitsAfterChecks = nil
        guard case .stillRunning(let pending) = await rig.coordinator.quit(slack()) else {
            Issue.record("expected stillRunning"); return
        }
        #expect(rig.terminator.forceCalls == 0, "no automatic escalation")
        #expect(pending.app.pid == 10)
        #expect(await rig.log.read().first?.outcome == .stillRunning)

        #expect(await rig.coordinator.forceQuit(pending, confirmed: true) == .quit)
        #expect(rig.terminator.forceCalls == 1)
        let entries = await rig.log.read()
        #expect(entries.map(\.kind) == [.forceQuit, .quit], "newest first")
        #expect(entries[0].outcome == .succeeded)
    }

    @Test func forceQuitTokenWorksOnlyOnce() async throws {
        let rig = try Rig()
        rig.terminator.exitsAfterChecks = nil
        guard case .stillRunning(let pending) = await rig.coordinator.quit(slack()) else { return }
        _ = await rig.coordinator.forceQuit(pending, confirmed: true)
        guard case .failed = await rig.coordinator.forceQuit(pending, confirmed: true) else {
            Issue.record("a reused token must be refused"); return
        }
        #expect(rig.terminator.forceCalls == 1)
    }

    @Test func discardedTokenCannotForceQuit() async throws {
        let rig = try Rig()
        rig.terminator.exitsAfterChecks = nil
        guard case .stillRunning(let pending) = await rig.coordinator.quit(slack()) else { return }
        await rig.coordinator.discard(pending)
        guard case .failed = await rig.coordinator.forceQuit(pending, confirmed: true) else {
            Issue.record("a cancelled confirmation must not force quit"); return
        }
        #expect(rig.terminator.forceCalls == 0)
    }

    @Test func appThatQuitDuringConfirmationIsNotForceQuit() async throws {
        let rig = try Rig()
        rig.terminator.exitsAfterChecks = 20 // 20 polls in the grace period, exits on the next check
        guard case .stillRunning(let pending) = await rig.coordinator.quit(slack()) else {
            Issue.record("expected stillRunning"); return
        }
        #expect(await rig.coordinator.forceQuit(pending, confirmed: true) == .notRunning)
        #expect(rig.terminator.forceCalls == 0)
    }

    @Test func pidNoLongerMatchingIsReportedNotActedOn() async throws {
        let rig = try Rig()
        rig.terminator.acceptsTerminate = false
        #expect(await rig.coordinator.quit(slack()) == .notRunning)
        #expect(await rig.log.read().first?.outcome == .notRunning)
    }

    @Test func backgroundGroupsCannotBeQuit() async throws {
        let rig = try Rig()
        guard case .failed = await rig.coordinator.quit(slack(pid: nil)) else {
            Issue.record("expected failure"); return
        }
        #expect(rig.terminator.terminateCalls == 0)
    }

    @Test func refusedForceQuitIsLoggedAsFailure() async throws {
        let rig = try Rig()
        rig.terminator.exitsAfterChecks = nil
        rig.terminator.acceptsForce = false
        guard case .stillRunning(let pending) = await rig.coordinator.quit(slack()) else { return }
        guard case .failed = await rig.coordinator.forceQuit(pending, confirmed: true) else {
            Issue.record("expected failure"); return
        }
        #expect(await rig.log.read().first?.outcome == .failed)
    }
}
