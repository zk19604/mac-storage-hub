import Foundation
import CryptoKit
import Testing
@testable import StorageHubCore

private struct FakeDisk: DiskSpaceService {
    let values: LockedValues
    func current() throws -> DiskSpace { DiskSpace(totalBytes: 1000, availableBytes: values.next()) }
}

private final class LockedValues: @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [Int64]
    init(_ values: [Int64]) { queue = values }
    func next() -> Int64 { lock.withLock { queue.count > 1 ? queue.removeFirst() : queue[0] } }
}

private struct Rig {
    let t: TempDir
    let home: URL
    let trash: URL
    let runner = FakeProcessRunner()
    let cleaner: Cleaner
    let log: CleanLog
    let logURL: URL

    init(disk: DiskSpaceService? = nil, running: RunningProcessProvider = NoRunningProcesses(),
         remeasure: @escaping Cleaner.Remeasure = { _ in nil }) throws {
        t = try TempDir()
        home = try t.dir("home")
        trash = try t.dir("fake-trash")
        let trashDir = trash
        let fs = LocalFileSystem(trashHandler: { url in
            // Stand-in for ~/.Trash so tests never touch the real one.
            let dest = trashDir.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: dest)
            return dest
        })
        logURL = t.path("logs/clean-log.jsonl")
        log = CleanLog(url: logURL)
        cleaner = Cleaner(fs: fs, runner: runner, safety: PathSafety(home: home, fs: fs), log: log, disk: disk,
                          running: running, remeasure: remeasure)
    }

    var trashedItems: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: trash.path)) ?? []).sorted() }

    func target(_ id: String, risk: RiskTier = .review, paths: [URL], action: CleanAction,
                guardName: String? = nil) -> CleanupTarget {
        CleanupTarget(id: id, name: id, category: .devtools, risk: risk, explanation: "",
                      detection: .paths(paths), cleanAction: action, runningGuard: guardName)
    }

    func scans(_ targets: [CleanupTarget]) async -> [String: TargetScan] {
        let scanner = StorageScanner(fs: LocalFileSystem(), runner: runner, home: home)
        return Dictionary(uniqueKeysWithValues: await scanner.scan(targets).map { ($0.id, $0) })
    }

    func plan(_ targets: [CleanupTarget], policy: DeletionPolicy = .init(),
              artifacts: [ProjectArtifact] = [], artifactIDs: Set<String> = []) async -> CleanPlan {
        await cleaner.makePlan(targets: targets, scans: await scans(targets), artifacts: artifacts,
                               selection: CleanSelection(targetIDs: Set(targets.map(\.id)), artifactIDs: artifactIDs),
                               policy: policy)
    }
}

struct CleanerTests {
    @Test func dryRunChangesNothingAndLogsNothing() async throws {
        let rig = try Rig()
        let cache = try rig.t.dir("home/Library/Caches/app")
        try rig.t.file("home/Library/Caches/app/blob", bytes: 20_000)
        let target = rig.target("cache", risk: .safe, paths: [cache], action: .deletePaths(.itself))
        let plan = await rig.plan([target])
        #expect(plan.items.count == 1)

        let report = await rig.cleaner.execute(plan, dryRun: true)

        #expect(FileManager.default.fileExists(atPath: cache.appendingPathComponent("blob").path))
        #expect(rig.trashedItems.isEmpty)
        #expect(report.results.allSatisfy { $0.outcome == .dryRun })
        #expect(report.reclaimedBytes == 0)
        #expect(!FileManager.default.fileExists(atPath: rig.logURL.path))
        #expect(rig.runner.calls.isEmpty)
    }

