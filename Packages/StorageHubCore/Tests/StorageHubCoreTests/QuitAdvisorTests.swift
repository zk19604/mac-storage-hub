import Foundation
import Testing
@testable import StorageHubCore

private let hour: TimeInterval = 3600
private let day: TimeInterval = 86_400

private func app(_ name: String = "Slack", bundleID: String? = "com.tinyspeck.slackmacgap", footprint: UInt64 = 1_843 * mb,
                 uptime: TimeInterval = 6 * day, idle: TimeInterval? = 2 * day, regular: Bool = true,
                 frontmost: Bool = false, path: String? = nil, stats: GroupStats = GroupStats(observedSeconds: 600)) -> ProcessGroup {
    ProcessGroup(
        id: "/applications/\(name.lowercased()).app", kind: .app, displayName: name, bundleID: bundleID,
        bundlePath: path ?? "/Applications/\(name).app", appPID: 10, launchDate: t0.addingTimeInterval(-uptime),
        footprintBytes: footprint, cpuPercent: stats.recentCPUPercent, processes: [],
        startDate: t0.addingTimeInterval(-uptime), lastFrontmost: idle.map { t0.addingTimeInterval(-$0) },
        isRegularApp: regular, isFrontmost: frontmost, stats: stats)
}

private let context = QuitContext(now: t0, selfBundleID: "com.storagehub.app", neverSuggest: ["com.never.me"])

struct QuitAdvisorTests {
    @Test func typicalMemoryHogGetsAHumanReason() throws {
        let s = try #require(QuitAdvisor.evaluate(app(), context: context))
        #expect(s.reason == "Slack: 1.8 GB, open 6 days, unused for 2 days")
        // memory 2 (500 MB, 1 GB) + idle 2 (2 h, 1 d) + uptime 2 (1 d, 3 d) + low CPU 1
        #expect(s.score == 7)
        #expect(s.reclaimableBytes == 1_843 * mb)
        #expect(!s.isRunaway)
    }

    // MARK: Eligibility, one rule per case

    struct EligibilityCase: CustomTestStringConvertible, Sendable {
        let label: String
        let group: ProcessGroup
        let expected: QuitIneligibility
        var testDescription: String { label }
    }

    static let eligibilityCases: [EligibilityCase] = [
        .init(label: "background helper", group: app(regular: false), expected: .notRegularApp),
        .init(label: "frontmost", group: app(frontmost: true), expected: .frontmost),
        .init(label: "StorageHub itself", group: app("StorageHub", bundleID: "com.storagehub.app"), expected: .isSelf),
        .init(label: "Finder", group: app("Finder", bundleID: "com.apple.finder", path: "/System/Library/CoreServices/Finder.app"), expected: .protected),
        .init(label: "Dock by bundle id", group: app("Dock", bundleID: "com.apple.dock", path: "/System/Library/CoreServices/Dock.app"), expected: .protected),
        .init(label: "loginwindow by identity", group: app("loginwindow", bundleID: "com.apple.loginwindow", path: "/System/Library/CoreServices/loginwindow.app"), expected: .protected),
        .init(label: "never-suggest list", group: app("Never", bundleID: "com.never.me"), expected: .userExcluded),
    ]

    @Test(arguments: eligibilityCases)
    func ineligibleAppsAreNeverSuggested(_ c: EligibilityCase) {
        #expect(QuitAdvisor.ineligibility(c.group, context: context, config: .init()) == c.expected)
        #expect(QuitAdvisor.evaluate(c.group, context: context) == nil)
    }

    @Test func neverSuggestFallsBackToGroupIDWithoutABundleID() {
        let g = app("NoID", bundleID: nil)
        let ctx = QuitContext(now: t0, selfBundleID: nil, neverSuggest: [g.id])
        #expect(QuitAdvisor.evaluate(g, context: ctx) == nil)
    }

    // MARK: Thresholds, one step per case

    /// Base: idle 3 h (1 point), uptime 3 h (0), no CPU observation (0). Score threshold off so only steps count.
    private func score(footprint: UInt64 = 600 * mb, idle: TimeInterval = 3 * hour, uptime: TimeInterval = 3 * hour,
                       stats: GroupStats = GroupStats()) -> Int? {
        var config = QuitAdvisorConfig()
        config.minimumScore = 0
        return QuitAdvisor.evaluate(app(footprint: footprint, uptime: uptime, idle: idle, stats: stats),
                                    context: context, config: config)?.score
    }

