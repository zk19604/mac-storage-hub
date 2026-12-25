import Foundation
import Testing
@testable import StorageHubCore

struct HardeningTests {
    @Test func rejectsMalformedAndTraversalPaths() throws {
        let t = try TempDir()
        let home = try t.dir("home")
        let safety = PathSafety(home: home, fs: LocalFileSystem())
        for suffix in ["Library/Caches/../Documents", "Library/Caches/x/../../../Documents", "Library/Caches/app/../other", "Library/Caches/a\0b", "Library/Caches/" + String(repeating: "x", count: 5000)] {
            #expect(throws: PathSafetyError.self) { try safety.validate(path: home.path + "/" + suffix) }
        }
    }

    @Test func refusesSymlinkParentEvenWhenDestinationIsCache() throws {
        let t = try TempDir()
        let home = try t.dir("home")
        let cache = try t.dir("home/Library/Caches/real")
        try t.symlink("home/Library/Caches/link", to: cache)
        let safety = PathSafety(home: home, fs: LocalFileSystem())
        #expect(throws: PathSafetyError.self) { try safety.validate(t.path("home/Library/Caches/link/child")) }
    }

    @Test func logIsPrivateSingleLineAndCorruptionTolerant() async throws {
        let t = try TempDir()
        let url = t.path("log")
        let log = CleanLog(url: url)
        let entry = CleanLogEntry(timestamp: Date(), targetID: "x", paths: ["a\n\"\r\u{1b}"], method: .trash,
                                  bytesEstimated: 1, bytesReclaimed: 1, success: true, error: nil)
        try await log.append([entry])
        let data = try Data(contentsOf: url)
        #expect(data.filter { $0 == 10 }.count == 1)
        #expect(await log.read().first?.paths == entry.paths)
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)
    }

    @Test func negativeDockerSizesAreRejected() {
        #expect(DockerDF.parseSize("-10GB") == nil)
    }

    @Test func symlinkedArtifactRootIsRejected() async throws {
        let t = try TempDir()
        let real = try t.dir("real")
        try t.file("real/app/node_modules/x", bytes: 10)
        try t.symlink("linked", to: real)
        let found = await ProjectArtifactScanner(fs: LocalFileSystem()).scan(.init(roots: [t.path("linked")]))
        #expect(found.isEmpty)
    }

    @Test func executableResolutionRejectsUntrustedAbsolutePath() throws {
        let t = try TempDir()
        let binary = try t.file("docker")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
        #expect(LocalProcessRunner(home: t.url).resolve(binary.path) == nil)
    }
}

extension HardeningTests {
    @Test func protectedPathMatrixAndNormalCache() throws {
        let t = try TempDir()
        let home = try t.dir("home")
        let safety = PathSafety(home: home, fs: LocalFileSystem())
        for path in ["", "relative", "~", "/", "/System", "/Library", "/Applications", "/usr", "/private", home.path] {
            #expect(throws: PathSafetyError.self) { try safety.validate(path: path) }
        }
        for name in ["Library", "Documents", "documents", "DOCUMENTS", "Desktop", "Downloads", "é", "e\u{301}", "arbitrary"] {
            #expect(throws: PathSafetyError.self) { try safety.validate(path: home.path + "/" + name + "/") }
        }
        _ = try safety.validate(path: home.path + "/Library/Caches/app")
    }

    @Test func directoryRemovalDoesNotFollowInnerLink() throws {
        let t = try TempDir()
        let victim = try t.file("protected/keep", bytes: 100)
        try t.symlink("cache/link", to: victim.deletingLastPathComponent())
        try LocalFileSystem().removeItem(at: t.path("cache"))
        #expect(try Data(contentsOf: victim).count == 100)
    }

    @Test func processArgumentsAreInertAndOutputIsBounded() async throws {
        let t = try TempDir()
        let runner = LocalProcessRunner(home: t.url)
        let result = await runner.run(CommandSpec("/bin/echo", ["; rm -rf ~", "$(touch nope)"]))
        #expect(result.succeeded)
        #expect(result.stdout == "; rm -rf ~ $(touch nope)\n")
        let huge = await runner.run(CommandSpec("/usr/bin/yes", ["x"], timeout: 0.1))
        #expect(huge.status == .timedOut)
        #expect(huge.stdout.utf8.count <= 1_048_576)
    }

