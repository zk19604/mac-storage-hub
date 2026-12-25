import Foundation
import Testing
@testable import StorageHubCore

/// Selected size must equal what the preview will clean, and the extra space hogs found on a real Mac are covered.
struct ToolFallbackTests {
    private func rig() throws -> (TempDir, URL, URL, FakeProcessRunner, Cleaner) {
        let t = try TempDir()
        let home = try t.dir("home")
        let trash = try t.dir("fake-trash")
        let fs = LocalFileSystem(trashHandler: { url in
            let dest = trash.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: dest)
            return dest
        })
        let runner = FakeProcessRunner()
        runner.refuseCleanup = "Tool cleanup is disabled"
        let cleaner = Cleaner(fs: fs, runner: runner, safety: PathSafety(home: home, fs: fs),
                              log: CleanLog(url: t.path("log/clean-log.jsonl")), disk: nil,
                              running: NoRunningProcesses(), remeasure: { _ in nil })
        return (t, home, trash, runner, cleaner)
    }

    private func npmLike(_ cache: URL, fallback: Bool) -> CleanupTarget {
        CleanupTarget(id: "npm_cache", name: "npm cache", category: .javascript, risk: .safe, explanation: "",
                      detection: .paths([cache]),
                      cleanAction: .command(CommandSpec("npm", ["cache", "clean", "--force"]), fallbackDeletesPaths: fallback))
    }

    @Test func refusedToolCleanupFallsBackToTrashingThePreviewedFolderContents() async throws {
        let (t, home, trash, runner, cleaner) = try rig()
        let cache = try t.dir("home/.npm/_cacache")
        try t.file("home/.npm/_cacache/index-v5/a", bytes: 4_000)
        try t.file("home/.npm/_cacache/content-v2/b", bytes: 8_000)
        let target = npmLike(cache, fallback: true)
        let scans = Dictionary(uniqueKeysWithValues: await StorageScanner(fs: LocalFileSystem(), runner: runner, home: home)
            .scan([target]).map { ($0.id, $0) })
        let plan = await cleaner.makePlan(targets: [target], scans: scans, artifacts: [],
                                          selection: CleanSelection(targetIDs: ["npm_cache"], artifactIDs: []), policy: .init())
        #expect(!plan.items.isEmpty)
        #expect(plan.items.allSatisfy { $0.refusal == nil }, "\(plan.items.map(\.refusal))")
        #expect(plan.items.allSatisfy { if case .command = $0.action { false } else { true } })
        #expect(plan.items.allSatisfy { $0.method == .trash })
        #expect(plan.estimatedBytes > 0)

        let report = await cleaner.execute(plan, dryRun: false)
        #expect(report.results.allSatisfy { $0.outcome == .succeeded }, "\(report.results.map(\.outcome))")
        #expect(FileManager.default.fileExists(atPath: cache.path), "the cache folder itself stays")
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: cache.path)) ?? ["x"]).isEmpty)
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: trash.path)) ?? []).count == 2)
        #expect(!runner.calls.contains { $0.executable == "npm" && $0.arguments.first == "cache" && $0.arguments.contains("clean") })
    }

    @Test func refusedToolCleanupWithoutFallbackIsNotCleanableAndNotCounted() throws {
        let (t, _, _, runner, _) = try rig()
        let cache = try t.dir("home/Library/Caches/Homebrew")
        let noFallback = CleanupTarget(id: "pnpm_store", name: "pnpm", category: .javascript, risk: .safe, explanation: "",
                                       detection: .paths([cache]),
                                       cleanAction: .command(CommandSpec("pnpm", ["store", "prune"]), fallbackDeletesPaths: false))
        #expect(!Cleaner.canClean(noFallback, runner: runner))
        #expect(Cleaner.canClean(npmLike(cache, fallback: true), runner: runner))
        runner.refuseCleanup = nil
        #expect(Cleaner.canClean(noFallback, runner: runner))
        let report = CleanupTarget(id: "r", name: "r", category: .system, risk: .manual, explanation: "",
                                   detection: .paths([cache]), cleanAction: .none)
        #expect(!Cleaner.canClean(report, runner: runner))
    }

    @Test func onlyExactBoundCommandsMayRunAsCleanup() {
        let live = LocalProcessRunner()
        for spec in ToolCleanupPolicy.boundCommands { #expect(live.cleanupUnavailableReason(for: spec) == nil, "\(spec.display)") }
        #expect(live.cleanupUnavailableReason(for: CommandSpec("npm", ["cache", "clean", "--force"])) != nil)
        #expect(live.cleanupUnavailableReason(for: CommandSpec("xcrun", ["simctl", "runtime", "delete", "all"])) != nil)
        #expect(live.cleanupUnavailableReason(for: CommandSpec("xcrun", ["simctl", "runtime", "delete", "--notUsedSinceDays", "0"])) != nil)
        #expect(Set(ToolCleanupPolicy.boundCommands.map(\.display)) == [
            "xcrun simctl delete unavailable", "xcrun simctl runtime delete --notUsedSinceDays 30"])
    }

    @Test func homebrewCacheFallsBackToItsOwnFolder() throws {
        let brew = try #require(TargetRegistry.staticTargets(.init(home: URL(fileURLWithPath: "/Users/u"), env: [:]))
            .first { $0.id == "homebrew_cleanup" })
        guard case .command(_, let fallback) = brew.cleanAction else { Issue.record("not a command"); return }
        #expect(fallback)
    }
}

