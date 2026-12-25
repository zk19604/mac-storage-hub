import AppKit
import Foundation
import Observation
import StorageHubCore

enum AppSheet: Identifiable {
    case preview, onboarding, baselineReview, sensorDiagnostics
    var id: Self { self }
}

/// Lets the Cleaner's re-measure closure look up targets without touching the main actor.
private final class TargetBox: @unchecked Sendable {
    private let lock = NSLock()
    private var targets: [String: CleanupTarget] = [:]
    private var roots: [URL] = []
    private var downloads = false
    /// Downloads is privacy-protected: list it only with Full Disk Access or once the user opted in.
    func setIncludeDownloads(_ on: Bool) { lock.withLock { downloads = on } }
    func includeDownloads() -> Bool { lock.withLock { downloads } }
    func setRoots(_ list: [String]) { lock.withLock { roots = list.map { URL(fileURLWithPath: $0) } } }
    func getRoots() -> [URL] { lock.withLock { roots } }
    func set(_ list: [CleanupTarget]) { lock.withLock { targets = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) } }
    func get(_ id: String) -> CleanupTarget? { lock.withLock { targets[id] } }
}

/// Shared app state. Heavy work runs in Core actors; this class only holds results for the UI.
@MainActor
@Observable
final class AppModel {
    // Disk
    private(set) var diskSpace: DiskSpace?
    private(set) var diskError: String?

    // Scan results
    private(set) var targets: [CleanupTarget] = TargetRegistry.staticTargets()
    private(set) var scans: [String: TargetScan] = [:]
    private(set) var artifacts: [ProjectArtifact] = []
    private(set) var lastScanDate: Date?
    private(set) var isScanning = false
    private(set) var scanFraction = 0.0
    private(set) var scanLabel = ""
    private(set) var fdaStatus: FullDiskAccessStatus = .unknown

    // Selection
    var selectedTargetIDs: Set<String> = []
    var selectedArtifactIDs: Set<String> = []

    // Cleaning
    var sheet: AppSheet?
    private(set) var plan: CleanPlan?
    private(set) var report: CleanReport?
    private(set) var liveResults: [ItemResult] = []
    private(set) var currentItemName: String?
    private(set) var isPreparingPlan = false
    private(set) var isCleaning = false

    // History
    private(set) var cleanHistory: [CleanLogEntry] = []
    private(set) var totalReclaimed: Int64 = 0

    let settings: AppSettings
    let memory: MemoryModel
    let history: HistoryModel
    let health: HealthModel
    let projects = ProjectsModel()
    let updates: UpdateModel
    @ObservationIgnored let scheduler = Scheduler()
    @ObservationIgnored private let dock = DockPresence()
    /// Set by an always-present view so non-view code (notifications, panels) can open windows.
    @ObservationIgnored var openWindow: ((String) -> Void)?
    @ObservationIgnored private var lastHistoryRecord = Date.distantPast
    @ObservationIgnored private var lastTrashMeasure = Date.distantPast

    /// Sidebar selection, here so the popover can open a specific section.
    var mainSection: MainSection? = .overview

    @ObservationIgnored private let paths = AppPaths.standard()
    @ObservationIgnored private let home = FileManager.default.homeDirectoryForCurrentUser
    @ObservationIgnored private let fs = LocalFileSystem()
    @ObservationIgnored private let disk = VolumeDiskSpaceService()
    @ObservationIgnored let power: PowerStateProvider = PowerSource()
    @ObservationIgnored private let running = RunningApps()
    @ObservationIgnored private let targetBox = TargetBox()
    @ObservationIgnored private let scanner: StorageScanner
    @ObservationIgnored private let artifactScanner: ProjectArtifactScanner
    @ObservationIgnored private let runner: ProcessRunner
    @ObservationIgnored private let cleaner: Cleaner
    @ObservationIgnored private let log: CleanLog
    @ObservationIgnored private let cache: ScanCacheStore
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var rescanRequested = false
    @ObservationIgnored private var cleanTask: Task<Void, Never>?

