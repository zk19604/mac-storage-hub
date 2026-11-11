import SwiftUI

enum MainSection: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case clean = "Clean"
    case artifacts = "Project artifacts"
    case apps = "Apps & Memory"
    case history = "History"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .overview: "chart.bar.xaxis"
        case .clean: "sparkles"
        case .artifacts: "folder.badge.gearshape"
        case .apps: "memorychip"
        case .history: "clock.arrow.circlepath"
        }
    }
}

struct MainWindowView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(MainSection.allCases, selection: $model.mainSection) { item in
                Label(item.rawValue, systemImage: item.symbol).tag(item)
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190)
        } detail: {
            switch model.mainSection ?? .overview {
            case .overview: OverviewView()
            case .clean: CleanView()
            case .artifacts: ArtifactsView()
            case .apps: AppsMemoryView()
            case .history: HistoryView()
            }
        }
        .frame(minWidth: 780, minHeight: 520)
        .sheet(item: $model.sheet) { sheet in
            switch sheet {
            case .preview: PreviewSheet()
            case .onboarding: OnboardingView()
            }
        }
        .onAppear { model.presentOnboardingIfNeeded() }
    }
}