struct SimulatorRuntimeParserTests {
    private let now = ISO8601DateFormatter().date(from: "2026-12-15T12:00:00Z")!
    private let json = """
    {
      "A": {"identifier": "15F8F5B8-0B4B-4D2D-BACE-6CF92830A180", "version": "26.5", "runtimeIdentifier": "com.apple.CoreSimulator.SimRuntime.iOS-26-5",
            "sizeBytes": 8494282293, "lastUsedAt": "2026-07-30T17:02:50Z", "deletable": true, "state": "Ready"},
      "B": {"identifier": "B", "version": "18.0", "runtimeIdentifier": "com.apple.CoreSimulator.SimRuntime.iOS-18-0",
            "sizeBytes": 7000000000, "lastUsedAt": "2026-12-14T09:00:00Z", "deletable": true},
      "C": {"identifier": "C", "version": "17.0", "runtimeIdentifier": "com.apple.CoreSimulator.SimRuntime.watchOS-17-0",
            "sizeBytes": 3000000000, "lastUsedAt": "2025-01-01T00:00:00Z", "deletable": false},
      "D": {"identifier": "D", "version": "17.2", "runtimeIdentifier": "com.apple.CoreSimulator.SimRuntime.tvOS-17-2",
            "sizeBytes": 2000000000, "lastUsedAt": "2025-06-01T00:00:00Z", "deletable": true}
    }
    """

    @Test func countsOnlyDeletableRuntimesUnusedForThirtyDays() throws {
        let parsed = try #require(OutputParser.simctlRuntimes(unusedForDays: 30).parse(json, now: now))
        #expect(parsed.bytes == Int64(10_494_282_293))
        let detail = try #require(parsed.detail)
        #expect(detail.contains("iOS 26.5") && detail.contains("tvOS 17.2") && !detail.contains("18.0") && !detail.contains("watchOS"))
    }

    @Test func noneUnusedIsZeroNotAnError() throws {
        let parsed = try #require(OutputParser.simctlRuntimes(unusedForDays: 30).parse("{}", now: now))
        #expect(parsed.bytes == 0)
    }

    @Test func malformedOrHostileOutputIsRejectedOrBounded() {
        let parser = OutputParser.simctlRuntimes(unusedForDays: 30)
        #expect(parser.parse("not json", now: now) == nil)
        #expect(parser.parse("[1,2]", now: now) == nil)
        let huge = #"{"A": {"version": "1\#u{202E}\#n\#(String(repeating: "x", count: 500))", "runtimeIdentifier": "x", "sizeBytes": -5, "lastUsedAt": "2020-01-01T00:00:00Z", "deletable": true}}"#
        let parsed = parser.parse(huge, now: now)
        #expect((parsed?.bytes ?? 0) >= 0)
        #expect((parsed?.detail ?? "").count <= 200 && !(parsed?.detail ?? "").contains("\n"))
    }
}