    init() {
        let settings = AppSettings()
        self.settings = settings
        memory = MemoryModel(settings: settings, paths: AppPaths.standard())
        history = HistoryModel(paths: AppPaths.standard(), retentionDays: settings.historyRetentionDays)
        health = HealthModel(settings: settings, paths: AppPaths.standard())
        updates = UpdateModel(settings: settings)
        let runner = LocalProcessRunner()
        self.runner = runner
        let scanner = StorageScanner(fs: fs, runner: runner)
        let box = targetBox
        self.scanner = scanner
        artifactScanner = ProjectArtifactScanner(fs: fs)
        log = CleanLog(url: paths.cleanLog)
        cache = ScanCacheStore(url: paths.scanCache)
        cleaner = Cleaner(
            fs: fs, runner: runner, safety: PathSafety(home: home, fs: fs), log: log, disk: disk, running: running,
            registry: { [home = home, fs = fs, running = running] in
                Self.liveTargets(home: home, fs: fs, running: running, includeDownloads: box.includeDownloads())
            }, projectRoots: { box.getRoots() }, remeasure: { id in
                guard let target = box.get(id) else { return nil }
                return await scanner.measure(target).bytes
            })
        targetBox.set(targets)
        refreshDisk()
        startPolling()
        Task { await loadCachedState() }
        scheduler.start(model: self)
        health.powerSaving = { [weak self] in self?.isSavingPower ?? false }
        projects.app = self
    }

    // MARK: - Derived

    var menuBarTitle: String {
        let disk = diskSpace.map { ByteFormat.string($0.availableBytes) } ?? "--"
        switch settings.menuBarTitleMode {
        case .disk: return disk
        case .diskAndMemory:
            guard let used = memory.memory?.usedFraction else { return disk }
            return "\(disk) · \(Int((used * 100).rounded()))% RAM"
        case .iconOnly: return ""
        }
    }

    var visibleTargets: [CleanupTarget] { targets }

    func scan(for target: CleanupTarget) -> TargetScan? { scans[target.id] }

    /// Targets that can be selected: measured, cleanable, something to reclaim.
    /// Only what a clean can actually remove is selectable, so "selected" always equals what the preview cleans.
    func isSelectable(_ target: CleanupTarget) -> Bool {
        guard let scan = scans[target.id], scan.state == .ok, scan.bytes > 0 else { return false }
        return Cleaner.canClean(target, runner: runner)
    }

    /// For a target the app measures but can't clean itself: the command to run by hand.
    func manualCommand(for target: CleanupTarget) -> String? {
        guard target.risk != .manual, case .command(let spec, _) = target.cleanAction,
              !Cleaner.canClean(target, runner: runner) else { return nil }
        return spec.display
    }

    /// `includeDownloads` also covers other apps' containers (Docker's disk image, aerial downloads): both can
    /// raise a macOS privacy prompt, so both wait for Full Disk Access or the user's opt-in.
    nonisolated static func liveTargets(home: URL, fs: FileSystem, running: RunningApps, includeDownloads: Bool) -> [CleanupTarget] {
        let context = TargetRegistry.Context(home: home)
        return TargetRegistry.staticTargets(context)
            + TargetRegistry.libraryCacheTargets(context: context, fs: fs, runningBundleIDs: running.runningBundleIdentifiers())
            + TargetRegistry.chromeProfileCacheTargets(context: context, fs: fs)
            + (includeDownloads ? TargetRegistry.downloadsTargets(context: context, fs: fs) + TargetRegistry.containerTargets(context) : [])
    }

    var safeReclaimableBytes: Int64 {
        targets.filter { $0.risk == .safe && isSelectable($0) }.reduce(0) { $0 + (scans[$1.id]?.bytes ?? 0) }
    }

    var totalReclaimableBytes: Int64 {
        targets.filter(isSelectable).reduce(0) { $0 + (scans[$1.id]?.bytes ?? 0) } + artifacts.reduce(0) { $0 + $1.bytes }
    }

    var selectedBytes: Int64 {
        let t = targets.filter { selectedTargetIDs.contains($0.id) && isSelectable($0) }.reduce(0) { $0 + (scans[$1.id]?.bytes ?? 0) }
        let a = artifacts.filter { selectedArtifactIDs.contains($0.id) }.reduce(0) { $0 + $1.bytes }
        return t + a
    }

    var selectionCount: Int {
        targets.filter { selectedTargetIDs.contains($0.id) && isSelectable($0) }.count
            + artifacts.filter { selectedArtifactIDs.contains($0.id) }.count
    }

    var needsFullDiskAccess: Bool {
        scans.values.contains { $0.state == .needsFullDiskAccess }
    }

    // MARK: - Disk

    func refreshDisk() {
        do {
            diskSpace = try disk.current()
            diskError = nil
        } catch {
            diskError = error.localizedDescription
            Log.storage.error("Disk space unavailable: \(error.localizedDescription)")
            RecentErrors.record("Disk space: \(error.localizedDescription)")
        }
    }

    /// Once a minute, and never faster.
    /// Battery saver is on right now (setting plus power state). Lengthens every interval.
    var isSavingPower: Bool {
        PollingSchedule.isSaving(settings.batterySaver, conditions: PowerConditions(
            uiVisible: false, lowPowerMode: power.isLowPowerMode, onBattery: power.isOnBattery),
            slowOnBattery: settings.slowSamplingOnBattery)
    }

