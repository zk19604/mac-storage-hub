import Foundation
import Testing
@testable import StorageHubCore

private struct Seeded {
    var state: UInt64 = 0x5eed_2026
    mutating func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state }
}

private actor SampleCounter {
    var value = 0
    func increment() { value += 1 }
}

private actor ManualSleeper: SamplingSleeper {
    private var pending: [UUID: CheckedContinuation<Void, Error>] = [:]
    var count: Int { pending.count }
    func sleep(seconds: TimeInterval, tolerance: TimeInterval) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()) }
                else { pending[id] = continuation }
            }
        } onCancel: { Task { await self.cancel(id) } }
    }
    private func cancel(_ id: UUID) { pending.removeValue(forKey: id)?.resume(throwing: CancellationError()) }
    func advance() {
        let saved = pending
        pending.removeAll()
        saved.values.forEach { $0.resume() }
    }
}

private func settle() async { for _ in 0..<200 { await Task.yield() } }

private final class RecyclingLibproc: LibprocAccess, @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    func pids() -> [Int32] { [42] }
    func usage(_ pid: Int32) -> KernelUsage? {
        lock.withLock { calls += 1; return .init(startTime: calls == 1 ? 1 : 2, footprint: 100) }
    }
    func identity(_ pid: Int32) -> KernelIdentity? { .init(startDate: t0, pathBytes: Array("/bin/new".utf8) + [0]) }
}

private actor GatedTerminator: AppTerminator {
    private var gate: CheckedContinuation<Void, Never>?
    var calls = 0
    func requestTerminate(_ app: AppIdentity) async -> Bool {
        calls += 1
        await withCheckedContinuation { gate = $0 }
        return true
    }
    func forceTerminate(_ app: AppIdentity) async -> Bool { true }
    func isRunning(_ app: AppIdentity) async -> Bool { false }
    func release() { gate?.resume(); gate = nil }
}

struct Phase2AdversarialTests {
    @Test func overflowingGroupSumSaturates() {
        let groups = AppGrouper.group([entry(1, path: "/A.app/a", footprint: .max), entry(2, path: "/A.app/b", footprint: .max)], activity: [])
        #expect(groups.first?.footprintBytes == .max)
    }

    @Test func overflowingPageCountsStayWithinPhysicalMemory() {
        var rng = Seeded()
        for _ in 0..<1000 {
            let memory = SystemMemorySnapshot.from(counts: .init(internalPages: rng.next(), purgeablePages: rng.next(),
                externalPages: rng.next(), wiredPages: rng.next(), compressorPages: rng.next()), pageSize: .max, totalBytes: 16384)
            #expect(memory.usedBytes <= memory.totalBytes)
            #expect(memory.usedBytes + memory.cachedFilesBytes + memory.freeBytes == memory.totalBytes)
        }
    }

    @Test func maximumFootprintSurvivesHistoryAndCodable() async throws {
        let monitor = ProcessMonitor(sampler: FakeSampler([sample(at: 0, [proc(1, path: "/bin/max", footprint: .max)])]),
                                     memory: FakeMemory(), activity: FakeActivity(), clock: FakeProcessTime())
        #expect(await monitor.sample().groups.first?.stats.peakFootprintBytes == .max)
        let stats = await monitor.stats()
        #expect(stats.topGroups.first?.peakFootprintBytes == .max)
        _ = try JSONEncoder().encode(stats)
    }

    @Test func malformedPathsSeeded() {
        var rng = Seeded()
        let parts = ["..", ".", "\0", String(repeating: "a", count: 256)]
        for _ in 0..<500 {
            let bad = parts[Int(rng.next() % UInt64(parts.count))]
            let path = "/Applications/A.app/" + bad + "/bin/a"
            #expect(AppGrouper.group([entry(1, path: path)], activity: []).first?.kind == .background)
        }
    }

    @Test func validUnicodePathsSeeded() {
        var rng = Seeded()
        let names = ["工具", "Café", "Cafe\u{301}", "مرحبا", "A B", "👩🏽‍💻"]
        for _ in 0..<500 {
            let name = names[Int(rng.next() % UInt64(names.count))]
            let path = "/Applications/\(name).app/Contents/MacOS/run"
            let group = AppGrouper.group([entry(1, path: path)], activity: []).first
            #expect(group?.kind == .app)
            #expect(group?.bundlePath == "/Applications/\(name).app")
        }
    }

