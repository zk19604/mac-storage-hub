import Foundation
import Testing
@testable import StorageHubCore

struct AppGrouperTests {
    let chrome = "/Applications/Google Chrome.app"
    var chromeMain: String { "\(chrome)/Contents/MacOS/Google Chrome" }
    var chromeRenderer: String {
        "\(chrome)/Contents/Frameworks/Google Chrome Framework.framework/Versions/131.0/Helpers/"
            + "Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)"
    }
    var chromeGPU: String {
        "\(chrome)/Contents/Frameworks/Google Chrome Framework.framework/Versions/131.0/Helpers/"
            + "Google Chrome Helper (GPU).app/Contents/MacOS/Google Chrome Helper (GPU)"
    }

    @Test func appBundlesListsOutermostFirst() {
        #expect(AppGrouper.appBundles(in: chromeRenderer) == [
            chrome,
            "\(chrome)/Contents/Frameworks/Google Chrome Framework.framework/Versions/131.0/Helpers/Google Chrome Helper (Renderer).app",
        ])
        #expect(AppGrouper.appBundles(in: "/usr/bin/python3").isEmpty)
    }

    @Test func nestedChromeHelpersRollUpToChrome() throws {
        let groups = AppGrouper.group([
            entry(1, path: chromeMain, footprint: 300 * mb, cpu: 2),
            entry(2, path: chromeRenderer, footprint: 500 * mb, cpu: 10),
            entry(3, path: chromeGPU, footprint: 200 * mb, cpu: 5),
        ], activity: [AppActivity(pid: 1, bundleID: "com.google.Chrome", name: "Google Chrome", bundlePath: chrome,
                                  launchDate: t0, policy: .regular)])
        #expect(groups.count == 1)
        let g = try #require(groups.first)
        #expect(g.displayName == "Google Chrome")
        #expect(g.bundleID == "com.google.Chrome")
        #expect(g.kind == .app)
        #expect(g.processCount == 3)
        #expect(g.footprintBytes == 1000 * mb)
        #expect(g.cpuPercent == 17)
        #expect(g.appPID == 1)
        #expect(g.isRegularApp)
        #expect(g.processes.first?.pid == 2, "children sorted by footprint")
    }

    @Test func helpersGroupEvenWhenTheAppIsUnknownToTheWindowServer() throws {
        let groups = AppGrouper.group([entry(2, path: chromeRenderer), entry(3, path: chromeGPU)], activity: [])
        let g = try #require(groups.first)
        #expect(groups.count == 1)
        #expect(g.displayName == "Google Chrome")
        #expect(!g.isRegularApp)
        #expect(g.appPID == nil)
    }

    @Test func nestedRegularAppGetsItsOwnRow() {
        let xcode = "/Applications/Xcode.app"
        let simulator = "\(xcode)/Contents/Developer/Applications/Simulator.app"
        let groups = AppGrouper.group([
            entry(1, path: "\(xcode)/Contents/MacOS/Xcode"),
            entry(2, path: "\(simulator)/Contents/MacOS/Simulator"),
            entry(3, path: "\(xcode)/Contents/Developer/usr/bin/clang"),
        ], activity: [
            AppActivity(pid: 1, bundleID: "com.apple.dt.Xcode", name: "Xcode", bundlePath: xcode, launchDate: t0),
            AppActivity(pid: 2, bundleID: "com.apple.iphonesimulator", name: "Simulator", bundlePath: simulator, launchDate: t0),
        ])
        #expect(Set(groups.map(\.displayName)) == ["Xcode", "Simulator"])
        #expect(groups.first { $0.displayName == "Xcode" }?.processCount == 2)
    }

    @Test func nonAppProcessesGroupByExecutableName() {
        let groups = AppGrouper.group([
            entry(10, path: "/opt/homebrew/bin/node", footprint: 100),
            entry(11, path: "/Users/x/.nvm/versions/node/v20/bin/node", footprint: 50),
            entry(12, path: "/usr/sbin/cfprefsd", footprint: 10),
            entry(13, path: nil, name: "mystery", footprint: 5),
        ], activity: [])
        #expect(groups.map(\.id) == ["exe:node", "exe:cfprefsd", "exe:mystery"])
        #expect(groups.allSatisfy { $0.kind == .background && !$0.isRegularApp })
        #expect(groups[0].processCount == 2)
    }

    @Test func versionNamedExecutablesUseTheirToolFolder() {
        let groups = AppGrouper.group([
            entry(20, path: "/Users/x/.local/share/claude/versions/2.1.310"),
            entry(21, path: "/Users/x/.local/share/claude/versions/2.1.309"),
            entry(22, path: "/opt/tool/v18.2.0/bin/18.2.0"),
            entry(23, path: nil, name: "1.0"),
        ], activity: [])
        #expect(Set(groups.map(\.id)) == ["exe:claude", "exe:tool", "exe:1.0"])
        #expect(groups.first { $0.id == "exe:claude" }?.displayName == "claude")
        #expect(groups.first { $0.id == "exe:claude" }?.processCount == 2)
    }

    @Test func bundleMatchingIgnoresCaseAndTrailingSlash() {
        let groups = AppGrouper.group(
            [entry(1, path: "/Applications/Slack.app/Contents/MacOS/Slack")],
            activity: [AppActivity(pid: 1, bundleID: "com.tinyspeck.slackmacgap", name: "Slack",
                                   bundlePath: "/applications/slack.app/", launchDate: t0)])
        #expect(groups.first?.bundleID == "com.tinyspeck.slackmacgap")
    }

    @Test func frontmostAndLastActivatedComeFromActivity() {
        let used = t0.addingTimeInterval(-3600)
        let groups = AppGrouper.group(
            [entry(1, path: "/Applications/Notes.app/Contents/MacOS/Notes")],
            activity: [AppActivity(pid: 1, bundleID: "com.apple.Notes", name: "Notes", bundlePath: "/Applications/Notes.app",
                                   launchDate: t0, isFrontmost: true, lastActivated: used)])
        #expect(groups.first?.isFrontmost == true)
        #expect(groups.first?.lastFrontmost == used)
    }

    @Test func groupsSortByFootprint() {
        let groups = AppGrouper.group([
            entry(1, path: "/Applications/A.app/Contents/MacOS/A", footprint: 1),
            entry(2, path: "/Applications/B.app/Contents/MacOS/B", footprint: 3),
            entry(3, path: "/bin/zsh", footprint: 2),
        ], activity: [])
        #expect(groups.map(\.displayName) == ["B", "zsh", "A"])
    }
}
