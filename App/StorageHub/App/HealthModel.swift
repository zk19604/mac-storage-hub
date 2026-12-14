import AppKit
import Foundation
import Observation
import StorageHubCore

/// Thermal state, optional sensor readings, and alert-only security checks.
@MainActor
@Observable
final class HealthModel {
    // Thermal
    private(set) var thermal: ThermalLevel = ThermalLevel(ProcessInfo.processInfo.thermalState)
    @ObservationIgnored private var thermalLog = ThermalLog()

    // Sensors (experimental, off by default)
    private(set) var sensors: SensorReading?
    private(set) var sensorDiagnostics: SensorReading?
    private(set) var sensorsDisabledReason: String?
    @ObservationIgnored private var sensorFailures = 0

    // Security
    private(set) var baseline: BaselineStatus = .needsReview(corrupt: false)
    private(set) var reviewItems: [ReviewItem] = []
    private(set) var report: SecurityReport?
    private(set) var isChecking = false
    private(set) var isLoadingReview = false
    private(set) var securityError: String?

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let monitor: SecurityMonitor
    @ObservationIgnored private let sensorProvider: SensorProvider
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var lastCheck = Date.distantPast
    @ObservationIgnored let calendar = Calendar.autoupdatingCurrent
    /// Set by AppModel; true while battery saver is on.
    @ObservationIgnored var powerSaving: @MainActor () -> Bool = { false }

    init(settings: AppSettings, paths: AppPaths) {
        self.settings = settings
        let home = FileManager.default.homeDirectoryForCurrentUser
        monitor = SecurityMonitor(store: SecurityStore(storage: LocalPrivateDirectory(directory: paths.security)),
                                  scanner: .standard(home: home), evaluator: CachedSignatureEvaluator(backend: SecuritySignatureBackend()),
                                  home: home.path)
        let helperDirectory = Bundle.main.executableURL?.deletingLastPathComponent().path ?? ""
        let helper = helperDirectory + "/storagehub-sensors"
        if FileManager.default.isExecutableFile(atPath: helper) {
            sensorProvider = HelperSensorProvider(helperPath: helper, runner: LocalProcessRunner(extraTrustedDirectories: [helperDirectory]))
        } else {
            sensorProvider = NullSensorProvider()
        }
        thermalLog.append(ThermalEvent(date: Date(), level: thermal))
        observers.append(NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.thermalChanged() }
        })
        Task { await refreshBaselineStatus() }
    }

    private func thermalChanged() {
        thermal = ThermalLevel(ProcessInfo.processInfo.thermalState)
        thermalLog.append(ThermalEvent(date: Date(), level: thermal))
    }

    var thermalSummaryForToday: ThermalSummary {
        thermalLog.summary(for: DayKey(date: Date(), calendar: calendar), calendar: calendar, now: Date())
    }

    // MARK: - Sensors

    /// Called while a surface showing temperatures is visible; never on a background timer.
    func refreshSensors() async {
        guard settings.showTemperatures, sensorsDisabledReason == nil else { sensors = nil; return }
        // Battery saver pauses optional work: keep the last reading, don't run the helper.
        guard PollingSchedule.interval(.sensorRefresh, saving: powerSaving()) != nil else { return }
        if let reading = await sensorProvider.read() {
            sensors = reading
            sensorFailures = 0
        } else {
            sensors = nil
            sensorFailures += 1
            // Kill switch: a helper that keeps failing is turned off for this session.
            Log.sensors.error("Sensor helper returned nothing (failure \(self.sensorFailures))")
            if sensorFailures >= 3 { sensorsDisabledReason = "The sensor helper failed three times and was turned off until StorageHub restarts." }
        }
    }

    func loadSensorDiagnostics() async {
        sensorDiagnostics = await (sensorProvider as? HelperSensorProvider)?.diagnostics()
    }

    // MARK: - Security

    func refreshBaselineStatus() async {
        baseline = await monitor.status()
    }

    func loadReview() async {
        isLoadingReview = true
        reviewItems = await monitor.reviewItems()
        isLoadingReview = false
    }

    func acceptBaseline() async {
        do {
            try await monitor.acceptBaseline(reviewItems.map(\.item))
            securityError = nil
            reviewItems = []
            await refreshBaselineStatus()
            lastCheck = .distantPast
        } catch {
            securityError = "Couldn't save the baseline: \(error.localizedDescription)"
            Log.security.error("Couldn't save the baseline: \(error.localizedDescription)")
            RecentErrors.record("Couldn't save the baseline: \(error.localizedDescription)")
        }
    }

    /// At most every 10 minutes unless forced. Signatures are cached, so repeat checks are cheap.
    func checkIfDue(groups: [ProcessGroup], force: Bool = false) async {
        guard settings.securityChecksEnabled, !isChecking else { return }
        let interval = PollingSchedule.interval(.securityCheck, saving: powerSaving()) ?? 1800
        guard force || Date().timeIntervalSince(lastCheck) >= interval - 1 else { return }
        isChecking = true
        lastCheck = Date()
        report = await monitor.check(groups: groups)
        baseline = await monitor.status()
        isChecking = false
    }

    var visibleFindings: [Finding] {
        (report?.findings ?? []).filter { !settings.dismissedFindings.contains($0.id) }
    }

    /// New medium/high findings the user hasn't opened yet: the only thing that badges the menu bar.
    var hasUnseenSerious: Bool {
        visibleFindings.contains { $0.severity >= .medium && !settings.seenFindings.contains($0.id) }
    }

    func markSeen() {
        let ids = visibleFindings.map(\.id)
        settings.seenFindings = Array((settings.seenFindings + ids).suffix(2000))
    }

    func dismiss(_ finding: Finding) {
        settings.dismissedFindings = Array((settings.dismissedFindings + [finding.id]).suffix(2000))
    }

    func trust(_ finding: Finding) async {
        do {
            try await monitor.trust(finding)
            report?.findings.removeAll { $0.id == finding.id }
        } catch {
            securityError = "Couldn't save the trusted list: \(error.localizedDescription)"
            Log.security.error("Couldn't save the trusted list: \(error.localizedDescription)")
            RecentErrors.record("Couldn't save the trusted list: \(error.localizedDescription)")
        }
    }

    func resetSecurity() async {
        do {
            try await monitor.reset()
            settings.dismissedFindings = []
            settings.seenFindings = []
            report = nil
            await refreshBaselineStatus()
        } catch {
            securityError = "Couldn't reset: \(error.localizedDescription)"
            Log.security.error("Couldn't reset: \(error.localizedDescription)")
            RecentErrors.record("Couldn't reset: \(error.localizedDescription)")
        }
    }

    var securitySummaryForToday: SecuritySummary? {
        guard let report else { return nil }
        let serious = report.findings.filter { !settings.dismissedFindings.contains($0.id) }
        return SecuritySummary(newFindings: serious.filter { $0.severity >= .medium }.count,
                               highestSeverity: serious.map(\.severity.rawValue).max() ?? 0)
    }

    // MARK: - Actions (all user-initiated)

    func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }
}
