import Foundation
import Observation
import StorageHubCore

/// Daily snapshots and weekly reports. Storage and composition live in Core; this only gathers
/// inputs from the other models and holds what the report window shows.
@MainActor
@Observable
final class HistoryModel {
    private(set) var report: WeeklyReport?
    private(set) var reportEnd: DayKey
    private(set) var isLoading = false
    private(set) var lastError: String?
    private(set) var skippedFiles = 0
    private(set) var daysOnRecord = 0

    @ObservationIgnored private let store: FileSnapshotStore
    @ObservationIgnored private let recorder: SnapshotRecorder
    @ObservationIgnored let calendar: Calendar

    init(paths: AppPaths, retentionDays: Int = FileSnapshotStore.retentionDays, clock: WallClock = SystemWallClock(),
         calendar: Calendar = .autoupdatingCurrent) {
        self.calendar = calendar
        store = FileSnapshotStore(storage: LocalPrivateDirectory(directory: paths.history), retentionDays: retentionDays)
        recorder = SnapshotRecorder(store: store, clock: clock, calendar: calendar)
        reportEnd = DayKey(date: Date(), calendar: calendar).adding(days: -1)
    }

    var today: DayKey { DayKey(date: Date(), calendar: calendar) }

    /// Rate-limited to once an hour inside the recorder unless forced.
    func record(_ inputs: SnapshotInputs, force: Bool = false) async {
        let written = await recorder.record(inputs, force: force)
        if written == nil && force { lastError = "Couldn't write today's history record." } else if written != nil { lastError = nil }
        skippedFiles = await store.skippedFiles
    }

    func snapshot(for day: DayKey) async -> DailySnapshot? {
        await store.snapshot(for: day)
    }

    func loadReport(endingOn end: DayKey? = nil) async {
        let end = end ?? reportEnd
        reportEnd = end
        isLoading = true
        let period = ReportComposer.period(endingOn: end)
        let current = await store.snapshots(from: period.start, through: period.end)
        let previous = await store.snapshots(from: period.start.adding(days: -7), through: period.start.adding(days: -1))
        report = ReportComposer.compose(current: current, previous: previous, endingOn: end)
        daysOnRecord = await store.snapshots(from: today.adding(days: -FileSnapshotStore.retentionDays), through: today).count
        skippedFiles = await store.skippedFiles
        isLoading = false
    }

    func showPreviousWeek() { Task { await loadReport(endingOn: reportEnd.adding(days: -7)) } }

    func showNextWeek() {
        guard canShowNextWeek else { return }
        Task { await loadReport(endingOn: reportEnd.adding(days: 7)) }
    }

    var canShowNextWeek: Bool { reportEnd.adding(days: 7) <= today }

    func showLatestWeek() { Task { await loadReport(endingOn: today) } }

    func reset() async {
        do {
            try await store.reset()
            report = nil
            lastError = nil
        } catch {
            lastError = "Couldn't clear history: \(error.localizedDescription)"
        }
    }
}
