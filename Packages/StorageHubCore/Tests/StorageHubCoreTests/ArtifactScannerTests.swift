import Foundation
import Testing
@testable import StorageHubCore

private struct FixedClock: WallClock { let now: Date }

struct ArtifactScannerTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func daysAgo(_ n: Double) -> Date { now.addingTimeInterval(-n * 86_400) }

    func scanner() -> ProjectArtifactScanner {
        ProjectArtifactScanner(fs: LocalFileSystem(), clock: FixedClock(now: now))
    }

    func artifacts(_ t: TempDir, staleDays: Int = 30) async -> [ProjectArtifact] {
        await scanner().scan(ArtifactScanConfig(roots: [t.url], staleDays: staleDays))
    }

    @Test func findsNodeModulesAndDoesNotDescendIntoIt() async throws {
        let t = try TempDir()
        try t.file("app/package.json", modified: daysAgo(1))
        try t.file("app/node_modules/pkg/index.js", bytes: 5_000)
        // Nested project inside node_modules must not be reported separately.
        try t.file("app/node_modules/pkg/package.json")
        try t.file("app/node_modules/pkg/node_modules/inner/x.js", bytes: 5_000)
        try t.file("app/node_modules/pkg/dist/y.js", bytes: 5_000)
        let found = await artifacts(t)
        // Compare by suffix: Foundation reports /private/var where /var was passed in.
        #expect(found.count == 1)
        #expect(found[0].url.path.hasSuffix("/app/node_modules"))
        #expect(found[0].kind == .nodeModules)
        #expect(found[0].bytes >= 15_000)   // sizes still include the nested content
    }

    @Test func overlappingRootsReportEachArtifactOnce() async throws {
        // "Add all" can add a parent folder while one of its projects is already tracked.
        let t = try TempDir()
        try t.file("work/app/package.json", modified: daysAgo(1))
        try t.file("work/app/node_modules/pkg/index.js", bytes: 5_000)
        let found = await scanner().scan(ArtifactScanConfig(roots: [t.path("work/app"), t.path("work"), t.path("work/")]))
        #expect(found.count == 1)
        #expect(Set(found.map(\.id)).count == found.count)
    }

    @Test func buildAndDistNeedPackageJsonSibling() async throws {
        let t = try TempDir()
        try t.file("js/package.json")
        try t.file("js/build/out.js", bytes: 100)
        try t.file("js/dist/out.js", bytes: 100)
        try t.file("plain/build/out.o", bytes: 100)
        try t.file("plain/dist/out.o", bytes: 100)
        let kinds = Set(await artifacts(t).map { "\($0.projectName)/\($0.kind.rawValue)" })
        #expect(kinds == ["js/buildOutput", "js/distOutput"])
    }

    @Test func targetNeedsCargoTomlAndPodsNeedPodfile() async throws {
        let t = try TempDir()
        try t.file("rust/Cargo.toml")
        try t.file("rust/target/debug/x", bytes: 100)
        try t.file("other/target/x", bytes: 100)
        try t.file("ios/Podfile")
        try t.file("ios/Pods/x", bytes: 100)
        try t.file("nopod/Pods/x", bytes: 100)
        let kinds = Set(await artifacts(t).map { "\($0.projectName)/\($0.kind.rawValue)" })
        #expect(kinds == ["rust/rustTarget", "ios/cocoapods"])
    }

    @Test func venvNeedsPyvenvCfg() async throws {
        let t = try TempDir()
        try t.file("py/requirements.txt")
        try t.file("py/.venv/pyvenv.cfg")
        try t.file("py/.venv/lib/site-packages/x.py", bytes: 100)
        try t.file("py/venv/just-a-folder/x", bytes: 100)
        try t.file("py/__pycache__/m.pyc", bytes: 100)
        let kinds = Set(await artifacts(t).map(\.kind))
        #expect(kinds == [.pythonVenv, .pycache])
    }

    @Test func nextTurboNuxtAreMatchedAnywhere() async throws {
        let t = try TempDir()
        try t.file("web/package.json")
        for name in [".next", ".turbo", ".nuxt"] { try t.file("web/\(name)/x", bytes: 100) }
        #expect(Set(await artifacts(t).map(\.kind)) == [.nextCache, .turboCache, .nuxtCache])
    }

    @Test func neverEntersGitOrSymlinks() async throws {
        let t = try TempDir()
        try t.file("repo/package.json")
        try t.file("repo/.git/node_modules/x", bytes: 100)
        let elsewhere = try t.dir("elsewhere")
        try t.file("elsewhere/node_modules/x", bytes: 100)
        try t.symlink("repo/linked", to: elsewhere)
        try t.symlink("repo/node_modules", to: t.path("elsewhere/node_modules"))
        let scan = await scanner().scan(ArtifactScanConfig(roots: [t.path("repo")]))
        #expect(scan.isEmpty)
    }

    @Test func stalenessUsesProjectFilesNotTheArtifact() async throws {
        let t = try TempDir()
        try t.file("old/package.json", modified: daysAgo(60))
        try t.file("old/node_modules/x", bytes: 100)
        try t.file("fresh/package.json", modified: daysAgo(2))
        try t.file("fresh/node_modules/x", bytes: 100)
        let found = await artifacts(t)
        let byProject = Dictionary(uniqueKeysWithValues: found.map { ($0.projectName, $0) })
        #expect(byProject["old"]?.isStale == true)
        #expect(byProject["fresh"]?.isStale == false)
        // Stale ones are listed first.
        #expect(found.first?.projectName == "old")
    }

    @Test func newestSignalWins() async throws {
        let t = try TempDir()
        // Old manifest, but a recent lockfile and git activity keep the project active.
        try t.file("a/package.json", modified: daysAgo(90))
        try t.file("a/pnpm-lock.yaml", modified: daysAgo(3))
        try t.file("a/node_modules/x", bytes: 100)
        try t.file("b/package.json", modified: daysAgo(90))
        try t.file("b/.git/index", modified: daysAgo(1))
        try t.file("b/node_modules/x", bytes: 100)
        try t.file("c/package.json", modified: daysAgo(90))
        try t.file("c/src/main.ts", modified: daysAgo(4))
        try t.file("c/node_modules/x", bytes: 100)
        let stale = Dictionary(uniqueKeysWithValues: await artifacts(t).map { ($0.projectName, $0.isStale) })
        #expect(stale == ["a": false, "b": false, "c": false])
    }

    @Test func staleThresholdIsConfigurable() async throws {
        let t = try TempDir()
        try t.file("p/package.json", modified: daysAgo(20))
        try t.file("p/node_modules/x", bytes: 100)
        #expect(await artifacts(t, staleDays: 30).first?.isStale == false)
        #expect(await artifacts(t, staleDays: 14).first?.isStale == true)
        #expect(await artifacts(t, staleDays: 90).first?.isStale == false)
    }

    @Test func nestedPycacheBelongsToTheEnclosingProject() async throws {
        let t = try TempDir()
        try t.file("svc/pyproject.toml", modified: daysAgo(40))
        try t.file("svc/pkg/sub/__pycache__/a.pyc", bytes: 100)
        let found = await artifacts(t)
        #expect(found.first?.projectName == "svc")
        #expect(found.first?.isStale == true)
    }

    @Test func minimumBytesHidesTinyHits() async throws {
        let t = try TempDir()
        try t.file("p/package.json")
        try t.file("p/node_modules/x", bytes: 10)
        let hidden = await scanner().scan(ArtifactScanConfig(roots: [t.url], minimumBytes: 1_000_000))
        #expect(hidden.isEmpty)
    }

    @Test func missingRootIsIgnored() async {
        let found = await scanner().scan(ArtifactScanConfig(roots: [URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)")]))
        #expect(found.isEmpty)
    }

    @Test func defaultRootsOnlyIncludeExistingFolders() throws {
        let t = try TempDir()
        try t.dir("Developer")
        try t.dir("Code")
        let roots = ArtifactScanConfig.defaultRoots(home: t.url, fs: LocalFileSystem())
        #expect(roots.map(\.lastPathComponent) == ["Developer", "Code"])
    }
}

extension ArtifactScannerTests {
    @Test func bigProjectDoesNotHideItsNeighbours() async throws {
        // One project with more than 10,000 source files used to use up the whole walk budget, so later projects
        // under the same folder were silently never scanned.
        let t = try TempDir()
        // Several small projects around the big one, so whatever order the walk takes, some come after it.
        for name in ["a-small", "m-small", "z-small"] {
            try t.file("work/\(name)/package.json", modified: daysAgo(1))
            try t.file("work/\(name)/node_modules/pkg/index.js", bytes: 5_000)
        }
        try t.file("work/big/package.json", modified: daysAgo(1))
        for i in 0..<10_050 { try t.file("work/big/src/f\(i).js") }
        let found = await scanner().scan(ArtifactScanConfig(roots: [t.path("work")]))
        #expect(found.filter { $0.url.path.hasSuffix("-small/node_modules") }.count == 3)
    }

    @Test func wideFolderIsStillListed() throws {
        let t = try TempDir()
        let wide = try t.dir("wide")
        for i in 0...10_000 { try t.dir("wide/d\(i)") }
        #expect(try LocalFileSystem().listDirectory(wide).count == 10_001)
    }
}