    @Test func realRunTrashesByDefaultAndWritesLog() async throws {
        let rig = try Rig()
        let cache = try rig.t.dir("home/Library/Caches/app")
        try rig.t.file("home/Library/Caches/app/blob", bytes: 20_000)
        let target = rig.target("cache", risk: .safe, paths: [cache], action: .deletePaths(.itself))
        let plan = await rig.plan([target])
        #expect(plan.items[0].method == .trash)

        let report = await rig.cleaner.execute(plan, dryRun: false)

        #expect(!FileManager.default.fileExists(atPath: cache.path))
        #expect(rig.trashedItems.count == 1)
        #expect(report.results[0].outcome == .succeeded)
        #expect(report.bytesAwaitingTrashEmpty >= 20_000)

        let entries = await rig.log.read()
        #expect(entries.count == 1)
        #expect(entries[0].targetID == "cache")
        #expect(entries[0].method == .trash)
        #expect(entries[0].success)
        #expect(entries[0].bytesReclaimed >= 20_000)
        #expect(entries[0].paths == [cache.path])
    }

    @Test func permanentDeleteIsAnExplicitPolicyChoice() async throws {
        let rig = try Rig()
        let cache = try rig.t.dir("home/Library/Caches/app")
        try rig.t.file("home/Library/Caches/app/blob", bytes: 5_000)
        let target = rig.target("cache", risk: .safe, paths: [cache], action: .deletePaths(.itself))
        let plan = await rig.plan([target], policy: DeletionPolicy(safeTier: .permanent))
        #expect(plan.usesPermanentDelete)
        _ = await rig.cleaner.execute(plan, dryRun: false)
        #expect(!FileManager.default.fileExists(atPath: cache.path))
        #expect(rig.trashedItems.isEmpty)
    }

    @Test func contentsScopeKeepsTheFolderItself() async throws {
        let rig = try Rig()
        let derived = try rig.t.dir("home/Library/Developer/Xcode/DerivedData")
        try rig.t.file("home/Library/Developer/Xcode/DerivedData/ProjA/x", bytes: 5_000)
        try rig.t.file("home/Library/Developer/Xcode/DerivedData/ProjB/x", bytes: 5_000)
        let target = rig.target("dd", risk: .safe, paths: [derived], action: .deletePaths(.contents))
        let plan = await rig.plan([target], policy: DeletionPolicy(safeTier: .permanent))
        #expect(plan.items.count == 2)   // one row per child, with exact paths
        _ = await rig.cleaner.execute(plan, dryRun: false)
        #expect(FileManager.default.fileExists(atPath: derived.path))
        #expect((try FileManager.default.contentsOfDirectory(atPath: derived.path)).isEmpty)
    }

    @Test func largeFoldersCollapseToOneContentsRow() async throws {
        let rig = try Rig()
        let big = try rig.t.dir("home/.cache/many")
        for i in 0..<(Cleaner.expandLimit + 1) { try rig.t.file("home/.cache/many/f\(i)", bytes: 1) }
        let target = rig.target("many", risk: .safe, paths: [big], action: .deletePaths(.contents))
        let plan = await rig.plan([target], policy: DeletionPolicy(safeTier: .permanent))
        #expect(plan.items.count == 1)
        guard case .removeContents(_, let count) = plan.items[0].action else { Issue.record("expected contents row"); return }
        #expect(count == Cleaner.expandLimit + 1)
        _ = await rig.cleaner.execute(plan, dryRun: false)
        #expect((try FileManager.default.contentsOfDirectory(atPath: big.path)).isEmpty)
    }

    @Test func manualTargetsNeverEnterAPlan() async throws {
        let rig = try Rig()
        let backups = try rig.t.dir("home/Library/Backup")
        try rig.t.file("home/Library/Backup/a", bytes: 100)
        let target = rig.target("manual", risk: .manual, paths: [backups], action: .deletePaths(.itself))
        let plan = await rig.plan([target])
        #expect(plan.items.isEmpty)
        #expect(FileManager.default.fileExists(atPath: backups.path))
    }