    @Test func pathDecoderGarbageSeeded() {
        var rng = Seeded()
        for _ in 0..<1000 {
            let bytes = (0..<Int(rng.next() % 128)).map { _ in UInt8(truncatingIfNeeded: rng.next() >> 32) }
            if let path = LibprocSampler.decodePath(bytes) {
                #expect(path.hasPrefix("/"))
                #expect(!path.utf8.contains(0))
                #expect(path.utf8.count < 4096)
            }
        }
    }

    @Test func identityReadCannotCrossPIDReuse() {
        let sampled = LibprocSampler(timebase: .init(numer: 1, denom: 1),access: RecyclingLibproc(), clock: FakeProcessTime()).sample()
        #expect(sampled.processes.isEmpty)
        #expect(sampled.inaccessibleCount == 1)
    }

    @Test func duplicateAndInvalidPIDsAreIgnored() {
        let access = FakeLibproc()
        access.listed = [0, -1, 1, 1, 1]
        #expect(LibprocSampler(timebase: .init(numer: 1, denom: 1),access: access, clock: FakeProcessTime()).sample().processes.count == 1)
    }

    @Test func pidWraparoundAndChurnNeverProduceOldCPU() async {
        var samples: [ProcessSample] = []
        for i in 0..<100 {
            let processes = (1...1000).map { proc(Int32($0), start: UInt64(i + 1), path: "/bin/churn", cpuNanos: UInt64(i) * 1_000_000_000) }
            samples.append(sample(at: Double(i), processes))
        }
        let monitor = ProcessMonitor(sampler: FakeSampler(samples), memory: FakeMemory(), activity: FakeActivity(), clock: FakeProcessTime())
        for _ in samples { #expect(await monitor.sample().groups.first?.cpuPercent == 0) }
    }

    @Test func processRenameWithSameKeyDoesNotReuseAnotherPID() async {
        let monitor = ProcessMonitor(sampler: FakeSampler([
            sample(at: 0, [proc(Int32.max, start: .max, path: "/bin/old", cpuNanos: 100)]),
            sample(at: 1, [proc(Int32.max, start: .max, path: "/bin/new", cpuNanos: 200)]),
            sample(at: 2, [proc(1, start: 1, path: "/bin/new", cpuNanos: .max)])]), memory: FakeMemory(), activity: FakeActivity(), clock: FakeProcessTime())
        await monitor.sample()
        #expect(await monitor.sample().groups.first?.id == "exe:new")
        #expect(await monitor.sample().groups.first?.cpuPercent == 0)
    }

    @Test func untrustedLabelsAreEscapedAndBounded() {
        for label in ["Finder\u{202e}txt", "\n\r\u{0}\u{1b}", String(repeating: "a", count: 10_000), "[click](https://example.invalid)"] {
            let shown = DisplayText.escaped(label)
            #expect(shown.utf8.count <= 4099)
            #expect(!shown.unicodeScalars.contains { $0.properties.generalCategory == .control || $0.properties.generalCategory == .format })
        }
    }

    @Test func nonFiniteAdvisorAndDurationInputsDoNotTrap() {
        for cpu in [Double.nan, .infinity, -.infinity, -1, Double.greatestFiniteMagnitude] {
            #expect(QuitAdvisor.evaluate(advisorGroup(cpu: cpu), context: .init(now: t0, selfBundleID: nil)) == nil)
            _ = DurationFormat.compact(cpu)
            _ = DurationFormat.words(cpu)
        }
    }

    @Test func forgedProtectedPathsCannotEstablishIdentity() {
        for path in ["/System/../Applications/Finder.app", "/System/Library/CoreServices/Finder.app.evil", "/tmp/Finder.app", "/System/Library/CoreServices/Finder.app/../Finder.app", "/System/Library/CoreServices/Finder.app\0"] {
            #expect(!ProtectedApps.contains(bundleID: "com.apple.finder", path: path))
        }
        #expect(!ProtectedApps.contains(bundleID: "x.evil", path: "/System/Library/CoreServices/Finder.app"))
    }

    @Test func identityComparisonFailsClosed() {
        let expected = AppIdentity(pid: 10, bundleID: "x.a", launchDate: t0, name: "A", processKey: .init(pid: 10, startTime: 1), bundlePath: "/Applications/A.app")
        #expect(expected.matches(expected))
        for observed in [
            AppIdentity(pid: 10, bundleID: "x.a", launchDate: t0, name: "A", processKey: .init(pid: 10, startTime: 2), bundlePath: "/Applications/A.app"),
            AppIdentity(pid: 10, bundleID: "x.a", launchDate: nil, name: "A"),
            AppIdentity(pid: 10, bundleID: "x.evil", launchDate: t0, name: "A", processKey: .init(pid: 10, startTime: 1), bundlePath: "/Applications/A.app"),
            AppIdentity(pid: 10, bundleID: "x.a", launchDate: t0.addingTimeInterval(0.001), name: "A", processKey: .init(pid: 10, startTime: 1), bundlePath: "/Applications/A.app"),
        ] { #expect(!expected.matches(observed)) }
        #expect(!AppIdentity(pid: 10, bundleID: nil, launchDate: nil, name: "A").matches(expected))
    }

    @Test func midLaunchAppCannotBeQuit() {
        #expect(QuitCoordinator.identity(for: advisorGroup(lastUsed: t0)) == nil, "no sampled main process identity")
    }

    @Test func doubleQuitIsRefusedDuringAwait() async throws {
        let temp = try TempDir()
        let terminator = GatedTerminator()
        let coordinator = QuitCoordinator(terminator: terminator, log: .init(url: temp.path("log")), clock: QuitTestClock(), sleep: { _ in })
        let first = Task { await coordinator.quit(slack()) }
        for _ in 0..<1000 { if await terminator.calls == 1 { break }; await Task.yield() }
        guard case .failed = await coordinator.quit(slack()) else { Issue.record("double quit accepted"); await terminator.release(); return }
        #expect(await terminator.calls == 1)
        await terminator.release()
        #expect(await first.value == .quit)
    }

    @Test func historyAndRollingWindowCapsSurviveLongRuns() async {
        var config = ProcessMonitor.Configuration()
        config.maximumTrackedGroups = 8
        let samples = (0..<100).map { i in sample(at: Double(i), [proc(1, path: "/bin/unique\(i)")]) }
        let monitor = ProcessMonitor(sampler: FakeSampler(samples), memory: FakeMemory(), activity: FakeActivity(), configuration: config, clock: FakeProcessTime())
        for _ in samples { await monitor.sample() }
        #expect(await monitor.stats().topGroups.count <= 8)
        var window = RollingWindow(duration: .greatestFiniteMagnitude, bucketWidth: 1)
        for i in 0..<10000 { window.add(Double(i), at: t0.addingTimeInterval(Double(i))) }
        #expect(window.buckets.count <= 1441)
    }

    @Test func invalidWindowInputsAndClockReversalAreSafe() {
        var window = RollingWindow(duration: .infinity, bucketWidth: .nan)
        window.add(10, at: t0)
        window.add(100, at: Date(timeIntervalSince1970: .nan))
        window.add(999, at: t0.addingTimeInterval(-100))
        #expect(window.average == 10)
        window.trim(now: Date(timeIntervalSince1970: .infinity))
        #expect(window.average == 10)
    }

    @Test func spikeIsNotFiveMinutesOfRunawayCPU() async throws {
        let path = "/Applications/A.app/Contents/MacOS/A"
        let activity = FakeActivity([.init(pid: 1, bundleID: "x.a", name: "A", bundlePath: "/Applications/A.app", launchDate: t0)])
        let samples = (0...6).map { i in sample(at: Double(i * 60), [proc(1, path: path, cpuNanos: i == 0 ? 0 : 600_000_000_000)]) }
        let monitor = ProcessMonitor(sampler: FakeSampler(samples), memory: FakeMemory(), activity: activity, clock: FakeProcessTime())
        var snapshot: ProcessSnapshot?
        for _ in samples { snapshot = await monitor.sample() }
        let stats = try #require(snapshot?.groups.first?.stats)
        #expect(stats.sustainedHighCPUSeconds == 0)
        #expect(stats.recentCPUPercent > 80, "a high average alone must not establish sustained runaway")
    }

    @Test func sustainedCPUResetsOnAppRelaunch() async throws {
        let path = "/Applications/A.app/Contents/MacOS/A"
        let activity = FakeActivity([.init(pid: 1, bundleID: "x.a", name: "A", bundlePath: "/Applications/A.app", launchDate: t0)])
        var samples = (0...6).map { i in sample(at: Double(i * 60), [proc(1, path: path, cpuNanos: UInt64(i) * 54_000_000_000)]) }
        samples.append(sample(at: 420, [proc(1, start: 2, path: path, cpuNanos: 999_000_000_000)]))
        let monitor = ProcessMonitor(sampler: FakeSampler(samples), memory: FakeMemory(), activity: activity, clock: FakeProcessTime())
        for _ in 0...6 { await monitor.sample() }
        #expect(await monitor.sample().groups.first?.stats.sustainedHighCPUSeconds == 0)
    }

    @Test func schedulerStopsWithNoObserversAndRejectsStaleRevision() async {
        let sleeper = ManualSleeper(), counter = SampleCounter()
        let loop = SamplingLoop(sleeper: sleeper) { await counter.increment() }
        await loop.configure(observers: 1, mode: .active, revision: 1)
        await settle()
        #expect(await loop.isScheduled)
        #expect(await counter.value == 1)
        #expect(await sleeper.count == 1)
        await loop.configure(observers: 0, mode: .active, revision: 3)
        await loop.configure(observers: 1, mode: .active, revision: 2)
        await settle()
        #expect(await loop.isScheduled == false)
        #expect(await sleeper.count == 0)
    }

    @Test func rapidVisibilityChurnDoesNotAccumulateTimers() async {
        let sleeper = ManualSleeper(), counter = SampleCounter()
        let loop = SamplingLoop(sleeper: sleeper) { await counter.increment() }
        for revision in 1...100 {
            await loop.configure(observers: revision % 2, mode: .active, revision: UInt64(revision))
        }
        await settle()
        #expect(await loop.isScheduled == false)
        #expect(await sleeper.count == 0)
        await loop.configure(observers: 1, mode: .background, revision: 101)
        await settle()
        #expect(await sleeper.count == 1)
        await sleeper.advance()
        await settle()
        #expect(await sleeper.count == 1)
        await loop.configure(observers: 0, mode: .background, revision: 102)
    }

    @Test func invalidSamplingIntervalsAreClamped() {
        var policy = SamplingPolicy()
        policy.activeInterval = .nan
        policy.backgroundInterval = -1
        policy.batterySaverInterval = .infinity
        for mode: SamplingMode in [.active, .background, .batterySaver] {
            #expect((policy.interval(for: mode) ?? 0).isFinite)
            #expect((policy.interval(for: mode) ?? 0) >= 1)
        }
    }

    @Test func activityHistoryRejectsFutureAndBoundsChurn() {
        var history = ActivityHistory(saved: ["future": t0.addingTimeInterval(1), "old": t0.addingTimeInterval(-40 * 86400), "valid": t0], now: t0)
        #expect(history.lastUsed == ["valid": t0])
        for i in 0..<2000 { history.activate("x.\(i)", at: t0.addingTimeInterval(Double(i))) }
        #expect(history.lastUsed.count <= 512)
        #expect(!history.lastUsed.isEmpty)
    }
}

extension Phase2AdversarialTests {
    @Test func highAverageWithoutContinuityIsNotRunaway() {
        let group = advisorGroup(cpu: 100)
        #expect(group.stats.sustainedHighCPUSeconds == 0)
        #expect(QuitAdvisor.evaluate(group, context: .init(now: t0, selfBundleID: nil))?.isRunaway == false)
    }

    @Test func continuousHighCPUCoversFiveMinuteBoundary() async throws {
        let path = "/Applications/A.app/Contents/MacOS/A"
        let activity = FakeActivity([.init(pid: 1, bundleID: "x.a", name: "A", bundlePath: "/Applications/A.app", launchDate: t0, lastActivated: t0)])
        let samples = (0...5).map { i in sample(at: Double(i * 60), [proc(1, path: path, cpuNanos: UInt64(i) * 54_000_000_000)]) }
        let monitor = ProcessMonitor(sampler: FakeSampler(samples), memory: FakeMemory(), activity: activity, clock: FakeProcessTime())
        for _ in 0..<5 { await monitor.sample() }
        let group = try #require(await monitor.sample().groups.first)
        #expect(group.stats.sustainedHighCPUSeconds == 300)
        #expect(group.stats.recentCPUPercent == 90)
        #expect(QuitAdvisor.evaluate(group, context: .init(now: t0.addingTimeInterval(300), selfBundleID: nil))?.isRunaway == true)
    }

    @Test func actionLogRejectsAliasesAndSurvivesTruncatedJSON() async throws {
        let temp = try TempDir()
        let victim = try temp.file("victim", bytes: 10)
        try temp.symlink("link", to: victim)
        try FileManager.default.linkItem(at: victim, to: temp.path("hard"))
        let entry = ActionLogEntry(timestamp: t0, kind: .quit, name: "A\n\u{202e}", bundleID: "x.a", pid: 1, footprintBytes: 0, outcome: .pending)
        for url in [temp.path("link"), temp.path("hard")] {
            do { try await ActionLog(url: url).append(entry); Issue.record("log alias accepted") } catch {}
        }
        #expect(try Data(contentsOf: victim).count == 10)
        let url = try temp.file("log")
        try Data("{\"truncated\":".utf8).write(to: url)
        let log = ActionLog(url: url)
        try await log.append(entry)
        #expect(await log.read() == [entry])
        #expect((try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        try Data(repeating: 32, count: 16_777_217).write(to: url)
        #expect(await log.read().isEmpty)
    }

    @Test func activityHistoryPrunesDuringLongRunAndRejectsBadIDs() {
        var history = ActivityHistory(saved: ["old": t0], now: t0)
        history.activate("new", at: t0.addingTimeInterval(40 * 86400))
        #expect(history.lastUsed["old"] == nil)
        history.activate(String(repeating: "x", count: 10000), at: t0.addingTimeInterval(40 * 86400))
        #expect(history.lastUsed.keys.allSatisfy { $0.utf8.count <= 255 })
    }
}

extension Phase2AdversarialTests {
    @Test func olderGroupStatsDecodeWithoutNewContinuityField() throws {
        let data = Data("{\"avgFootprintBytes\":1,\"peakFootprintBytes\":2,\"recentCPUPercent\":3,\"observedSeconds\":4,\"backgroundSeconds\":5}".utf8)
        #expect(try JSONDecoder().decode(GroupStats.self, from: data).sustainedHighCPUSeconds == 0)
    }

    @Test func samplingLoopDoesNotRetainItselfAcrossSleep() async {
        let sleeper = ManualSleeper()
        var loop: SamplingLoop? = SamplingLoop(sleeper: sleeper) {}
        weak var weakLoop = loop
        await loop?.configure(observers: 1, mode: .active, revision: 1)
        await settle()
        loop = nil
        await settle()
        #expect(weakLoop == nil)
        #expect(await sleeper.count == 0)
    }

    @Test func actionLogRejectsOversizedFieldsBeforeEncoding() async throws {
        let temp = try TempDir()
        let log = ActionLog(url: temp.path("log"))
        let huge = ActionLogEntry(timestamp: t0, kind: .quit, name: String(repeating: "a", count: 100_000), bundleID: "x.a", pid: 1, footprintBytes: 0, outcome: .pending)
        do { try await log.append(huge); Issue.record("oversized action accepted") } catch {}
        #expect(await log.read().isEmpty)
    }
}

private final class FailNthAudit: CleanLogStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    let failure: Int
    private var data = Data()
    init(failure: Int) { self.failure = failure }
    func append(_ value: Data, to url: URL) throws {
        try lock.withLock {
            calls += 1
            if calls == failure { throw CocoaError(.fileWriteOutOfSpace) }
            data.append(value)
        }
    }
    func read(_ url: URL) throws -> Data { lock.withLock { data } }
}

extension Phase2AdversarialTests {
    @Test func completionFailurePreservesPendingEvidence() async throws {
        let temp = try TempDir(), terminator = FakeTerminator()
        let log = ActionLog(url: temp.path("unused"), storage: FailNthAudit(failure: 2))
        let coordinator = QuitCoordinator(terminator: terminator, log: log, clock: QuitTestClock(), gracePeriod: 0, sleep: { _ in })
        guard case .failed = await coordinator.quit(slack()) else { Issue.record("completion failure hidden"); return }
        #expect(terminator.terminateCalls == 1)
        #expect(terminator.forceCalls == 0)
        #expect(await log.read().first?.outcome == .pending)
    }