    @Test func malformedToolJSONIsIgnored() {
        for text in ["", "[]", "null", "{", "{\"devices\":42}", "{\"devices\":{\"x\":[{\"udid\":\"../Documents\"}]}}"] {
            let parsed = OutputParser.simctlUnavailableDevices(devicesRoot: URL(fileURLWithPath: "/fixture")).parse(text)
            #expect(parsed == nil || parsed?.paths.isEmpty == true)
            #expect(OutputParser.dockerReclaimable(.images).parse(text) == nil)
        }
    }
}

extension HardeningTests {
    @Test func dockerNonFiniteAndOverflowSizesAreRejected() {
        for value in ["nanB", "infGB", "1e300TB", "9223372036854775808B", "-0.1kB"] {
            #expect(DockerDF.parseSize(value) == nil)
        }
    }

    @Test func hugeToolOutputIsRejectedBeforeParsing() {
        let huge = String(repeating: " ", count: 1_048_577)
        for parser: OutputParser in [.firstLinePath, .localSnapshots, .dockerReclaimable(.images), .simctlUnavailableDevices(devicesRoot: URL(fileURLWithPath: "/fixture"))] {
            #expect(parser.parse(huge) == nil)
        }
    }

    @Test func logRejectsSymlinkAndHardlinkAliases() async throws {
        let t = try TempDir()
        let victim = try t.file("victim", bytes: 16)
        try t.symlink("link", to: victim)
        try FileManager.default.linkItem(at: victim, to: t.path("hard"))
        let entry = CleanLogEntry(timestamp: Date(), targetID: "x", paths: [], method: .trash,
                                  bytesEstimated: 0, bytesReclaimed: 0, success: true, error: nil)
        for url in [t.path("link"), t.path("hard")] {
            do { try await CleanLog(url: url).append([entry]); Issue.record("alias accepted") } catch {}
        }
        #expect(try Data(contentsOf: victim) == Data(repeating: 0x41, count: 16))
    }

    @Test func concurrentLogInstancesRemainLineAtomic() async throws {
        let t = try TempDir()
        let url = t.path("log")
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<50 {
                group.addTask {
                    let entry = CleanLogEntry(timestamp: Date(), targetID: "\(i)", paths: [String(repeating: "x", count: 4096)], method: .trash,
                                              bytesEstimated: 0, bytesReclaimed: 0, success: true, error: nil)
                    try await CleanLog(url: url).append([entry])
                }
            }
            try await group.waitForAll()
        }
        #expect(await CleanLog(url: url).read().count == 50)
    }

    @Test func truncatedLogDoesNotSwallowNextEntry() async throws {
        let t = try TempDir()
        let url = try t.file("log")
        try Data("{\"partial\":".utf8).write(to: url)
        let log = CleanLog(url: url)
        try await log.append([CleanLogEntry(timestamp: Date(), targetID: "after", paths: [], method: .trash,
                                           bytesEstimated: 0, bytesReclaimed: 0, success: true, error: nil)])
        #expect(await log.read().map(\.targetID) == ["after"])
    }

    @Test func processGroupTimeoutKillsPipeHoldingDescendant() async throws {
        let t = try TempDir()
        let result = await LocalProcessRunner(home: t.url).run(CommandSpec("/bin/sh", ["-c", "sleep 30 & wait"], timeout: 0.1))
        #expect(result.status == .timedOut)
    }

    @Test func cancellingARunKillsTheCommandPromptly() async throws {
        // Cancelling a scan must not wait out a hung `docker system df`.
        let t = try TempDir()
        let runner = LocalProcessRunner(home: t.url)
        let started = Date()
        let task = Task { await runner.run(CommandSpec("/bin/sleep", ["30"], timeout: 60)) }
        try await Task.sleep(for: .milliseconds(300))
        task.cancel()
        let result = await task.value
        #expect(Date().timeIntervalSince(started) < 10)
        #expect(result.status != .exited(0))
    }

    @Test func processEnvironmentDoesNotInheritCacheOrLoaderSettings() async throws {
        let t = try TempDir()
        let result = await LocalProcessRunner(home: t.url).run(CommandSpec("/usr/bin/env"))
        #expect(result.succeeded)
        #expect(Set(result.stdout.split(separator: "\n").compactMap { $0.split(separator: "=").first.map(String.init) }) == ["PATH", "LANG", "LC_ALL"])
    }

    @Test func invalidProcessDeadlinesAndNULArgumentsFailClosed() async throws {
        let t = try TempDir()
        for timeout in [Double.nan, Double.infinity, -1, 0] {
            let result = await LocalProcessRunner(home: t.url).run(CommandSpec("/bin/echo", timeout: timeout))
            if case .failedToLaunch = result.status {} else { Issue.record("invalid deadline accepted") }
        }
        let result = await LocalProcessRunner(home: t.url).run(CommandSpec("/bin/echo", ["a\0b"]))
        if case .failedToLaunch = result.status {} else { Issue.record("NUL accepted") }
    }

    @Test func seededPathAndJSONAbuse() throws {
        let t = try TempDir()
        let home = try t.dir("home")
        let safety = PathSafety(home: home, fs: LocalFileSystem())
        var seed: UInt64 = 0x51AFE
        let components = ["..", "Documents", "DOCUMENTS", "e\u{301}", "é", "\0", "x", "\n", "\u{202e}", "quotes\""]
        for _ in 0..<256 {
            seed = seed &* 6364136223846793005 &+ 1
            let component = components[Int(seed % UInt64(components.count))]
            let path = home.path + "/Library/Caches/" + component + "/child"
            if component == ".." || component == "\0" {
                #expect(throws: PathSafetyError.self) { try safety.validate(path: path) }
            }
            let data = try JSONSerialization.data(withJSONObject: ["devices": ["runtime": [["udid": component]]]])
            let parsed = OutputParser.simctlUnavailableDevices(devicesRoot: home).parse(String(decoding: data, as: UTF8.self))
            #expect(parsed?.paths.allSatisfy { $0.deletingLastPathComponent().path == home.path } == true)
        }
    }

    @Test func dynamicCacheRejectsSpoofedLabelsAndCaseExclusions() throws {
        let t = try TempDir()
        for name in ["COM.APPLE.fake", "homebrew", "bad\nlabel", "bad\u{202e}label", "good"] {
            try t.dir("Library/Caches/" + name)
        }
        let targets = TargetRegistry.libraryCacheTargets(context: .init(home: t.url, env: [:]), fs: LocalFileSystem(), runningBundleIDs: [])
        #expect(targets.map(\.name) == ["good"])
    }
}