    @Test func pathSafetyBlocksProtectedFoldersEvenIfARegistryEntryIsWrong() async throws {
        let rig = try Rig()
        let docs = try rig.t.dir("home/Documents")
        try rig.t.file("home/Documents/thesis.txt", bytes: 100)
        let target = rig.target("oops", risk: .safe, paths: [docs], action: .deletePaths(.itself))
        let plan = await rig.plan([target], policy: DeletionPolicy(safeTier: .permanent))
        #expect(plan.items[0].refusal != nil)
        #expect(plan.runnableItems.isEmpty)
        let report = await rig.cleaner.execute(plan, dryRun: false)
        if case .refused = report.results[0].outcome {} else { Issue.record("expected refused") }
        #expect(FileManager.default.fileExists(atPath: docs.appendingPathComponent("thesis.txt").path))
    }

    @Test func pathSwappedForSymlinkAfterPreviewIsSkipped() async throws {
        let rig = try Rig()
        let cache = try rig.t.dir("home/Library/Caches/app")
        try rig.t.file("home/Library/Caches/app/blob", bytes: 100)
        let precious = try rig.t.dir("home/Documents/precious")
        try rig.t.file("home/Documents/precious/keep.txt", bytes: 100)
        let target = rig.target("cache", risk: .safe, paths: [cache], action: .deletePaths(.itself))
        let plan = await rig.plan([target], policy: DeletionPolicy(safeTier: .permanent))

        try FileManager.default.removeItem(at: cache)
        try rig.t.symlink("home/Library/Caches/app", to: precious)

        let report = await rig.cleaner.execute(plan, dryRun: false)
        #expect(!report.results[0].outcome.isSuccess)
        #expect(FileManager.default.fileExists(atPath: precious.appendingPathComponent("keep.txt").path))
    }

    @Test func overlappingPathsAcrossTargetsAreCountedOnce() async throws {
        let rig = try Rig()
        let outer = try rig.t.dir("home/.cache/tool")
        let inner = try rig.t.dir("home/.cache/tool/sub")
        try rig.t.file("home/.cache/tool/sub/x", bytes: 5_000)
        let a = rig.target("outer", risk: .safe, paths: [outer], action: .deletePaths(.itself))
        let b = rig.target("inner", risk: .safe, paths: [inner], action: .deletePaths(.itself))
        let plan = await rig.plan([a, b])
        #expect(plan.items.map(\.targetID) == ["outer"])
        #expect(plan.duplicatesRemoved == 1)
    }

    @Test func stalledArtifactsGoToTrashAndAreLogged() async throws {
        let rig = try Rig()
        let nm = try rig.t.dir("home/Developer/app/node_modules")
        try rig.t.file("home/Developer/app/node_modules/pkg/index.js", bytes: 9_000)
        let artifact = ProjectArtifact(url: nm, kind: .nodeModules, bytes: 12_288, projectName: "app",
                                       projectRoot: nm.deletingLastPathComponent(), projectLastModified: .distantPast, isStale: true)
        let plan = await rig.plan([], artifacts: [artifact], artifactIDs: [artifact.id])
        #expect(plan.items.count == 1)
        #expect(plan.items[0].method == .trash)
        #expect(plan.items[0].targetID == "stale_node_modules")

        _ = await rig.cleaner.execute(plan, dryRun: false)
        #expect(!FileManager.default.fileExists(atPath: nm.path))
        #expect(rig.trashedItems.count == 1)
        #expect(await rig.log.read().first?.targetID == "stale_node_modules")
    }

    /// The app drops cleaned artifacts from every list by matching `removedPaths` against `ProjectArtifact.id`.
    /// Artifacts loaded from the scan cache carry a trailing slash; the match must still hold.
    @Test func cleanedArtifactReportsItsOwnIDAsRemoved() async throws {
        let rig = try Rig()
        let nm = try rig.t.dir("home/Developer/app/node_modules")
        try rig.t.file("home/Developer/app/node_modules/pkg/index.js", bytes: 9_000)
        let cached = try #require(URL(string: "file://" + nm.path + "/"))
        let artifact = ProjectArtifact(url: cached, kind: .nodeModules, bytes: 12_288, projectName: "app",
                                       projectRoot: nm.deletingLastPathComponent(), projectLastModified: .distantPast, isStale: true)
        let plan = await rig.plan([], artifacts: [artifact], artifactIDs: [artifact.id])
        let report = await rig.cleaner.execute(plan, dryRun: false)
        #expect(report.results.flatMap(\.removedPaths).contains(artifact.id), "\(report.results.flatMap(\.removedPaths)) vs \(artifact.id)")
    }

