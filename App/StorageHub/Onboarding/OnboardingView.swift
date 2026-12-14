import AppKit
import StorageHubCore
import SwiftUI

struct OnboardingView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                SignalMark(size: 12)
                MonoLabel("storage + memory + health", size: 10)
                Spacer()
                MonoLabel("/a disk hygiene sheet/", size: 10)
            }
            .padding(.bottom, 14)
            Text("storagehub").font(Theme.display(48))
            Aside(text: "a careful cleaner for your mac")
                .padding(.bottom, 18)
            GridCell(label: "how it works") {
                Text("StorageHub finds caches and stale build folders you can safely remove. You always see exactly what will be removed before anything happens, and items go to the Trash by default.")
                    .font(Theme.body(13))
                    .fixedSize(horizontal: false, vertical: true)
            }
            GridCell(label: "full disk access", caption: "optional") {
                Text("macOS hides some folders, such as the Trash and iOS backups, from apps. Without access StorageHub still works, but those items show \"Needs Full Disk Access\" instead of a size.")
                    .font(Theme.body(13))
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    statusLabel
                    Spacer()
                    Button("Open privacy settings") { model.openFullDiskAccessSettings() }.buttonStyle(.sheet(.secondary))
                }
                Aside(text: "turn on StorageHub under Privacy & Security › Full Disk Access; macOS may ask you to reopen the app")
            }
            .padding(.top, -Theme.hairline)

            HStack {
                Spacer()
                Button("Continue") {
                    model.settings.onboardingCompleted = true
                    model.dismissSheet()
                    if model.lastScanDate == nil { model.startScan() }
                }
                .buttonStyle(.sheetPrimary)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 18)
        }
        .padding(28)
        .frame(width: 560)
        .background(Theme.paper)
        .onAppear { model.refreshFDA() }
        // The user flips the switch in System Settings, then comes back.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshFDA()
        }
    }

    @ViewBuilder
    private var statusLabel: some View {
        switch model.fdaStatus {
        case .granted: MonoLabel("○ access granted", size: 10, color: Theme.ink)
        case .denied: HStack(spacing: 4) { SignalMark(size: 9); MonoLabel("not granted", size: 10, color: Theme.ink) }
        case .unknown: MonoLabel("◐ couldn't tell", size: 10)
        }
    }
}
