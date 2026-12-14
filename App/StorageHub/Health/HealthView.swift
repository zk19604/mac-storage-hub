import AppKit
import StorageHubCore
import SwiftUI

/// Thermal state, optional temperatures, and heuristic security findings. Everything here alerts;
/// nothing acts without a click, and Quit asks for confirmation.
struct HealthView: View {
    @Environment(AppModel.self) private var model
    @State private var quitTarget: Finding?

    var body: some View {
        let health = model.health
        SheetPage(parts: ["health", "thermal", "security"]) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(alignment: .top, spacing: 0) {
                        thermalCell(health)
                        temperatureCell(health)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    securityHeader(health)
                    findings(health)
                    Aside(text: "heuristics, not antivirus · for real-time protection see KnockKnock, BlockBlock and macOS XProtect")
                }
                .padding(18)
            }
        }
        .task {
            await health.refreshBaselineStatus()
            await health.refreshSensors()
            await model.runSecurityCheckIfDue()
        }
        .onAppear { health.markSeen() }
        .onDisappear { health.markSeen() }
        .confirmationDialog(quitTarget.map { "Quit \(DisplayText.escaped($0.title))?" } ?? "",
                            isPresented: Binding(get: { quitTarget != nil }, set: { if !$0 { quitTarget = nil } }),
                            presenting: quitTarget) { finding in
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
            Button("Quit") { quit(finding) }
        } message: { _ in
            Text("StorageHub asks the process to quit. It can refuse or ask to save. Nothing is deleted.")
        }
    }

    // MARK: Thermal

    private func thermalCell(_ health: HealthModel) -> some View {
        GridCell(label: "thermal state", mark: health.thermal >= .serious, padding: 20, fillHeight: true) {
            DisplayFigure(value: health.thermal.word, size: 40)
            Text(health.thermal.meaning).font(Theme.body(12)).foregroundStyle(Theme.graphite)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 3) {
                ForEach(ThermalLevel.allCases, id: \.self) { level in
                    Rectangle().fill(level <= health.thermal ? (level >= .serious ? Theme.signal : Theme.ink) : Theme.faint)
                        .frame(height: 6)
                }
            }
            .accessibilityHidden(true)
            let summary = health.thermalSummaryForToday
            MonoLabel("today: \(summary.elevatedSeconds / 60) min elevated · peak \(ThermalLevel(rawValue: summary.maxLevel)?.word ?? "nominal")", size: 9)
        }
    }

    private func temperatureCell(_ health: HealthModel) -> some View {
        GridCell(label: "temperatures", caption: "experimental", fillHeight: true) {
            if !model.settings.showTemperatures {
                Aside(text: "off · turn on \"Show temperatures\" in Settings › Advanced")
            } else if let reason = health.sensorsDisabledReason {
                Text(reason).font(Theme.body(12)).foregroundStyle(Theme.graphite)
            } else if let s = health.sensors {
                tempRow("cpu", s.cpuCelsius.map { String(format: "%.0f °C", $0) })
                tempRow("gpu", s.gpuCelsius.map { String(format: "%.0f °C", $0) })
                tempRow("battery", s.batteryCelsius.map { String(format: "%.0f °C", $0) })
                if !s.fanRPM.isEmpty { tempRow("fans", s.fanRPM.map { "\(Int($0))" }.joined(separator: " / ") + " rpm") }
            } else {
                Aside(text: "no readings on this Mac")
            }
            HStack {
                Button("Refresh") { Task { await health.refreshSensors() } }.buttonStyle(.sheet(.quiet))
                Button("Diagnostics") { model.sheet = .sensorDiagnostics }.buttonStyle(.sheet(.quiet))
            }
            .disabled(!model.settings.showTemperatures)
        }
        .frame(width: 280)
    }

    private func tempRow(_ label: String, _ value: String?) -> some View {
        SheetRow {
            MonoLabel(label, size: 10)
        } trailing: {
            Text(value ?? "—").font(Theme.mono(13, weight: .semibold))
        }
    }

    // MARK: Security

    @ViewBuilder
    private func securityHeader(_ health: HealthModel) -> some View {
        switch health.baseline {
        case .needsReview(let corrupt):
            SheetBanner(text: corrupt
                ? "The saved baseline couldn't be read, so nothing is trusted. Review the startup items again."
                : "Review the apps that start automatically once. After that, StorageHub tells you when one is added or changed.") {
                Button("Review startup items") { model.sheet = .baselineReview }.buttonStyle(.sheet(.primary))
            }
        case .active(let date, let count):
            HStack(spacing: 12) {
                MonoLabel("baseline: \(count) items · accepted \(date.formatted(date: .abbreviated, time: .omitted))", size: 9)
                if let report = health.report {
                    MonoLabel("· checked \(report.checkedProcesses) processes \(report.date.formatted(.relative(presentation: .named)))", size: 9)
                    if report.unreadableDirectories > 0 { MonoLabel("· \(report.unreadableDirectories) folders unreadable", size: 9) }
                }
                Spacer()
                Button(health.isChecking ? "Checking…" : "Check now") { Task { await model.runSecurityCheckIfDue(force: true) } }
                    .buttonStyle(.sheet(.secondary))
                    .disabled(health.isChecking || !model.settings.securityChecksEnabled)
                Button("Review again") { model.sheet = .baselineReview }.buttonStyle(.sheet(.quiet))
            }
        }
        if let error = health.securityError {
            SheetBanner(text: error) { EmptyView() }
        }
    }

    @ViewBuilder
    private func findings(_ health: HealthModel) -> some View {
        let items = health.visibleFindings
        if !model.settings.securityChecksEnabled {
            SheetEmptyState(title: "Security checks are off", detail: "turn them on in Settings › Security")
        } else if items.isEmpty {
            if health.report == nil {
                SheetEmptyState(title: "Not checked yet", detail: "checking now · the first pass reads every signature and can take a few seconds")
            } else {
                SheetEmptyState(title: "Nothing flagged", detail: "no process or startup item matched the heuristics")
            }
        } else {
            GridCell(label: "findings", caption: "\(items.count)") {
                VStack(spacing: 0) {
                    ForEach(items) { FindingRow(finding: $0, onQuit: { quitTarget = $0 }) }
                }
            }
        }
    }

    private func quit(_ finding: Finding) {
        guard let pid = finding.pid,
              let group = model.memory.snapshot?.groups.first(where: { $0.processes.contains { $0.pid == pid } }) else { return }
        model.memory.quit(group.id)
    }
}