    @Test func failedCommandIsReportedAndLogged() async throws {
        let rig = try Rig()
        let dir = try rig.t.dir("home/.tool/cache")
        try rig.t.file("home/.tool/cache/x", bytes: 100)
        rig.runner.set("tool clean", CommandResult(status: .exited(2), stderr: "boom\nmore"))
        let target = rig.target("tool", risk: .safe, paths: [dir],
                                action: .command(CommandSpec("tool", ["clean"]), fallbackDeletesPaths: true))
        let report = await rig.cleaner.execute(await rig.plan([target]), dryRun: false)
        guard case .failed(let message) = report.results[0].outcome else { Issue.record("expected failure"); return }
        #expect(message.contains("boom"))
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("x").path))
        let entry = try #require(await rig.log.read().first)
        #expect(!entry.success)
        #expect(entry.error?.contains("boom") == true)
    }

    @Test func missingToolFallsBackToDeletingItsCacheThroughPathSafety() async throws {
        let rig = try Rig()
        let dir = try rig.t.dir("home/.npm/_cacache")
        try rig.t.file("home/.npm/_cacache/content", bytes: 8_000)
        let target = rig.target("npm", risk: .safe, paths: [dir],
                                action: .command(CommandSpec("npm", ["cache", "clean", "--force"]), fallbackDeletesPaths: true))
        let plan = await rig.plan([target], policy: DeletionPolicy(safeTier: .permanent))
        let report = await rig.cleaner.execute(plan, dryRun: false)
        #expect(report.results[0].outcome == .succeeded)
        #expect((try FileManager.default.contentsOfDirectory(atPath: dir.path)).isEmpty)
        #expect(report.results[0].bytesReclaimed >= 8_000)
    }

    @Test func commandReclaimUsesRemeasuredSize() async throws {
        let rig = try Rig(remeasure: { _ in 100 })
        let dir = try rig.t.dir("home/.tool/cache")
        try rig.t.file("home/.tool/cache/x", bytes: 20_000)
        rig.runner.set("tool clean", CommandResult(status: .exited(0)))
        let target = rig.target("tool", risk: .safe, paths: [dir],
                                action: .command(CommandSpec("tool", ["clean"]), fallbackDeletesPaths: false))
        let plan = await rig.plan([target])
        let report = await rig.cleaner.execute(plan, dryRun: false)
        #expect(report.results[0].bytesReclaimed == plan.items[0].estimatedBytes - 100)
    }

    @Test func oneLockedItemDoesNotStopTheRest() async throws {
        let rig = try Rig()
        let root = try rig.t.dir("home/.cache/mixed")
        try rig.t.file("home/.cache/mixed/free/x", bytes: 5_000)
        let locked = try rig.t.dir("home/.cache/mixed/locked")
        try rig.t.file("home/.cache/mixed/locked/y", bytes: 5_000)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }

        let target = rig.target("mixed", risk: .safe, paths: [root], action: .deletePaths(.contents))
        let plan = await rig.plan([target], policy: DeletionPolicy(safeTier: .permanent))
        let report = await rig.cleaner.execute(plan, dryRun: false)

        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("free").path))
        let outcomes = report.results.map(\.outcome)
        #expect(outcomes.contains(.succeeded))
        #expect(outcomes.contains { if case .failed = $0 { true } else { false } })
        #expect(report.failureCount == 1)
        #expect(await rig.log.read().contains { !$0.success && $0.error != nil })
    }

    @Test func runningGuardAddsAWarning() async throws {
        struct XcodeRunning: RunningProcessProvider {
            func runningBundleIdentifiers() -> Set<String> { [] }
            func runningNames() -> Set<String> { ["Xcode"] }
        }
        let rig = try Rig(running: XcodeRunning())
        let dd = try rig.t.dir("home/Library/Developer/Xcode/DerivedData")
        try rig.t.file("home/Library/Developer/Xcode/DerivedData/p/x", bytes: 100)
        let target = rig.target("dd", risk: .safe, paths: [dd], action: .deletePaths(.contents), guardName: "Xcode")
        let plan = await rig.plan([target])
        #expect(plan.items.allSatisfy { $0.warnings.first?.contains("Xcode") == true })
    }

    @Test func reportExposesMeasuredFreeSpaceChange() async throws {
        let rig = try Rig(disk: FakeDisk(values: LockedValues([100, 350])))
        let cache = try rig.t.dir("home/.cache/a")
        try rig.t.file("home/.cache/a/x", bytes: 100)
        let target = rig.target("a", risk: .safe, paths: [cache], action: .deletePaths(.itself))
        let report = await rig.cleaner.execute(await rig.plan([target], policy: DeletionPolicy(safeTier: .permanent)), dryRun: false)
        #expect(report.freeSpaceBefore == 100)
        #expect(report.freeSpaceAfter == 350)
        #expect(report.freeSpaceDelta == 250)
    }

    @Test func trashTargetIsEmptiedPermanently() async throws {
        let rig = try Rig()
        let trashFolder = try rig.t.dir("home/.Trash")
        try rig.t.file("home/.Trash/old.zip", bytes: 5_000)
        let target = rig.target("trash", risk: .review, paths: [trashFolder],
                                action: .deletePaths(.contents, forcePermanent: true))
        let plan = await rig.plan([target])   // default policy is Trash, but emptying Trash can't go to Trash
        #expect(plan.items.allSatisfy { $0.method == .permanent })
        _ = await rig.cleaner.execute(plan, dryRun: false)
        #expect((try FileManager.default.contentsOfDirectory(atPath: trashFolder.path)).isEmpty)
    }
}

