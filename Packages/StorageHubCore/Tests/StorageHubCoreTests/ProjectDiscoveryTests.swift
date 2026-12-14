import Foundation
import Testing
@testable import StorageHubCore

struct ProjectDiscoveryTests {
    private func discover(_ home: URL, tracked: [URL] = [], skipProtected: Bool = false,
                          maxProjects: Int = 500, maxDirectories: Int = 20_000) async -> ProjectDiscoveryResult {
        await ProjectDiscovery(fs: LocalFileSystem(), clock: FixedWallClock(t0), home: home)
            .discover(ProjectDiscoveryConfig(trackedRoots: tracked, skipProtected: skipProtected,
                                             maxProjects: maxProjects, maxDirectories: maxDirectories))
    }

    @Test func findsProjectsOfEachKindAnywhereUnderHome() async throws {
        let t = try TempDir(); let home = try t.dir("home")
        try t.file("home/Desktop/web/package.json")
        try t.file("home/Desktop/web/packages/ui/package.json")        // monorepo member: part of "web"
        try t.file("home/Documents/school/rusty/Cargo.toml")
        try t.file("home/work/api/pyproject.toml")
        try t.file("home/work/ios/App.xcodeproj/project.pbxproj")
        try t.file("home/work/tool/Package.swift")
        try t.file("home/work/svc/go.mod")
        try t.dir("home/notes/.git")
        try t.file("home/Pictures/not-a-project.txt")
        let found = await discover(home).projects
        let names = Set(found.map(\.name))
        #expect(names == ["web", "rusty", "api", "ios", "tool", "svc", "notes"], "\(names)")
        #expect(found.first { $0.name == "web" }?.kinds.contains(.node) == true)
        #expect(found.first { $0.name == "rusty" }?.kinds.contains(.rust) == true)
        #expect(found.first { $0.name == "ios" }?.kinds.contains(.xcode) == true)
        #expect(found.first { $0.name == "notes" }?.kinds == [.git])
    }

    @Test func marksProjectsInsideTrackedFoldersAsTracked() async throws {
        let t = try TempDir(); let home = try t.dir("home")
        let code = try t.dir("home/Code")
        try t.file("home/Code/a/package.json")
        try t.file("home/Code/deep/x/y/b/Cargo.toml")
        try t.file("home/Desktop/c/package.json")
        let found = await discover(home, tracked: [code]).projects
        #expect(found.first { $0.name == "a" }?.isTracked == true)
        #expect(found.first { $0.name == "b" }?.isTracked == true)
        #expect(found.first { $0.name == "c" }?.isTracked == false)
    }

    @Test func aTrackedFolderOutsideHomeIsSearchedToo() async throws {
        let t = try TempDir(); let home = try t.dir("home")
        let external = try t.dir("external/src")
        try t.file("external/src/p/package.json")
        let found = await discover(home, tracked: [external]).projects
        #expect(found.map(\.name) == ["p"])
        #expect(found.first?.isTracked == true)
    }

    @Test func skipsLibraryHiddenTrashAndDependencyFolders() async throws {
        let t = try TempDir(); let home = try t.dir("home")
        try t.file("home/Library/Application Support/x/package.json")
        try t.file("home/.Trash/old/package.json")
        try t.file("home/.config/thing/package.json")
        try t.file("home/Code/node_modules/left-pad/package.json")
        try t.file("home/Movies/Final Cut/Cargo.toml")
        try t.file("home/Code/real/package.json")
        #expect(await discover(home).projects.map(\.name) == ["real"])
    }

    @Test func homeItselfIsNeverAProjectEvenWithDotfilesRepo() async throws {
        let t = try TempDir(); let home = try t.dir("home")
        try t.dir("home/.git")
        try t.file("home/package.json")
        try t.file("home/Code/real/package.json")
        #expect(await discover(home).projects.map(\.name) == ["real"])
    }

    @Test func symlinksAreNeverFollowed() async throws {
        let t = try TempDir(); let home = try t.dir("home")
        let outside = try t.dir("outside")
        try t.file("outside/secret/package.json")
        try t.symlink("home/Code/link", to: outside)
        try t.symlink("home/Code/loop", to: home)
        try t.file("home/Code/real/package.json")
        #expect(await discover(home).projects.map(\.name) == ["real"])
    }

