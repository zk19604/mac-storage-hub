import Foundation
import Testing
@testable import StorageHubCore

/// Build folders of projects kept in Desktop, Documents or Downloads (ADR 052).
struct ProtectedProjectArtifactTests {
    private let t: TempDir
    private let home: URL
    private let trash: URL
    private let fs: LocalFileSystem

    init() throws {
        t = try TempDir()
        home = try t.dir("home")
        trash = try t.dir("fake-trash")
        let trashDir = trash
        fs = LocalFileSystem(trashHandler: { url in
            let dest = trashDir.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: dest)
            return dest
        })
    }

    private func cleaner(roots: [URL]?) -> Cleaner {
        Cleaner(fs: fs, runner: FakeProcessRunner(), safety: PathSafety(home: home, fs: fs),
                log: CleanLog(url: t.path("logs/clean-log.jsonl")), projectRoots: { roots })
    }

    private func artifact(_ url: URL, _ kind: ArtifactKind = .nodeModules) -> ProjectArtifact {
        ProjectArtifact(url: url, kind: kind, bytes: 9_000, projectName: "app", projectRoot: url.deletingLastPathComponent(),
                        projectLastModified: .distantPast, isStale: true)
    }

    private func plan(_ cleaner: Cleaner, _ artifacts: [ProjectArtifact]) async -> CleanPlan {
        await cleaner.makePlan(targets: [], scans: [:], artifacts: artifacts,
                               selection: CleanSelection(artifactIDs: Set(artifacts.map(\.id))), policy: .init())
    }

    @Test(arguments: ["Desktop", "Documents", "Downloads"])
    func buildFolderInATrackedProjectMovesToTrash(_ folder: String) async throws {
        let root = try t.dir("home/\(folder)/work/app")
        let source = try t.file("home/\(folder)/work/app/index.js", bytes: 10)
        let modules = try t.dir("home/\(folder)/work/app/node_modules")
        try t.file("home/\(folder)/work/app/node_modules/p/i.js", bytes: 9_000)
        let c = cleaner(roots: [root])
        let built = await plan(c, [artifact(modules)])
        #expect(built.runnableItems.count == 1)
        #expect(built.items.first?.method == .trash)
        let report = await c.execute(built, dryRun: false)
        #expect(report.results.map(\.outcome) == [.succeeded])
        #expect(!fs.exists(modules))
        #expect(fs.exists(source))
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).count == 1)
    }

    @Test func blockedFoldersStayVisibleWithAReason() async throws {
        let tracked = try t.dir("home/Desktop/tracked")
        let untracked = try t.dir("home/Desktop/other/node_modules")
        let notABuild = try t.dir("home/Desktop/tracked/dist")   // no package.json next to it
        for roots in [[tracked], nil] as [[URL]?] {
            let c = cleaner(roots: roots)
            let built = await plan(c, [artifact(untracked), artifact(notABuild, .distOutput)])
            #expect(built.items.count == 2)
            #expect(built.runnableItems.isEmpty)
            #expect(built.items.allSatisfy { $0.refusal != nil })
            _ = await c.execute(built, dryRun: false)
            #expect(fs.exists(untracked) && fs.exists(notABuild))
        }
    }

    @Test func losingTheProjectAfterThePreviewBlocksTheClean() async throws {
        let modules = try t.dir("home/Desktop/app/node_modules")
        let roots = Roots([t.path("home/Desktop/app")])
        let c = Cleaner(fs: fs, runner: FakeProcessRunner(), safety: PathSafety(home: home, fs: fs),
                        log: CleanLog(url: t.path("logs/clean-log.jsonl")), projectRoots: { roots.value })
        let built = await plan(c, [artifact(modules)])
        #expect(built.runnableItems.count == 1)
        roots.value = []
        let report = await c.execute(built, dryRun: false)
        #expect(report.results.first?.outcome.isSuccess == false)
        #expect(fs.exists(modules))
    }

    @Test func exceptionIsNarrow() throws {
        let safety = PathSafety(home: home, fs: fs)
        let root = try t.dir("home/Desktop/app")
        let modules = try t.dir("home/Desktop/app/node_modules")
        #expect(try safety.validateBuildFolder(modules, projectRoots: [root]).path == modules.path)
        // The plain rules, used for every other target, still refuse it.
        #expect(throws: PathSafetyError.self) { try safety.validate(modules) }
        let desktop = t.path("home/Desktop")
        for (path, roots) in [
            ("home/Desktop/app", [desktop]), ("home/Desktop/app/src", [root]), ("home/Desktop/app/node_modules/p", [root]),
            ("home/Desktop/node_modules", [desktop]), ("home/Desktop/app2/node_modules", [root]),
            ("home/Desktop/app/node_modules", [modules]), ("home/Desktop/app/node_modules", [home]),
            ("home/Pictures/app/node_modules", [t.path("home/Pictures/app")]), ("home/.ssh/app/node_modules", [t.path("home/.ssh/app")]),
            ("home/Library/Mail/app/node_modules", [t.path("home/Library/Mail/app")]),
        ] {
            #expect(throws: PathSafetyError.self, "\(path)") { try safety.validateBuildFolder(t.path(path), projectRoots: roots) }
        }
    }

    @Test func symlinksAreStillRefused() throws {
        let safety = PathSafety(home: home, fs: fs)
        let root = try t.dir("home/Desktop/app")
        let precious = try t.dir("home/Documents/precious")
        let link = root.appendingPathComponent("node_modules")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: precious)
        #expect(throws: PathSafetyError.self) { try safety.validateBuildFolder(link, projectRoots: [root]) }
    }

    @Test func folderNamesCoverEveryKind() {
        let names = ArtifactKind.allCases.map { $0 == .pythonVenv ? ".venv" : $0.displayName }
        #expect(Set(names).union(["venv"]) == ArtifactKind.folderNames)
    }
}

private final class Roots: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [URL]
    init(_ value: [URL]) { stored = value }
    var value: [URL] {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
