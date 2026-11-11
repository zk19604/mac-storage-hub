import AppKit
import Foundation
import Observation
import OSLog
import StorageHubCore

enum QuitState: Equatable {
    case quitting
    /// Graceful quit timed out; the user may confirm a force quit.
    case stillRunning(PendingForceQuit)
    case failed(String)
}

/// Where the Apps monitor is visible. Sampling is active only while one of these is on screen.
enum MonitorSurface: Hashable {
    case popover, mainWindow
}

/// UI state for Apps & Memory. Sampling runs on the `ProcessMonitor` actor; this class only
/// schedules it and holds results. The cadence follows `SamplingPolicy` and visibility.
@MainActor
@Observable
final class MemoryModel {
    private(set) var snapshot: ProcessSnapshot?
    private(set) var stats: MemoryStats = .empty
    private(set) var suggestions: [QuitSuggestion] = []
    private(set) var pressure: MemoryPressure = .normal
    private(set) var mode: SamplingMode = .background
    private(set) var quitStates: [String: QuitState] = [:]

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let activity: AppActivityMonitor
    @ObservationIgnored private let monitor: ProcessMonitor
    @ObservationIgnored private let coordinator: QuitCoordinator
    @ObservationIgnored private var pressureObserver: MemoryPressureObserver?
    @ObservationIgnored private var visible: Set<MonitorSurface> = []
    @ObservationIgnored private var loopTask: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "StorageHub", category: "memory")
    @ObservationIgnored let selfBundleID = Bundle.main.bundleIdentifier

    init(settings: AppSettings, paths: AppPaths) {
        self.settings = settings
        let activity = AppActivityMonitor()
        self.activity = activity
        monitor = ProcessMonitor(sampler: LibprocSampler(), memory: HostSystemMemory(), activity: activity)
        coordinator = QuitCoordinator(terminator: activity, log: ActionLog(url: paths.actionLog), selfBundleID: Bundle.main.bundleIdentifier)
        pressure = HostSystemMemory.currentPressure()
        pressureObserver = MemoryPressureObserver { [weak self] level in
            Task { @MainActor in self?.pressure = level }
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reschedule() }
        })
        reschedule()
    }

    // MARK: - Derived

    var memory: SystemMemorySnapshot? { snapshot?.memory }

    var topApps: [ProcessGroup] { Array((snapshot?.appGroups ?? []).prefix(3)) }

    var suggestedBytes: UInt64 { suggestions.reduce(0) { $0 + $1.reclaimableBytes } }

    func suggestion(for groupID: String) -> QuitSuggestion? { suggestions.first { $0.groupID == groupID } }

    func group(_ id: String) -> ProcessGroup? { snapshot?.groups.first { $0.id == id } }

    /// StorageHub's own row, so the app can show what it costs.
    var ownGroup: ProcessGroup? {
        guard let selfBundleID else { return nil }
        return snapshot?.groups.first { $0.bundleID == selfBundleID }
    }

    var currentInterval: TimeInterval? { settings.samplingPolicy.interval(for: mode) }

    /// Quit is offered for any app the window server knows, except ourselves and session-critical apps.
    func canQuit(_ group: ProcessGroup) -> Bool {
        guard group.appPID != nil else { return false }
        let context = QuitContext(now: Date(), selfBundleID: selfBundleID)
        switch QuitAdvisor.ineligibility(group, context: context, config: settings.quitAdvisorConfig) {
        case .isSelf, .protected: return false
        default: return true
        }
    }

    // MARK: - Visibility and cadence

    private var uiVisible: Bool {
        #if DEBUG
        // scripts/measure-cpu.sh --force-active: measure the active cadence even if the window gets covered.
        if ProcessInfo.processInfo.arguments.contains("-perf-force-active") { return true }
        #endif
        return !visible.isEmpty
    }

    func setVisible(_ surface: MonitorSurface, _ isVisible: Bool) {
        let changed = isVisible ? visible.insert(surface).inserted : visible.remove(surface) != nil
        if changed { reschedule() }
    }

    /// Picks the mode and restarts the loop. Becoming visible samples immediately so numbers are fresh.
    func reschedule() {
        let policy = settings.samplingPolicy
        let newMode = policy.mode(for: PowerConditions(
            uiVisible: uiVisible, lowPowerMode: PowerSource.isLowPowerMode, onBattery: PowerSource.isOnBattery))
        let sampleNow = newMode == .active && mode != .active || snapshot == nil
        mode = newMode
        logger.debug("sampling mode \(newMode.rawValue, privacy: .public)")
        loopTask?.cancel()
        loopTask = Task { [weak self] in
            await self?.runLoop(policy: policy, sampleFirst: sampleNow)
        }
    }

    private func runLoop(policy: SamplingPolicy, sampleFirst: Bool) async {
        if sampleFirst { await tick() }
        while !Task.isCancelled, let interval = policy.interval(for: mode) {
            do {
                try await Task.sleep(for: .seconds(interval), tolerance: .seconds(policy.tolerance(for: mode)))
            } catch { return }
            // Power state can change without a notification (unplugging), so re-check each pass.
            let current = policy.mode(for: PowerConditions(
                uiVisible: uiVisible, lowPowerMode: PowerSource.isLowPowerMode, onBattery: PowerSource.isOnBattery))
            if current != mode {
                reschedule()
                return
            }
            await tick()
        }
    }

    func refreshNow() {
        Task { await tick() }
    }

    private func tick() async {
        let next = await monitor.sample()
        snapshot = next
        if let level = next.memory?.pressure { pressure = level }
        // The chart and averages only matter while someone is looking.
        if uiVisible || stats.timeline.isEmpty { stats = await monitor.stats() }
        updateSuggestions()
        quitStates = quitStates.filter { id, state in
            if case .quitting = state { return true }
            return next.groups.contains { $0.id == id }
        }
    }

    func updateSuggestions() {
        guard settings.quitSuggestionsEnabled, let snapshot else {
            suggestions = []
            return
        }
        let context = QuitContext(now: snapshot.date, selfBundleID: selfBundleID,
                                  neverSuggest: Set(settings.neverSuggest), trackingSince: activity.trackingSince)
        suggestions = QuitAdvisor.suggestions(for: snapshot.groups, context: context, config: settings.quitAdvisorConfig)
    }

    // MARK: - Quit

    func quit(_ groupID: String) {
        guard let group = group(groupID), quitStates[groupID] != .quitting else { return }
        quitStates[groupID] = .quitting
        Task {
            handle(await coordinator.quit(group), for: groupID)
        }
    }

    /// Only reachable from the confirmation that warns about unsaved work.
    func forceQuit(_ groupID: String) {
        guard case .stillRunning(let pending) = quitStates[groupID] else { return }
        quitStates[groupID] = .quitting
        Task {
            handle(await coordinator.forceQuit(pending, confirmed: true), for: groupID)
        }
    }

    func cancelForceQuit(_ groupID: String) {
        guard case .stillRunning(let pending) = quitStates[groupID] else { return }
        quitStates[groupID] = nil
        Task { await coordinator.discard(pending) }
    }

    func dismissQuitError(_ groupID: String) {
        if case .failed = quitStates[groupID] { quitStates[groupID] = nil }
    }

    private func handle(_ outcome: QuitOutcome, for groupID: String) {
        switch outcome {
        case .quit, .notRunning:
            quitStates[groupID] = nil
            activity.refresh()
            Task { await tick() }
        case .stillRunning(let pending):
            quitStates[groupID] = .stillRunning(pending)
        case .failed(let message):
            quitStates[groupID] = .failed(message)
        }
    }

    func neverSuggest(_ group: ProcessGroup) {
        let key = group.bundleID ?? group.id
        if !settings.neverSuggest.contains(key) { settings.neverSuggest.append(key) }
        updateSuggestions()
    }

    func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func icon(forBundle path: String) -> NSImage {
        if let cached = icons[path] { return cached }
        let image = NSWorkspace.shared.icon(forFile: path)
        icons[path] = image
        return image
    }

    @ObservationIgnored private var icons: [String: NSImage] = [:]
}