extension HardeningTests {
    @Test func removalRefusesSymlinkParentAtUseTime() throws {
        let t = try TempDir()
        let keep = try t.file("protected/child/keep", bytes: 100)
        try t.symlink("cache/parent", to: t.path("protected"))
        #expect(throws: (any Error).self) { try LocalFileSystem().removeItem(at: t.path("cache/parent/child")) }
        #expect(try Data(contentsOf: keep).count == 100)
    }

    @Test func trashRefusesSymlinkParentAtUseTime() throws {
        let t = try TempDir()
        let keep = try t.file("protected/child/keep", bytes: 100)
        try t.symlink("cache/parent", to: t.path("protected"))
        let fs = LocalFileSystem(trashHandler: { _ in Issue.record("unsafe handler reached"); return nil })
        #expect(throws: (any Error).self) { try fs.trashItem(at: t.path("cache/parent/child")) }
        #expect(try Data(contentsOf: keep).count == 100)
    }

    @Test func homeAndLinkedParentArtifactRootsAreRefused() async throws {
        let t = try TempDir()
        let home = try t.dir("home")
        try t.file("home/project/node_modules/keep", bytes: 100)
        try t.symlink("alias", to: home)
        let scanner = ProjectArtifactScanner(fs: LocalFileSystem(), home: home)
        #expect(await scanner.scan(.init(roots: [home, t.path("HOME"), URL(fileURLWithPath: "/"), t.path("alias/project")])).isEmpty)
    }

    @Test func liveToolCleanupFailsClosed() async throws {
        let t = try TempDir()
        let result = await LocalProcessRunner(home: t.url).runCleanup(CommandSpec("/bin/echo", ["should never run"]))
        if case .failedToLaunch = result.status {} else { Issue.record("unconstrained cleanup permitted") }
        #expect(result.stdout.isEmpty)
    }

    @Test func negativeAndOverflowingCacheEstimatesAreRefused() async throws {
        let t = try TempDir()
        let url = t.path("cache")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        for targets in [[TargetScan(id: "a", bytes: -1)], [TargetScan(id: "a", bytes: Int64.max), TargetScan(id: "b", bytes: 1)]] {
            try encoder.encode(ScanSnapshot(date: Date(), targets: targets)).write(to: url)
            #expect(await ScanCacheStore(url: url).load() == nil)
        }
    }
}

