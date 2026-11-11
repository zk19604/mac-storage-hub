import Darwin
import Foundation

public struct ProcessSnapshot: Codable, Sendable, Equatable {
    public let date: Date
    /// Sorted by current footprint, largest first.
    public let groups: [ProcessGroup]
    public let memory: SystemMemorySnapshot?
    public let processCount: Int
    public let inaccessibleCount: Int
    /// Wall time this sample took to collect and group. Reported so the performance budget is measured, not guessed.
    public let sampleCostNanos: UInt64

    public init(date: Date, groups: [ProcessGroup], memory: SystemMemorySnapshot?, processCount: Int,
                inaccessibleCount: Int, sampleCostNanos: UInt64 = 0) {
        self.date = date
        self.groups = groups
        self.memory = memory
        self.processCount = processCount
        self.inaccessibleCount = inaccessibleCount
        self.sampleCostNanos = sampleCostNanos
    }

    public var appGroups: [ProcessGroup] { groups.filter { $0.kind == .app } }
}

/// One point on the last-hour chart: bucket means.
public struct MemoryPoint: Codable, Sendable, Equatable, Identifiable {
    public let date: Date
    public let usedBytes: UInt64
    public let appBytes: UInt64
    public let wiredBytes: UInt64
    public let compressedBytes: UInt64
    public var id: Date { date }

    public init(date: Date, usedBytes: UInt64, appBytes: UInt64, wiredBytes: UInt64, compressedBytes: UInt64) {
        self.date = date
        self.usedBytes = usedBytes
        self.appBytes = appBytes
        self.wiredBytes = wiredBytes
        self.compressedBytes = compressedBytes
    }
}

public struct GroupMemoryStat: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let displayName: String
    public let bundleID: String?
    public let avgFootprintBytes: UInt64
    public let peakFootprintBytes: UInt64

    public init(id: String, displayName: String, bundleID: String?, avgFootprintBytes: UInt64, peakFootprintBytes: UInt64) {
        self.id = id
        self.displayName = displayName
        self.bundleID = bundleID
        self.avgFootprintBytes = avgFootprintBytes
        self.peakFootprintBytes = peakFootprintBytes
    }
}

/// Aggregate over the rolling window. This is the seam Phase 3 persists into `daily_snapshot` and
/// `app_usage`; keep it Codable and additive-only.
public struct MemoryStats: Codable, Sendable, Equatable {
    public let windowStart: Date?
    public let windowEnd: Date?
    public let totalBytes: UInt64
    public let avgUsedBytes: UInt64
    public let peakUsedBytes: UInt64
    public let timeline: [MemoryPoint]
    /// Groups ranked by average footprint over the window, including ones that have since quit.
    public let topGroups: [GroupMemoryStat]

    public init(windowStart: Date?, windowEnd: Date?, totalBytes: UInt64, avgUsedBytes: UInt64, peakUsedBytes: UInt64,
                timeline: [MemoryPoint], topGroups: [GroupMemoryStat]) {
        self.windowStart = windowStart
        self.windowEnd = windowEnd
        self.totalBytes = totalBytes
        self.avgUsedBytes = avgUsedBytes
        self.peakUsedBytes = peakUsedBytes
        self.timeline = timeline
        self.topGroups = topGroups
    }

    public static let empty = MemoryStats(windowStart: nil, windowEnd: nil, totalBytes: 0, avgUsedBytes: 0,
                                          peakUsedBytes: 0, timeline: [], topGroups: [])
}

