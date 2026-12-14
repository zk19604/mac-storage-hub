import Foundation
import Testing
@testable import StorageHubCore

// Final red team: attacks that cross module boundaries. Single-module attacks live in the per-phase suites.

private let hostileName = "\u{202E}gpj.exe\n%@%n<script>" + String(repeating: "Ž", count: 20_000) + "\u{0}\u{7}"

private func hostileApp() -> ProcessGroup {
    ProcessGroup(id: "/applications/evil.app", kind: .app, displayName: hostileName, bundleID: "com.evil.app",
                 bundlePath: "/Applications/evil.app", appPID: 10, launchDate: t0.addingTimeInterval(-6 * 86_400),
                 footprintBytes: 4 << 30, cpuPercent: 0, processes: [], startDate: t0.addingTimeInterval(-6 * 86_400),
                 lastFrontmost: t0.addingTimeInterval(-2 * 86_400), isRegularApp: true, isFrontmost: false,
                 stats: GroupStats(observedSeconds: 600))
}

private func isTame(_ s: String, limit: Int) -> Bool {
    s.count <= limit && !s.contains("\n") && !s.contains("\u{202E}") && !s.contains("\u{0}") && !s.contains("\u{7}")
}

struct FinalRedTeamTests {
    /// Hostile app name: process monitor → quit suggestion → history → weekly report → greeting/notification text.
    @Test func hostileAppNameStaysInertEndToEnd() throws {
        let suggestion = try #require(QuitAdvisor.evaluate(hostileApp(), context: QuitContext(now: t0, selfBundleID: nil)))
        #expect(isTame(suggestion.reason, limit: 400))

        let usage = AppUsage(id: "/applications/evil.app", name: hostileName, bundleID: "com.evil.app", avgBytes: 4 << 30, peakBytes: 5 << 30)
        #expect(usage.name.count <= 200)
        var days: [DailySnapshot] = []
        for i in 0..<7 {
            var s = DailySnapshot(day: DayKey("2026-05-04")!.adding(days: i), updatedAt: t0)
            s.topApps = [usage]
            days.append(s.sanitized())
        }
        let report = ReportComposer.compose(current: days, previous: [], endingOn: DayKey("2026-05-10")!)
        for insight in report.insights {
            #expect(isTame(insight.title, limit: 300) && isTame(insight.detail, limit: 600), "\(insight.id)")
        }
        let greeting = GreetingComposer.compose(GreetingInputs(now: t0, freeBytes: 10 << 30, topAppName: hostileName), calendar: .current)
        for line in [greeting.salutation] + greeting.lines { #expect(isTame(line, limit: 300)) }
        // The notification body is built from these lines; the same bounds hold.
    }

    /// A poisoned scan cache claims a cache target resolved to ~/Documents. The plan must not delete it.
    @Test func poisonedScanCacheCannotRedirectTheCleaner() async throws {
        let t = try TempDir()
        let home = try t.dir("home")
        let cache = try t.dir("home/Library/Caches/tool")
        _ = try t.file("home/Library/Caches/tool/blob", bytes: 100)
        let precious = try t.file("home/Documents/thesis.pdf", bytes: 100)
        let fs = LocalFileSystem(trashHandler: { _ in nil })
        let cleaner = Cleaner(fs: fs, runner: FakeProcessRunner(), safety: PathSafety(home: home, fs: fs),
                              log: CleanLog(url: t.path("log/clean-log.jsonl")), disk: nil, running: NoRunningProcesses(),
                              remeasure: { _ in nil })
        let target = CleanupTarget(id: "tool_cache", name: "Tool", category: .devtools, risk: .safe, explanation: "",
                                   detection: .paths([cache]), cleanAction: .deletePaths(.contents), runningGuard: nil)
        // What a tampered scan-cache.json decodes to.
        let poisoned = TargetScan(id: "tool_cache", bytes: 100, state: .ok, resolvedPaths: [home.appendingPathComponent("Documents")])
        let plan = await cleaner.makePlan(targets: [target], scans: ["tool_cache": poisoned], artifacts: [],
                                          selection: CleanSelection(targetIDs: ["tool_cache"], artifactIDs: []), policy: .init())
        let mentioned = plan.items.flatMap { item -> [String] in
            if case .removeContents(let root, _) = item.action { return [root.path] + item.previewedChildren.map(\.path) }
            return [item.displayDescription]
        }
        #expect(!mentioned.contains { $0.contains("/Documents") }, "\(mentioned)")
        _ = await cleaner.execute(plan, dryRun: false)
        #expect(FileManager.default.fileExists(atPath: precious.path))
    }

    /// A poisoned clean log (garbage lines, absurd sizes, future dates) feeding History and the report.
    @Test func poisonedCleanLogStaysBoundedInHistory() async throws {
        let t = try TempDir()
        let url = t.path("clean-log.jsonl")
        let good = CleanLogEntry(timestamp: t0, targetID: "npm_cache", paths: ["/x"], method: .trash, bytesEstimated: Int64.max, bytesReclaimed: Int64.max - 5, success: true, error: nil)
        var data = Data()
        data.append(try JSONEncoder().encode(good)); data.append(Data("\n".utf8))
        data.append(Data("{not json\n\u{0}\u{0}\n".utf8))
        data.append(try JSONEncoder().encode(good)); data.append(Data("\n".utf8))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let entries = await CleanLog(url: url).read()
        #expect(entries.count <= 2)
        let today = DayKey(date: t0, calendar: Calendar(identifier: .gregorian))
        var merged = DailySnapshot(day: today, updatedAt: t0)
        SnapshotRecorder.merge(SnapshotInputs(freeBytes: 1, totalBytes: 2, cleanEntries: entries + entries + entries), pending: 0,
                               into: &merged, today: today, calendar: Calendar(identifier: .gregorian))
        #expect(merged.bytesReclaimed >= 0 && merged.bytesReclaimed <= Bounded.maxBytes)
        let report = ReportComposer.compose(current: [merged], previous: [], endingOn: today)
        #expect(report.summary.bytesReclaimed <= Bounded.maxBytes)
    }

    /// A fresh account: no tools installed, empty home, no permissions. Every target answers; nothing crashes.
    @Test func freshUserWithNoToolsScansCleanly() async throws {
        let t = try TempDir()
        let home = try t.dir("home")
        let runner = FakeProcessRunner()   // every command: not installed
        let scanner = StorageScanner(fs: LocalFileSystem(), runner: runner, home: home)
        let targets = TargetRegistry.staticTargets(.init(home: home))
        let results = await scanner.scan(targets)
        #expect(results.count == targets.count)
        #expect(results.allSatisfy { $0.bytes >= 0 })
        #expect(!results.contains { if case .failed = $0.state { true } else { false } })
        // Sensors off / helper missing, network off: both answer "nothing" without throwing.
        #expect(await NullSensorProvider().read() == nil)
    }

    /// A thousand project folders: the artifact scan finishes, finds each one, and stays bounded in time.
    @Test func thousandProjectFoldersScan() async throws {
        let t = try TempDir()
        let home = try t.dir("home")
        let root = try t.dir("home/Code")
        for i in 0..<1000 {
            _ = try t.file("home/Code/p\(i)/package.json", bytes: 2)
            _ = try t.file("home/Code/p\(i)/node_modules/x/index.js", bytes: 10)
        }
        let start = Date()
        let found = await ProjectArtifactScanner(fs: LocalFileSystem(), home: home)
            .scan(ArtifactScanConfig(roots: [root], staleDays: 30, minimumBytes: 0))
        #expect(found.filter { $0.kind == .nodeModules }.count == 1000)
        #expect(Date().timeIntervalSince(start) < 30)
    }

    /// Cancelling a clean part-way (the closest a test can get to kill -9): everything that moved is logged,
    /// and nothing is logged that didn't happen.
    @Test func cancelledCleanLeavesLogConsistentWithDisk() async throws {
        let t = try TempDir()
        let home = try t.dir("home")
        let trash = try t.dir("trash")
        let fs = LocalFileSystem(trashHandler: { url in
            Thread.sleep(forTimeInterval: 0.01)
            let dest = trash.appendingPathComponent(UUID().uuidString)
            try FileManager.default.moveItem(at: url, to: dest)
            return dest
        })
        var targets: [CleanupTarget] = []
        for i in 0..<40 {
            let dir = try t.dir("home/Library/Caches/t\(i)")
            _ = try t.file("home/Library/Caches/t\(i)/blob", bytes: 10)
            targets.append(CleanupTarget(id: "t\(i)", name: "t\(i)", category: .devtools, risk: .safe, explanation: "",
                                         detection: .paths([dir]), cleanAction: .deletePaths(.contents), runningGuard: nil))
        }
        let log = CleanLog(url: t.path("log/clean-log.jsonl"))
        let cleaner = Cleaner(fs: fs, runner: FakeProcessRunner(), safety: PathSafety(home: home, fs: fs), log: log,
                              disk: nil, running: NoRunningProcesses(), remeasure: { _ in nil })
        let scanner = StorageScanner(fs: LocalFileSystem(), runner: FakeProcessRunner(), home: home)
        let scans = Dictionary(uniqueKeysWithValues: await scanner.scan(targets).map { ($0.id, $0) })
        let plan = await cleaner.makePlan(targets: targets, scans: scans, artifacts: [],
                                          selection: CleanSelection(targetIDs: Set(targets.map(\.id)), artifactIDs: []), policy: .init())
        let task = Task { await cleaner.execute(plan, dryRun: false) }
        try await Task.sleep(for: .milliseconds(60))
        task.cancel()
        _ = await task.value
        let trashed = (try FileManager.default.contentsOfDirectory(atPath: trash.path)).count
        let logged = await log.read().filter(\.success).reduce(0) { $0 + $1.paths.count }
        #expect(logged == trashed, "logged \(logged) trashed \(trashed)")
    }
}
