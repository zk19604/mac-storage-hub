import SwiftUI
import StorageHubCore

struct MenuBarContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let space = model.diskSpace {
                StorageBar(usedFraction: space.usedFraction)
                Text("\(ByteFormat.string(space.availableBytes)) free of \(ByteFormat.string(space.totalBytes))")
                    .font(.headline)
            } else {
                Text(model.diskError ?? "Reading disk space…")
                    .foregroundStyle(.secondary)
            }

            Divider()

            Button("Open StorageHub…") { }
                .disabled(true) // wired up with the main window in Phase 1
            Button("Settings…") {
                openSettings()
                NSApp.activate(ignoringOtherApps: true)
            }
            Divider()
            Button("Quit StorageHub") { NSApplication.shared.terminate(nil) }
                .keyboardShortcut("q")
        }
        .padding(14)
        .frame(width: 280)
        .onAppear { model.refresh() }
    }
}