    @Test func forceIntentFailureNeverCallsForceTerminate() async throws {
        let temp = try TempDir(), terminator = FakeTerminator()
        let log = ActionLog(url: temp.path("unused"), storage: FailNthAudit(failure: 3))
        let coordinator = QuitCoordinator(terminator: terminator, log: log, clock: QuitTestClock(), gracePeriod: 0, sleep: { _ in })
        guard case .stillRunning(let token) = await coordinator.quit(slack()) else { Issue.record("no token"); return }
        guard case .failed = await coordinator.forceQuit(token, confirmed: true) else { Issue.record("intent failure hidden"); return }
        #expect(terminator.forceCalls == 0)
    }

    @Test func savedActivityFromPreviousLaunchCannotSuggestNewInstance() {
        #expect(QuitAdvisor.evaluate(advisorGroup(lastUsed: t0.addingTimeInterval(-700000)), context: .init(now: t0, selfBundleID: nil)) == nil)
    }
}

private actor IdentityTerminator: AppTerminator {
    var observed: AppIdentity
    var accepted = 0
    var forced = 0
    init(_ identity: AppIdentity) { observed = identity }
    func replace(with identity: AppIdentity) { observed = identity }
    func requestTerminate(_ app: AppIdentity) async -> Bool {
        guard app.matches(observed) else { return false }
        accepted += 1
        return true
    }
    func forceTerminate(_ app: AppIdentity) async -> Bool {
        guard app.matches(observed) else { return false }
        forced += 1
        return true
    }
    func isRunning(_ app: AppIdentity) async -> Bool { app.matches(observed) }
}

extension Phase2AdversarialTests {
    @Test func recycledPIDCannotReceiveGracefulOrForceQuit() async throws {
        let temp = try TempDir()
        let expected = try #require(QuitCoordinator.identity(for: slack()))
        let replacement = AppIdentity(pid: 10, bundleID: expected.bundleID, launchDate: expected.launchDate,
                                      name: "same name", processKey: .init(pid: 10, startTime: 2), bundlePath: expected.bundlePath)
        let terminator = IdentityTerminator(replacement)
        let coordinator = QuitCoordinator(terminator: terminator, log: .init(url: temp.path("log")), clock: QuitTestClock(), gracePeriod: 0, sleep: { _ in })
        #expect(await coordinator.quit(slack()) == .notRunning)
        #expect(await terminator.accepted == 0)
        await terminator.replace(with: expected)
        guard case .stillRunning(let pending) = await coordinator.quit(slack()) else { Issue.record("no token"); return }
        await terminator.replace(with: replacement)
        #expect(await coordinator.forceQuit(pending, confirmed: true) == .notRunning)
        #expect(await terminator.forced == 0)
    }

