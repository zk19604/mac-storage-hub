import Foundation

/// What a folder looks like it is, from the files at its top level.
public enum ProjectKind: String, Sendable, CaseIterable {
    case node, deno, rust, python, swift, xcode, go, ruby, java, php, cocoapods, git

    public var displayName: String {
        switch self {
        case .node: "Node"
        case .deno: "Deno"
        case .rust: "Rust"
        case .python: "Python"
        case .swift: "Swift"
        case .xcode: "Xcode"
        case .go: "Go"
        case .ruby: "Ruby"
        case .java: "Java"
        case .php: "PHP"
        case .cocoapods: "CocoaPods"
        case .git: "Git"
        }
    }

    static func kinds(forTopLevel names: Set<String>) -> [ProjectKind] {
        var found: Set<ProjectKind> = []
        for name in names {
            switch name {
            case "package.json": found.insert(.node)
            case "deno.json", "deno.jsonc": found.insert(.deno)
            case "Cargo.toml": found.insert(.rust)
            case "pyproject.toml", "requirements.txt", "setup.py", "Pipfile": found.insert(.python)
            case "Package.swift": found.insert(.swift)
            case "go.mod": found.insert(.go)
            case "Gemfile": found.insert(.ruby)
            case "pom.xml", "build.gradle", "build.gradle.kts": found.insert(.java)
            case "composer.json": found.insert(.php)
            case "Podfile": found.insert(.cocoapods)
            case ".git": found.insert(.git)
            default:
                if name.hasSuffix(".xcodeproj") || name.hasSuffix(".xcworkspace") { found.insert(.xcode) }
            }
        }
        // A repo with a manifest is described by the manifest; "Git" alone means "some repository".
        if found.count > 1 { found.remove(.git) }
        return allCases.filter(found.contains)
    }
}

public struct DiscoveredProject: Identifiable, Sendable, Equatable {
    public var id: String { url.path }
    public let url: URL
    public let kinds: [ProjectKind]
    public let lastActivity: Date
    /// Inside one of the folders the artifact scan already covers.
    public let isTracked: Bool

    public init(url: URL, kinds: [ProjectKind], lastActivity: Date, isTracked: Bool) {
        self.url = url; self.kinds = kinds; self.lastActivity = lastActivity; self.isTracked = isTracked
    }

    public var name: String { url.lastPathComponent }
    /// Folder names come from anyone who can write to disk: escaped and bounded before display.
    public var displayName: String { Bounded.string(DisplayText.escaped(name), 80) }

    public func isActive(now: Date, staleDays: Int) -> Bool {
        now.timeIntervalSince(lastActivity) < TimeInterval(max(1, staleDays)) * 86_400
    }
}

public struct ProjectDiscoveryConfig: Sendable {
    public var trackedRoots: [URL]
    /// Desktop, Documents and Downloads are privacy-protected: without Full Disk Access, listing them asks the user.
    /// Skip them unless the user chose to search there.
    public var skipProtected: Bool
    public var maxDepth: Int
    public var maxProjects: Int
    public var maxDirectories: Int

    public init(trackedRoots: [URL], skipProtected: Bool, maxDepth: Int = 6, maxProjects: Int = 500, maxDirectories: Int = 20_000) {
        self.trackedRoots = trackedRoots
        self.skipProtected = skipProtected
        self.maxDepth = maxDepth
        self.maxProjects = maxProjects
        self.maxDirectories = maxDirectories
    }
}

public struct ProjectDiscoveryResult: Sendable, Equatable {
    public var projects: [DiscoveredProject] = []
    public var skippedProtected: [URL] = []
    /// A cap was hit; there may be more projects than listed.
    public var truncated = false

    public init() {}
    public var tracked: [DiscoveredProject] { projects.filter(\.isTracked) }
    public var suggestions: [DiscoveredProject] { projects.filter { !$0.isTracked } }
}

