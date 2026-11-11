import Foundation
import Testing
@testable import StorageHubCore

struct TimebaseTests {
    @Test func appleSiliconTicksConvertToNanoseconds() {
        let tb = MachTimebase(numer: 125, denom: 3)
        #expect(tb.nanoseconds(24_000_000) == 1_000_000_000, "24 MHz ticks: one second")
        #expect(tb.nanoseconds(3) == 125)
    }

    @Test func intelTimebaseIsIdentity() {
        #expect(MachTimebase(numer: 1, denom: 1).nanoseconds(123_456) == 123_456)
    }

    @Test func largeTickCountsDoNotOverflow() {
        // A process with ~10 years of CPU time on a 24 MHz timebase.
        let ticks: UInt64 = 24_000_000 * 86_400 * 3650
        #expect(MachTimebase(numer: 125, denom: 3).nanoseconds(ticks) == 1_000_000_000 * 86_400 * 3650)
    }
}

struct ProcessMonitorTests {
    private func monitor(_ samples: [ProcessSample], activity: AppActivityProvider = FakeActivity(),
                         memory: SystemMemoryReader = FakeMemory()) -> ProcessMonitor {
        ProcessMonitor(sampler: FakeSampler(samples), memory: memory, activity: activity)
    }

    @Test func cpuPercentIsCPUDeltaOverWallDelta() async {
        let m = monitor([
            sample(at: 0, [proc(1, path: "/bin/a", cpuNanos: 1_000_000_000)]),
            sample(at: 3, [proc(1, path: "/bin/a", cpuNanos: 2_500_000_000)]),
        ])
        let first = await m.sample()
        #expect(first.groups[0].cpuPercent == 0, "no previous sample yet")
        let second = await m.sample()
        #expect(abs(second.groups[0].cpuPercent - 50) < 0.0001)
    }

    @Test func multithreadedProcessCanExceedOneHundredPercent() async {
        let m = monitor([
            sample(at: 0, [proc(1, path: "/bin/a", cpuNanos: 0)]),
            sample(at: 2, [proc(1, path: "/bin/a", cpuNanos: 6_000_000_000)]),
        ])
        await m.sample()
        #expect(await m.sample().groups[0].cpuPercent == 300)
    }

    @Test func recycledPIDIsTreatedAsANewProcess() async {
        // Same pid, different start time: a different process that happens to have a huge CPU total.
        let m = monitor([
            sample(at: 0, [proc(42, start: 100, path: "/bin/old", cpuNanos: 1_000_000_000)]),
            sample(at: 3, [proc(42, start: 200, path: "/bin/new", cpuNanos: 900_000_000_000)]),
            sample(at: 6, [proc(42, start: 200, path: "/bin/new", cpuNanos: 901_500_000_000)]),
        ])
        await m.sample()
        let reused = await m.sample()
        #expect(reused.groups.first { $0.id == "exe:new" }?.cpuPercent == 0)
        let steady = await m.sample()
        #expect(abs((steady.groups.first { $0.id == "exe:new" }?.cpuPercent ?? -1) - 50) < 0.0001)
    }

    @Test func cpuGoingBackwardsReadsZeroNotNegative() async {
        let m = monitor([
            sample(at: 0, [proc(1, path: "/bin/a", cpuNanos: 5_000)]),
            sample(at: 3, [proc(1, path: "/bin/a", cpuNanos: 1_000)]),
        ])
        await m.sample()
        #expect(await m.sample().groups[0].cpuPercent == 0)
    }

    @Test func rollingWindowTracksAverageAndPeakFootprint() async throws {
        let m = monitor([
            sample(at: 0, [proc(1, path: "/bin/a", footprint: 100)]),
            sample(at: 60, [proc(1, path: "/bin/a", footprint: 300)]),
            sample(at: 120, [proc(1, path: "/bin/a", footprint: 200)]),
        ])
        await m.sample(); await m.sample()
        let snap = await m.sample()
        let stats = try #require(snap.groups.first?.stats)
        #expect(stats.avgFootprintBytes == 200)
        #expect(stats.peakFootprintBytes == 300)
        #expect(stats.observedSeconds == 120)
    }

    @Test func systemStatsAverageAndPeakUsedMemory() async {
        let m = monitor([
            sample(at: 0, [proc(1, path: "/bin/a")]),
            sample(at: 60, [proc(1, path: "/bin/a")]),
            sample(at: 120, [proc(1, path: "/bin/a")]),
        ], memory: ScriptedMemory(appBytes: [1_000, 4_000, 7_000]))
        await m.sample(); await m.sample(); await m.sample()
        let stats = await m.stats()
        #expect(stats.avgUsedBytes == 4_000)
        #expect(stats.peakUsedBytes == 7_000)
        #expect(stats.totalBytes == 100_000)
        #expect(stats.timeline.map(\.usedBytes) == [1_000, 4_000, 7_000])
    }

