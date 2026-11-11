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
