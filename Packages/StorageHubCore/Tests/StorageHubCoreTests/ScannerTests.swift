import Foundation
import Testing
@testable import StorageHubCore

struct SizeTests {
    let fs = LocalFileSystem()

    @Test func sumsAllocatedSizeOfATree() throws {
        let t = try TempDir()
        try t.file("a/one.bin", bytes: 10_000)
        try t.file("a/b/two.bin", bytes: 5_000)
        try t.file("empty.txt")
        let size = fs.allocatedSize(of: t.url)
        // Allocation is in 4 KiB blocks: 12288 + 8192 at least, never less than the logical bytes.
        #expect(size.bytes >= 15_000)
        #expect(size.bytes <= 15_000 + 2 * 16_384)
        #expect(size.fileCount == 3)
        #expect(!size.hadPermissionErrors)
    }

    @Test func doesNotFollowSymlinks() throws {
        let t = try TempDir()
        let big = try t.dir("outside")
        try t.file("outside/huge.bin", bytes: 1_000_000)
        try t.dir("tree")
        try t.symlink("tree/link", to: big)
        #expect(fs.allocatedSize(of: t.path("tree")).bytes == 0)
    }

    @Test func countsHardLinksOnce() throws {
        let t = try TempDir()
        let original = try t.file("tree/original.bin", bytes: 20_000)
        try FileManager.default.linkItem(at: original, to: t.path("tree/linked.bin"))
        let single = LocalFileSystem().allocatedSize(of: original).bytes
        #expect(fs.allocatedSize(of: t.path("tree")).bytes == single)
    }

    @Test func unreadableFolderIsReportedWithoutFailingTheScan() throws {
        let t = try TempDir()
        try t.file("ok.bin", bytes: 8_000)
        let locked = try t.dir("locked")
        try t.file("locked/secret.bin", bytes: 8_000)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        let size = fs.allocatedSize(of: t.url)
        #expect(size.hadPermissionErrors)
        #expect(size.bytes >= 8_000)
    }

    @Test func missingPathMeasuresZero() {
        #expect(fs.allocatedSize(of: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)")).bytes == 0)
    }
}

struct ScannerTests {
    func target(_ id: String, _ detection: Detection, fda: Bool = false) -> CleanupTarget {
        CleanupTarget(id: id, name: id, category: .devtools, risk: .safe, explanation: "",
                      detection: detection, cleanAction: .deletePaths(.contents), requiresFullDiskAccess: fda)
    }

    @Test func measuresPathsAndMarksMissingOnesNotFound() async throws {
        let t = try TempDir()
        try t.file("cache/x.bin", bytes: 9_000)
        let scanner = StorageScanner(fs: LocalFileSystem(), runner: FakeProcessRunner(), home: t.url)
        let results = await scanner.scan([
            target("present", .paths([t.path("cache")])),
            target("absent", .paths([t.path("nope")])),
        ])
        #expect(results.map(\.id) == ["present", "absent"])
        #expect(results[0].bytes >= 9_000)
        #expect(results[0].state == .ok)
        if case .notFound = results[1].state {} else { Issue.record("expected notFound") }
    }

    @Test func dockerNotRunningIsAQuietState() async {
        let runner = FakeProcessRunner()
        runner.set(TargetRegistry.dockerDF.display,
                   CommandResult(status: .exited(1), stderr: "Cannot connect to the Docker daemon"))
        let scanner = StorageScanner(fs: LocalFileSystem(), runner: runner)
        let docker = TargetRegistry.dockerTargets(.init(home: URL(fileURLWithPath: "/x"), env: [:]))
        let results = await scanner.scan(docker)
        #expect(results.allSatisfy { $0.state == .unavailable("Docker not running") })
        // All four docker targets share one `docker system df` call.
        #expect(runner.calls.count == 1)
    }

    @Test func dockerReclaimableSizesComeFromTheTool() async {
        let runner = FakeProcessRunner()
        runner.set(TargetRegistry.dockerDF.display, CommandResult(status: .exited(0), stdout: """
        {"Reclaimable":"2GB (50%)","Type":"Images"}
        {"Reclaimable":"0B","Type":"Containers"}
        {"Reclaimable":"1GB","Type":"Build Cache"}
        {"Reclaimable":"3GB (100%)","Type":"Local Volumes","TotalCount":"7"}
        """))
        let scanner = StorageScanner(fs: LocalFileSystem(), runner: runner)
        let results = await scanner.scan(TargetRegistry.dockerTargets(.init(home: URL(fileURLWithPath: "/x"), env: [:])))
        let bytes = Dictionary(uniqueKeysWithValues: results.map { ($0.id, $0.bytes) })
        #expect(bytes["docker_dangling_images"] == 2_000_000_000)
        #expect(bytes["docker_build_cache"] == 1_000_000_000)
        #expect(bytes["docker_volumes"] == 3_000_000_000)
    }

