import AppKit
import Foundation
import StorageHubCore

/// Wake and unlock events. `com.apple.screenIsUnlocked` is a distributed notification any process can
/// post, so it is only ever a hint: GreetingPolicy decides, and its day and monotonic guards make a
/// flood of fake posts produce at most one greeting a day.
final class SystemLockEvents: LockStateProvider, @unchecked Sendable {
    func events() -> AsyncStream<LockEvent> {
        AsyncStream { continuation in
            let distributed = DistributedNotificationCenter.default()
            let workspace = NSWorkspace.shared.notificationCenter
            let tokens = ObserverTokens()
            tokens.add((distributed, distributed.addObserver(
                forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { _ in
                continuation.yield(.unlocked)
            }))
            for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
                tokens.add((workspace, workspace.addObserver(forName: name, object: nil, queue: .main) { _ in
                    continuation.yield(.woke)
                }))
            }
            continuation.onTermination = { _ in tokens.removeAll() }
        }
    }
}

/// Observer registrations, removed together when the stream ends.
private final class ObserverTokens: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [(NotificationCenter, NSObjectProtocol)] = []
    func add(_ item: (NotificationCenter, NSObjectProtocol)) { lock.withLock { items.append(item) } }
    func removeAll() {
        let all = lock.withLock { defer { items = [] }; return items }
        for (center, token) in all { center.removeObserver(token) }
    }
}

/// Continuous time, including sleep (Darwin's CLOCK_MONOTONIC). Can't be changed by setting the clock.
func continuousSeconds() -> TimeInterval {
    TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1_000_000_000
}

/// Turns lock/wake hints into at most one greeting a day and a weekly report.
@MainActor
final class Scheduler {
    private weak var model: AppModel?
    private let events: LockStateProvider
    private var task: Task<Void, Never>?
    private var lastHandled: TimeInterval = -.infinity
    let panel = GreetingPanelController()
    let notifier = Notifier()

    init(events: LockStateProvider = SystemLockEvents()) {
        self.events = events
    }

    func start(model: AppModel) {
        self.model = model
        notifier.onOpen = { [weak model] destination in
            switch destination {
            case .report: model?.openWindow?("report")
            case .greeting: model?.openWindow?("main")
            }
        }
        let stream = events.events()
        task = Task { [weak self] in
            await self?.handle(.launched)
            for await event in stream {
                await self?.handle(event)
            }
        }
    }

    /// Bursts of notifications (unlock + two wakes) collapse into one evaluation.
    func handle(_ event: LockEvent) async {
        let now = continuousSeconds()
        guard now - lastHandled > 2 else { return }
        lastHandled = now
        guard let model else { return }
        await model.recordHistoryIfDue()
        if event != .launched { await greetIfDue(model) }
        await reportIfDue(model)
    }

    /// Debug and QA path: runs exactly the same policy as a real unlock.
    func simulateUnlock() {
        lastHandled = -.infinity
        Task { await handle(.unlocked) }
    }

    private func greetIfDue(_ model: AppModel) async {
        let settings = model.settings
        guard let next = GreetingPolicy.evaluate(now: Date(), monotonic: continuousSeconds(), state: settings.greetingState,
                                                 settings: settings.greeting, calendar: model.history.calendar) else { return }
        // Persist before showing, so a second event during composition can't show it twice.
        settings.greetingState = next
        let content = await model.greetingContent()
        switch settings.greetingStyle {
        case .panel:
            showPanel(content, model: model)
        case .notification:
            let delivered = await notifier.post(id: "greeting", title: content.salutation,
                                                body: content.lines.joined(separator: " "), destination: .greeting)
            if !delivered { showPanel(content, model: model) }
        }
    }

    private func showPanel(_ content: GreetingContent, model: AppModel) {
        panel.show(appearance: model.settings.appearance) {
            GreetingView(content: content,
                         onReview: { [weak model, weak panel] in
                             panel?.dismiss()
                             model?.openWindow?("main")
                             model?.prepareQuickClean()
                         },
                         onDismiss: { [weak panel] in panel?.dismiss() },
                         onDisable: { [weak model, weak panel] in
                             model?.settings.greeting.enabled = false
                             panel?.dismiss()
                         })
        }
    }

    private func reportIfDue(_ model: AppModel) async {
        let settings = model.settings
        switch ReportPolicy.evaluate(now: Date(), state: settings.reportState, settings: settings.report,
                                     calendar: model.history.calendar) {
        case .notDue:
            return
        case .rebaseline(let day):
            settings.reportState = ReportState(anchorDay: day)
        case .due(let end):
            settings.reportState = ReportState(anchorDay: end.adding(days: 1))
            await model.history.loadReport(endingOn: end)
            let headline = model.history.report?.insights.first?.title ?? "Your weekly report is ready"
            let delivered = await notifier.post(id: "report-\(end)", title: "Weekly report", body: headline, destination: .report)
            if !delivered {
                panel.show(appearance: settings.appearance) {
                    ReportReadyView(headline: headline,
                                    onOpen: { [weak model, weak panel] in
                                        panel?.dismiss()
                                        model?.openWindow?("report")
                                    },
                                    onDismiss: { [weak panel] in panel?.dismiss() })
                }
            }
        }
    }
}
