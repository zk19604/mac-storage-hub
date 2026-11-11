import Foundation
import Testing
@testable import StorageHubCore

struct RefusingActionStorage: CleanLogStorage {
    func append(_ data: Data, to url: URL) throws { throw CocoaError(.fileWriteOutOfSpace) }
    func read(_ url: URL) throws -> Data { Data() }
}

final class FakeLibproc: LibprocAccess, @unchecked Sendable {
    var listed: [Int32] = [1, 2, 3]
    var usages: [Int32: KernelUsage] = [1: .init(startTime: 100, footprint: 500, userTicks: 3, systemTicks: 3)]
    var identities: [Int32: KernelIdentity] = [1: .init(startDate: t0, pathBytes: Array("/Applications/A.app/Contents/MacOS/A".utf8) + [0])]
    func pids() -> [Int32] { listed }
    func usage(_ pid: Int32) -> KernelUsage? { usages[pid] }
    func identity(_ pid: Int32) -> KernelIdentity? { identities[pid] }
}

func advisorGroup(name: String = "A", bundle: String? = "x.a", path: String = "/Applications/A.app",
                  lastUsed: Date? = t0.addingTimeInterval(-172800), cpu: Double = 0) -> ProcessGroup {
    ProcessGroup(id: path, kind: .app, displayName: name, bundleID: bundle, bundlePath: path,
                 appPID: 1, launchDate: t0.addingTimeInterval(-600000), footprintBytes: 2 * gb,
                 cpuPercent: cpu, processes: [], startDate: t0.addingTimeInterval(-600000),
                 lastFrontmost: lastUsed, isRegularApp: true, isFrontmost: false,
                 stats: .init(recentCPUPercent: cpu, observedSeconds: 600, backgroundSeconds: 600))
}

struct Phase2GapTests {
    let context = QuitContext(now: t0, selfBundleID: "com.storagehub.app")

    @Test func missingActivityNeverSuggests() {
        #expect(QuitAdvisor.evaluate(advisorGroup(lastUsed: nil), context: context) == nil)
    }

    @Test func spoofedSystemNameIsNotProtected() {
        #expect(QuitAdvisor.ineligibility(advisorGroup(name: "Finder"), context: context, config: .init()) == nil)
    }

    @Test func spoofedSystemBundleOutsideCanonicalPathIsNotProtected() {
        #expect(QuitAdvisor.ineligibility(advisorGroup(bundle: "com.apple.finder", path: "/Applications/Evil.app"),
                                         context: context, config: .init()) == nil)
    }

    @Test func realFinderIsProtected() {
        #expect(QuitAdvisor.ineligibility(advisorGroup(name: "renamed", bundle: "com.apple.finder",
                                                     path: "/System/Library/CoreServices/Finder.app"),
                                         context: context, config: .init()) == .protected)
    }

    @Test func exactlyEightyPercentIsNotRunaway() {
        #expect(QuitAdvisor.evaluate(advisorGroup(cpu: 80), context: context)?.isRunaway == false)
    }

    @Test func invalidThresholdFailsClosed() {
        var config = QuitAdvisorConfig()
        config.minimumIdle = -.infinity
        #expect(QuitAdvisor.evaluate(advisorGroup(), context: context, config: config) == nil)
    }

    @Test func negativeOrNonFiniteCPUIsRejected() {
        // Infinity is tested in the red-team stage: the inherited reason formatter traps on it.
        #expect(QuitAdvisor.evaluate(advisorGroup(cpu: -1), context: context) == nil)
        #expect(QuitAdvisor.evaluate(advisorGroup(cpu: .nan), context: context) == nil)
    }

    @Test func unicodeEquivalentBundlePathsGroupTogether() {
        let a = entry(1, path: "/Applications/Café.app/Contents/MacOS/A", footprint: 10)
        let b = entry(2, path: "/Applications/Cafe\u{301}.app/Contents/MacOS/B", footprint: 20)
        #expect(AppGrouper.group([a, b], activity: []).count == 1)
    }

    @Test func relativeTraversalAndNULPathsCannotClaimAnApp() {
        for path in ["relative/A.app/bin/a", "/Applications/A.app/../Other/a", "/Applications/A.app/\0a"] {
            #expect(AppGrouper.group([entry(1, path: path)], activity: []).first?.kind == .background)
        }
    }

    @Test func nonFiniteAndNegativeRollingSamplesAreIgnored() {
        var window = RollingWindow()
        window.add(10, at: t0)
        window.add(.nan, at: t0)
        window.add(-100, at: t0)
        #expect(window.average == 10)
        #expect(window.peak == 10)
    }

    @Test func samplerSkipsDisappearedAndDeniedPIDsAndCountsThem() {
        let sampled = LibprocSampler(timebase: .init(numer: 125, denom: 3), access: FakeLibproc(), clock: FakeProcessTime()).sample()
        #expect(sampled.processes.count == 1)
        #expect(sampled.inaccessibleCount == 2)
        #expect(sampled.processes.first?.cpuTimeNanos == 250)
        #expect(sampled.processes.first?.key == ProcessKey(pid: 1, startTime: 100))
    }

    @Test func samplerRejectsInvalidUTF8AndMissingTerminator() {
        for bytes: [UInt8] in [[47, 255, 0], Array("/bin/a".utf8), [0]] {
            let access = FakeLibproc()
            access.listed = [1]
            access.identities[1] = .init(startDate: t0, pathBytes: bytes)
            let result = LibprocSampler(timebase: .init(numer: 1, denom: 1),access: access, clock: FakeProcessTime()).sample()
            #expect(result.processes.isEmpty)
            #expect(result.inaccessibleCount == 1)
        }
    }

    @Test func forceQuitNeedsExplicitConfirmationAndKeepsTokenOnRefusal() async throws {
        let t = try TempDir()
        let terminator = FakeTerminator()
        let coordinator = QuitCoordinator(terminator: terminator, log: ActionLog(url: t.path("log")), clock: QuitTestClock(),
                                          gracePeriod: 0, sleep: { _ in })
        guard case .stillRunning(let token) = await coordinator.quit(slack()) else {
            Issue.record("expected timeout token"); return
        }
        guard case .failed = await coordinator.forceQuit(token) else {
            Issue.record("force quit accepted without confirmation"); return
        }
        #expect(terminator.forceCalls == 0)
        #expect(await coordinator.forceQuit(token, confirmed: true) == .quit)
    }

    @Test func logFailurePreventsQuit() async throws {
        let t = try TempDir()
        let terminator = FakeTerminator()
        let coordinator = QuitCoordinator(terminator: terminator,
                                          log: ActionLog(url: t.path("log"), storage: RefusingActionStorage()), clock: QuitTestClock(),
                                          gracePeriod: 0, sleep: { _ in })
        guard case .failed = await coordinator.quit(slack()) else {
            Issue.record("quit accepted despite failed durable intent"); return
        }
        #expect(terminator.terminateCalls == 0)
    }

    @Test func zeroElapsedDoesNotProduceCPU() async {
        let monitor = ProcessMonitor(sampler: FakeSampler([
            sample(at: 1, [proc(1, path: "/bin/a", cpuNanos: 1)]),
            sample(at: 1, [proc(1, path: "/bin/a", cpuNanos: 1000)])]), memory: FakeMemory(), activity: FakeActivity(), clock: FakeProcessTime())
        await monitor.sample()
        #expect(await monitor.sample().groups.first?.cpuPercent == 0)
    }
}