struct CleanLogTests {
    @Test func totalsOnlySuccessfulEntriesAndSkipsGarbageLines() async throws {
        let t = try TempDir()
        let url = t.path("log.jsonl")
        let log = CleanLog(url: url)
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        try await log.append([
            CleanLogEntry(timestamp: now, targetID: "a", paths: ["/x"], method: .permanent,
                          bytesEstimated: 100, bytesReclaimed: 100, success: true, error: nil),
            CleanLogEntry(timestamp: now.addingTimeInterval(1), targetID: "b", paths: [], method: .trash,
                          bytesEstimated: 50, bytesReclaimed: 0, success: false, error: "nope"),
        ])
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{not json}\n".utf8))
        try handle.close()
        try await log.append([
            CleanLogEntry(timestamp: now.addingTimeInterval(2), targetID: "c", paths: [], method: .command,
                          bytesEstimated: 7, bytesReclaimed: 7, success: true, error: nil),
        ])

        let entries = await log.read()
        #expect(entries.map(\.targetID) == ["c", "b", "a"])   // newest first
        #expect(await log.totalReclaimed() == 107)
    }

    @Test func missingLogReadsAsEmpty() async throws {
        let log = CleanLog(url: try TempDir().path("none.jsonl"))
        #expect(await log.read().isEmpty)
        #expect(await log.totalReclaimed() == 0)
    }
}

extension CleanerTests {
    @Test func tamperedScanCannotSupplyDeletionPaths() async throws {
        let rig = try Rig()
        let allowed = try rig.t.dir("home/.cache/allowed")
        let injected = try rig.t.dir("home/Documents/precious")
        try rig.t.file("home/Documents/precious/keep", bytes: 100)
        let target = rig.target("cache", paths: [allowed], action: .deletePaths(.itself))
        let scan = TargetScan(id: "cache", bytes: 100, resolvedPaths: [injected])
        let plan = await rig.cleaner.makePlan(targets: [target], scans: ["cache": scan], artifacts: [],
                                             selection: .init(targetIDs: ["cache"]), policy: .init())
        #expect(!plan.runnableItems.contains { $0.displayDescription == injected.path })
    }

