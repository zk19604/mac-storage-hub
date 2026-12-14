import SwiftUI

/// The menu bar item. A view (not inline in the scene) so it can reach `openWindow`.
struct MenuBarLabel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            // Template symbol; a new medium/high finding swaps in the badged variant (shape, not colour).
            let symbol = model.health.hasUnseenSerious ? "exclamationmark.triangle" : "internaldrive"
            if model.settings.menuBarTitleMode == .iconOnly {
                Image(systemName: symbol)
                    .accessibilityLabel(model.health.hasUnseenSerious ? "StorageHub, new security findings" : "StorageHub")
            } else {
                Label(model.menuBarTitle, systemImage: symbol)
            }
        }
        .task {
            // The label is always alive, so it lends openWindow to notifications and panels.
            model.openWindow = { [openWindow] id in
                openWindow(id: id)
                NSApp.activate(ignoringOtherApps: true)
            }
            NSApp.appearance = model.settings.appearance.nsAppearance
        }
        #if DEBUG
        // Used by scripts/measure-cpu.sh to measure the "window open" budget without clicking.
        .task {
            if ProcessInfo.processInfo.arguments.contains("-perf-open-apps") {
                model.mainSection = .apps
                openWindow(id: "main")
                // Bring it forward and keep it there: a covered window counts as not visible, and
                // SwiftUI skips updating it, so the measurement would miss the UI cost.
                NSApp.activate(ignoringOtherApps: true)
                try? await Task.sleep(for: .milliseconds(500))
                NSApp.windows.first { $0.identifier?.rawValue.contains("main") == true }?.level = .floating
            }
        }
        #endif
    }
}