    @Test func seededMalformedAuditJSONNeverCreatesAnAction() async throws {
        let temp = try TempDir(), url = temp.path("unused")
        let storage = FailNthAudit(failure: Int.max)
        var rng = Seeded()
        for _ in 0..<500 {
            let json = "{\"pid\":\(rng.next()),\"name\":\"\\u202e\",\"outcome\":\"\(rng.next())\"}\n"
            try storage.append(Data(json.utf8), to: url)
        }
        #expect(await ActionLog(url: url, storage: storage).read().isEmpty)
    }
}

private final class FakePressureEvents: MemoryPressureEvents, @unchecked Sendable {
    var pressure: MemoryPressure = .normal
    var handler: (@Sendable () -> Void)?
    var activated = 0, cancelled = 0
    func setHandler(_ handler: @escaping @Sendable () -> Void) { self.handler = handler }
    func activate() { activated += 1 }
    func cancel() { cancelled += 1 }
    func emit(_ pressure: MemoryPressure) { self.pressure = pressure; handler?() }
}

private final class PressureRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [MemoryPressure] = []
    func append(_ value: MemoryPressure) { lock.withLock { values.append(value) } }
    var recorded: [MemoryPressure] { lock.withLock { values } }
}

extension Phase2AdversarialTests {
    @Test func pressureObserverCancelsAndDoesNotRetainItself() {
        let events = FakePressureEvents(), recorder = PressureRecorder()
        var observer: MemoryPressureObserver? = MemoryPressureObserver(events: events) { recorder.append($0) }
        weak var weakObserver = observer
        #expect(events.activated == 1)
        events.emit(.warning)
        events.emit(.critical)
        #expect(recorder.recorded == [.warning, .critical])
        observer = nil
        #expect(weakObserver == nil)
        #expect(events.cancelled == 1)
        events.emit(.normal)
        #expect(recorder.recorded == [.warning, .critical])
    }
}