    @Test func protectedFoldersAreSkippedAndReportedWhenAsked() async throws {
        let t = try TempDir(); let home = try t.dir("home")
        try t.file("home/Desktop/a/package.json")
        try t.file("home/Documents/b/package.json")
        try t.file("home/Downloads/c/package.json")
        try t.file("home/Code/d/package.json")
        let result = await discover(home, skipProtected: true)
        #expect(result.projects.map(\.name) == ["d"])
        #expect(Set(result.skippedProtected.map(\.lastPathComponent)) == ["Desktop", "Documents", "Downloads"])
    }

    @Test func boundedByProjectAndDirectoryCaps() async throws {
        let t = try TempDir(); let home = try t.dir("home")
        for i in 0..<30 { try t.file("home/Code/p\(i)/package.json") }
        let capped = await discover(home, maxProjects: 10)
        #expect(capped.projects.count == 10 && capped.truncated)
        let walked = await discover(home, maxDirectories: 5)
        #expect(walked.truncated && walked.projects.count < 30)
    }

    @Test func newestActivityFirstAndUsesProjectFiles() async throws {
        let t = try TempDir(); let home = try t.dir("home")
        try t.file("home/Code/old/package.json", modified: t0.addingTimeInterval(-90 * 86_400))
        try t.file("home/Code/new/package.json", modified: t0.addingTimeInterval(-86_400))
        let found = await discover(home).projects
        #expect(found.map(\.name) == ["new", "old"])
        try #require(found.count == 2)
        #expect(found[0].lastActivity == t0.addingTimeInterval(-86_400))
        #expect(found[0].isActive(now: t0, staleDays: 30) && !found[1].isActive(now: t0, staleDays: 30))
    }

    @Test func suggestionsAreUntrackedAndAddingOneMakesItTracked() async throws {
        let t = try TempDir(); let home = try t.dir("home")
        try t.file("home/Desktop/mac-app/Package.swift")
        let first = await discover(home)
        let suggestion = try #require(first.suggestions.first)
        #expect(suggestion.name == "mac-app")
        let second = await discover(home, tracked: [suggestion.url])
        #expect(second.suggestions.isEmpty)
        #expect(second.tracked.map(\.name) == ["mac-app"])
    }

    @Test func hostileFolderNamesAreBoundedForDisplay() async throws {
        let t = try TempDir(); let home = try t.dir("home")
        let name = "\u{202E}evil\n" + String(repeating: "x", count: 200)
        try t.file("home/Code/\(name)/package.json")
        let p = try #require(await discover(home).projects.first)
        #expect(p.displayName.count <= 80 && !p.displayName.contains("\n") && !p.displayName.contains("\u{202E}"))
    }
}

struct ProjectRootsToAddTests {
    private let home = URL(fileURLWithPath: "/Users/u")
    private func project(_ path: String) -> DiscoveredProject {
        DiscoveredProject(url: URL(fileURLWithPath: path), kinds: [.node], lastActivity: t0, isTracked: false)
    }

    @Test func groupsThreeOrMoreSiblingsUnderTheirParent() {
        let s = ["/Users/u/Desktop/projects/a", "/Users/u/Desktop/projects/b", "/Users/u/Desktop/projects/c",
                 "/Users/u/Desktop/solo", "/Users/u/work/x"].map(project)
        let roots = ProjectDiscovery.rootsToAdd(for: s, home: home).map(\.path)
        #expect(roots == ["/Users/u/Desktop/projects", "/Users/u/Desktop/solo", "/Users/u/work/x"])
    }

    @Test func neverAddsHomeOrAProtectedFolderItself() {
        let s = ["/Users/u/a", "/Users/u/b", "/Users/u/c", "/Users/u/Desktop/d", "/Users/u/Desktop/e", "/Users/u/Desktop/f"].map(project)
        let roots = Set(ProjectDiscovery.rootsToAdd(for: s, home: home).map(\.path))
        #expect(!roots.contains("/Users/u") && !roots.contains("/Users/u/Desktop"))
        #expect(roots.count == 6)
    }

    @Test func boundedToTheScannerLimit() {
        let s = (0..<200).map { project("/Users/u/x\($0)/p") }
        #expect(ProjectDiscovery.rootsToAdd(for: s, home: home, limit: 64).count == 64)
    }
}
