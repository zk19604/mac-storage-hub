import AppKit
import SwiftUI

/// Reports whether the hosting view is actually on screen: in a window, that window visible and
/// not fully covered, minimised or on another Space. `onAppear` alone can't tell us this; in a
/// MenuBarExtra it fires once and never again when the popover closes.
struct WindowVisibilityReporter: NSViewRepresentable {
    let onChange: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> ReporterView {
        let view = ReporterView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: ReporterView, context: Context) {
        view.onChange = onChange
    }

    static func dismantleNSView(_ view: ReporterView, coordinator: ()) {
        view.report(false)
    }

    final class ReporterView: NSView {
        var onChange: (@MainActor (Bool) -> Void)?
        // Only touched on the main thread, and in deinit, which has exclusive access.
        nonisolated(unsafe) private var observers: [NSObjectProtocol] = []
        private var last: Bool?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else {
                report(false)
                return
            }
            let names: [Notification.Name] = [
                NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification,
                NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
            ]
            for name in names {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] note in
                    let closing = note.name == NSWindow.willCloseNotification
                    MainActor.assumeIsolated { self?.evaluate(closing: closing) }
                })
            }
            evaluate(closing: false)
        }

        private func evaluate(closing: Bool) {
            guard let window, !closing else {
                report(false)
                return
            }
            report(window.isVisible && window.occlusionState.contains(.visible) && !window.isMiniaturized)
        }

        func report(_ visible: Bool) {
            guard visible != last else { return }
            last = visible
            onChange?(visible)
        }

        deinit {
            observers.forEach(NotificationCenter.default.removeObserver)
        }
    }
}
