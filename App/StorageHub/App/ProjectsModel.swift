import Foundation
import Observation
import StorageHubCore

/// Project auto-discovery for the Projects page. Read-only: it lists folders and, when the user asks, adds them
/// to the folders the artifact scan covers. Cleaning still goes through the normal preview.
@MainActor
@Observable
final class ProjectsModel {
    private(set) var result: ProjectDiscoveryResult?
    private(set) var isSearching = false
    private(set) var searchedAt: Date?

    @ObservationIgnored weak var app: AppModel?
    @ObservationIgnored private let fs = LocalFileSystem()
    @ObservationIgnored private let home = FileManager.default.homeDirectoryForCurrentUser
    @ObservationIgnored private lazy var discovery = ProjectDiscovery(fs: fs, home: home)

    /// Discovery walks folder listings only; ten minutes keeps reopening the page free.
    func refreshIfStale() async {
        if let searchedAt, Date().timeIntervalSince(searchedAt) < 600 { return }
        await search()
    }

    func search() async {
        guard let app, !isSearching else { return }
        isSearching = true
        defer { isSearching = false }
        let granted = app.fdaStatus == .granted
        let config = ProjectDiscoveryConfig(
            trackedRoots: app.settings.projectRoots.map { URL(fileURLWithPath: $0) },
            skipProtected: !(granted || app.settings.searchProtectedFolders))
        let started = Date()
        let found = await discovery.discover(config)
        result = found
        searchedAt = Date()
        Log.storage.info("Project discovery: \(found.projects.count, privacy: .public) projects in \(Date().timeIntervalSince(started), format: .fixed(precision: 2), privacy: .public) s")
    }

    /// The user chose to look in Desktop, Documents and Downloads; macOS may ask once per folder.
    func searchProtectedFolders() async {
        app?.settings.searchProtectedFolders = true
        await search()
    }

    func add(_ project: DiscoveredProject) async {
        await add(roots: [project.url])
    }

    func addAll() async {
        guard let suggestions = result?.suggestions, !suggestions.isEmpty else { return }
        await add(roots: ProjectDiscovery.rootsToAdd(for: suggestions, home: home))
    }

    /// The project a build folder belongs to, as the user thinks of it: the outermost discovered project
    /// ("Cambridge-Assistant"), not the nearest manifest ("web"). Falls back to the scanner's project root.
    func owner(of artifact: ProjectArtifact) -> URL {
        let path = artifact.url.standardizedFileURL.path
        if let project = result?.projects.first(where: { path.hasPrefix($0.url.standardizedFileURL.path + "/") }) {
            return project.url
        }
        return artifact.projectRoot
    }

    /// Paths the user may remove from tracking (only exact roots they or "Add" put there).
    func isRoot(_ project: DiscoveredProject) -> Bool {
        app?.settings.projectRoots.contains(project.url.path) ?? false
    }

    func stopTracking(_ project: DiscoveredProject) async {
        guard let app else { return }
        app.settings.projectRoots.removeAll { $0 == project.url.path }
        await search()
        app.startScan()
    }

    private func add(roots: [URL]) async {
        guard let app else { return }
        var current = app.settings.projectRoots
        for root in roots where !current.contains(root.path) && current.count < 64 { current.append(root.path) }
        app.settings.projectRoots = current
        await search()
        app.startScan()   // measure the new projects' node_modules, builds and venvs
    }
}
