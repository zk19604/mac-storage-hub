import Foundation

/// Every number the quit heuristic uses. Each step crossed adds one point. Memory is in binary
/// units so "1 GB" here is the "1 GB" Activity Monitor and our UI show.
public struct QuitAdvisorConfig: Codable, Sendable, Equatable {
    public var memorySteps: [UInt64] = [500 << 20, 1 << 30, 2 << 30]
    /// Time since the app was last frontmost.
    public var idleSteps: [TimeInterval] = [2 * 3600, 86_400, 3 * 86_400]
    public var uptimeSteps: [TimeInterval] = [86_400, 3 * 86_400]
    /// Gates: below either, an app is never suggested for memory (runaways still are). User-adjustable.
    public var minimumFootprint: UInt64 = 500 << 20
    public var minimumIdle: TimeInterval = 2 * 3600
    /// Recent average CPU below this adds a point: the app is just sitting on memory.
    public var lowCPUPercent: Double = 1
    public var minimumScore = 3
    public var runawayCPUPercent: Double = 80
    public var runawayDuration: TimeInterval = 300
    /// System apps quitting would break the session or just relaunch.
    public var protectedBundleIDs: Set<String> = [
        "com.apple.finder", "com.apple.dock", "com.apple.loginwindow", "com.apple.systemuiserver",
        "com.apple.WindowManager", "com.apple.controlcenter", "com.apple.notificationcenterui",
        "com.apple.Spotlight", "com.apple.coreservices.uiagent", "com.apple.TextInputMenuAgent",
    ]
    public var protectedNames: Set<String> = ["WindowServer", "loginwindow", "Finder", "Dock", "SystemUIServer"]

    public init() {}
}

public struct QuitContext: Sendable {
    public var now: Date
    public var selfBundleID: String?
    /// Bundle ids (or group ids for apps without one) the user never wants suggested.
    public var neverSuggest: Set<String>
    /// Before this we weren't watching, so "unused" is only a lower bound.
    public var trackingSince: Date

    public init(now: Date, selfBundleID: String?, neverSuggest: Set<String> = [], trackingSince: Date = .distantPast) {
        self.now = now
        self.selfBundleID = selfBundleID
        self.neverSuggest = neverSuggest
        self.trackingSince = trackingSince
    }
}

public struct QuitSuggestion: Codable, Sendable, Equatable, Identifiable {
    public let groupID: String
    public let displayName: String
    public let bundleID: String?
    public let score: Int
    /// "Slack: 1.8 GB, open 6 days, unused for 2 days"
    public let reason: String
    /// Roughly what quitting would free: the group's current footprint.
    public let reclaimableBytes: UInt64
    public let isRunaway: Bool
    public var id: String { groupID }
}

public enum QuitIneligibility: Equatable, Sendable {
    case notRegularApp, frontmost, isSelf, protected, userExcluded
}

/// Pure scoring. Never acts: the user decides, and quitting goes through `QuitCoordinator`.
public enum QuitAdvisor {
    public static func ineligibility(_ group: ProcessGroup, context: QuitContext,
                                     config: QuitAdvisorConfig) -> QuitIneligibility? {
        if !group.isRegularApp { return .notRegularApp }
        if group.isFrontmost { return .frontmost }
        if let id = group.bundleID, id == context.selfBundleID { return .isSelf }
        if let id = group.bundleID, config.protectedBundleIDs.contains(id) { return .protected }
        if config.protectedNames.contains(group.displayName) { return .protected }
        if context.neverSuggest.contains(group.bundleID ?? group.id) { return .userExcluded }
        return nil
    }

    public static func evaluate(_ group: ProcessGroup, context: QuitContext,
                                config: QuitAdvisorConfig = .init()) -> QuitSuggestion? {
        guard ineligibility(group, context: context, config: config) == nil else { return nil }

        let launched = group.launchDate ?? group.startDate
        let uptime = context.now.timeIntervalSince(launched)
        let idleSince = group.lastFrontmost ?? max(launched, context.trackingSince)
        let idle = context.now.timeIntervalSince(idleSince)
        // Without a recorded activation from before tracking began, we only know a lower bound.
        let idleIsLowerBound = group.lastFrontmost == nil && context.trackingSince > launched
        let footprint = group.footprintBytes

        let isRunaway = group.stats.recentCPUPercent >= config.runawayCPUPercent
            && group.stats.observedSeconds >= config.runawayDuration
            && group.stats.backgroundSeconds >= config.runawayDuration

        var score = 0
        score += config.memorySteps.filter { footprint >= $0 }.count
        score += config.idleSteps.filter { idle >= $0 }.count
        score += config.uptimeSteps.filter { uptime >= $0 }.count
        if group.stats.observedSeconds > 0, group.stats.recentCPUPercent < config.lowCPUPercent { score += 1 }

        let memoryHog = footprint >= config.minimumFootprint && idle >= config.minimumIdle && score >= config.minimumScore
        guard memoryHog || isRunaway else { return nil }
        if isRunaway { score += 3 }

        var parts = [ByteFormat.memory(footprint)]
        if isRunaway {
            parts.append("\(Int(group.stats.recentCPUPercent.rounded()))% CPU for \(DurationFormat.words(group.stats.backgroundSeconds)) in the background")
        }
        if uptime >= (config.uptimeSteps.first ?? .infinity) {
            parts.append("open \(DurationFormat.words(uptime))")
        }
        if idle >= config.minimumIdle {
            parts.append("unused for \(DurationFormat.words(idle))\(idleIsLowerBound ? "+" : "")")
        }
        return QuitSuggestion(
            groupID: group.id, displayName: group.displayName, bundleID: group.bundleID, score: score,
            reason: "\(group.displayName): " + parts.joined(separator: ", "),
            reclaimableBytes: footprint, isRunaway: isRunaway)
    }

    /// Highest score first, then biggest.
    public static func suggestions(for groups: [ProcessGroup], context: QuitContext,
                                   config: QuitAdvisorConfig = .init()) -> [QuitSuggestion] {
        groups.compactMap { evaluate($0, context: context, config: config) }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.reclaimableBytes > $1.reclaimableBytes }
    }
}
