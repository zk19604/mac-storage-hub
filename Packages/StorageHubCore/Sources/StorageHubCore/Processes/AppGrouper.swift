import Foundation

/// One process inside a group, with its CPU rate already computed.
public struct ProcessEntry: Codable, Sendable, Equatable, Identifiable {
    public let key: ProcessKey
    public let name: String
    public let path: String?
    public let footprintBytes: UInt64
    /// Percent of one core, like Activity Monitor (a busy 4-thread process can show 400%).
    public let cpuPercent: Double
    public let startDate: Date

    public var id: ProcessKey { key }
    public var pid: Int32 { key.pid }

    public init(key: ProcessKey, name: String, path: String?, footprintBytes: UInt64, cpuPercent: Double, startDate: Date) {
        self.key = key
        self.name = name
        self.path = path
        self.footprintBytes = footprintBytes
        self.cpuPercent = cpuPercent
        self.startDate = startDate
    }
}

public enum ProcessGroupKind: String, Codable, Sendable {
    /// Rolled up under a `.app` bundle.
    case app
    /// Everything else, grouped by executable name ("System & background" in the UI).
    case background
}

/// Rolling-window figures for a group. Zero until the monitor has seen it for a while.
public struct GroupStats: Codable, Sendable, Equatable {
    public var avgFootprintBytes: UInt64
    public var peakFootprintBytes: UInt64
    /// Average CPU over the runaway window (default the last 5 minutes).
    public var recentCPUPercent: Double
    /// How long the group has been continuously observed. Bounds every "for N minutes" claim.
    public var observedSeconds: TimeInterval
    /// How long it has been continuously not frontmost, as far as we've seen.
    public var sustainedHighCPUSeconds: TimeInterval = 0
    public var backgroundSeconds: TimeInterval

    public init(avgFootprintBytes: UInt64 = 0, peakFootprintBytes: UInt64 = 0, recentCPUPercent: Double = 0,
                observedSeconds: TimeInterval = 0, backgroundSeconds: TimeInterval = 0, sustainedHighCPUSeconds: TimeInterval = 0) {
        self.sustainedHighCPUSeconds = sustainedHighCPUSeconds
        self.avgFootprintBytes = avgFootprintBytes
        self.peakFootprintBytes = peakFootprintBytes
        self.recentCPUPercent = recentCPUPercent
        self.observedSeconds = observedSeconds
        self.backgroundSeconds = backgroundSeconds
    }
}

// Additive decoding for the Phase 3 seam: snapshots made before continuity tracking remain readable.
extension GroupStats {
    private enum CodingKeys: String, CodingKey {
        case avgFootprintBytes, peakFootprintBytes, recentCPUPercent, observedSeconds, backgroundSeconds, sustainedHighCPUSeconds
    }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(avgFootprintBytes: try values.decode(UInt64.self, forKey: .avgFootprintBytes),
                  peakFootprintBytes: try values.decode(UInt64.self, forKey: .peakFootprintBytes),
                  recentCPUPercent: try values.decode(Double.self, forKey: .recentCPUPercent),
                  observedSeconds: try values.decode(Double.self, forKey: .observedSeconds),
                  backgroundSeconds: try values.decode(Double.self, forKey: .backgroundSeconds),
                  sustainedHighCPUSeconds: try values.decodeIfPresent(Double.self, forKey: .sustainedHighCPUSeconds) ?? 0)
    }
}

public struct ProcessGroup: Codable, Sendable, Equatable, Identifiable {
    /// Stable across samples: the lowercased bundle path, or `exe:<name>`.
    public let id: String
    public let kind: ProcessGroupKind
    public let displayName: String
    public let bundleID: String?
    public let bundlePath: String?
    /// The app's main process as the window server sees it. Quit targets this pid.
    public let appPID: Int32?
    public let launchDate: Date?
    public let footprintBytes: UInt64
    public let cpuPercent: Double
    public let processes: [ProcessEntry]
    /// Earliest start among the group's processes.
    public let startDate: Date
    public let lastFrontmost: Date?
    public let isRegularApp: Bool
    public let isFrontmost: Bool
    public var stats: GroupStats

    public var processCount: Int { processes.count }

    public init(id: String, kind: ProcessGroupKind, displayName: String, bundleID: String?, bundlePath: String?,
                appPID: Int32?, launchDate: Date?, footprintBytes: UInt64, cpuPercent: Double, processes: [ProcessEntry],
                startDate: Date, lastFrontmost: Date?, isRegularApp: Bool, isFrontmost: Bool, stats: GroupStats = .init()) {
        self.id = id
        self.kind = kind
        self.displayName = displayName
        self.bundleID = bundleID
        self.bundlePath = bundlePath
        self.appPID = appPID
        self.launchDate = launchDate
        self.footprintBytes = footprintBytes
        self.cpuPercent = cpuPercent
        self.processes = processes
        self.startDate = startDate
        self.lastFrontmost = lastFrontmost
        self.isRegularApp = isRegularApp
        self.isFrontmost = isFrontmost
        self.stats = stats
    }
}

