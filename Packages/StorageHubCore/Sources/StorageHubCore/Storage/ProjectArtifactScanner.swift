import Foundation

public enum ArtifactKind: String, Codable, Sendable, CaseIterable {
    case nodeModules, nextCache, turboCache, nuxtCache, distOutput, buildOutput, rustTarget, pythonVenv, pycache, cocoapods

    /// History/AI-facing id for this artifact type. Stable.
    public var targetID: String {
        switch self {
        case .nodeModules: "stale_node_modules"
        case .nextCache: "stale_next_cache"
        case .turboCache: "stale_turbo"
        case .nuxtCache: "stale_nuxt_cache"
        case .distOutput: "stale_dist_output"
        case .buildOutput: "stale_build_output"
        case .rustTarget: "stale_rust_target"
        case .pythonVenv: "stale_venv"
        case .pycache: "stale_pycache"
        case .cocoapods: "stale_pods"
        }
    }

    /// Every folder name `ProjectArtifactScanner.match` can return a kind for.
    static let folderNames: Set<String> = [
        "node_modules", ".next", ".turbo", ".nuxt", "__pycache__", "dist", "build", "target", "Pods", "venv", ".venv",
    ]

    public var displayName: String {
        switch self {
        case .nodeModules: "node_modules"
        case .nextCache: ".next"
        case .turboCache: ".turbo"
        case .nuxtCache: ".nuxt"
        case .distOutput: "dist"
        case .buildOutput: "build"
        case .rustTarget: "target"
        case .pythonVenv: "virtualenv"
        case .pycache: "__pycache__"
        case .cocoapods: "Pods"
        }
    }

    public var explanation: String {
        switch self {
        case .nodeModules: "Installed JavaScript dependencies. Restored by `npm install` (or pnpm/yarn/bun)."
        case .nextCache: "Next.js build cache and output. Rebuilt by `next dev` or `next build`."
        case .turboCache: "Turborepo task cache. Rebuilt on the next run."
        case .nuxtCache: "Nuxt build cache and output. Rebuilt on the next run."
        case .distOutput: "Compiled output. Rebuilt by the project's build command."
        case .buildOutput: "Compiled output. Rebuilt by the project's build command."
        case .rustTarget: "Cargo build output. Rebuilt by `cargo build`, which can take a while."
        case .pythonVenv: "Python virtual environment. Recreate it and reinstall requirements to restore."
        case .pycache: "Compiled Python bytecode. Regenerated automatically."
        case .cocoapods: "Installed CocoaPods dependencies. Restored by `pod install`."
        }
    }
}

public struct ProjectArtifact: Codable, Identifiable, Sendable, Equatable {
    public var id: String { url.path }
    public let url: URL
    public let kind: ArtifactKind
    public var bytes: Int64
    public let projectName: String
    public let projectRoot: URL
    public let projectLastModified: Date
    public let isStale: Bool
    public var scanState: TargetState = .ok

    public init(url: URL, kind: ArtifactKind, bytes: Int64, projectName: String, projectRoot: URL,
                projectLastModified: Date, isStale: Bool) {
        self.url = url
        self.kind = kind
        self.bytes = bytes
        self.projectName = projectName
        self.projectRoot = projectRoot
        self.projectLastModified = projectLastModified
        self.isStale = isStale
    }
}

public struct ArtifactScanConfig: Sendable {
    public var roots: [URL]
    public var staleDays: Int
    /// Hide tiny hits (a lone __pycache__ is not worth a row).
    public var minimumBytes: Int64
    public var maxDepth: Int
    public var maxConcurrentSizing: Int

    public init(roots: [URL], staleDays: Int = 30, minimumBytes: Int64 = 0, maxDepth: Int = 10, maxConcurrentSizing: Int = 4) {
        self.roots = roots
        self.staleDays = staleDays
        self.minimumBytes = minimumBytes
        self.maxDepth = maxDepth
        self.maxConcurrentSizing = maxConcurrentSizing
    }

    public static func defaultRoots(home: URL, fs: FileSystem) -> [URL] {
        ["Developer", "Projects", "Code", "dev"].map { home.appendingPathComponent($0) }.filter { fs.isDirectory($0) }
    }
}

