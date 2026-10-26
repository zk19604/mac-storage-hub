import AppKit
import StorageHubCore
import SwiftUI

struct OnboardingView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Welcome to StorageHub").font(.title.bold())
            Text("StorageHub finds caches and stale build folders you can safely remove. You always see exactly what will be removed before anything happens, and items go to the Trash by default.")

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Full Disk Access (optional)", systemImage: "lock.shield").font(.headline)
                    Text("macOS hides some folders, such as the Trash and iOS backups, from apps. Without access StorageHub still works, but those items show \"Needs Full Disk Access\" instead of a size.")
                    HStack {
                        statusLabel
                        Spacer()
                        Button("Open Privacy Settings…") { model.openFullDiskAccessSettings() }
                    }
                    Text("Turn on StorageHub under Privacy & Security > Full Disk Access. macOS may ask you to reopen the app.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(4)
            }

            HStack {
                Spacer()
                Button("Continue") {
                    model.settings.onboardingCompleted = true
                    model.dismissSheet()
                    if model.lastScanDate == nil { model.startScan() }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 520)
        .onAppear { model.refreshFDA() }
        // The user flips the switch in System Settings, then comes back.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshFDA()
        }
    }

    @ViewBuilder
    private var statusLabel: some View {
        switch model.fdaStatus {
        case .granted: Label("Access granted", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .denied: Label("Not granted", systemImage: "xmark.circle").foregroundStyle(.orange)
        case .unknown: Label("Couldn't tell", systemImage: "questionmark.circle").foregroundStyle(.secondary)
        }
    }
}
