import AppKit
import StorageHubCore
import SwiftUI

/// Settings, in six tabs. Native form controls (they carry keyboard and VoiceOver support), tinted ink.
struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            StorageSettings().tabItem { Label("Storage", systemImage: "internaldrive") }
            AppsSettings().tabItem { Label("Apps", systemImage: "memorychip") }
            NotificationSettings().tabItem { Label("Notifications", systemImage: "bell") }
            SecuritySettings().tabItem { Label("Security", systemImage: "lock.shield") }
            AdvancedSettings().tabItem { Label("Advanced", systemImage: "slider.horizontal.3") }
        }
        .frame(width: 540, height: 560)
        .tint(Theme.ink)
    }
}

private struct Note: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.caption).foregroundStyle(Theme.graphite).fixedSize(horizontal: false, vertical: true) }
}

// MARK: - General

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @State private var launchAtLogin = LaunchAtLogin()
    @State private var confirmReset = false

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section {
                Toggle("Launch at login", isOn: Binding(get: { launchAtLogin.isEnabled }, set: { launchAtLogin.setEnabled($0) }))
                if launchAtLogin.needsApproval {
                    Note("Approval needed in System Settings › General › Login Items.")
                    Button("Open Login Items…") { LaunchAtLogin.openLoginItemsSettings() }
                }
                if let message = launchAtLogin.errorMessage { Text(message).font(.callout).foregroundStyle(Theme.signal) }
                Picker("Menu bar shows", selection: $settings.menuBarTitleMode) {
                    ForEach(MenuBarTitleMode.allCases) { Text($0.label).tag($0) }
                }
                Picker("Appearance", selection: $settings.appearance) {
                    ForEach(AppearanceMode.allCases) { Text($0.label).tag($0) }
                }
            }
            Section("Battery saver") {
                Picker("Battery saver", selection: $settings.batterySaver) {
                    Text("Automatic").tag(BatterySaverSetting.auto)
                    Text("Always on").tag(BatterySaverSetting.on)
                    Text("Off").tag(BatterySaverSetting.off)
                }
                Toggle("Count running on battery as a reason (automatic mode)", isOn: $settings.slowSamplingOnBattery)
                    .disabled(settings.batterySaver != .auto)
                LabeledContent("Right now", value: model.isSavingPower ? "saving power" : "normal")
                Note("Battery saver triples every polling interval and pauses temperature readings. Automatic turns on in Low Power Mode, and on battery if the option above is on.")
            }
            Section("Data") {
                Button("Reset all data…", role: .destructive) { confirmReset = true }
                Note("Removes StorageHub's own history, logs, caches, security baseline and settings. Your files are never touched.")
                Note("To uninstall: quit StorageHub, use Reset all data first if you want, then drag StorageHub from Applications to the Trash.")
            }
        }
        .formStyle(.grouped)
        .onAppear { launchAtLogin.refresh() }
        .sheet(isPresented: $confirmReset) { ResetAllDataSheet() }
    }
}

/// Lists the exact folders before anything is removed.
private struct ResetAllDataSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var outcomes: [DataReset.Outcome]?

    var body: some View {
        let targets = model.resetTargets
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) { SignalMark(size: 11); MonoLabel("reset / all data", size: 10, color: Theme.ink) }
            Text("Reset all StorageHub data?").font(Theme.title(20))
            Text("These folders are removed permanently, and StorageHub's settings are cleared. Nothing else is touched. StorageHub quits afterwards.")
                .font(Theme.body(12)).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(targets, id: \.self) { url in
                    Text(verbatim: DisplayText.escaped(url.path)).font(Theme.mono(10)).textSelection(.enabled)
                }
                Text("Preferences: \(Bundle.main.bundleIdentifier ?? "")").font(Theme.mono(10))
            }
            .padding(10)
            .overlay(Rectangle().strokeBorder(Theme.rule, lineWidth: Theme.hairline))
            if let outcomes {
                ForEach(outcomes.filter { $0.error != nil }, id: \.path) { Text(verbatim: "Couldn't remove \($0.path)").font(Theme.body(11)).foregroundStyle(Theme.signal) }
            }
            HStack {
                Button("Cancel") { dismiss() }.buttonStyle(.sheetSecondary).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Remove and quit") { outcomes = model.resetAllData() }.buttonStyle(.sheetDestructive)
            }
        }
        .padding(22)
        .frame(width: 520)
        .background(Theme.paper)
    }
}