public actor ProjectArtifactScanner {
    private let fs: FileSystem
    private let clock: WallClock
    private let home: URL

    private static let projectMarkers = [
        "package.json", "Cargo.toml", "Podfile", "pyproject.toml", "requirements.txt", "setup.py", "Pipfile", ".git",
    ]
    private static let lockfiles = [
        "package.json", "package-lock.json", "yarn.lock", "pnpm-lock.yaml", "bun.lockb", "bun.lock",
        "Cargo.toml", "Cargo.lock", "Podfile", "Podfile.lock", "pyproject.toml", "requirements.txt",
        "uv.lock", "poetry.lock", "Pipfile", "Pipfile.lock",
    ]

    public init(fs: FileSystem, clock: WallClock = SystemWallClock(), home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.fs = fs
        self.clock = clock
        self.home = fs.resolvingSymlinks(home).standardizedFileURL
    }

    public func scan(_ config: ArtifactScanConfig,
                     onProgress: (@Sendable (ScanProgress) -> Void)? = nil) async -> [ProjectArtifact] {
        let fs = self.fs
        var hits: [(URL, ArtifactKind, URL)] = []   // artifact, kind, root it was found under
        // Roots can overlap (a parent added by "Add all" next to an already tracked project). Without this, the
        // same folder was listed twice: double-counted totals and duplicate row IDs in the list.
        var seen: Set<String> = []
        for root in config.roots.prefix(600) where fs.isDirectory(root) {
            let canonical = fs.resolvingSymlinks(root).standardizedFileURL
            let folded = canonical.path.precomposedStringWithCanonicalMapping.lowercased()
            guard !["/", "/users", "/system", "/library", "/applications", "/usr", "/private", "/volumes",
                    home.path.precomposedStringWithCanonicalMapping.lowercased()].contains(folded),
                  !Self.hasLinkedComponent(root, fs: fs) else { continue }
            for (url, kind) in Self.discover(in: root, fs: fs, maxDepth: config.maxDepth) {
                if hits.count >= 10_000 { break }
                guard seen.insert(url.standardizedFileURL.path).inserted else { continue }
                hits.append((url, kind, root))
            }
            if Task.isCancelled { return [] }
        }

        var projectCache: [URL: (root: URL, modified: Date)] = [:]
        let now = clock.now
        let staleAfter = TimeInterval(config.staleDays) * 86_400
        var pending: [(url: URL, kind: ArtifactKind, project: URL, modified: Date)] = []
        for (url, kind, root) in hits {
            let parent = url.deletingLastPathComponent()
            let project: (root: URL, modified: Date)
            if let cached = projectCache[parent] {
                project = cached
            } else {
                let projectRoot = Self.projectRoot(for: parent, under: root, fs: fs)
                project = (projectRoot, Self.lastModified(of: projectRoot, fs: fs))
                projectCache[parent] = project
            }
            pending.append((url, kind, project.root, project.modified))
        }

        // Size in a bounded group; sizing is the slow part.
        var sized: [String: Int64] = [:]
        var denied: Set<String> = []
        var next = 0
        await withTaskGroup(of: (String, SizeResult).self) { group in
            func addNext() {
                guard next < pending.count, !Task.isCancelled else { return }
                let url = pending[next].url
                next += 1
                group.addTask { (url.path, fs.allocatedSize(of: url)) }
            }
            for _ in 0..<min(max(1, min(16, config.maxConcurrentSizing)), pending.count) { addNext() }
            while let (path, size) = await group.next() {
                sized[path] = size.bytes
                if size.hadPermissionErrors { denied.insert(path) }
                onProgress?(ScanProgress(completed: sized.count, total: pending.count, lastFinished: path))
                if Task.isCancelled { group.cancelAll() } else { addNext() }
            }
        }

        var artifacts: [ProjectArtifact] = pending.compactMap { item in
            guard let bytes = sized[item.url.path], bytes >= config.minimumBytes else { return nil }
            var artifact = ProjectArtifact(
                url: item.url, kind: item.kind, bytes: bytes,
                projectName: item.project.lastPathComponent, projectRoot: item.project,
                projectLastModified: item.modified,
                isStale: now.timeIntervalSince(item.modified) >= staleAfter)
            if denied.contains(item.url.path) { artifact.scanState = .needsFullDiskAccess }
            return artifact
        }
        artifacts.sort { a, b in
            if a.isStale != b.isStale { return a.isStale }
            return a.bytes > b.bytes
        }
        return artifacts
    }

    private static func hasLinkedComponent(_ root: URL, fs: FileSystem) -> Bool {
        var current = root
        while current.path != "/" {
            if !["/var", "/tmp", "/etc"].contains(current.path), fs.isSymlink(current) { return true }
            current.deleteLastPathComponent()
        }
        return false
    }

    // MARK: - Discovery

    /// Depth-first walk. A match is recorded and never descended into (the `skipDescendants` rule);
    /// symlinks and `.git` are never entered, so a link loop can't trap the walk.
    static func discover(in root: URL, fs: FileSystem, maxDepth: Int) -> [(URL, ArtifactKind)] {
        var found: [(URL, ArtifactKind)] = []
        var stack: [(URL, Int)] = [(root, 0)]
        // One budget per root. At 10,000 entries (source files included) a folder holding a few projects ran out
        // part way and the rest were silently never scanned; matches are not descended, so this stays cheap.
        var visited = 0
        var entryBudget = 2_000_000
        while let (directory, depth) = stack.popLast() {
            if Task.isCancelled || visited >= 200_000 { break }
            visited += 1
            guard let entries = try? fs.listDirectory(directory) else { continue }
            let siblings = Set(entries.map(\.name))
            for entry in entries {
                if entryBudget == 0 || found.count >= 10_000 { return found }
                entryBudget -= 1
                guard entry.isDirectory && !entry.isSymlink else { continue }
                if let kind = match(entry, siblings: siblings, fs: fs) {
                    found.append((entry.url, kind))
                    continue
                }
                // Other hidden folders (.git, .cache, .idea) are never project source.
                if entry.name.hasPrefix(".") { continue }
                if depth + 1 < min(32, max(0, maxDepth)), stack.count + visited < 200_000 { stack.append((entry.url, depth + 1)) }
            }
        }
        return found
    }

    static func match(_ entry: FSEntry, siblings: Set<String>, fs: FileSystem) -> ArtifactKind? {
        switch entry.name {
        case "node_modules": return .nodeModules
        case ".next": return .nextCache
        case ".turbo": return .turboCache
        case ".nuxt": return .nuxtCache
        case "__pycache__": return .pycache
        case "dist": return siblings.contains("package.json") ? .distOutput : nil
        case "build": return siblings.contains("package.json") ? .buildOutput : nil
        case "target": return siblings.contains("Cargo.toml") ? .rustTarget : nil
        case "Pods": return siblings.contains("Podfile") ? .cocoapods : nil
        case "venv", ".venv":
            return fs.exists(entry.url.appendingPathComponent("pyvenv.cfg")) ? .pythonVenv : nil
        default: return nil
        }
    }

    // MARK: - Project info

    /// Nearest directory at or above `directory` (up to the scan root) that looks like a project.
    static func projectRoot(for directory: URL, under root: URL, fs: FileSystem) -> URL {
        var current = directory
        let rootPath = root.standardizedFileURL.path
        while true {
            if projectMarkers.contains(where: { fs.exists(current.appendingPathComponent($0)) }) { return current }
            if current.standardizedFileURL.path == rootPath { break }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { break }
            current = parent
        }
        return directory
    }

    /// Newest mtime among top-level manifests/lockfiles, `src` (and its direct children), and `.git/index`.
    static func lastModified(of project: URL, fs: FileSystem) -> Date {
        var candidates: [URL] = lockfiles.map { project.appendingPathComponent($0) }
        candidates.append(project.appendingPathComponent(".git/index"))
        let src = project.appendingPathComponent("src")
        candidates.append(src)
        if let children = try? fs.listDirectory(src) { candidates += children.map(\.url) }
        let dates = candidates.compactMap { fs.modificationDate($0) }
        return dates.max() ?? fs.modificationDate(project) ?? .distantPast
    }
}
