import AppKit
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var launchAtLogin = LaunchAtLogin()

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section("General") {
                Toggle("Launch at login", isOn: Binding(
                    get: { launchAtLogin.isEnabled },
                    set: { launchAtLogin.setEnabled($0) }
                ))
                if launchAtLogin.needsApproval {
                    Text("Approval needed in System Settings > General > Login Items.")
                        .font(.callout).foregroundStyle(.secondary)
                    Button("Open Login Items…") { LaunchAtLogin.openLoginItemsSettings() }
                }
                if let message = launchAtLogin.errorMessage {
                    Text(message).font(.callout).foregroundStyle(.red)
                }
            }

            Section("Cleaning") {
                Toggle("Dry run (never change anything)", isOn: $settings.dryRun)
                Toggle("Delete safe-tier caches permanently", isOn: $settings.safeTierPermanent)
                Toggle("Delete review-tier items and project artifacts permanently", isOn: $settings.reviewTierPermanent)
                Text("Default is Move to Trash. Trash does not free disk space until emptied. Permanent deletion asks for an extra confirmation in every preview.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Project folders") {
                ForEach(settings.projectRoots, id: \.self) { path in
                    HStack {
                        Text(path).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button { settings.projectRoots.removeAll { $0 == path } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Remove \(path)")
                    }
                }
                if settings.projectRoots.isEmpty {
                    Text("No folders. Add one to find stale node_modules and build output.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Button("Add folder…") { addFolder() }
                Picker("Stale after", selection: $settings.staleDays) {
                    ForEach(AppSettings.staleOptions, id: \.self) { Text("\($0) days").tag($0) }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 520)
        .onAppear { launchAtLogin.refresh() }
    }

    private func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.message = "Choose folders that contain your projects."
        guard panel.runModal() == .OK else { return }
        for url in panel.urls where !model.settings.projectRoots.contains(url.path) {
            model.settings.projectRoots.append(url.path)
        }
    }
}
