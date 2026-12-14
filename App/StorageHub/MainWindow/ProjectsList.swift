import StorageHubCore
import SwiftUI

/// Tracked projects first, then the ones discovery found elsewhere, each with an Add button.
struct ProjectsList: View {
    @Environment(AppModel.self) private var model
    let openCleanup: () -> Void

    var body: some View {
        let projects = model.projects
        let result = projects.result
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                GridCell(label: "your projects", caption: trackedCaption) {
                    if let tracked = result?.tracked, !tracked.isEmpty {
                        VStack(spacing: 0) {
                            ForEach(tracked) { project in
                                ProjectRow(project: project, reclaimable: reclaimable(project)) {
                                    if model.projects.isRoot(project) {
                                        Button("Stop tracking") { Task { await model.projects.stopTracking(project) } }
                                            .buttonStyle(.sheet(.quiet))
                                    }
                                }
                            }
                        }
                        if model.artifacts.contains(where: { $0.bytes > 0 }) {
                            HStack {
                                Spacer()
                                Button("Clean up build output") { openCleanup() }.buttonStyle(.sheet(.secondary))
                            }
                        }
                    } else if result == nil {
                        Aside(text: "looking for projects…")
                    } else {
                        Aside(text: "none tracked yet · add the ones found below")
                    }
                }

                GridCell(label: "found on this mac", caption: result.map { "\($0.suggestions.count) not tracked" },
                         mark: !(result?.suggestions.isEmpty ?? true)) {
                    if let skipped = result?.skippedProtected, !skipped.isEmpty {
                        SheetBanner(text: "\(skipped.map(\.lastPathComponent).joined(separator: ", ")) weren't searched. macOS asks before StorageHub can look inside them.", mark: false) {
                            Button("Search them too") { Task { await model.projects.searchProtectedFolders() } }
                                .buttonStyle(.sheet(.secondary))
                        }
                    }
                    if let suggestions = result?.suggestions, !suggestions.isEmpty {
                        HStack {
                            Aside(text: "folders with a package.json, Cargo.toml, pyproject.toml, Package.swift, Xcode project, go.mod or .git")
                            Spacer()
                            Button("Add all") { Task { await model.projects.addAll() } }.buttonStyle(.sheet(.secondary))
                        }
                        VStack(spacing: 0) {
                            ForEach(suggestions) { project in
                                ProjectRow(project: project, reclaimable: nil) {
                                    Button("Add") { Task { await model.projects.add(project) } }
                                        .buttonStyle(.sheet(.secondary))
                                        .accessibilityLabel("Add \(project.displayName)")
                                }
                            }
                        }
                    } else if result != nil {
                        Aside(text: "nothing else found · every project StorageHub can see is tracked")
                    }
                    if result?.truncated == true {
                        Aside(text: "stopped early: the search is capped at 500 projects and 20,000 folders")
                    }
                }

                HStack {
                    Aside(text: "searches your home folder (not Library, Movies, Music, Pictures, hidden or dependency folders) · nothing is changed")
                    Spacer()
                    Button(projects.isSearching ? "Searching…" : "Search again") { Task { await model.projects.search() } }
                        .buttonStyle(.sheet(.quiet))
                        .disabled(projects.isSearching)
                }
            }
            .padding(18)
        }
        .defaultScrollAnchor(.top)
    }

    private var trackedCaption: String {
        let n = model.settings.projectRoots.count
        return "\(n) tracked folder\(n == 1 ? "" : "s") · manage in settings › storage"
    }

    private func reclaimable(_ project: DiscoveredProject) -> Int64 {
        let root = project.url.standardizedFileURL.path
        return model.artifacts.filter { $0.url.path.hasPrefix(root + "/") }.reduce(0) { $0 + $1.bytes }
    }
}

private struct ProjectRow<Actions: View>: View {
    @Environment(AppModel.self) private var model
    let project: DiscoveredProject
    let reclaimable: Int64?
    @ViewBuilder var actions: Actions

    var body: some View {
        let active = project.isActive(now: Date(), staleDays: model.settings.staleDays)
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(verbatim: project.displayName).font(Theme.title(14)).lineLimit(1)
                    MonoLabel(project.kinds.map(\.displayName).joined(separator: " · "), size: 9)
                    if !active { StaleBadge() }
                }
                Text(verbatim: DisplayText.escaped(abbreviated(project.url.path)))
                    .font(Theme.mono(10)).foregroundStyle(Theme.graphite)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            MonoLabel(lastActivity, size: 9)
                .frame(width: 110, alignment: .trailing)
            if let reclaimable {
                Text(reclaimable > 0 ? ByteFormat.string(reclaimable) : "—")
                    .font(Theme.mono(12)).frame(width: 80, alignment: .trailing)
            }
            Button("Reveal") { model.reveal(project.url) }.buttonStyle(.sheet(.quiet))
            actions
        }
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) { Rule(color: Theme.faint) }
        .accessibilityElement(children: .contain)
    }

    private var lastActivity: String {
        guard project.lastActivity > Date(timeIntervalSince1970: 946_684_800) else { return "no activity date" }
        return project.lastActivity.formatted(.relative(presentation: .named))
    }

    private func abbreviated(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}
