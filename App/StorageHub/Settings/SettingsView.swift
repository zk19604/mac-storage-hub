import AppKit
import StorageHubCore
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
                Picker("Menu bar shows", selection: $settings.menuBarTitleMode) {
                    ForEach(MenuBarTitleMode.allCases) { Text($0.label).tag($0) }
                }
            }

            Section("Apps and memory") {
                Toggle("Keep monitoring when StorageHub is closed", isOn: $settings.monitorInBackground)
                Picker("Check every", selection: $settings.backgroundIntervalSeconds) {
                    ForEach(AppSettings.backgroundIntervalOptions, id: \.self) { seconds in
                        Text(seconds < 60 ? "\(seconds) seconds" : "\(seconds / 60) min").tag(seconds)
                    }
                }
                .disabled(!settings.monitorInBackground)
                Toggle("Check less often on battery", isOn: $settings.slowSamplingOnBattery)
                    .disabled(!settings.monitorInBackground)
                Text("While the popover or Apps window is open it updates every 3 s. Low Power Mode always slows it down.")
                    .font(.caption).foregroundStyle(.secondary)
                if let own = model.memory.ownGroup {
                    LabeledContent("StorageHub itself") {
                        Text("\(MemoryFormat.bytes(own.footprintBytes)) · \(MemoryFormat.cpu(own.stats.recentCPUPercent)) CPU, 5-min avg")
                            .monospacedDigit()
                    }
                }
            }

            Section("Quit suggestions") {
                Toggle("Suggest apps to quit", isOn: $settings.quitSuggestionsEnabled)
                Picker("Using at least", selection: $settings.suggestMinMemoryMB) {
                    ForEach(AppSettings.suggestMemoryOptions, id: \.self) { mb in
                        Text(MemoryFormat.bytes(UInt64(mb) << 20)).tag(mb)
                    }
                }
                .disabled(!settings.quitSuggestionsEnabled)
                Picker("Unused for at least", selection: $settings.suggestMinIdleHours) {
                    ForEach(AppSettings.suggestIdleOptions, id: \.self) { hours in
                        Text(hours < 24 ? "\(hours) hours" : hours == 24 ? "1 day" : "\(hours / 24) days").tag(hours)
                    }
                }
                .disabled(!settings.quitSuggestionsEnabled)
                LabeledContent("Never suggest") {
                    Menu("Add app") {
                        ForEach(neverSuggestCandidates, id: \.key) { candidate in
                            Button(DisplayText.escaped(candidate.name)) { settings.neverSuggest.append(candidate.key) }
                        }
                    }
                    .fixedSize()
                    .disabled(neverSuggestCandidates.isEmpty)
                }
                ForEach(settings.neverSuggest, id: \.self) { key in
                    HStack {
                        Text(verbatim: DisplayText.escaped(name(forNeverSuggest: key))).lineLimit(1)
                        Spacer()
                        Button { settings.neverSuggest.removeAll { $0 == key } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Remove \(DisplayText.escaped(name(forNeverSuggest: key)))")
                    }
                }
                Text("Suggestions are a heuristic. StorageHub never quits anything on its own.")
                    .font(.caption).foregroundStyle(.secondary)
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
        .frame(width: 480, height: 620)
        .onAppear { launchAtLogin.refresh() }
        .onChange(of: model.settings.samplingPolicy) { model.memory.reschedule() }
        .onChange(of: model.settings.quitAdvisorConfig) { model.memory.updateSuggestions() }
        .onChange(of: model.settings.quitSuggestionsEnabled) { model.memory.updateSuggestions() }
        .onChange(of: model.settings.neverSuggest) { model.memory.updateSuggestions() }
    }

    /// Running regular apps not already excluded.
    private var neverSuggestCandidates: [(key: String, name: String)] {
        let excluded = Set(model.settings.neverSuggest)
        return (model.memory.snapshot?.groups ?? [])
            .filter { $0.isRegularApp && $0.bundleID != model.memory.selfBundleID }
            .map { (key: $0.bundleID ?? $0.id, name: $0.displayName) }
            .filter { !excluded.contains($0.key) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func name(forNeverSuggest key: String) -> String {
        model.memory.snapshot?.groups.first { ($0.bundleID ?? $0.id) == key }?.displayName ?? key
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
