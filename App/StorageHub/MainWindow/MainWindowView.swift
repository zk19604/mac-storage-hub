import StorageHubCore
import SwiftUI

enum MainSection: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case clean = "Clean"
    case artifacts = "Project artifacts"
    case apps = "Apps & Memory"
    case health = "Health"
    case history = "History"

    var id: String { rawValue }

    var index: String { String(format: "%02d", (Self.allCases.firstIndex(of: self) ?? 0) + 1) }

    var caption: String {
        switch self {
        case .overview: "disk / reclaimable"
        case .clean: "caches / tools"
        case .artifacts: "builds / deps"
        case .apps: "memory / quit"
        case .health: "thermal / security"
        case .history: "clean log"
        }
    }
}

/// The window is one sheet: an index rail on the left, the selected page on the right.
struct MainWindowView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 0) {
            rail
            Rule(axis: .vertical)
            Group {
                switch model.mainSection ?? .overview {
                case .overview: OverviewView()
                case .clean: CleanView()
                case .artifacts: ArtifactsView()
                case .apps: AppsMemoryView()
                case .health: HealthView()
                case .history: HistoryView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.paper)
        .foregroundStyle(Theme.ink)
        .tint(Theme.ink)
        .frame(minWidth: 900, minHeight: 600)
        .sheet(item: $model.sheet) { sheet in
            Group {
                switch sheet {
                case .preview: PreviewSheet()
                case .onboarding: OnboardingView()
                case .baselineReview: BaselineReviewView()
                case .sensorDiagnostics: SensorDiagnosticsView()
                }
            }
            .background(Theme.paper)
            .foregroundStyle(Theme.ink)
            .tint(Theme.ink)
        }
        .onAppear { model.presentOnboardingIfNeeded() }
    }

    private var rail: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("storagehub").font(.system(size: 20, weight: .black).width(.expanded))
                HStack(spacing: 6) {
                    SignalMark(size: 9)
                    MonoLabel("disk + memory + health", size: 9)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottom) { Rule() }

            ForEach(MainSection.allCases) { section in
                railItem(section)
            }
            Spacer()
            if let update = model.updates.availableUpdate {
                Button { model.updates.openRelease() } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) { SignalMark(size: 8); MonoLabel("update available", size: 9, color: Theme.ink) }
                        Text("Version \(update.version) on GitHub").font(Theme.body(11)).foregroundStyle(Theme.graphite)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .top) { Rule() }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Version \(update.version) is available. Opens the GitHub release page.")
            }
            if model.isSavingPower {
                HStack(spacing: 6) { Image(systemName: "leaf").font(.system(size: 9, weight: .light)); MonoLabel("battery saver on", size: 9) }
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .top) { Rule(color: Theme.faint) }
            }
            VStack(alignment: .leading, spacing: 0) {
                Button { openWindow(id: "report"); NSApp.activate(ignoringOtherApps: true) } label: {
                    railFooter("weekly report", symbol: "arrow.up.right")
                }
                .buttonStyle(.plain)
                SettingsLink { railFooter("settings", symbol: "slider.horizontal.3") }
                    .buttonStyle(.plain)
            }
        }
        .frame(width: 200)
        .background(Theme.sheet)
    }

    private func railItem(_ section: MainSection) -> some View {
        let selected = (model.mainSection ?? .overview) == section
        let badge = section == .health && model.health.hasUnseenSerious
        return Button { model.mainSection = section } label: {
            HStack(alignment: .top, spacing: 10) {
                Text(section.index).font(Theme.mono(10)).foregroundStyle(selected ? Theme.onInk : Theme.graphite)
                VStack(alignment: .leading, spacing: 2) {
                    Text(section.rawValue).font(Theme.body(13, weight: .semibold))
                    Text(section.caption.uppercased()).font(Theme.label(8)).tracking(0.8)
                        .foregroundStyle(selected ? Theme.onInk.opacity(0.75) : Theme.graphite)
                }
                Spacer()
                if badge { SignalMark(size: 9, accessibility: "New findings") }
            }
            .foregroundStyle(selected ? Theme.onInk : Theme.ink)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Theme.ink : .clear)
            .overlay(alignment: .bottom) { Rule(color: Theme.faint) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .keyboardShortcut(KeyEquivalent(Character(String((MainSection.allCases.firstIndex(of: section) ?? 0) + 1))), modifiers: .command)
    }

    private func railFooter(_ text: String, symbol: String) -> some View {
        HStack {
            MonoLabel(text, size: 10, color: Theme.ink)
            Spacer()
            Image(systemName: symbol).font(.system(size: 10, weight: .light))
        }
        .padding(.horizontal, 16)
        .frame(height: 36)
        .overlay(alignment: .top) { Rule() }
        .contentShape(Rectangle())
    }
}