extension HardeningTests {
    @Test func sizingRefusesParentLinksAndCountsHardlinksOnce() throws {
        let t = try TempDir()
        let file = try t.file("protected/keep", bytes: 16384)
        try t.symlink("cache/parent", to: t.path("protected"))
        #expect(LocalFileSystem().allocatedSize(of: t.path("cache/parent/keep")).bytes == 0)
        let root = try t.dir("links")
        try FileManager.default.linkItem(at: file, to: root.appendingPathComponent("one"))
        try FileManager.default.linkItem(at: file, to: root.appendingPathComponent("two"))
        let size = LocalFileSystem().allocatedSize(of: root)
        #expect(size.fileCount == 1)
        try LocalFileSystem().removeItem(at: root)
        #expect(try Data(contentsOf: file).count == 16384)
    }

    @Test func deepArtifactTreesAreBoundedAndZeroConcurrencyDoesNotStall() async throws {
        let t = try TempDir()
        let home = try t.dir("home")
        var path = "projects"
        for _ in 0..<40 { path += "/nested" }
        try t.file(path + "/node_modules/keep", bytes: 100)
        try t.file("projects/shallow/node_modules/x", bytes: 100)
        let scanner = ProjectArtifactScanner(fs: LocalFileSystem(), home: home)
        let found = await scanner.scan(.init(roots: [t.path("projects")], maxDepth: Int.max, maxConcurrentSizing: 0))
        #expect(found.count == 1)
        #expect(found.first?.projectName == "shallow")
    }

    @Test func protectedEnvironmentOverridesCannotAuthorizeChildren() throws {
        let t = try TempDir()
        let home = try t.dir("home")
        let safety = PathSafety(home: home, fs: LocalFileSystem())
        for name in ["NPM_CONFIG_CACHE", "CARGO_HOME", "GRADLE_USER_HOME", "BUN_INSTALL", "GOCACHE", "PIP_CACHE_DIR", "UV_CACHE_DIR"] {
            for base in [home.appendingPathComponent("Documents").path, "/"] {
                let targets = TargetRegistry.staticTargets(.init(home: home, env: [name: base]))
                for target in targets {
                    guard case .paths(let paths) = target.detection else { continue }
                    for path in paths where path.path.hasPrefix(base == "/" ? "/registry/" : base + "/") || path.path == "/_cacache" || path.path == "/install/cache" || path.path == "/caches" {
                        #expect(throws: PathSafetyError.self) { try safety.validate(path) }
                    }
                }
                #expect(throws: PathSafetyError.self) { try safety.validate(path: base) }
            }
        }
    }
}

private struct FailingCleanLogStorage: CleanLogStorage {
    func append(_ data: Data, to url: URL) throws { throw POSIXError(.ENOSPC) }
    func read(_ url: URL) throws -> Data { Data() }
}

extension HardeningTests {
    @Test func unavailableAuditLogPreventsDeletion() async throws {
        let t = try TempDir()
        let home = try t.dir("home")
        let cache = try t.dir("home/.cache/tool")
        let keep = try t.file("home/.cache/tool/keep", bytes: 100)
        let fs = LocalFileSystem()
        let cleaner = Cleaner(fs: fs, runner: FakeProcessRunner(), safety: PathSafety(home: home, fs: fs),
                              log: CleanLog(url: t.path("log"), storage: FailingCleanLogStorage()))
        let target = CleanupTarget(id: "cache", name: "cache", category: .devtools, risk: .safe, explanation: "",
                                   detection: .paths([cache]), cleanAction: .deletePaths(.itself))
        let plan = await cleaner.makePlan(targets: [target], scans: ["cache": TargetScan(id: "cache", bytes: 100, resolvedPaths: [cache])], artifacts: [], selection: .init(targetIDs: ["cache"]), policy: .init(safeTier: .permanent))
        let result = await cleaner.execute(plan, dryRun: false)
        #expect(FileManager.default.fileExists(atPath: keep.path))
        #expect(result.loggingError != nil)
        #expect(result.results.allSatisfy { !$0.outcome.isSuccess })
    }
}

extension HardeningTests {
    @Test func untrustedDisplayEscapesControlsAndBoundsLength() {
        #expect(DisplayText.escaped("a\n\r\u{202e}b") == "a\\u{A}\\u{D}\\u{202E}b")
        #expect(DisplayText.escaped("a\\u{202E}") == "a\\\\u{202E}")
        #expect(DisplayText.escaped(String(repeating: "x", count: 100_000)).utf8.count <= 4100)
        #expect(DisplayText.escaped("normal cache é") == "normal cache é")
    }
}