    /// One slow loop for disk, history, security and updates. Each task keeps its own due time, so a
    /// tick does nothing unless something is due.
    private func startPolling() {
        pollTask = Task { [weak self] in
            var lastRun: [PollingTask: Date] = [:]
            while !Task.isCancelled {
                guard let self else { return }
                let saving = self.isSavingPower
                let tick = (PollingSchedule.interval(.diskRefresh, saving: saving) ?? 180)
                try? await Task.sleep(for: .seconds(tick))
                let now = Date()
                func due(_ task: PollingTask) -> Bool {
                    guard let interval = PollingSchedule.interval(task, saving: saving) else { return false }
                    return now.timeIntervalSince(lastRun[task] ?? .distantPast) >= interval - 1
                }
                if due(.diskRefresh) { self.refreshDisk(); lastRun[.diskRefresh] = now }
                if due(.historyRecord) { await self.recordHistoryIfDue(); lastRun[.historyRecord] = now }
                if due(.securityCheck) { await self.runSecurityCheckIfDue(); lastRun[.securityCheck] = now }
                await self.updates.checkIfDue()
            }
        }
    }

    // MARK: - History and greeting

    func recordHistoryIfDue() async {
        // The recorder itself writes at most hourly; this avoids even gathering inputs more often.
        guard Date().timeIntervalSince(lastHistoryRecord) >= 15 * 60 else { return }
        await recordHistory()
    }

    func recordHistory(force: Bool = false) async {
        lastHistoryRecord = Date()
        var categories: [String: Int64] = [:]
        for target in targets where isSelectable(target) {
            categories[target.category.rawValue, default: 0] += scans[target.id]?.bytes ?? 0
        }
        let artifactBytes = artifacts.reduce(Int64(0)) { $0 + $1.bytes }
        if artifactBytes > 0 { categories[TargetCategory.projectArtifacts.rawValue] = artifactBytes }
        let stats = await memory.currentStats()
        let inputs = SnapshotInputs(
            freeBytes: diskSpace?.availableBytes, totalBytes: diskSpace?.totalBytes,
            reclaimableByCategory: lastScanDate == nil ? [:] : categories,
            safeReclaimableBytes: lastScanDate == nil ? nil : safeReclaimableBytes,
            memory: stats.avgUsedBytes > 0 ? stats : nil, newPressureEvents: memory.takePressureEvents(),
            cleanEntries: Array(cleanHistory.prefix(5000)),
            thermal: health.thermalSummaryForToday, security: health.securitySummaryForToday)
        await self.history.record(inputs, force: force)
    }

    func runSecurityCheckIfDue(force: Bool = false) async {
        await health.checkIfDue(groups: memory.snapshot?.groups ?? [], force: force)
    }

    /// Built from cached numbers only: no scan at unlock.
    func greetingContent() async -> GreetingContent {
        refreshDisk()
        let yesterday = await history.snapshot(for: history.today.adding(days: -1))
        let top = memory.snapshot?.appGroups.first
        return GreetingComposer.compose(GreetingInputs(
            now: Date(), freeBytes: diskSpace?.availableBytes, yesterdayFreeBytes: yesterday?.freeBytes,
            topAppName: top?.displayName, topAppBytes: top?.footprintBytes,
            safeReclaimableBytes: lastScanDate == nil ? nil : safeReclaimableBytes,
            thermalLevel: health.thermal.rawValue), calendar: history.calendar)
    }

    // MARK: - Startup

    private func loadCachedState() async {
        refreshFDA()
        // Rebuild the live registry first. With only the static targets, per-app caches and Downloads installers
        // from the cached scan stayed hidden until a rescan, so "selected" changed between launches.
        targetBox.setIncludeDownloads(fdaStatus == .granted || settings.searchProtectedFolders)
        let live = Self.liveTargets(home: home, fs: fs, running: running, includeDownloads: targetBox.includeDownloads())
        targets = live
        targetBox.set(live)
        if let snapshot = await cache.load() {
            apply(snapshot.targets, snapshot.artifacts, date: snapshot.date, preselect: true)
        }
        await remeasureAfterAccessChange()
        await reloadHistory()
    }

    func presentOnboardingIfNeeded() {
        if !settings.onboardingCompleted, sheet == nil { sheet = .onboarding }
    }

    func refreshFDA() {
        fdaStatus = FullDiskAccess.check(fs: fs, home: home)
    }