    @Test func planCannotExecuteTwice() async throws {
        let rig = try Rig()
        let cache = try rig.t.dir("home/.cache/tool")
        let target = rig.target("tool", paths: [cache], action: .command(CommandSpec("tool", ["clean"]), fallbackDeletesPaths: false))
        rig.runner.set("tool clean", .init(status: .exited(0)))
        let plan = await rig.plan([target])
        let cleaner = rig.cleaner
        async let first = cleaner.execute(plan, dryRun: false)
        async let second = cleaner.execute(plan, dryRun: false)
        _ = await (first, second)
        #expect(rig.runner.calls.filter { $0.display == "tool clean" }.count == 1)
    }
}

extension CleanerTests {
    @Test func bulkContentsNeverDeletesChildrenAddedAfterPreview() async throws {
        let rig = try Rig()
        let root = try rig.t.dir("home/.cache/many")
        for i in 0...Cleaner.expandLimit { try rig.t.file("home/.cache/many/f\(i)", bytes: 1) }
        let target = rig.target("many", paths: [root], action: .deletePaths(.contents))
        let plan = await rig.plan([target], policy: .init(reviewTier: .permanent))
        let added = try rig.t.file("home/.cache/many/added-after-preview", bytes: 100)
        _ = await rig.cleaner.execute(plan, dryRun: false)
        #expect(FileManager.default.fileExists(atPath: added.path))
    }

    @Test func refusalIsLoggedAndDryRunDoesNotConsumePlan() async throws {
        let rig = try Rig()
        let docs = try rig.t.dir("home/Documents")
        let target = rig.target("blocked", paths: [docs], action: .deletePaths(.itself))
        let plan = await rig.plan([target])
        _ = await rig.cleaner.execute(plan, dryRun: true)
        #expect(await rig.log.read().isEmpty)
        _ = await rig.cleaner.execute(plan, dryRun: false)
        #expect(await rig.log.read().count == 1)
        #expect(await rig.log.read().first?.success == false)
    }
}


extension CleanerTests {
    @Test func dryRunPreservesWholeFixtureHash() async throws {
        let rig = try Rig()
        let root = try rig.t.dir("home/Library/Caches/app")
        try rig.t.file("home/Library/Caches/app/blob", bytes: 12345)
        func digest() throws -> Data {
            var data = Data()
            for path in try FileManager.default.subpathsOfDirectory(atPath: rig.t.url.path).sorted() {
                data.append(contentsOf: path.utf8)
                let url = rig.t.path(path)
                if !LocalFileSystem().isDirectory(url) { data.append(try Data(contentsOf: url)) }
            }
            return Data(SHA256.hash(data: data))
        }
        let target = rig.target("app", paths: [root], action: .deletePaths(.contents))
        let plan = await rig.plan([target])
        let before = try digest()
        _ = await rig.cleaner.execute(plan, dryRun: true)
        #expect(try digest() == before)
        #expect(await rig.log.read().isEmpty)
    }
}

extension CleanerTests {
    @Test func duplicateRegistryRowsDoNotTrapPlanDeduplication() async throws {
        let rig = try Rig()
        let path = try rig.t.dir("home/.cache/tool")
        let target = rig.target("cache", paths: [path], action: .deletePaths(.itself))
        let plan = await rig.cleaner.makePlan(targets: [target, target], scans: ["cache": TargetScan(id: "cache", resolvedPaths: [path])], artifacts: [], selection: .init(targetIDs: ["cache"]), policy: .init())
        #expect(plan.items.count == 1)
        #expect(plan.duplicatesRemoved == 1)
    }
}