struct SeverityMark: View {
    let severity: FindingSeverity
    var body: some View {
        HStack(spacing: 2) {
            ForEach(1...3, id: \.self) { i in
                Rectangle().fill(i <= severity.rawValue ? (severity == .high ? Theme.signal : Theme.ink) : Theme.faint)
                    .frame(width: 5, height: 10)
            }
            MonoLabel(severity.word, size: 9, color: Theme.ink).padding(.leading, 4)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Severity \(severity.word)")
    }
}

private struct FindingRow: View {
    @Environment(AppModel.self) private var model
    let finding: Finding
    let onQuit: (Finding) -> Void
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                SeverityMark(severity: finding.severity).frame(width: 100, alignment: .leading)
                Text(verbatim: DisplayText.escaped(finding.title)).font(Theme.body(13, weight: .semibold)).lineLimit(1)
                Spacer()
                Button(expanded ? "Less" : "Why?") { expanded.toggle() }.buttonStyle(.sheet(.quiet))
            }
            Text(verbatim: DisplayText.escaped(finding.subjectPath)).font(Theme.mono(10)).foregroundStyle(Theme.graphite)
                .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            if expanded {
                Text(verbatim: DisplayText.escaped(finding.explanation)).font(Theme.body(12)).fixedSize(horizontal: false, vertical: true)
                ForEach(finding.evidence, id: \.self) { line in
                    Text(verbatim: "· " + DisplayText.escaped(line)).font(Theme.mono(10)).foregroundStyle(Theme.graphite)
                }
            }
            HStack(spacing: 6) {
                ForEach(finding.actions, id: \.self) { action in
                    switch action {
                    case .revealInFinder:
                        Button("Reveal") { model.health.reveal(finding.programPath ?? finding.subjectPath) }.buttonStyle(.sheet(.secondary))
                    case .openPlist:
                        Button("Open plist") { model.health.reveal(finding.subjectPath) }.buttonStyle(.sheet(.secondary))
                    case .quit:
                        Button("Quit…") { onQuit(finding) }.buttonStyle(.sheet(.secondary))
                    case .markTrusted:
                        Button(finding.kind == .persistence ? "Accept change" : "Mark trusted") { Task { await model.health.trust(finding) } }
                            .buttonStyle(.sheet(.secondary))
                            .help(finding.kind == .persistence ? "Adds exactly these contents to your baseline." : "Trusts this exact binary at this path.")
                    }
                }
                Spacer()
                Button("Dismiss") { model.health.dismiss(finding) }.buttonStyle(.sheet(.quiet))
            }
        }
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { Rule(color: Theme.faint) }
    }
}

