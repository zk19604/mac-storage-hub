import SwiftUI
import StorageHubCore

/// The popover: one small sheet with three tabs.
struct MenuBarContentView: View {
    enum Tab: Hashable { case storage, apps, health }

    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @State private var tab: Tab = .storage

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text("storagehub").font(.system(size: 13, weight: .black).width(.expanded)).lineLimit(1).fixedSize()
                Rule().frame(minWidth: 8)
                SheetTabs(tabs: [(.storage, "storage"), (.apps, "apps"), (.health, "health")], selection: $tab, size: 10, spacing: 8)
                    .fixedSize()
                if model.health.hasUnseenSerious { SignalMark(size: 9, accessibility: "New security findings") }
            }
            .padding(.horizontal, 14)
            .frame(height: 38)
            .background(Theme.sheet)
            .overlay(alignment: .bottom) { Rule() }

            Group {
                switch tab {
                case .storage: storage
                case .apps:
                    MemorySection { model.mainSection = .apps; openMain() }
                case .health: health
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 4) {
                Button("Open") { openMain() }.buttonStyle(.sheet(.secondary))
                Button("Settings") {
                    openSettings()
                    NSApp.activate(ignoringOtherApps: true)
                }
                .buttonStyle(.sheet(.quiet))
                Spacer()
                Button("Quit") { NSApplication.shared.terminate(nil) }
                    .buttonStyle(.sheet(.quiet))
                    .keyboardShortcut("q")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .overlay(alignment: .top) { Rule() }
        }
        .frame(width: 360)
        .background(Theme.paper)
        .foregroundStyle(Theme.ink)
        .onAppear { model.refreshDisk() }
        .background(WindowVisibilityReporter { visible in
            model.memory.setVisible(.popover, visible)
            if visible { model.refreshDisk() }
        })
    }

    private var storage: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let space = model.diskSpace {
                HStack(spacing: 6) { MonoLabel("free space", size: 9); Spacer(); MonoLabel("of \(ByteFormat.string(space.totalBytes))", size: 9) }
                DisplayFigure(value: ByteFormat.string(space.availableBytes), size: 36)
                CapacityRail(usedFraction: space.usedFraction, height: 10)
            } else {
                Aside(text: model.diskError ?? "reading disk space")
            }
            Rule(color: Theme.faint)
            if model.lastScanDate != nil {
                SheetRow {
                    MonoLabel("safe to clean", size: 9)
                } trailing: {
                    Text(ByteFormat.string(model.safeReclaimableBytes)).font(Theme.mono(13, weight: .semibold))
                }
                Button("Quick clean (safe items)") {
                    openMain()
                    model.prepareQuickClean()
                }
                .buttonStyle(.sheetPrimary)
                .disabled(model.safeReclaimableBytes == 0 || model.isPreparingPlan || model.isCleaning)
                Aside(text: "opens a preview first")
            } else {
                Aside(text: "not scanned yet")
                Button(model.isScanning ? "Scanning…" : "Scan now") { model.startScan() }
                    .buttonStyle(.sheetPrimary)
                    .disabled(model.isScanning)
            }
        }
    }

    private var health: some View {
        let health = model.health
        return VStack(alignment: .leading, spacing: 8) {
            SheetRow {
                MonoLabel("thermal", size: 9)
            } trailing: {
                HStack(spacing: 4) {
                    if health.thermal >= .serious { SignalMark(size: 9) }
                    Text(health.thermal.word).font(Theme.mono(12, weight: .semibold))
                }
            }
            if model.settings.showTemperatures, let cpu = health.sensors?.cpuCelsius {
                SheetRow { MonoLabel("cpu", size: 9) } trailing: { Text(String(format: "%.0f °C", cpu)).font(Theme.mono(12)) }
            }
            SheetRow {
                MonoLabel("findings", size: 9)
            } trailing: {
                let items = health.visibleFindings
                Text(items.isEmpty ? "none" : "\(items.count) · highest \(items.map(\.severity).max()?.word ?? "")")
                    .font(Theme.mono(12, weight: .semibold))
            }
            if case .needsReview = health.baseline {
                Aside(text: "startup items not reviewed yet")
            }
            Button("Open Health") { model.mainSection = .health; openMain() }.buttonStyle(.sheet(.secondary))
            MonoLabel("heuristics, not antivirus", size: 8)
        }
        .task { await health.refreshSensors() }
    }

    private func openMain() {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}
