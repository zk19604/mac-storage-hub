import StorageHubCore
import SwiftUI

/// Projects page: what StorageHub found on this Mac, and the build output it can clean in tracked projects.
struct ArtifactsView: View {
    @Environment(AppModel.self) private var model
    @State private var tab: Tab = .projects

    enum Tab: Hashable { case projects, cleanup }

    var body: some View {
        SheetPage(parts: ["projects", "artifacts"]) {
            HStack(spacing: 12) {
                SheetTabs(tabs: [(Tab.projects, "Projects"), (Tab.cleanup, cleanupTitle)], selection: $tab)
                Spacer()
                // Here, not inside the scroll view: a row appearing and disappearing above the list shifted it.
                if model.projects.isSearching {
                    ProgressView().controlSize(.small)
                    MonoLabel("searching for projects…", size: 9)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .overlay(alignment: .bottom) { Rule() }
            switch tab {
            case .projects: ProjectsList(openCleanup: { tab = .cleanup })
            case .cleanup: ArtifactCleanupView()
            }
        }
        .task { await model.projects.refreshIfStale() }
    }

    private var cleanupTitle: String {
        let bytes = model.artifacts.reduce(0) { $0 + $1.bytes }
        return bytes > 0 ? "Clean up · \(ByteFormat.string(bytes))" : "Clean up"
    }
}

private struct ArtifactCleanupView: View {
    @Environment(AppModel.self) private var model
    @State private var sort: Sort = .staleness

    enum Sort: String, CaseIterable, Identifiable, Hashable {
        case staleness = "Staleness"
        case size = "Size"
        var id: String { rawValue }
    }

    private struct ProjectGroup: Identifiable {
        let id: String
        let name: String
        let root: URL
        let modified: Date
        let isStale: Bool
        let items: [ProjectArtifact]
        var bytes: Int64 { items.reduce(0) { $0 + $1.bytes } }
    }

    private var groups: [ProjectGroup] {
        let byProject = Dictionary(grouping: model.artifacts, by: { model.projects.owner(of: $0) })
        let built = byProject.map { owner, items in
            ProjectGroup(id: owner.path, name: owner.lastPathComponent, root: owner,
                         modified: items.map(\.projectLastModified).max() ?? .distantPast,
                         isStale: items.allSatisfy(\.isStale),
                         items: items.sorted { $0.bytes > $1.bytes })
        }
        switch sort {
        case .size: return built.sorted { $0.bytes > $1.bytes }
        case .staleness: return built.sorted { a, b in a.isStale != b.isStale ? a.isStale : a.modified < b.modified }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            ScrollView {
                LazyVStack(spacing: 0) {
                    if model.artifacts.isEmpty {
                        SheetEmptyState(
                            title: model.lastScanDate == nil ? "Scan first" : "No project artifacts found",
                            detail: model.settings.projectRoots.isEmpty
                                ? "add projects on the Projects tab to look for node_modules, build output and virtualenvs"
                                : "nothing reclaimable in your tracked projects")
                    }
                    ForEach(groups) { group in
                        GridCell(label: nil) {
                            HStack(spacing: 8) {
                                Text(verbatim: DisplayText.escaped(group.name)).font(Theme.title(15))
                                if group.isStale { StaleBadge() }
                                Spacer()
                                MonoLabel("modified \(group.modified.formatted(date: .abbreviated, time: .omitted))", size: 9)
                                Text(ByteFormat.string(group.bytes)).font(Theme.mono(12, weight: .semibold))
                            }
                            VStack(spacing: 0) { ForEach(group.items) { ArtifactRow(artifact: $0) } }
                        }
                        .padding(.bottom, -Theme.hairline)
                    }
                }
                .padding(18)
            }
            footer
        }
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            MonoLabel("sort", size: 9)
            SheetTabs(tabs: Sort.allCases.map { ($0, $0.rawValue) }, selection: $sort)
            Spacer()
            Button("Select all stale") { model.selectAllStaleArtifacts() }
                .buttonStyle(.sheet(.secondary))
                .disabled(!model.artifacts.contains(where: \.isStale))
            Button("Clear") { model.clearArtifactSelection() }
                .buttonStyle(.sheet(.quiet))
                .disabled(model.selectedArtifactIDs.isEmpty)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { Rule() }
    }

    private var footer: some View {
        let selected = model.artifacts.filter { model.selectedArtifactIDs.contains($0.id) }
        return HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                MonoLabel("selected", size: 9)
                Text(ByteFormat.string(selected.reduce(0) { $0 + $1.bytes })).font(Theme.title(20))
            }
            Aside(text: "stale = no project activity for \(model.settings.staleDays)+ days · items go to the Trash")
            Spacer()
            Button("Review & clean") { model.prepareSelectionPlan() }
                .buttonStyle(.sheetPrimary)
                .disabled(model.selectionCount == 0 || model.isPreparingPlan || model.isCleaning)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(Theme.sheet)
        .overlay(alignment: .top) { Rule() }
    }
}

/// One build-output folder with its checkbox. Shared by the Clean page and Projects › Clean up (one selection).
struct ArtifactRow: View {
    @Environment(AppModel.self) private var model
    let artifact: ProjectArtifact

    var body: some View {
        HStack(spacing: 10) {
            SheetCheckbox(isOn: Binding(
                get: { model.selectedArtifactIDs.contains(artifact.id) },
                set: { on in
                    if on { model.selectedArtifactIDs.insert(artifact.id) } else { model.selectedArtifactIDs.remove(artifact.id) }
                }), label: "Select \(DisplayText.escaped(artifact.projectName)) \(artifact.kind.displayName)")
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(artifact.kind.displayName).font(Theme.body(13))
                    RiskBadge(risk: .review)
                }
                Text(verbatim: DisplayText.escaped(artifact.url.path))
                    .font(Theme.mono(10)).foregroundStyle(Theme.graphite)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Text(ByteFormat.string(artifact.bytes)).font(Theme.mono(12))
            Button("Reveal") { model.reveal(artifact.url) }.buttonStyle(.sheet(.quiet))
        }
        .padding(.vertical, 7)
        .overlay(alignment: .bottom) { Rule(color: Theme.faint) }
    }
}