/// First-run review: the user sees every startup item before it becomes the baseline.
struct BaselineReviewView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let health = model.health
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) { SignalMark(size: 11); MonoLabel("security / startup items", size: 10, color: Theme.ink) }
                Text("Review what starts automatically").font(Theme.title(22))
                Aside(text: "accepting makes this list the baseline · later additions and changes are flagged · nothing is changed or removed")
            }
            .padding(18)
            Rule()
            ScrollView {
                LazyVStack(spacing: 0) {
                    if health.isLoadingReview {
                        ProgressLine(fraction: 0.5).padding(.vertical, 20)
                    } else if health.reviewItems.isEmpty {
                        SheetEmptyState(title: "No startup items", detail: "nothing in the LaunchAgents or LaunchDaemons folders")
                    }
                    ForEach(health.reviewItems) { row in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(verbatim: DisplayText.escaped(row.item.label ?? (row.item.plistPath as NSString).lastPathComponent))
                                    .font(Theme.body(13, weight: .semibold))
                                Spacer()
                                if let f = row.preliminary { SeverityMark(severity: f.severity) }
                                MonoLabel(row.signature.map { signatureWord($0.kind) } ?? (row.programExists ? "unknown" : "missing program"), size: 9)
                            }
                            Text(verbatim: DisplayText.escaped(row.item.program ?? "no program")).font(Theme.mono(10)).foregroundStyle(Theme.graphite)
                                .lineLimit(1).truncationMode(.middle)
                            MonoLabel(row.item.scope.label, size: 8)
                        }
                        .padding(.vertical, 8)
                        .overlay(alignment: .bottom) { Rule(color: Theme.faint) }
                    }
                }
                .padding(.horizontal, 18)
            }
            Rule()
            HStack {
                Button("Cancel") { model.dismissSheet() }.buttonStyle(.sheetSecondary).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Accept \(health.reviewItems.count) items as baseline") {
                    Task { await health.acceptBaseline(); model.dismissSheet() }
                }
                .buttonStyle(.sheetPrimary)
                .disabled(health.isLoadingReview)
            }
            .padding(18)
        }
        .frame(width: 680, height: 560)
        .task { await health.loadReview() }
    }

    private func signatureWord(_ kind: SignatureKind) -> String {
        switch kind {
        case .apple: "apple"
        case .appStore: "app store"
        case .developerID: "developer id"
        case .otherCertificate: "signed"
        case .adHoc: "ad-hoc"
        case .unsigned: "unsigned"
        case .invalid: "invalid signature"
        case .unknown: "unknown"
        }
    }
}

struct SensorDiagnosticsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                MonoLabel("sensors / diagnostics", size: 10, color: Theme.ink)
                Text("Every sensor the helper can read").font(Theme.title(20))
                Aside(text: "read through private macOS interfaces in a separate process · names vary by chip")
            }
            .padding(18)
            Rule()
            ScrollView {
                LazyVStack(spacing: 0) {
                    if let reading = model.health.sensorDiagnostics, !reading.sensors.isEmpty {
                        ForEach(reading.sensors) { sensor in
                            SheetRow {
                                Text(verbatim: sensor.name).font(Theme.mono(11))
                            } trailing: {
                                MonoLabel(sensor.kind.rawValue, size: 9)
                                Text(sensor.kind == .fan ? "\(Int(sensor.value)) rpm" : String(format: "%.1f °C", sensor.value))
                                    .font(Theme.mono(11, weight: .semibold)).frame(width: 80, alignment: .trailing)
                            }
                        }
                    } else {
                        SheetEmptyState(title: "No sensors", detail: "the helper returned nothing or isn't available")
                    }
                }
                .padding(.horizontal, 18)
            }
            Rule()
            HStack { Spacer(); Button("Done") { model.dismissSheet() }.buttonStyle(.sheetPrimary).keyboardShortcut(.defaultAction) }
                .padding(18)
        }
        .frame(width: 560, height: 520)
        .task { await model.health.loadSensorDiagnostics() }
    }
}