    @Test(arguments: [(499 * mb, nil), (500 * mb, 2), (1 * gb, 3), (2 * gb, 4), (8 * gb, 4)] as [(UInt64, Int?)])
    func memorySteps(_ footprint: UInt64, _ expected: Int?) {
        #expect(score(footprint: footprint) == expected)
    }

    @Test(arguments: [(119 * 60.0, nil), (2 * hour, 2), (day, 3), (3 * day, 4)] as [(TimeInterval, Int?)])
    func idleSteps(_ idle: TimeInterval, _ expected: Int?) {
        #expect(score(idle: idle, uptime: 4 * day) .map { $0 - 2 } == expected, "uptime adds a constant 2")
    }

    @Test(arguments: [(23 * hour, 2), (day, 3), (3 * day, 4)] as [(TimeInterval, Int)])
    func uptimeSteps(_ uptime: TimeInterval, _ expected: Int) {
        #expect(score(idle: 3 * hour, uptime: uptime) == expected)
    }

    @Test func lowCPUAddsAPointOnlyOnceObserved() {
        #expect(score() == 2)
        #expect(score(stats: GroupStats(recentCPUPercent: 0.2, observedSeconds: 60)) == 3)
        #expect(score(stats: GroupStats(recentCPUPercent: 5, observedSeconds: 60)) == 2)
    }

    @Test func belowMinimumScoreIsNotSuggested() {
        // 600 MB (1) + idle 3 h (1) = 2 < 3
        #expect(QuitAdvisor.evaluate(app(footprint: 600 * mb, uptime: 3 * hour, idle: 3 * hour, stats: GroupStats()),
                                     context: context) == nil)
        // A quiet app tips it over.
        #expect(QuitAdvisor.evaluate(app(footprint: 600 * mb, uptime: 3 * hour, idle: 3 * hour,
                                         stats: GroupStats(recentCPUPercent: 0, observedSeconds: 300)),
                                     context: context) != nil)
    }

    @Test func userGatesOverrideTheDefaults() {
        var config = QuitAdvisorConfig()
        config.minimumFootprint = 2 * gb
        #expect(QuitAdvisor.evaluate(app(footprint: 1_843 * mb), context: context, config: config) == nil)
        config = QuitAdvisorConfig()
        config.minimumIdle = 3 * day
        #expect(QuitAdvisor.evaluate(app(idle: 2 * day), context: context, config: config) == nil)
        #expect(QuitAdvisor.evaluate(app(idle: 4 * day), context: context, config: config) != nil)
    }

    @Test func recentlyUsedBigAppIsNotSuggested() {
        #expect(QuitAdvisor.evaluate(app(footprint: 6 * gb, idle: 10 * 60), context: context) == nil)
    }

    @Test func unknownLastUseDoesNotAuthorizeSuggestion() {
        let ctx = QuitContext(now: t0, selfBundleID: nil, trackingSince: t0.addingTimeInterval(-day))
        #expect(QuitAdvisor.evaluate(app(idle: nil), context: ctx) == nil)
    }

    @Test func launchDateDoesNotProveLastUse() {
        let ctx = QuitContext(now: t0, selfBundleID: nil, trackingSince: t0.addingTimeInterval(-10 * day))
        #expect(QuitAdvisor.evaluate(app(uptime: 2 * day, idle: nil), context: ctx) == nil)
    }

    // MARK: Runaway

    @Test func runawayIsFlaggedEvenWithLittleMemory() throws {
        let busy = GroupStats(recentCPUPercent: 92, observedSeconds: 400, backgroundSeconds: 400, sustainedHighCPUSeconds: 400)
        let s = try #require(QuitAdvisor.evaluate(app(footprint: 200 * mb, idle: 10 * 60, stats: busy), context: context))
        #expect(s.isRunaway)
        #expect(s.reason.contains("92% CPU for 6 minutes in the background"))
    }

    @Test(arguments: [
        GroupStats(recentCPUPercent: 79, observedSeconds: 400, backgroundSeconds: 400, sustainedHighCPUSeconds: 400),
        GroupStats(recentCPUPercent: 95, observedSeconds: 200, backgroundSeconds: 200),
        GroupStats(recentCPUPercent: 95, observedSeconds: 400, backgroundSeconds: 100),
    ])
    func notRunawayBelowThresholdOrDuration(_ stats: GroupStats) {
        #expect(QuitAdvisor.evaluate(app(footprint: 200 * mb, idle: 10 * 60, stats: stats), context: context) == nil)
    }

    @Test func runawayStillRespectsEligibility() {
        let busy = GroupStats(recentCPUPercent: 300, observedSeconds: 900, backgroundSeconds: 900, sustainedHighCPUSeconds: 900)
        #expect(QuitAdvisor.evaluate(app(regular: false, stats: busy), context: context) == nil)
    }

    @Test func suggestionsSortByScoreThenSize() {
        let groups = [
            app("Small", bundleID: "a", footprint: 600 * mb, uptime: 4 * day, idle: 4 * day),
            app("Big", bundleID: "b", footprint: 3 * gb, uptime: 4 * day, idle: 4 * day),
            app("Recent", bundleID: "c", footprint: 3 * gb, idle: 60),
        ]
        #expect(QuitAdvisor.suggestions(for: groups, context: context).map(\.displayName) == ["Big", "Small"])
    }
}