public enum AppGrouper {
    /// Groups processes under their enclosing `.app`. Helpers nested several bundles deep (Chrome's
    /// `Google Chrome Helper (Renderer).app` inside a framework inside `Google Chrome.app`) roll up to
    /// the outermost bundle. The exception is a nested bundle that is itself a regular running app
    /// (Simulator inside Xcode): it gets its own row, because that's how the user thinks of it.
    public static func group(_ entries: [ProcessEntry], activity: [AppActivity]) -> [ProcessGroup] {
        var byBundle: [String: AppActivity] = [:]
        var byPID: [Int32: AppActivity] = [:]
        for app in activity {
            if let path = app.bundlePath { byBundle[normalize(path)] = app }
            byPID[app.pid] = app
        }

        var members: [String: [ProcessEntry]] = [:]
        var bundleForGroup: [String: String] = [:]
        for entry in entries {
            let candidates = entry.path.map(appBundles(in:)) ?? []
            if let bundle = choose(candidates, regularApps: byBundle) {
                let id = normalize(bundle)
                members[id, default: []].append(entry)
                bundleForGroup[id] = bundle
            } else {
                members["exe:\(executableLabel(entry))", default: []].append(entry)
            }
        }

        return members.map { id, processes in
            let bundlePath = bundleForGroup[id]
            let app = byBundle[id] ?? processes.lazy.compactMap { byPID[$0.pid] }.first
            let fallbackName = bundlePath.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
            let sorted = processes.sorted { $0.footprintBytes > $1.footprintBytes }
            return ProcessGroup(
                id: id, kind: bundlePath == nil ? .background : .app,
                displayName: app?.name ?? fallbackName ?? executableLabel(processes[0]),
                bundleID: app?.bundleID, bundlePath: bundlePath, appPID: app?.pid, launchDate: app?.launchDate,
                footprintBytes: processes.reduce(0) { ProcessNumbers.add($0, $1.footprintBytes) },
                cpuPercent: processes.reduce(0) { min(1_000_000, $0 + ($1.cpuPercent.isFinite ? max(0, $1.cpuPercent) : 0)) },
                processes: sorted,
                startDate: processes.map(\.startDate).filter(ProcessNumbers.validDate).min() ?? Date(timeIntervalSince1970: 0),
                lastFrontmost: app?.lastActivated,
                isRegularApp: app?.policy == .regular,
                isFrontmost: app?.isFrontmost ?? false)
        }
        .sorted { $0.footprintBytes != $1.footprintBytes ? $0.footprintBytes > $1.footprintBytes : $0.id < $1.id }
    }

    /// Every `.app` prefix of a path, outermost first.
    static func appBundles(in path: String) -> [String] {
        guard ProcessPath.valid(path) else { return [] }
        var result: [String] = []
        var current = ""
        for component in path.split(separator: "/", omittingEmptySubsequences: true) {
            current += "/" + component
            if component.lowercased().hasSuffix(".app") { result.append(current) }
        }
        return result
    }

    private static func choose(_ candidates: [String], regularApps: [String: AppActivity]) -> String? {
        guard let outermost = candidates.first else { return nil }
        let nestedRegular = candidates.dropFirst().last { regularApps[normalize($0)]?.policy == .regular }
        return nestedRegular ?? outermost
    }

    /// Tools installed as `<tool>/versions/2.1.3` run an executable named after its version. Name
    /// those after the nearest meaningful folder instead, so every version shares one row.
    static func executableLabel(_ entry: ProcessEntry) -> String {
        guard looksLikeVersion(entry.name), let path = entry.path else { return entry.name }
        let skip: Set<String> = ["versions", "bin", "sbin", "libexec", "current", "latest"]
        let parent = path.split(separator: "/").dropLast().reversed()
            .first { !looksLikeVersion(String($0)) && !skip.contains($0.lowercased()) }
        return parent.map(String.init) ?? entry.name
    }

    private static func looksLikeVersion(_ name: String) -> Bool {
        let body = name.hasPrefix("v") ? name.dropFirst() : Substring(name)
        return body.contains(where: \.isNumber) && body.allSatisfy { $0.isNumber || $0 == "." }
    }

    /// APFS is usually case-insensitive and NSRunningApplication may report a trailing slash.
    static func normalize(_ path: String) -> String {
        var p = path.precomposedStringWithCanonicalMapping.lowercased()
        while p.count > 1, p.hasSuffix("/") { p.removeLast() }
        return p
    }
}
