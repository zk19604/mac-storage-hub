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
        #expect(await scanner.scan(.init(roots: [home, URL(fileURLWithPath: "/"), t.path("alias/project")])).isEmpty)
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