struct SpaceHogTargetTests {
    private let home = URL(fileURLWithPath: "/Users/u")
    private var targets: [CleanupTarget] { TargetRegistry.staticTargets(.init(home: home, env: [:])) }
    private func paths(_ id: String) -> [String] {
        guard let target = targets.first(where: { $0.id == id }) else { return [] }
        switch target.detection {
        case .paths(let urls): return urls.map(\.path)
        case .command(_, _, let fallback): return fallback.map(\.path)
        case .matching(let dir, _, _): return [dir.path]
        }
    }

    @Test func newTargetsExistWithTheRightTier() {
        let byID = Dictionary(uniqueKeysWithValues: targets.map { ($0.id, $0) })
        for (id, risk) in [("huggingface_hub", RiskTier.review), ("chrome_on_device_model", .review), ("vscode_caches", .safe),
                           ("cursor_caches", .safe), ("aerial_wallpapers", .review), ("simulator_runtimes_unused", .review)] {
            #expect(byID[id]?.risk == risk, "\(id)")
        }
    }

    @Test func huggingFaceTouchesOnlyTheHubNeverTokens() {
        #expect(paths("huggingface_hub") == ["/Users/u/.cache/huggingface/hub"])
        let custom = TargetRegistry.staticTargets(.init(home: home, env: ["HF_HOME": "/Volumes/x/hf"]))
            .first { $0.id == "huggingface_hub" }
        if case .paths(let urls)? = custom?.detection { #expect(urls.map(\.path) == ["/Volumes/x/hf/hub"]) }
        else { Issue.record("expected paths") }
    }

    @Test func editorCachesAreCacheFoldersOnlyNotSettingsOrExtensions() {
        let all = paths("vscode_caches") + paths("cursor_caches")
        #expect(all.contains("/Users/u/Library/Application Support/Code/CachedExtensionVSIXs"))
        #expect(all.contains("/Users/u/Library/Application Support/Cursor/Cache"))
        let forbidden = ["User", "extensions", "Backups", "globalStorage", "workspaceStorage"]
        #expect(!all.contains { path in forbidden.contains { path.hasSuffix("/" + $0) } })
    }

    @Test func chromeModelAndWallpapersPaths() {
        let chrome = "/Users/u/Library/Application Support/Google/Chrome/"
        // Current Chrome keeps its on-device models under these names; the old one alone matched nothing.
        #expect(paths("chrome_on_device_model") == ["OptGuideOnDeviceModel", "OptGuideOnDeviceClassifierModel",
                                                    "optimization_guide_model_store"].map { chrome + $0 })
        #expect(Set(paths("chrome_components")) == Set(["component_crx_cache", "screen_ai", "SODALanguagePacks",
                                                         "WasmTtsEngine"].map { chrome + $0 }))
        #expect(targets.first { $0.id == "chrome_components" }?.runningGuard == "Google Chrome")
        #expect(paths("aerial_wallpapers") == ["/Users/u/Library/Application Support/com.apple.wallpaper/aerials/videos"])
    }

    @Test func npxCacheIsCoveredSeparatelyFromTheNpmCache() {
        #expect(paths("npx_cache") == ["/Users/u/.npm/_npx"])
        #expect(targets.first { $0.id == "npx_cache" }?.risk == .safe)
    }

    @Test func chromeProfileCachesCoverEveryProfileButNeverProfileData() throws {
        let t = try TempDir()
        let home = try t.dir("home")
        let chrome = "home/Library/Application Support/Google/Chrome/"
        for profile in ["Default", "Profile 1", "Profile 22", "Guest Profile"] {
            try t.file(chrome + profile + "/Service Worker/CacheStorage/abc/data", bytes: 10)
            try t.file(chrome + profile + "/Code Cache/js/x", bytes: 10)
            try t.file(chrome + profile + "/History", bytes: 10)
        }
        try t.file(chrome + "Profile 1/GPUCache/data_0", bytes: 10)
        try t.dir(chrome + "Crashpad")
        let target = try #require(TargetRegistry.chromeProfileCacheTargets(context: .init(home: home, env: [:]),
                                                                           fs: LocalFileSystem()).first)
        #expect(target.id == "chrome_profile_caches" && target.risk == .review && target.runningGuard == "Google Chrome")
        guard case .paths(let urls) = target.detection else { Issue.record("expected paths"); return }
        let relative = Set(urls.map { $0.path.replacingOccurrences(of: t.path(chrome).path + "/", with: "") })
        #expect(relative.contains("Profile 22/Service Worker/CacheStorage"))
        #expect(relative.contains("Profile 1/GPUCache"))
        #expect(relative.contains("Default/Code Cache"))
        #expect(relative.count == 9)
        #expect(!relative.contains { $0.hasSuffix("History") || $0.hasPrefix("Crashpad") })
    }

    @Test func noChromeGivesNoProfileTarget() throws {
        let t = try TempDir()
        #expect(TargetRegistry.chromeProfileCacheTargets(context: .init(home: t.url, env: [:]), fs: LocalFileSystem()).isEmpty)
    }

    @Test func otherAppContainersAreReportedOnlyWhenAllowed() {
        let ids = Dictionary(uniqueKeysWithValues: TargetRegistry.containerTargets(.init(home: home, env: [:])).map { ($0.id, $0) })
        let disk = ids["docker_disk_image"]
        #expect(disk?.risk == .manual)
        if case .paths(let urls)? = disk?.detection {
            #expect(urls.map(\.path) == ["/Users/u/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw"])
        } else { Issue.record("expected paths") }
        let aerial = ids["aerial_wallpaper_downloads"]
        #expect(aerial?.risk == .review)
        if case .paths(let urls)? = aerial?.detection {
            #expect(urls.map(\.path) == ["/Users/u/Library/Containers/com.apple.wallpaper.extension.aerials/Data/tmp"])
        } else { Issue.record("expected paths") }
        // Neither is in the always-on registry: listing another app's container can raise a macOS privacy prompt.
        #expect(!targets.contains { ids[$0.id] != nil })
    }

    @Test func downloadsInstallersPickOnlyInstallersAndNeverFollowLinks() throws {
        let t = try TempDir()
        let home = try t.dir("home")
        try t.file("home/Downloads/Openscreen.dmg", bytes: 10)
        try t.file("home/Downloads/Openscreen (1).dmg", bytes: 10)
        try t.file("home/Downloads/tool.pkg", bytes: 10)
        try t.dir("home/Downloads/RSCode.app/Contents")
        try t.file("home/Downloads/Xcode.xip", bytes: 10)
        try t.file("home/Downloads/thesis.pdf", bytes: 10)
        try t.file("home/Downloads/photos.zip", bytes: 10)
        try t.file("home/Downloads/.hidden.dmg", bytes: 10)
        let outside = try t.file("elsewhere/real.dmg", bytes: 10)
        try t.symlink("home/Downloads/link.dmg", to: outside)
        let target = try #require(TargetRegistry.downloadsTargets(context: .init(home: home, env: [:]), fs: LocalFileSystem()).first)
        #expect(target.id == "downloads_installers" && target.risk == .review)
        guard case .paths(let urls) = target.detection else { Issue.record("expected paths"); return }
        #expect(Set(urls.map(\.lastPathComponent)) == ["Openscreen.dmg", "Openscreen (1).dmg", "tool.pkg", "RSCode.app", "Xcode.xip"])
        guard case .deletePaths(.itself, false) = target.cleanAction else { Issue.record("expected Trash of each item"); return }
    }

    @Test func emptyDownloadsGivesNoTarget() throws {
        let t = try TempDir()
        let home = try t.dir("home")
        try t.file("home/Downloads/notes.txt")
        #expect(TargetRegistry.downloadsTargets(context: .init(home: home, env: [:]), fs: LocalFileSystem()).isEmpty)
    }
}
