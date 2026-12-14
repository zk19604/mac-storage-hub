import SwiftUI

/// The menu bar item. A view (not inline in the scene) so it can reach `openWindow`.
struct MenuBarLabel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            if model.settings.menuBarTitleMode == .iconOnly {
                Image(systemName: "internaldrive")
            } else {
                Label(model.menuBarTitle, systemImage: "internaldrive")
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
