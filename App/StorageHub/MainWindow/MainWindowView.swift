import SwiftUI

enum MainSection: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case clean = "Clean"
    case artifacts = "Project artifacts"
    case history = "History"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .overview: "chart.bar.xaxis"
        case .clean: "sparkles"
        case .artifacts: "folder.badge.gearshape"
        case .history: "clock.arrow.circlepath"
        }
    }
}

struct MainWindowView: View {
    @Environment(AppModel.self) private var model
    @State private var section: MainSection? = .overview

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(MainSection.allCases, selection: $section) { item in
                Label(item.rawValue, systemImage: item.symbol).tag(item)
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190)
        } detail: {
            switch section ?? .overview {
            case .overview: OverviewView()
            case .clean: CleanView()
            case .artifacts: ArtifactsView()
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