/// Read-only search for project folders. It never sizes, opens or changes anything; adding a suggestion only
/// widens what the artifact scan looks at, and every clean still goes through the preview.
public actor ProjectDiscovery {
    private let fs: FileSystem
    private let clock: WallClock
    private let home: URL

    /// Top-level home folders that hold media, apps or system data, never source.
    static let skippedInHome: Set<String> = ["Library", "Applications", "Movies", "Music", "Pictures", "Public"]
    public static let protectedInHome = ["Desktop", "Documents", "Downloads"]
    /// Dependency and build folders: full of manifests that aren't the user's projects.
    static let skippedAnywhere: Set<String> = ["node_modules", "Pods", "DerivedData", "vendor", "venv", "site-packages", "target"]
    static let bundleSuffixes = [".app", ".photoslibrary", ".musiclibrary", ".tvlibrary", ".xcarchive", ".bundle", ".framework"]

    public init(fs: FileSystem, clock: WallClock = SystemWallClock(), home: URL) {
        self.fs = fs
        self.clock = clock
        self.home = fs.resolvingSymlinks(home).standardizedFileURL
    }

    public func discover(_ config: ProjectDiscoveryConfig) -> ProjectDiscoveryResult {
        var walk = Walk(fs: fs, home: home, config: config)
        let tracked = config.trackedRoots.prefix(64).map { $0.standardizedFileURL }
        // Tracked folders first, so projects deeper than the home walk reaches (or outside home) still show.
        for root in tracked where !fs.isSymlink(root) && fs.isDirectory(root) {
            walk.run(from: root, isHome: false)
        }
        if config.skipProtected {
            walk.result.skippedProtected = Self.protectedInHome.map { home.appendingPathComponent($0) }.filter { fs.isDirectory($0) }
        }
        walk.run(from: home, isHome: true)

        let keys = tracked.map(Self.key)
        var projects = walk.found.map { url, kinds in
            let k = Self.key(url)
            return DiscoveredProject(url: url, kinds: kinds,
                                     lastActivity: ProjectArtifactScanner.lastModified(of: url, fs: fs),
                                     isTracked: keys.contains { k == $0 || k.hasPrefix($0 + "/") })
        }
        projects.sort { a, b in a.lastActivity != b.lastActivity ? a.lastActivity > b.lastActivity : a.name < b.name }
        walk.result.projects = projects
        return walk.result
    }

    /// Folders to add for "Add all". Three or more suggestions under one parent add the parent (fewer rows, and
    /// new projects there are picked up later); never home itself or Desktop/Documents/Downloads as a whole.
    public static func rootsToAdd(for suggestions: [DiscoveredProject], home: URL, limit: Int = 64) -> [URL] {
        let homeKey = key(home)
        let refused = Set([homeKey] + protectedInHome.map { key(home.appendingPathComponent($0)) })
        let byParent = Dictionary(grouping: suggestions) { key($0.url.deletingLastPathComponent()) }
        var roots: [URL] = []
        var seen: Set<String> = []
        for project in suggestions {
            let parent = project.url.deletingLastPathComponent()
            let parentKey = key(parent)
            let root = (byParent[parentKey]?.count ?? 0) >= 3 && !refused.contains(parentKey) ? parent : project.url
            if seen.insert(key(root)).inserted { roots.append(root.standardizedFileURL) }
        }
        return Array(roots.sorted { $0.path < $1.path }.prefix(max(0, limit)))
    }

    static func key(_ url: URL) -> String {
        let path = url.standardizedFileURL.path.precomposedStringWithCanonicalMapping.lowercased()
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    private struct Walk {
        let fs: FileSystem
        let home: URL
        let config: ProjectDiscoveryConfig
        var found: [(URL, [ProjectKind])] = []
        var visited: Set<String> = []
        var result = ProjectDiscoveryResult()

        init(fs: FileSystem, home: URL, config: ProjectDiscoveryConfig) {
            self.fs = fs; self.home = home; self.config = config
        }

        mutating func run(from root: URL, isHome: Bool) {
            var stack: [(URL, Int)] = [(root, 0)]
            let depthLimit = min(12, max(1, config.maxDepth))
            while let (directory, depth) = stack.popLast() {
                if Task.isCancelled { result.truncated = true; return }
                guard visited.insert(ProjectDiscovery.key(directory)).inserted else { continue }
                if visited.count > config.maxDirectories { result.truncated = true; return }
                guard let entries = try? fs.listDirectory(directory) else { continue }
                let names = Set(entries.prefix(5_000).map(\.name))
                let atHome = isHome && depth == 0
                if !atHome {
                    let kinds = ProjectKind.kinds(forTopLevel: names)
                    if !kinds.isEmpty {
                        if found.count >= config.maxProjects { result.truncated = true; return }
                        found.append((directory, kinds))
                        continue   // a project's subfolders (monorepo members, examples) belong to it
                    }
                }
                guard depth + 1 < depthLimit else { continue }
                for entry in entries.prefix(5_000) where entry.isDirectory && !entry.isSymlink {
                    let name = entry.name
                    if name.hasPrefix(".") || ProjectDiscovery.skippedAnywhere.contains(name)
                        || ProjectDiscovery.bundleSuffixes.contains(where: name.hasSuffix) { continue }
                    if atHome {
                        if ProjectDiscovery.skippedInHome.contains(name) { continue }
                        if config.skipProtected && ProjectDiscovery.protectedInHome.contains(name) { continue }
                    }
                    stack.append((entry.url, depth + 1))
                }
            }
        }
    }
}