/// Samples processes, turns CPU time into rates, groups by app, and keeps a rolling window.
/// Cadence is the caller's business (see `SamplingPolicy`); this actor only does work when asked.
public actor ProcessMonitor {
    public struct Configuration: Sendable, Equatable {
        public var window: TimeInterval = 3600
        public var bucketWidth: TimeInterval = 60
        /// The span "recent CPU" averages over, for runaway detection.
        public var recentWindow: TimeInterval = 300
        /// A group unseen for longer than this starts a fresh observation (app relaunched, Mac slept).
        public var continuityGap: TimeInterval = 600
        public var topGroupCount = 10
        public var maximumTrackedGroups = 512
        public var runawayCPUPercent: Double = 80

        public init() {}
    }

    private struct Track {
        var footprint: RollingWindow
        var cpu: RollingWindow
        var firstSeen: Date
        var lastSeen: Date
        var backgroundSince: Date?
        var highCPUSince: Date?
        var instance: ProcessKey?
        var displayName: String
        var bundleID: String?
    }

    private let sampler: ProcessSampler
    private let memory: SystemMemoryReader
    private let activity: AppActivityProvider
    private let config: Configuration
    private let clock: ProcessTimeSource

    private var previousCPU: [ProcessKey: UInt64] = [:]
    private var previousMonotonic: UInt64?
    private var tracks: [String: Track] = [:]
    private var used: RollingWindow
    private var app: RollingWindow
    private var wired: RollingWindow
    private var compressed: RollingWindow
    private var totalBytes: UInt64 = 0
    public private(set) var latest: ProcessSnapshot?

    public init(sampler: ProcessSampler, memory: SystemMemoryReader, activity: AppActivityProvider,
                configuration: Configuration = .init(), clock: ProcessTimeSource = SystemProcessTime()) {
        self.clock = clock
        self.sampler = sampler
        self.memory = memory
        self.activity = activity
        var bounded = configuration
        bounded.maximumTrackedGroups = min(2048, max(1, configuration.maximumTrackedGroups))
        bounded.topGroupCount = min(100, max(0, configuration.topGroupCount))
        bounded.recentWindow = configuration.recentWindow.isFinite ? max(1, configuration.recentWindow) : 300
        bounded.continuityGap = configuration.continuityGap.isFinite ? max(1, configuration.continuityGap) : 600
        bounded.runawayCPUPercent = configuration.runawayCPUPercent.isFinite ? max(0, min(1_000_000, configuration.runawayCPUPercent)) : 80
        config = bounded
        used = RollingWindow(duration: configuration.window, bucketWidth: configuration.bucketWidth)
        app = used
        wired = used
        compressed = used
    }

    @discardableResult
    public func sample() -> ProcessSnapshot {
        let began = clock.monotonicNanos
        let raw = sampler.sample()
        let apps = activity.runningApps()
        let system = memory.read()

        let entries = cpuRates(raw)
        var groups = AppGrouper.group(entries, activity: apps)
        record(system, at: raw.date)
        for index in groups.indices {
            groups[index].stats = update(groups[index], at: raw.date)
        }
        trimTracks(now: raw.date)

        let snapshot = ProcessSnapshot(
            date: raw.date, groups: groups, memory: system, processCount: raw.processes.count,
            inaccessibleCount: raw.inaccessibleCount,
            sampleCostNanos: clock.monotonicNanos >= began ? clock.monotonicNanos - began : 0)
        latest = snapshot
        return snapshot
    }

    public func stats() -> MemoryStats {
        let points = used.buckets.indices.map { i in
            MemoryPoint(date: used.buckets[i].start, usedBytes: ProcessNumbers.bytes(used.buckets[i].mean),
                        appBytes: ProcessNumbers.bytes(app.buckets[safe: i]?.mean ?? 0),
                        wiredBytes: ProcessNumbers.bytes(wired.buckets[safe: i]?.mean ?? 0),
                        compressedBytes: ProcessNumbers.bytes(compressed.buckets[safe: i]?.mean ?? 0))
        }
        let top = tracks.map { id, track in
            GroupMemoryStat(id: id, displayName: track.displayName, bundleID: track.bundleID,
                            avgFootprintBytes: ProcessNumbers.bytes(track.footprint.average), peakFootprintBytes: ProcessNumbers.bytes(track.footprint.peak))
        }
        .sorted { $0.avgFootprintBytes != $1.avgFootprintBytes ? $0.avgFootprintBytes > $1.avgFootprintBytes : $0.id < $1.id }
        return MemoryStats(
            windowStart: used.buckets.first?.start, windowEnd: latest?.date, totalBytes: totalBytes,
            avgUsedBytes: ProcessNumbers.bytes(used.average), peakUsedBytes: ProcessNumbers.bytes(used.peak),
            timeline: points, topGroups: Array(top.prefix(config.topGroupCount)))
    }

    // MARK: - Internals

    /// CPU % = CPU-time delta / wall-time delta, per process key. A process seen for the first time
    /// (including a recycled pid with a new start time) reads 0% rather than its lifetime total.
    private func cpuRates(_ sample: ProcessSample) -> [ProcessEntry] {
        let elapsed = previousMonotonic.map { sample.monotonicNanos > $0 ? sample.monotonicNanos - $0 : 0 } ?? 0
        var next: [ProcessKey: UInt64] = [:]
        next.reserveCapacity(sample.processes.count)
        let entries = sample.processes.map { process -> ProcessEntry in
            next[process.key] = process.cpuTimeNanos
            var percent = 0.0
            if elapsed > 0, let before = previousCPU[process.key], process.cpuTimeNanos >= before {
                percent = Double(process.cpuTimeNanos - before) / Double(elapsed) * 100
            }
            return ProcessEntry(key: process.key, name: process.name, path: process.path,
                                footprintBytes: process.footprintBytes, cpuPercent: percent, startDate: process.startDate)
        }
        previousCPU = next
        previousMonotonic = sample.monotonicNanos
        return entries
    }

    private func record(_ system: SystemMemorySnapshot?, at date: Date) {
        guard let system else { return }
        totalBytes = system.totalBytes
        used.add(Double(system.usedBytes), at: date)
        app.add(Double(system.appBytes), at: date)
        wired.add(Double(system.wiredBytes), at: date)
        compressed.add(Double(system.compressedBytes), at: date)
    }

    private func update(_ group: ProcessGroup, at date: Date) -> GroupStats {
        let instance = group.processes.first(where: { $0.pid == group.appPID })?.key
        var track = tracks[group.id].flatMap {
            let gap = date.timeIntervalSince($0.lastSeen)
            return gap >= 0 && gap <= config.continuityGap && $0.instance == instance ? $0 : nil
        }
            ?? Track(footprint: RollingWindow(duration: config.window, bucketWidth: config.bucketWidth),
                     cpu: RollingWindow(duration: config.window, bucketWidth: config.bucketWidth),
                     firstSeen: date, lastSeen: date, backgroundSince: nil, highCPUSince: nil, instance: instance,
                     displayName: group.displayName, bundleID: group.bundleID)
        track.footprint.add(Double(group.footprintBytes), at: date)
        // A first/zero-elapsed sample has no measured CPU interval.
        if date > track.lastSeen { track.cpu.add(group.cpuPercent, at: date) }
        if !group.isFrontmost && group.cpuPercent > config.runawayCPUPercent {
            track.highCPUSince = track.highCPUSince ?? track.lastSeen
        } else { track.highCPUSince = nil }
        track.lastSeen = date
        track.displayName = group.displayName
        track.bundleID = group.bundleID ?? track.bundleID
        track.backgroundSince = group.isFrontmost ? nil : (track.backgroundSince ?? date)
        if tracks[group.id] != nil || tracks.count < config.maximumTrackedGroups { tracks[group.id] = track }

        return GroupStats(
            avgFootprintBytes: ProcessNumbers.bytes(track.footprint.average),
            peakFootprintBytes: ProcessNumbers.bytes(track.footprint.peak),
            recentCPUPercent: track.cpu.average(since: date.addingTimeInterval(-config.recentWindow)),
            observedSeconds: date.timeIntervalSince(track.firstSeen),
            backgroundSeconds: track.backgroundSince.map { max(0, date.timeIntervalSince($0)) } ?? 0,
            sustainedHighCPUSeconds: track.highCPUSince.map { max(0, date.timeIntervalSince($0)) } ?? 0)
    }

    private func trimTracks(now: Date) {
        for id in tracks.keys {
            tracks[id]?.footprint.trim(now: now)
            tracks[id]?.cpu.trim(now: now)
            if tracks[id]?.footprint.isEmpty == true { tracks[id] = nil }
        }
        used.trim(now: now)
        app.trim(now: now)
        wired.trim(now: now)
        compressed.trim(now: now)
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
