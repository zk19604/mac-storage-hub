import AppKit
import Foundation
import Observation
import StorageHubCore

/// User preferences. Nothing secret lives here (secrets go in the Keychain).
@MainActor
@Observable
final class AppSettings {
    private enum Key {
        static let roots = "projectRoots"
        static let searchProtected = "searchProtectedFolders"
        static let scanDiscovered = "scanDiscoveredProjects"
        static let staleDays = "staleDays"
        static let dryRun = "dryRun"
        static let safePermanent = "safeTierPermanent"
        static let reviewPermanent = "reviewTierPermanent"
        static let onboarded = "onboardingCompleted"
        static let titleMode = "menuBarTitleMode"
        static let monitorInBackground = "monitorAppsInBackground"
        static let backgroundInterval = "appSampleIntervalSeconds"
        static let saveBattery = "slowSamplingOnBattery"
        static let suggestions = "quitSuggestionsEnabled"
        static let suggestMinMB = "quitSuggestMinMemoryMB"
        static let suggestMinIdleHours = "quitSuggestMinIdleHours"
        static let neverSuggest = "quitNeverSuggest"
        static let greeting = "greetingSettings"
        static let greetingStyle = "greetingStyle"
        static let greetingState = "greetingState"
        static let report = "reportSettings"
        static let reportState = "reportState"
        static let appearance = "appearance"
        static let temperatures = "showTemperatures"
        static let securityChecks = "securityChecksEnabled"
        static let dismissedFindings = "dismissedFindings"
        static let seenFindings = "seenFindings"
        static let batterySaver = "batterySaver"
        static let updateChecks = "updateChecksEnabled"
        static let lastUpdateCheck = "lastUpdateCheck"
        static let retention = "historyRetentionDays"
    }

    static let retentionOptions = [90, 180, 400]

    static let staleOptions = [14, 30, 60, 90]
    static let backgroundIntervalOptions = [30, 60, 120, 300]
    static let suggestMemoryOptions = [500, 1000, 2000, 4000]
    static let suggestIdleOptions = [2, 24, 72]

    @ObservationIgnored private let defaults: UserDefaults

    var projectRoots: [String] { didSet { defaults.set(projectRoots, forKey: Key.roots) } }
    var staleDays: Int { didSet { defaults.set(staleDays, forKey: Key.staleDays) } }
    /// When on, "Clean" only builds and reports the plan.
    var dryRun: Bool { didSet { defaults.set(dryRun, forKey: Key.dryRun) } }
    var safeTierPermanent: Bool { didSet { defaults.set(safeTierPermanent, forKey: Key.safePermanent) } }
    var reviewTierPermanent: Bool { didSet { defaults.set(reviewTierPermanent, forKey: Key.reviewPermanent) } }
    var onboardingCompleted: Bool { didSet { defaults.set(onboardingCompleted, forKey: Key.onboarded) } }

    var menuBarTitleMode: MenuBarTitleMode { didSet { defaults.set(menuBarTitleMode.rawValue, forKey: Key.titleMode) } }
    /// Off: apps are only sampled while the popover or window is open.
    var monitorInBackground: Bool { didSet { defaults.set(monitorInBackground, forKey: Key.monitorInBackground) } }
    var backgroundIntervalSeconds: Int { didSet { defaults.set(backgroundIntervalSeconds, forKey: Key.backgroundInterval) } }
    var slowSamplingOnBattery: Bool { didSet { defaults.set(slowSamplingOnBattery, forKey: Key.saveBattery) } }
    var quitSuggestionsEnabled: Bool { didSet { defaults.set(quitSuggestionsEnabled, forKey: Key.suggestions) } }
    var suggestMinMemoryMB: Int { didSet { defaults.set(suggestMinMemoryMB, forKey: Key.suggestMinMB) } }
    var suggestMinIdleHours: Int { didSet { defaults.set(suggestMinIdleHours, forKey: Key.suggestMinIdleHours) } }
    /// Bundle ids (or group ids for apps without one) never suggested for quitting.
    var neverSuggest: [String] { didSet { defaults.set(neverSuggest, forKey: Key.neverSuggest) } }