    @Test func missingToolWithoutFallbackIsNotFound() async {
        let scanner = StorageScanner(fs: LocalFileSystem(), runner: FakeProcessRunner())
        let go = target("go", .command(CommandSpec("go", ["env", "GOCACHE"]), parser: .firstLinePath, fallbackPaths: []))
        let result = await scanner.scan([go])[0]
        #expect(result.state == .notFound("go is not installed"))
    }

    @Test func xcrunWithoutXcodeIsQuietlyNotFound() async {
        let runner = FakeProcessRunner()
        runner.fallback = CommandResult(status: .exited(72), stderr: "xcrun: error: unable to find utility \"simctl\"")
        let scanner = StorageScanner(fs: LocalFileSystem(), runner: runner)
        let sims = TargetRegistry.staticTargets(.init(home: URL(fileURLWithPath: "/x"), env: [:]))
            .first { $0.id == "xcode_unavailable_simulators" }!
        #expect(await scanner.scan([sims])[0].state == .notFound("Xcode is not installed"))
    }

    @Test func toolPathIsMeasuredAndFallbackUsedWhenToolMissing() async throws {
        let t = try TempDir()
        try t.file("store/pkg.bin", bytes: 6_000)
        try t.file("fallback/pkg.bin", bytes: 6_000)
        let runner = FakeProcessRunner()
        let viaTool = target("tool", .command(CommandSpec("pnpm", ["store", "path"]), parser: .firstLinePath,
                                              fallbackPaths: [t.path("fallback")]))
        let scanner = StorageScanner(fs: LocalFileSystem(), runner: runner, home: t.url)

        // Tool missing -> fallback path is measured.
        var result = await scanner.scan([viaTool])[0]
        #expect(result.resolvedPaths == [t.path("fallback")])

        // Tool answers -> its path wins.
        runner.set("pnpm store path", CommandResult(status: .exited(0), stdout: t.path("store").path + "\n"))
        result = await scanner.scan([viaTool])[0]
        #expect(result.resolvedPaths == [t.path("store")])
        #expect(result.bytes >= 6_000)
    }

    @Test func matchingFindsInstallersByPrefix() async throws {
        let t = try TempDir()
        try t.file("Install macOS Sonoma.app/Contents/x.bin", bytes: 5_000)
        try t.dir("Safari.app")
        let scanner = StorageScanner(fs: LocalFileSystem(), runner: FakeProcessRunner())
        let result = await scanner.scan([target("installers", .matching(directory: t.url, prefix: "Install macOS", suffix: ".app"))])[0]
        #expect(result.resolvedPaths.map(\.lastPathComponent) == ["Install macOS Sonoma.app"])
    }

    @Test func protectedFolderWithoutAccessReportsNeedsFullDiskAccess() async throws {
        let t = try TempDir()
        let backups = try t.dir("Backup")
        try t.file("Backup/a.bin", bytes: 5_000)
        var fs = AccessOverrideFS()
        fs.access[backups.path] = .denied
        let scanner = StorageScanner(fs: fs, runner: FakeProcessRunner(), home: t.url)
        let result = await scanner.scan([target("backups", .paths([backups]), fda: true)])[0]
        #expect(result.state == .needsFullDiskAccess)
        #expect(result.bytes == 0)
    }

    @Test func fullDiskAccessProbe() throws {
        let t = try TempDir()
        #expect(FullDiskAccess.check(fs: LocalFileSystem(), home: t.url) == .unknown)
        try t.dir("Library/Safari")
        #expect(FullDiskAccess.check(fs: LocalFileSystem(), home: t.url) == .granted)
        var fs = AccessOverrideFS()
        fs.access[t.path("Library/Safari").path] = .denied
        #expect(FullDiskAccess.check(fs: fs, home: t.url) == .denied)
    }

    @Test func scanCacheRoundTrips() async throws {
        let t = try TempDir()
        let store = ScanCacheStore(url: t.path("cache/scan.json"))
        #expect(await store.load() == nil)
        let snapshot = ScanSnapshot(date: Date(timeIntervalSince1970: 1_700_000_000),
                                    targets: [TargetScan(id: "a", bytes: 42, scannedAt: Date(timeIntervalSince1970: 1_700_000_000))])
        await store.save(snapshot)
        let reloaded = await ScanCacheStore(url: t.path("cache/scan.json")).load()
        #expect(reloaded == snapshot)
    }

    @Test func cancellationStopsEarly() async throws {
        let t = try TempDir()
        var targets: [CleanupTarget] = []
        for i in 0..<40 {
            try t.file("d\(i)/f.bin", bytes: 100)
            targets.append(target("t\(i)", .paths([t.path("d\(i)")])))
        }
        let scanner = StorageScanner(fs: LocalFileSystem(), runner: FakeProcessRunner(), home: t.url, maxConcurrent: 2)
        let frozen = targets
        let task = Task { await scanner.scan(frozen) }
        task.cancel()
        let results = await task.value
        #expect(results.count < targets.count)
    }
}