    /// macOS relaunches the app (or the user switches back to it) after Full Disk Access is granted. Results from
    /// before the grant kept saying "Needs Full Disk Access" until a manual rescan, so measure just those again.
    func remeasureAfterAccessChange() async {
        refreshFDA()
        guard fdaStatus == .granted, !isScanning, !isCleaning else { return }
        for target in targets where scans[target.id]?.state == .needsFullDiskAccess {
            let fresh = await scanner.measure(target)
            if isScanning || isCleaning { return }
            scans[target.id] = fresh
        }
    }

    // MARK: - Trash

    /// Only a definite "no" counts; if access can't be determined, the preview itself shows what is readable.
    var trashNeedsAccess: Bool { fdaStatus == .denied }

    var trashBytes: Int64? {
        guard let scan = scans["trash"], scan.state == .ok else { return nil }
        return scan.bytes
    }

    /// The app came to the front: pick up a new access grant, and what Finder did to the Trash since. Sizing the
    /// Trash walks every file in it, so at most once a minute.
    func appBecameActive() async {
        await remeasureAfterAccessChange()
        guard !trashNeedsAccess, !isScanning, !isCleaning, Date().timeIntervalSince(lastTrashMeasure) >= 60 else { return }
        await measureTrash()
    }

    private func measureTrash() async {
        guard !trashNeedsAccess, let trash = targets.first(where: { $0.id == "trash" }) else { return }
        lastTrashMeasure = Date()
        scans["trash"] = await scanner.measure(trash)
    }

    // MARK: - Scan

    /// Folders the project scan covers: the ones the user added, plus (unless turned off) every project discovery
    /// found. Scan, preview and the Cleaner's root check all use this one list, so a discovered project's
    /// node_modules can be cleaned through the same preview as a tracked one.
    var scanRoots: [URL] {
        var seen: Set<String> = []
        var roots: [URL] = []
        let discovered = settings.scanDiscoveredProjects ? (projects.result?.suggestions.map(\.url) ?? []) : []
        for url in settings.projectRoots.map({ URL(fileURLWithPath: $0) }) + discovered {
            let standard = url.standardizedFileURL
            if seen.insert(standard.path).inserted { roots.append(standard) }
        }
        return roots
    }

    func startScan() {
        // A request during a scan (e.g. adding a project folder) used to be dropped, so the new folder's
        // node_modules and builds never showed until the next manual rescan. Queue one follow-up instead.
        guard !isScanning else { rescanRequested = true; return }
        scanTask = Task { await runScan() }
    }

    func cancelScan() {
        rescanRequested = false
        scanTask?.cancel()
    }

    private func runScan() async {
        isScanning = true
        scanFraction = 0
        scanLabel = "Checking caches…"
        running.refresh()
        refreshFDA()

        targetBox.setIncludeDownloads(fdaStatus == .granted || settings.searchProtectedFolders)
        let all = Self.liveTargets(home: home, fs: fs, running: running, includeDownloads: targetBox.includeDownloads())
        targetBox.set(all)

        let scanResults = await scanner.scan(all) { [weak self] progress in
            Task { @MainActor in
                self?.scanFraction = 0.6 * Double(progress.completed) / Double(max(1, progress.total))
                self?.scanLabel = "Checking caches… \(progress.completed)/\(progress.total)"
            }
        }
        var found: [ProjectArtifact] = []
        if !Task.isCancelled {
            scanLabel = "Scanning projects…"
            if settings.scanDiscoveredProjects { await projects.search() }
            let roots = scanRoots
            targetBox.setRoots(roots.map(\.path))
            let config = ArtifactScanConfig(
                roots: roots,
                staleDays: settings.staleDays, minimumBytes: 512 * 1024)
            found = await artifactScanner.scan(config) { [weak self] progress in
                Task { @MainActor in
                    self?.scanFraction = 0.6 + 0.4 * Double(progress.completed) / Double(max(1, progress.total))
                }
            }
        }

        if Task.isCancelled {
            isScanning = false
            scanLabel = "Scan cancelled"
            return
        }
        let now = Date()
        targets = all
        apply(scanResults, found, date: now, preselect: true)
        await cache.save(ScanSnapshot(date: now, targets: scanResults, artifacts: found))
        scanFraction = 1
        isScanning = false
        scanLabel = ""
        if rescanRequested {
            rescanRequested = false
            startScan()
        }
    }

