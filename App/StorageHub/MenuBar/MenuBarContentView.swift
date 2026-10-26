import SwiftUI
import StorageHubCore

struct MenuBarContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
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

            if model.lastScanDate != nil {
                Text("Reclaimable: \(ByteFormat.string(model.safeReclaimableBytes)) (safe)")
                    .font(.subheadline)
                Button("Quick clean (safe items)…") {
                    openMain()
                    model.prepareQuickClean()
                }
                .disabled(model.safeReclaimableBytes == 0 || model.isPreparingPlan || model.isCleaning)
            } else {
                Text("Not scanned yet")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button(model.isScanning ? "Scanning…" : "Scan now") { model.startScan() }
                    .disabled(model.isScanning)
            }

            Divider()

            Button("Open StorageHub…") { openMain() }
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
        .onAppear { model.refreshDisk() }
    }

    private func openMain() {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}