extension HardeningTests {
    @Test func simulatorIdentifiersRejectTrailingNewlineAndExcessLength() throws {
        let root = URL(fileURLWithPath: "/fixture")
        for identifier in ["ABC\n", String(repeating: "A", count: 4096)] {
            let json = try JSONSerialization.data(withJSONObject: ["devices": ["runtime": [["udid": identifier]]]])
            let parsed = OutputParser.simctlUnavailableDevices(devicesRoot: root).parse(String(decoding: json, as: UTF8.self))
            #expect(parsed?.paths.isEmpty == true)
        }
    }

    @Test func logParentLinkCannotRedirectWrites() async throws {
        let t = try TempDir()
        let protected = try t.dir("protected")
        try t.symlink("logs", to: protected)
        let entry = CleanLogEntry(timestamp: Date(), targetID: "x", paths: [], method: .trash,
                                  bytesEstimated: 0, bytesReclaimed: 0, success: true, error: nil)
        do { try await CleanLog(url: t.path("logs/log")).append([entry]); Issue.record("parent alias accepted") } catch {}
        #expect(!FileManager.default.fileExists(atPath: protected.appendingPathComponent("log").path))
    }

    @Test func cacheWriteIsAtomicPrivateAndDoesNotFollowDestinationLink() throws {
        let t = try TempDir()
        let keep = try t.file("keep", bytes: 16)
        try t.symlink("cache", to: keep)
        try LocalScanCacheStorage().write(Data("cache".utf8), to: t.path("cache"))
        #expect(try Data(contentsOf: keep).count == 16)
        #expect(try Data(contentsOf: t.path("cache")) == Data("cache".utf8))
        let mode = try FileManager.default.attributesOfItem(atPath: t.path("cache").path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)
    }

    @Test func oversizedLogAndSnapshotAreRefused() async throws {
        let t = try TempDir()
        let file = try t.file("huge")
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 16_777_217)
        try handle.close()
        #expect(await CleanLog(url: file).read().isEmpty)
        #expect(await ScanCacheStore(url: file).load() == nil)
    }

    @Test func executeRechecksLiveRegistryAndRejectsUnissuedPlans() async throws {
        let t = try TempDir()
        let home = try t.dir("home")
        let cache = try t.dir("home/.cache/tool")
        let fs = LocalFileSystem()
        let cleaner = Cleaner(fs: fs, runner: FakeProcessRunner(), safety: PathSafety(home: home, fs: fs),
                              log: CleanLog(url: t.path("log")), registry: { [] })
        let target = CleanupTarget(id: "cache", name: "cache", category: .devtools, risk: .safe, explanation: "",
                                   detection: .paths([cache]), cleanAction: .deletePaths(.itself))
        let plan = await cleaner.makePlan(targets: [target], scans: ["cache": TargetScan(id: "cache", resolvedPaths: [cache])], artifacts: [], selection: .init(targetIDs: ["cache"]), policy: .init(safeTier: .permanent))
        let report = await cleaner.execute(plan, dryRun: false)
        #expect(report.results.allSatisfy { !$0.outcome.isSuccess })
        let forged = CleanPlan(items: plan.items, createdAt: plan.createdAt, duplicatesRemoved: 0)
        let forgedReport = await cleaner.execute(forged, dryRun: false)
        #expect(forgedReport.results.allSatisfy { !$0.outcome.isSuccess })
        #expect(FileManager.default.fileExists(atPath: cache.path))
    }
}

extension HardeningTests {
    @Test func implausibleToolSizesCannotOverflowAggregateUI() {
        #expect(DockerDF.parseSize("9000000000000000000B") == nil)
    }

    @Test func broadExtraAllowlistCannotAuthorizeSystemDeletion() throws {
        let t = try TempDir()
        let home = try t.dir("home")
        for root in ["/", "/System", "/Library", "/private"] {
            let safety = PathSafety(home: home, extraAllowedRoots: [URL(fileURLWithPath: root)], fs: LocalFileSystem())
            #expect(throws: PathSafetyError.self) { try safety.validate(path: "/System/Library/keep") }
        }
    }
}