    var greeting: GreetingSettings { didSet { store(greeting, Key.greeting) } }
    var greetingStyle: GreetingStyle { didSet { defaults.set(greetingStyle.rawValue, forKey: Key.greetingStyle) } }
    var report: ReportSettings { didSet { store(report, Key.report) } }
    var appearance: AppearanceMode {
        didSet {
            defaults.set(appearance.rawValue, forKey: Key.appearance)
            NSApp?.appearance = appearance.nsAppearance
        }
    }
    /// Experimental private-API temperatures via the isolated helper. Off by default.
    var showTemperatures: Bool { didSet { defaults.set(showTemperatures, forKey: Key.temperatures) } }
    /// Project discovery also looks in Desktop, Documents and Downloads. Off until the user asks, because without
    /// Full Disk Access macOS asks for each of those folders.
    var searchProtectedFolders: Bool { didSet { defaults.set(searchProtectedFolders, forKey: Key.searchProtected) } }
    /// The project scan also covers projects found by discovery, not only the folders added by hand. Without it,
    /// projects outside ~/Developer, ~/Projects, ~/Code and ~/dev were never measured until the user added them.
    var scanDiscoveredProjects: Bool { didSet { defaults.set(scanDiscoveredProjects, forKey: Key.scanDiscovered) } }
    var securityChecksEnabled: Bool { didSet { defaults.set(securityChecksEnabled, forKey: Key.securityChecks) } }
    var dismissedFindings: [String] { didSet { defaults.set(dismissedFindings, forKey: Key.dismissedFindings) } }
    var seenFindings: [String] { didSet { defaults.set(seenFindings, forKey: Key.seenFindings) } }
    /// Battery saver: auto (Low Power Mode or battery), always on, or off.
    var batterySaver: BatterySaverSetting { didSet { defaults.set(batterySaver.rawValue, forKey: Key.batterySaver) } }
    /// Opt-in weekly update check (the app's only network call). Off by default.
    var updateChecksEnabled: Bool { didSet { defaults.set(updateChecksEnabled, forKey: Key.updateChecks) } }
    var lastUpdateCheck: Date? { didSet { defaults.set(lastUpdateCheck, forKey: Key.lastUpdateCheck) } }
    /// Applies on next launch.
    var historyRetentionDays: Int { didSet { defaults.set(historyRetentionDays, forKey: Key.retention) } }
    /// Scheduler bookkeeping. Not user-facing, but kept here so "Reset history" can clear it.
    var greetingState: GreetingState { didSet { store(greetingState, Key.greetingState) } }
    var reportState: ReportState { didSet { store(reportState, Key.reportState) } }

    private func store<T: Encodable>(_ value: T, _ key: String) {
        defaults.set(try? JSONEncoder().encode(value), forKey: key)
    }