    @Test func topGroupsIncludeAppsThatHaveQuit() async {
        let m = monitor([
            sample(at: 0, [proc(1, path: "/bin/big", footprint: 900), proc(2, path: "/bin/small", footprint: 100)]),
            sample(at: 60, [proc(2, path: "/bin/small", footprint: 100)]),
        ])
        await m.sample(); await m.sample()
        #expect(await m.stats().topGroups.map(\.id) == ["exe:big", "exe:small"])
    }

    @Test func oldDataFallsOutOfTheWindow() async {
        let m = monitor([
            sample(at: 0, [proc(1, path: "/bin/gone", footprint: 900)]),
            sample(at: 3700, [proc(2, path: "/bin/now", footprint: 100)]),
        ])
        await m.sample(); await m.sample()
        let stats = await m.stats()
        #expect(stats.topGroups.map(\.id) == ["exe:now"])
        #expect(stats.timeline.count == 1)
    }

    @Test func recentCPUAndBackgroundTimeFeedRunawayDetection() async throws {
        let app = "/Applications/Busy.app/Contents/MacOS/Busy"
        let activity = FakeActivity([AppActivity(pid: 1, bundleID: "x.busy", name: "Busy",
                                                 bundlePath: "/Applications/Busy.app", launchDate: t0)])
        // 90% of a core, sampled each minute for six minutes.
        let samples = (0...6).map { i in
            sample(at: Double(i) * 60, [proc(1, path: app, cpuNanos: UInt64(Double(i) * 60 * 0.9 * 1e9))])
        }
        let m = monitor(samples, activity: activity)
        var last: ProcessSnapshot?
        for _ in samples { last = await m.sample() }
        let stats = try #require(last?.groups.first?.stats)
        #expect(stats.recentCPUPercent > 80)
        #expect(stats.backgroundSeconds == 360)
    }

    @Test func becomingFrontmostResetsBackgroundTime() async throws {
        let path = "/Applications/A.app/Contents/MacOS/A"
        let activity = FakeActivity([AppActivity(pid: 1, bundleID: "x.a", name: "A", bundlePath: "/Applications/A.app", launchDate: t0)])
        let m = monitor([sample(at: 0, [proc(1, path: path)]), sample(at: 600, [proc(1, path: path)]),
                         sample(at: 660, [proc(1, path: path)])], activity: activity)
        await m.sample()
        activity.set([AppActivity(pid: 1, bundleID: "x.a", name: "A", bundlePath: "/Applications/A.app", launchDate: t0, isFrontmost: true)])
        #expect(await m.sample().groups[0].stats.backgroundSeconds == 0)
        activity.set([AppActivity(pid: 1, bundleID: "x.a", name: "A", bundlePath: "/Applications/A.app", launchDate: t0)])
        #expect(await m.sample().groups[0].stats.backgroundSeconds == 0, "background clock restarts")
    }

    @Test func longGapStartsAFreshObservation() async throws {
        let m = monitor([sample(at: 0, [proc(1, path: "/bin/a")]), sample(at: 3000, [proc(1, path: "/bin/a")])])
        await m.sample()
        #expect(await m.sample().groups[0].stats.observedSeconds == 0)
    }

    @Test func snapshotCountsInaccessibleProcesses() async {
        let s = ProcessSample(date: t0, monotonicNanos: 0, processes: [proc(1, path: "/bin/a")], inaccessibleCount: 7)
        let snap = await monitor([s]).sample()
        #expect(snap.inaccessibleCount == 7)
        #expect(snap.processCount == 1)
    }

    @Test func snapshotAndStatsRoundTripThroughCodable() async throws {
        let m = monitor([sample(at: 0, [proc(1, path: "/Applications/A.app/Contents/MacOS/A", footprint: 5)])])
        let snap = await m.sample()
        let stats = await m.stats()
        let encoder = JSONEncoder()
        #expect(try JSONDecoder().decode(ProcessSnapshot.self, from: encoder.encode(snap)) == snap)
        #expect(try JSONDecoder().decode(MemoryStats.self, from: encoder.encode(stats)) == stats)
    }
}

