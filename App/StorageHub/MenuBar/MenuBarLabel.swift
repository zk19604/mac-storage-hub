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
        // Screenshot harness (Debug only): `-open-section clean -force-appearance dark -onboardingCompleted YES`.
        // The last one uses the argument domain, so nothing is persisted.
        .task {
            let args = ProcessInfo.processInfo.arguments
            if let i = args.firstIndex(of: "-force-appearance"), i + 1 < args.count, let mode = AppearanceMode(rawValue: args[i + 1]) {
                NSApp.appearance = mode.nsAppearance
            }
            if let i = args.firstIndex(of: "-open-section"), i + 1 < args.count {
                model.mainSection = MainSection.allCases.first { $0.rawValue.lowercased().hasPrefix(args[i + 1].lowercased()) } ?? .overview
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
            // `-rescan` measures everything (read-only); `-open-preview` then builds the plan for the current
            // selection and shows the preview sheet. Neither cleans anything.
            if args.contains("-rescan") {
                model.startScan()
                try? await Task.sleep(for: .seconds(1))
                while model.isScanning { try? await Task.sleep(for: .milliseconds(250)) }
            }
            if args.contains("-open-preview") {
                // Wait for the cached scan and its default selection to load, as a person would.
                for _ in 0..<80 where model.lastScanDate == nil || model.selectionCount == 0 {
                    try? await Task.sleep(for: .milliseconds(250))
                }
                model.prepareSelectionPlan()
            }
        }
        #endif
    }
}
