import StorageHubCore
import SwiftUI

struct ArtifactsView: View {
    @Environment(AppModel.self) private var model
    @State private var sort: Sort = .staleness

    enum Sort: String, CaseIterable, Identifiable {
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
        let byProject = Dictionary(grouping: model.artifacts, by: { $0.projectRoot.path })
        let built = byProject.map { path, items in
            ProjectGroup(id: path, name: items[0].projectName, root: items[0].projectRoot,
                         modified: items[0].projectLastModified, isStale: items[0].isStale,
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
            Divider()
            if model.artifacts.isEmpty {
                ContentUnavailableView(
                    model.lastScanDate == nil ? "Scan first" : "No project artifacts found",
                    systemImage: "folder",
                    description: Text(model.settings.projectRoots.isEmpty
                        ? "Add project folders in Settings to look for node_modules, build output and virtualenvs."
                        : "Nothing reclaimable found in your project folders."))
            } else {
                List {
                    ForEach(groups) { group in
                        Section {
                            ForEach(group.items) { ArtifactRow(artifact: $0) }
                        } header: {
                            HStack {
                                Text(DisplayText.escaped(group.name)).font(.headline)
                                if group.isStale { StaleBadge() }
                                Spacer()
                                Text("Last modified \(group.modified.formatted(date: .abbreviated, time: .omitted))")
                                    .font(.caption).foregroundStyle(.secondary)
                                Text(ByteFormat.string(group.bytes)).font(.caption).monospacedDigit()
                            }
                        }
                    }
                }
            }
            Divider()
            footer
        }
        .navigationTitle("Project artifacts")
    }

    private var toolbar: some View {
        HStack {
            Picker("Sort by", selection: $sort) {
                ForEach(Sort.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .frame(width: 220)
            Spacer()
            Button("Select all stale") { model.selectAllStaleArtifacts() }
                .disabled(!model.artifacts.contains(where: \.isStale))
            Button("Clear") { model.clearArtifactSelection() }
                .disabled(model.selectedArtifactIDs.isEmpty)
        }
        .padding(12)
    }

    private var footer: some View {
        let selected = model.artifacts.filter { model.selectedArtifactIDs.contains($0.id) }
        return HStack {
            Text("Selected: \(ByteFormat.string(selected.reduce(0) { $0 + $1.bytes }))").font(.headline)
            Text("Stale = no project activity for \(model.settings.staleDays)+ days. Items go to the Trash.")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("Review & Clean…") { model.prepareSelectionPlan() }
                .buttonStyle(.borderedProminent)
                .disabled(model.selectionCount == 0 || model.isPreparingPlan || model.isCleaning)
        }
        .padding(12)
    }
}

private struct ArtifactRow: View {
    @Environment(AppModel.self) private var model
    let artifact: ProjectArtifact

    var body: some View {
        HStack(spacing: 10) {
            Toggle("", isOn: Binding(
                get: { model.selectedArtifactIDs.contains(artifact.id) },
                set: { on in
                    if on { model.selectedArtifactIDs.insert(artifact.id) } else { model.selectedArtifactIDs.remove(artifact.id) }
                }))
                .labelsHidden()
                .accessibilityLabel("Select \(artifact.projectName) \(artifact.kind.displayName)")
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(artifact.kind.displayName)
                    RiskBadge(risk: .review)
                }
                Text(DisplayText.escaped(artifact.url.path))
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Text(ByteFormat.string(artifact.bytes)).monospacedDigit()
            Button { model.reveal(artifact.url) } label: { Image(systemName: "magnifyingglass") }
                .buttonStyle(.borderless)
                .help("Reveal in Finder")
                .accessibilityLabel("Reveal in Finder")
        }
    }
}
