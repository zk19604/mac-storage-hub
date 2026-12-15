import Foundation
import Testing
@testable import StorageHubCore

/// Failures found in a real clean: what the app selects and estimates must be what it can actually do and report.
struct CleanAccountingTests {
    private final class Disk: DiskSpaceService, @unchecked Sendable {
        let runner: FakeProcessRunner
        let spec: CommandSpec
        let before: Int64, after: Int64
        init(runner: FakeProcessRunner, spec: CommandSpec, before: Int64, after: Int64) {
            self.runner = runner; self.spec = spec; self.before = before; self.after = after
        }
        // Free space jumps once the tool has run, as with simctl's background delete.
        func current() throws -> DiskSpace {
            DiskSpace(totalBytes: 1 << 40, availableBytes: runner.calls.contains(spec) ? after : before)
        }
    }

    private func cleaner(_ t: TempDir, home: URL, trash: URL, runner: FakeProcessRunner, disk: DiskSpaceService? = nil,
                         remeasure: @escaping Cleaner.Remeasure = { _ in nil }) -> Cleaner {
        let fs = LocalFileSystem(trashHandler: { url in
            let dest = trash.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: dest)
            return dest
        })
        return Cleaner(fs: fs, runner: runner, safety: PathSafety(home: home, fs: fs),
                       log: CleanLog(url: t.path("log/clean-log.jsonl")), disk: disk,
                       running: NoRunningProcesses(), remeasure: remeasure)
    }

    private func run(_ cleaner: Cleaner, _ targets: [CleanupTarget], home: URL, runner: FakeProcessRunner) async -> (CleanPlan, CleanReport) {
        let scans = Dictionary(uniqueKeysWithValues: await StorageScanner(fs: LocalFileSystem(), runner: runner, home: home)
            .scan(targets).map { ($0.id, $0) })
        let plan = await cleaner.makePlan(targets: targets, scans: scans, artifacts: [],
                                          selection: CleanSelection(targetIDs: Set(targets.map(\.id)), artifactIDs: []),
                                          policy: .init())
        return (plan, await cleaner.execute(plan, dryRun: false))
    }

    // MARK: Downloads installers

    @Test func pathSafetyAllowsOnlyTopLevelInstallersInDownloads() throws {
        let t = try TempDir()
        let home = try t.dir("home")
        try t.file("home/Downloads/a.dmg"); try t.file("home/Downloads/b.pkg"); try t.file("home/Downloads/c.xip")
        try t.dir("home/Downloads/RSCode.app/Contents")
        try t.file("home/Downloads/thesis.pdf"); try t.file("home/Downloads/sub/d.dmg")
        try t.file("home/Documents/e.dmg")
        let safety = PathSafety(home: home, fs: LocalFileSystem())
        for ok in ["a.dmg", "b.pkg", "c.xip", "RSCode.app"] {
            #expect((try? safety.validate(home.appendingPathComponent("Downloads/\(ok)"))) != nil, "\(ok)")
        }
        for no in ["Downloads", "Downloads/thesis.pdf", "Downloads/sub/d.dmg", "Downloads/RSCode.app/Contents", "Documents/e.dmg"] {
            #expect((try? safety.validate(home.appendingPathComponent(no))) == nil, "\(no)")
        }
    }

    @Test func downloadsInstallersMoveToTheTrash() async throws {
        let t = try TempDir()
        let home = try t.dir("home"), trash = try t.dir("fake-trash")
        try t.file("home/Downloads/Openscreen.dmg", bytes: 50_000)
        try t.file("home/Downloads/thesis.pdf", bytes: 50_000)
        let runner = FakeProcessRunner()
        let target = try #require(TargetRegistry.downloadsTargets(context: .init(home: home, env: [:]), fs: LocalFileSystem()).first)
        let (plan, report) = await run(cleaner(t, home: home, trash: trash, runner: runner), [target], home: home, runner: runner)
        #expect(plan.items.allSatisfy { $0.refusal == nil })
        #expect(report.failureCount == 0 && report.reclaimedBytes > 0)
        #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent("Downloads/Openscreen.dmg").path))
        #expect(FileManager.default.fileExists(atPath: home.appendingPathComponent("Downloads/thesis.pdf").path))
    }

    // MARK: Symlinks inside a cache folder

    @Test func symlinksInsideACacheFolderAreLeftOutNotFailed() async throws {
        let t = try TempDir()
        let home = try t.dir("home"), trash = try t.dir("fake-trash")
        let cache = try t.dir("home/Library/Caches/Homebrew")
        try t.file("home/Library/Caches/Homebrew/downloads/abc--redis.tar.gz", bytes: 40_000)
        try t.symlink("home/Library/Caches/Homebrew/redis--8.12", to: t.path("home/Library/Caches/Homebrew/downloads/abc--redis.tar.gz"))
        let runner = FakeProcessRunner()
        runner.refuseCleanup = "Tool cleanup is disabled"
        let target = CleanupTarget(id: "homebrew_cleanup", name: "Homebrew", category: .devtools, risk: .safe, explanation: "",
                                   detection: .paths([cache]),
                                   cleanAction: .command(CommandSpec("brew", ["cleanup"]), fallbackDeletesPaths: true))
        let (plan, report) = await run(cleaner(t, home: home, trash: trash, runner: runner), [target], home: home, runner: runner)
        #expect(!plan.items.isEmpty && plan.items.allSatisfy { $0.refusal == nil })
        #expect(report.failureCount == 0)
        #expect(!FileManager.default.fileExists(atPath: cache.appendingPathComponent("downloads").path))
    }

    // MARK: Tools that finish in the background

    @Test func deletingRuntimesAreNotCountedAsStillThere() throws {
        let json = #"{"A": {"version": "26.5", "runtimeIdentifier": "iOS-26-5", "sizeBytes": 8000, "lastUsedAt": "2026-01-01T00:00:00Z", "deletable": true, "state": "Deleting"}}"#
        let now = ISO8601DateFormatter().date(from: "2026-12-15T12:00:00Z")!
        let parsed = try #require(OutputParser.simctlRuntimes(unusedForDays: 30).parse(json, now: now))
        #expect(parsed.bytes == 0)
    }

    @Test func commandReportsMeasuredFreeSpaceWhenRemeasureLags() async throws {
        let t = try TempDir()
        let home = try t.dir("home"), trash = try t.dir("fake-trash")
        let spec = ToolCleanupPolicy.deleteUnusedRuntimes
        let runner = FakeProcessRunner()
        runner.refuseCleanup = "Tool cleanup is disabled"
        runner.boundCleanup = [spec]
        runner.set("xcrun simctl runtime list -j", CommandResult(status: .exited(0), stdout:
            #"{"A": {"version": "26.5", "runtimeIdentifier": "iOS-26-5", "sizeBytes": 8000000, "lastUsedAt": "2025-01-01T00:00:00Z", "deletable": true, "state": "Ready"}}"#))
        runner.set(spec.display, CommandResult(status: .exited(0)))
        let target = try #require(TargetRegistry.staticTargets(.init(home: home, env: [:]))
            .first { $0.id == "simulator_runtimes_unused" })
        // simctl deletes in the background: a re-measure right after still sees the runtime, free space has moved.
        let disk = Disk(runner: runner, spec: spec, before: 1_000_000, after: 9_000_000)
        let c = cleaner(t, home: home, trash: trash, runner: runner, disk: disk, remeasure: { _ in 8_000_000 })
        let (plan, report) = await run(c, [target], home: home, runner: runner)
        #expect(plan.estimatedBytes == 8_000_000)
        #expect(report.results.first?.outcome.isSuccess == true)
        #expect(report.reclaimedBytes == 8_000_000)
    }
}