private struct SwapAtRemovalFS: FileSystem {
    let base: LocalFileSystem
    let parent: URL
    let saved: URL
    let protected: URL
    func exists(_ u: URL) -> Bool { base.exists(u) }
    func isDirectory(_ u: URL) -> Bool { base.isDirectory(u) }
    func isSymlink(_ u: URL) -> Bool { base.isSymlink(u) }
    func modificationDate(_ u: URL) -> Date? { base.modificationDate(u) }
    func listDirectory(_ u: URL) throws -> [FSEntry] { try base.listDirectory(u) }
    func resolvingSymlinks(_ u: URL) -> URL { base.resolvingSymlinks(u) }
    func allocatedSize(of u: URL) -> SizeResult { base.allocatedSize(of: u) }
    func readAccess(_ u: URL) -> ReadAccess { base.readAccess(u) }
    private func swap() throws {
        try FileManager.default.moveItem(at: parent, to: saved)
        try FileManager.default.createSymbolicLink(at: parent, withDestinationURL: protected)
    }
    func trashItem(at u: URL) throws -> URL? { try swap(); return try base.trashItem(at: u) }
    func removeItem(at u: URL) throws { try swap(); try base.removeItem(at: u) }
}

extension HardeningTests {
    @Test(arguments: [false, true]) func swapAfterFinalValidationCannotEscape(permanent: Bool) async throws {
        let t = try TempDir()
        let home = try t.dir("home")
        let child = try t.dir("home/.cache/tool/child")
        try t.file("home/.cache/tool/child/cache", bytes: 100)
        let keep = try t.file("home/Documents/child/keep", bytes: 100)
        let base = LocalFileSystem(trashHandler: { _ in Issue.record("escaped into Trash handler"); return nil })
        let fs = SwapAtRemovalFS(base: base, parent: t.path("home/.cache/tool"), saved: t.path("saved"), protected: t.path("home/Documents"))
        let cleaner = Cleaner(fs: fs, runner: FakeProcessRunner(), safety: PathSafety(home: home, fs: fs), log: CleanLog(url: t.path("log")))
        let target = CleanupTarget(id: "cache", name: "cache", category: .devtools, risk: .safe, explanation: "",
                                   detection: .paths([child]), cleanAction: .deletePaths(.itself))
        let plan = await cleaner.makePlan(targets: [target], scans: ["cache": TargetScan(id: "cache", bytes: 100, resolvedPaths: [child])], artifacts: [], selection: .init(targetIDs: ["cache"]), policy: .init(safeTier: permanent ? .permanent : .trash))
        let result = await cleaner.execute(plan, dryRun: false)
        #expect(result.results.allSatisfy { !$0.outcome.isSuccess })
        #expect(try Data(contentsOf: keep).count == 100)
    }
}

extension HardeningTests {
    @Test func wideDirectoryAndUnreadableRootsFailClosed() async throws {
        let t = try TempDir()
        let wide = try t.dir("wide")
        for i in 0...10_000 { try t.dir("wide/d\(i)") }
        let narrow = LocalFileSystem(maxDirectoryEntries: 10_000)
        #expect(throws: (any Error).self) { try narrow.listDirectory(wide) }
        let found = await ProjectArtifactScanner(fs: narrow, home: t.path("home")).scan(.init(roots: [wide, t.path("missing")]))
        #expect(found.isEmpty)
    }

    @Test func failedTrashRestoresItemWithoutTouchingRealTrash() throws {
        let t = try TempDir()
        let item = try t.file("cache/keep", bytes: 100)
        let fs = LocalFileSystem(trashHandler: { _ in throw POSIXError(.EACCES) })
        #expect(throws: (any Error).self) { try fs.trashItem(at: item) }
        #expect(try Data(contentsOf: item).count == 100)
    }
}

extension HardeningTests {
    @Test func failedTrashRecoveryNeverOverwritesReplacement() throws {
        let t = try TempDir()
        let item = try t.file("cache/keep", bytes: 100)
        let fs = LocalFileSystem(trashHandler: { _ in
            try Data("replacement".utf8).write(to: item)
            throw POSIXError(.EACCES)
        })
        do { _ = try fs.trashItem(at: item); Issue.record("expected failure") } catch {
            #expect(error.localizedDescription.contains("Recover the staged item"))
        }
        #expect(try Data(contentsOf: item) == Data("replacement".utf8))
        let staged = try FileManager.default.contentsOfDirectory(at: t.path("cache"), includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("storagehub-trash-") }
        #expect(staged.count == 1)
        if let stage = staged.first { #expect(try Data(contentsOf: stage.appendingPathComponent("keep")).count == 100) }
    }
}