struct RollingWindowTests {
    @Test func bucketsAverageEquallyRegardlessOfSampleCount() {
        var w = RollingWindow(duration: 600, bucketWidth: 60)
        // Twenty samples of 10 in the first minute (window open), one sample of 40 in the next.
        for i in 0..<20 { w.add(10, at: t0.addingTimeInterval(Double(i) * 3)) }
        w.add(40, at: t0.addingTimeInterval(60))
        #expect(w.buckets.count == 2)
        #expect(w.average == 25)
        #expect(w.peak == 40)
    }

    @Test func trimDropsBucketsOlderThanTheWindow() {
        var w = RollingWindow(duration: 120, bucketWidth: 60)
        w.add(1, at: t0)
        w.add(2, at: t0.addingTimeInterval(60))
        w.add(3, at: t0.addingTimeInterval(180))
        #expect(w.buckets.map(\.peak) == [2, 3])
    }

    @Test func averageSinceOnlyCountsRecentBuckets() {
        var w = RollingWindow(duration: 3600, bucketWidth: 60)
        w.add(100, at: t0)
        w.add(0, at: t0.addingTimeInterval(600))
        #expect(w.average(since: t0.addingTimeInterval(300)) == 0)
    }

    @Test func outOfOrderSamplesAreDropped() {
        var w = RollingWindow(duration: 3600, bucketWidth: 60)
        w.add(1, at: t0.addingTimeInterval(120))
        w.add(99, at: t0)
        #expect(w.buckets.count == 1)
        #expect(w.peak == 1)
    }
}

struct SystemMemoryTests {
    @Test func breakdownMatchesActivityMonitorFormula() {
        let counts = VMPageCounts(internalPages: 100, purgeablePages: 10, externalPages: 30, wiredPages: 20, compressorPages: 15)
        let m = SystemMemorySnapshot.from(counts: counts, pageSize: 16_384, totalBytes: 300 * 16_384)
        #expect(m.appBytes == 90 * 16_384)
        #expect(m.wiredBytes == 20 * 16_384)
        #expect(m.compressedBytes == 15 * 16_384)
        #expect(m.cachedFilesBytes == 40 * 16_384)
        #expect(m.usedBytes == 125 * 16_384)
        #expect(m.appBytes + m.wiredBytes + m.compressedBytes + m.cachedFilesBytes + m.freeBytes == m.totalBytes)
    }

    @Test func racyCountsNeverExceedTotal() {
        let counts = VMPageCounts(internalPages: 500, purgeablePages: 0, externalPages: 500, wiredPages: 50, compressorPages: 50)
        let m = SystemMemorySnapshot.from(counts: counts, pageSize: 1, totalBytes: 400)
        #expect(m.usedBytes <= 400)
        #expect(m.appBytes + m.wiredBytes + m.compressedBytes + m.cachedFilesBytes + m.freeBytes == 400)
    }

    @Test func kernelPressureLevels() {
        #expect(MemoryPressure(kernelLevel: 1) == .normal)
        #expect(MemoryPressure(kernelLevel: 2) == .warning)
        #expect(MemoryPressure(kernelLevel: 4) == .critical)
        #expect(MemoryPressure(kernelLevel: 0) == .normal)
    }
}

/// Smoke tests against the real kernel. They only read this test process's own numbers and
/// aggregate memory counters, never user data.
struct LiveSamplerTests {
    @Test func libprocSamplerSeesThisProcess() throws {
        let s = LibprocSampler().sample()
        let me = try #require(s.processes.first { $0.pid == getpid() })
        #expect(me.footprintBytes > 0)
        #expect(me.path != nil)
        #expect(s.processes.count > 10)
    }

    @Test func libprocCPUTimeIsInNanoseconds() throws {
        let sampler = LibprocSampler()
        let before = try #require(sampler.sample().processes.first { $0.pid == getpid() }).cpuTimeNanos
        let clockStart = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        var x = 0.0
        for i in 0..<5_000_000 { x += sin(Double(i)) }
        #expect(x != 0.5)
        let burned = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - clockStart
        let after = try #require(sampler.sample().processes.first { $0.pid == getpid() }).cpuTimeNanos
        // Other test threads also burn CPU, so only a lower bound holds. Raw ticks would be ~40x too small.
        #expect(after - before >= burned / 2)
    }

    @Test func hostMemoryAddsUp() throws {
        let m = try #require(HostSystemMemory().read())
        #expect(m.totalBytes > 0)
        #expect(m.appBytes + m.wiredBytes + m.compressedBytes + m.cachedFilesBytes + m.freeBytes == m.totalBytes)
    }
}