// MARK: - Storage

private struct StorageSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section("Cleaning") {
                Toggle("Dry run (never change anything)", isOn: $settings.dryRun)
                Toggle("Delete safe-tier caches permanently", isOn: $settings.safeTierPermanent)
                Toggle("Delete review-tier items and project artifacts permanently", isOn: $settings.reviewTierPermanent)
                Note("Default is Move to Trash. Trash does not free disk space until emptied. Permanent deletion asks for an extra confirmation in every preview.")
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
                    Note("No folders. Add one to find stale node_modules and build output.")
                }
                Button("Add folder…") { addFolder() }
                Toggle("Also scan projects found automatically", isOn: $settings.scanDiscoveredProjects)
                Note("Measures node_modules, builds and virtual environments in every project on the Projects page, not only the folders above.")
                Picker("Stale after", selection: $settings.staleDays) {
                    ForEach(AppSettings.staleOptions, id: \.self) { Text("\($0) days").tag($0) }
                }
            }
        }
        .formStyle(.grouped)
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

// MARK: - Apps

private struct AppsSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section("Apps and memory") {
                Toggle("Keep monitoring when StorageHub is closed", isOn: $settings.monitorInBackground)
                Picker("Check every", selection: $settings.backgroundIntervalSeconds) {
                    ForEach(AppSettings.backgroundIntervalOptions, id: \.self) { seconds in
                        Text(seconds < 60 ? "\(seconds) seconds" : "\(seconds / 60) min").tag(seconds)
                    }
                }
                .disabled(!settings.monitorInBackground)
                Note("While the popover or Apps window is open it updates every 3 s. Battery saver slows it down.")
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
                    ForEach(AppSettings.suggestMemoryOptions, id: \.self) { mb in Text(MemoryFormat.bytes(UInt64(mb) << 20)).tag(mb) }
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
                Note("Suggestions are a heuristic. StorageHub never quits anything on its own.")
            }
        }
        .formStyle(.grouped)
        .onChange(of: model.settings.samplingPolicy) { model.memory.reschedule() }
        .onChange(of: model.settings.quitAdvisorConfig) { model.memory.updateSuggestions() }
        .onChange(of: model.settings.quitSuggestionsEnabled) { model.memory.updateSuggestions() }
        .onChange(of: model.settings.neverSuggest) { model.memory.updateSuggestions() }
    }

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
}

// MARK: - Notifications