    private static func load<T: Decodable>(_ type: T.Type, _ key: String, _ defaults: UserDefaults) -> T? {
        guard let data = defaults.data(forKey: key), data.count < 4096 else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    init(defaults: UserDefaults = .standard, fs: FileSystem = LocalFileSystem()) {
        self.defaults = defaults
        if let saved = defaults.array(forKey: Key.roots) as? [String] {
            projectRoots = saved
        } else {
            let home = FileManager.default.homeDirectoryForCurrentUser
            projectRoots = ArtifactScanConfig.defaultRoots(home: home, fs: fs).map(\.path)
        }
        let days = defaults.integer(forKey: Key.staleDays)
        staleDays = Self.staleOptions.contains(days) ? days : 30
        dryRun = defaults.bool(forKey: Key.dryRun)
        safeTierPermanent = defaults.bool(forKey: Key.safePermanent)
        reviewTierPermanent = defaults.bool(forKey: Key.reviewPermanent)
        onboardingCompleted = defaults.bool(forKey: Key.onboarded)
        menuBarTitleMode = defaults.string(forKey: Key.titleMode).flatMap(MenuBarTitleMode.init) ?? .disk
        monitorInBackground = defaults.object(forKey: Key.monitorInBackground) as? Bool ?? true
        let interval = defaults.integer(forKey: Key.backgroundInterval)
        backgroundIntervalSeconds = Self.backgroundIntervalOptions.contains(interval) ? interval : 60
        slowSamplingOnBattery = defaults.object(forKey: Key.saveBattery) as? Bool ?? true
        quitSuggestionsEnabled = defaults.object(forKey: Key.suggestions) as? Bool ?? true
        let minMB = defaults.integer(forKey: Key.suggestMinMB)
        suggestMinMemoryMB = Self.suggestMemoryOptions.contains(minMB) ? minMB : 500
        let idle = defaults.integer(forKey: Key.suggestMinIdleHours)
        suggestMinIdleHours = Self.suggestIdleOptions.contains(idle) ? idle : 2
        neverSuggest = defaults.stringArray(forKey: Key.neverSuggest) ?? []
        greeting = Self.load(GreetingSettings.self, Key.greeting, defaults) ?? GreetingSettings()
        greetingStyle = defaults.string(forKey: Key.greetingStyle).flatMap(GreetingStyle.init) ?? .panel
        report = Self.load(ReportSettings.self, Key.report, defaults) ?? ReportSettings()
        appearance = defaults.string(forKey: Key.appearance).flatMap(AppearanceMode.init) ?? .system
        batterySaver = BatterySaverSetting(rawValue: defaults.string(forKey: Key.batterySaver) ?? "") ?? .auto
        updateChecksEnabled = defaults.bool(forKey: Key.updateChecks)
        lastUpdateCheck = defaults.object(forKey: Key.lastUpdateCheck) as? Date
        let retention = defaults.integer(forKey: Key.retention)
        historyRetentionDays = Self.retentionOptions.contains(retention) ? retention : 400
        showTemperatures = defaults.bool(forKey: Key.temperatures)
        searchProtectedFolders = defaults.bool(forKey: Key.searchProtected)
        scanDiscoveredProjects = defaults.object(forKey: Key.scanDiscovered) as? Bool ?? true
        securityChecksEnabled = defaults.object(forKey: Key.securityChecks) as? Bool ?? true
        dismissedFindings = Array((defaults.stringArray(forKey: Key.dismissedFindings) ?? []).suffix(2000))
        seenFindings = Array((defaults.stringArray(forKey: Key.seenFindings) ?? []).suffix(2000))
        greetingState = Self.load(GreetingState.self, Key.greetingState, defaults) ?? GreetingState()
        reportState = Self.load(ReportState.self, Key.reportState, defaults) ?? ReportState()
    }

    var samplingPolicy: SamplingPolicy {
        var policy = SamplingPolicy()
        policy.backgroundInterval = TimeInterval(backgroundIntervalSeconds)
        policy.saveBatteryWhenUnplugged = slowSamplingOnBattery
        policy.monitorInBackground = monitorInBackground
        policy.batterySaver = batterySaver
        return policy
    }

    var quitAdvisorConfig: QuitAdvisorConfig {
        var config = QuitAdvisorConfig()
        config.minimumFootprint = UInt64(suggestMinMemoryMB) << 20
        config.minimumIdle = TimeInterval(suggestMinIdleHours) * 3600
        return config
    }

    var deletionPolicy: DeletionPolicy {
        DeletionPolicy(safeTier: safeTierPermanent ? .permanent : .trash,
                       reviewTier: reviewTierPermanent ? .permanent : .trash)
    }
}

enum MenuBarTitleMode: String, CaseIterable, Identifiable {
    case disk, diskAndMemory, iconOnly

    var id: String { rawValue }

    var label: String {
        switch self {
        case .disk: "Free disk space"
        case .diskAndMemory: "Free disk space and memory used"
        case .iconOnly: "Icon only"
        }
    }
}

enum GreetingStyle: String, CaseIterable, Identifiable {
    case panel, notification
    var id: String { rawValue }
    var label: String { self == .panel ? "Panel near the menu bar" : "Notification" }
}