    private func apply(_ results: [TargetScan], _ found: [ProjectArtifact], date: Date, preselect: Bool) {
        // Cache entries are display data. Only a live registry can define cleanable targets.
        scans = Dictionary(results.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        artifacts = found
        lastScanDate = date
        if preselect {
            // Safe items start checked. Review-tier items and artifacts are always opt-in.
            selectedTargetIDs = Set(targets.filter { $0.risk == .safe && isSelectable($0) }.map(\.id))
            selectedArtifactIDs = []
        }
    }

    // MARK: - Selection helpers

    func selectAllStaleArtifacts() {
        selectedArtifactIDs.formUnion(artifacts.filter(\.isStale).map(\.id))
    }

    func clearArtifactSelection() { selectedArtifactIDs = [] }

    // MARK: - Clean

    /// Builds the plan and opens the preview sheet. Nothing is changed on disk here.
    func prepareSelectionPlan() {
        Task { await preparePlan(targetIDs: selectedTargetIDs, artifactIDs: selectedArtifactIDs) }
    }

    func prepareQuickClean() {
        let ids = Set(targets.filter { $0.risk == .safe && isSelectable($0) }.map(\.id))
        Task { await preparePlan(targetIDs: ids, artifactIDs: []) }
    }

    func prepareEmptyTrash() {
        Task { await preparePlan(targetIDs: ["trash"], artifactIDs: []) }
    }

    private func preparePlan(targetIDs: Set<String>, artifactIDs: Set<String>) async {
        guard !isPreparingPlan, !isCleaning else { return }
        isPreparingPlan = true
        running.refresh()
        // After a relaunch the cached scan can list artifacts in discovered projects before discovery has run;
        // without this the preview would silently drop them.
        if !artifactIDs.isEmpty, settings.scanDiscoveredProjects, projects.result == nil { await projects.search() }
        let roots = scanRoots
        targetBox.setRoots(roots.map(\.path))
        // Rebuild from live registry and rediscover selected artifacts; cached paths are never authority.
        let liveTargets = Self.liveTargets(home: home, fs: fs, running: running, includeDownloads: targetBox.includeDownloads())
        targets = liveTargets
        targetBox.set(liveTargets)
        let fresh = await scanner.scan(liveTargets.filter { targetIDs.contains($0.id) })
        let liveArtifacts = artifactIDs.isEmpty ? [] : await artifactScanner.scan(ArtifactScanConfig(
            roots: roots, staleDays: settings.staleDays))
        let built = await cleaner.makePlan(
            targets: liveTargets, scans: Dictionary(fresh.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }), artifacts: liveArtifacts,
            selection: CleanSelection(targetIDs: targetIDs, artifactIDs: artifactIDs),
            policy: settings.deletionPolicy)
        plan = built
        report = nil
        liveResults = []
        isPreparingPlan = false
        sheet = .preview
    }

    func execute(dryRun: Bool) {
        guard let plan, !isCleaning else { return }
        running.refresh()
        targetBox.setRoots(scanRoots.map(\.path))
        isCleaning = true
        liveResults = []
        cleanTask = Task {
            let result = await cleaner.execute(plan, dryRun: dryRun) { [weak self = self] event in
                Task { @MainActor in
                    switch event {
                    case .started(let item): self?.currentItemName = item.name
                    case .finished(let result): self?.liveResults.append(result)
                    }
                }
            }
            report = result
            currentItemName = nil
            isCleaning = false
            if !dryRun { await afterClean(result) }
        }
    }

    func cancelCleaning() { cleanTask?.cancel() }

    func dismissSheet() {
        if isCleaning { return }
        sheet = nil
    }

    /// Re-measure what was touched so the numbers on screen match the disk.
    private func afterClean(_ report: CleanReport) async {
        refreshDisk()
        let touched = Set(report.results.filter { $0.outcome != .dryRun }.map(\.targetID))
        let removedPaths = Set(report.results.flatMap(\.removedPaths))
        artifacts.removeAll { removedPaths.contains($0.url.path) }
        selectedArtifactIDs.subtract(removedPaths)
        for target in targets where touched.contains(target.id) {
            scans[target.id] = await scanner.measure(target)
        }
        // Cleaning moves things into the Trash, so its size in the sidebar changes too.
        if !touched.contains("trash") { await measureTrash() }
        selectedTargetIDs = selectedTargetIDs.filter { id in targets.first { $0.id == id }.map(isSelectable) ?? false }
        lastScanDate = lastScanDate ?? Date()
        if let date = lastScanDate {
            await cache.save(ScanSnapshot(date: date, targets: Array(scans.values), artifacts: artifacts))
        }
        await reloadHistory()
    }

    // MARK: - History

    func reloadHistory() async {
        cleanHistory = await log.read()
        totalReclaimed = await log.totalReclaimed()
    }

    // MARK: - Finder

    func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func openFullDiskAccessSettings() {
        NSWorkspace.shared.open(FullDiskAccess.settingsURL)
    }
}