private struct NotificationSettings: View {
    @Environment(AppModel.self) private var model
    private let weekdays = Calendar.current.weekdaySymbols

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section("Daily greeting") {
                Toggle("Greet me on the first unlock of the day", isOn: $settings.greeting.enabled)
                Picker("Show as", selection: $settings.greetingStyle) {
                    ForEach(GreetingStyle.allCases) { Text($0.label).tag($0) }
                }
                .disabled(!settings.greeting.enabled)
                Picker("Not before", selection: $settings.greeting.earliestHour) {
                    ForEach(0..<24, id: \.self) { Text(String(format: "%02d:00", $0)).tag($0) }
                }
                .disabled(!settings.greeting.enabled)
                Button("Simulate first unlock") { model.scheduler.simulateUnlock() }
                Note("At most one greeting a day. Simulating on a day that already had one shows nothing.")
            }
            Section("Weekly report") {
                Toggle("Tell me when the weekly report is ready", isOn: $settings.report.enabled)
                Picker("Report day", selection: Binding(get: { settings.report.weekday ?? 0 },
                                                         set: { settings.report.weekday = $0 == 0 ? nil : $0 })) {
                    Text("Every 7 days").tag(0)
                    ForEach(1...7, id: \.self) { Text(weekdays[$0 - 1]).tag($0) }
                }
                .disabled(!settings.report.enabled)
                Button("Open weekly report") { model.openWindow?("report") }
                Note("Reports are built on this Mac from local history. Nothing is sent anywhere.")
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Security

private struct SecuritySettings: View {
    @Environment(AppModel.self) private var model
    @State private var confirmReset = false

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section("Security checks") {
                Toggle("Check startup items and running programs", isOn: $settings.securityChecksEnabled)
                Note("Heuristics, not antivirus. StorageHub only alerts: it never kills, unloads or deletes anything. Checks run at most every 10 minutes (30 in battery saver).")
                Button("Review startup items…") { model.mainSection = .health; model.openWindow?("main"); model.sheet = .baselineReview }
                Button("Reset baseline and trusted list…", role: .destructive) { confirmReset = true }
            }
            Section("For real protection") {
                Note("Keep macOS updated (XProtect and Gatekeeper are built in). For real-time persistence alerts, consider Objective-See's BlockBlock; for a thorough one-off scan, KnockKnock.")
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Reset the security baseline and trusted list?", isPresented: $confirmReset) {
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
            Button("Reset", role: .destructive) { Task { await model.health.resetSecurity() } }
        } message: {
            Text("You'll review your startup items again. Dismissed findings come back.")
        }
    }
}

// MARK: - Advanced

private struct AdvancedSettings: View {
    @Environment(AppModel.self) private var model
    @State private var confirmHistoryReset = false
    @State private var copied = false

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section("Temperatures") {
                Toggle("Show temperatures (experimental)", isOn: $settings.showTemperatures)
                Note("Reads CPU, GPU, battery and fan sensors through private macOS interfaces in a separate helper process. If it fails three times it turns itself off until restart. Thermal state (public) is always shown.")
                Button("Sensor diagnostics…") { model.mainSection = .health; model.openWindow?("main"); model.sheet = .sensorDiagnostics }
                    .disabled(!settings.showTemperatures)
            }
            Section("History") {
                Picker("Keep history for", selection: $settings.historyRetentionDays) {
                    ForEach(AppSettings.retentionOptions, id: \.self) { Text("\($0) days").tag($0) }
                }
                Note("Applies the next time StorageHub starts.")
                Button("Reset history…", role: .destructive) { confirmHistoryReset = true }
            }
            Section("Updates") {
                Toggle("Check for updates weekly", isOn: $settings.updateChecksEnabled)
                HStack {
                    Button(model.updates.isChecking ? "Checking…" : "Check now") { Task { await model.updates.checkNow() } }
                        .disabled(model.updates.isChecking)
                    Spacer()
                    Text(updateStatus).font(.caption).foregroundStyle(Theme.graphite)
                }
                if let update = model.updates.availableUpdate {
                    Button("Open the \(update.version) release page") { model.updates.openRelease() }
                }
                Note("This is StorageHub's only network call: an anonymous request to api.github.com for this app's release list. It never downloads or installs anything; a newer version opens its GitHub page in your browser.")
            }
            Section("Diagnostics") {
                Button(copied ? "Copied" : "Copy diagnostics") { model.copyDiagnostics(); copied = true }
                Note("Versions, settings flags, permission states and recent errors. Paths, names, emails and keys are removed.")
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Reset history?", isPresented: $confirmHistoryReset) {
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
            Button("Reset history", role: .destructive) { Task { await model.history.reset() } }
        } message: {
            Text("Deletes the daily snapshots used by the weekly report. The clean log is kept.")
        }
    }

    private var updateStatus: String {
        switch model.updates.result {
        case nil: model.settings.lastUpdateCheck.map { "Last checked \($0.formatted(.relative(presentation: .named)))" } ?? "Never checked"
        case .upToDate?: "Up to date (\(UpdateModel.currentVersion))"
        case .available(let version, _)?: "Version \(version) is available"
        case .rateLimited?: "GitHub asked us to wait. Try later."
        case .failed(let why)?: why
        case .notConfigured?: "Not configured in this build"
        }
    }
}