struct SamplingPolicyTests {
    @Test(arguments: [
        (PowerConditions(uiVisible: true), SamplingMode.active),
        (PowerConditions(uiVisible: true, lowPowerMode: true, onBattery: true), .active),
        (PowerConditions(uiVisible: false), .background),
        (PowerConditions(uiVisible: false, onBattery: true), .batterySaver),
        (PowerConditions(uiVisible: false, lowPowerMode: true), .batterySaver),
    ])
    func modeSelection(_ conditions: PowerConditions, _ expected: SamplingMode) {
        #expect(SamplingPolicy().mode(for: conditions) == expected)
    }

    @Test func batteryIsIgnoredWhenSaverIsOff() {
        var policy = SamplingPolicy()
        policy.saveBatteryWhenUnplugged = false
        #expect(policy.mode(for: PowerConditions(uiVisible: false, onBattery: true)) == .background)
        #expect(policy.mode(for: PowerConditions(uiVisible: false, lowPowerMode: true)) == .batterySaver)
    }

    @Test func backgroundMonitoringOffMeansNoTimer() {
        var policy = SamplingPolicy()
        policy.monitorInBackground = false
        #expect(policy.mode(for: PowerConditions(uiVisible: false)) == .paused)
        #expect(policy.interval(for: .paused) == nil)
        #expect(policy.mode(for: PowerConditions(uiVisible: true)) == .active)
    }

    @Test func intervalsGetLongerAsModesGetQuieter() throws {
        let policy = SamplingPolicy()
        let active = try #require(policy.interval(for: .active))
        let background = try #require(policy.interval(for: .background))
        let saver = try #require(policy.interval(for: .batterySaver))
        #expect(active == 3)
        #expect(active < background && background <= saver)
    }

    @Test func batterySaverIsNeverFasterThanBackground() {
        var policy = SamplingPolicy()
        policy.backgroundInterval = 300
        #expect(policy.interval(for: .batterySaver) == 300)
    }
}

struct DurationFormatTests {
    @Test(arguments: [(30.0, "<1m"), (45 * 60, "45m"), (3 * hour + 12 * 60, "3h 12m"), (2 * hour, "2h"),
                      (6 * day + 4 * hour, "6d 4h"), (2 * day, "2d")] as [(TimeInterval, String)])
    func compact(_ seconds: TimeInterval, _ expected: String) {
        #expect(DurationFormat.compact(seconds) == expected)
    }

    @Test func words() {
        #expect(DurationFormat.words(60) == "1 minute")
        #expect(DurationFormat.words(2 * hour + 59 * 60) == "2 hours")
        #expect(DurationFormat.words(day) == "1 day")
        #expect(DurationFormat.ago(10) == "just now")
        #expect(DurationFormat.ago(2 * hour) == "2h ago")
    }
}
