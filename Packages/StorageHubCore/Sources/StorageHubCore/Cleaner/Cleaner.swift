import Foundation

public actor Cleaner {
    /// Folders with more children than this are shown as a single "contents" row.
    static let expandLimit = 100

    public typealias Remeasure = @Sendable (_ targetID: String) async -> Int64?

    private let fs: FileSystem
    private let runner: ProcessRunner
    private let safety: PathSafety
    private let log: CleanLog
    private let disk: DiskSpaceService?
    private let running: RunningProcessProvider
    private let clock: WallClock
    private let remeasure: Remeasure
    private var issuedPlans: [UUID: CleanPlan] = [:]
    private var planTargets: [UUID: [CleanupTarget]] = [:]
    private let registry: @Sendable () -> [CleanupTarget]?
    private let projectRoots: @Sendable () -> [URL]?

    public init(fs: FileSystem, runner: ProcessRunner, safety: PathSafety, log: CleanLog,
                disk: DiskSpaceService? = nil, running: RunningProcessProvider = NoRunningProcesses(),
                clock: WallClock = SystemWallClock(),
                registry: @escaping @Sendable () -> [CleanupTarget]? = { nil },
                projectRoots: @escaping @Sendable () -> [URL]? = { nil }, remeasure: @escaping Remeasure = { _ in nil }) {
        self.fs = fs
        self.runner = runner
        self.safety = safety
        self.log = log
        self.disk = disk
        self.running = running
        self.clock = clock
        self.remeasure = remeasure
        self.registry = registry
        self.projectRoots = projectRoots
    }

    // MARK: - Plan

    /// Builds the exact list of actions. Nothing here changes the disk.
    /// Whether a clean of this target can do anything. The app only lets the user select (and only counts)
    /// targets for which this is true, so the selected size matches what the preview will actually clean.
    public static func canClean(_ target: CleanupTarget, runner: ProcessRunner) -> Bool {
        guard target.risk != .manual else { return false }
        switch target.cleanAction {
        case .none, .custom: return false
        case .deletePaths: return true
        case .command(let spec, let fallbackDeletes): return fallbackDeletes || runner.cleanupUnavailableReason(for: spec) == nil
        }
    }

    public func makePlan(targets: [CleanupTarget], scans: [String: TargetScan], artifacts: [ProjectArtifact],
                         selection: CleanSelection, policy: DeletionPolicy) -> CleanPlan {
        let runningNames = Set(running.runningNames().map { $0.lowercased() })
        var items: [CleanPlanItem] = []

        for target in targets where selection.targetIDs.contains(target.id) {
            // Manual targets are report-only; they can't enter a plan even if a caller selects them.
            guard target.risk != .manual, let scan = scans[target.id], scan.state == .ok else { continue }
            var warnings: [String] = []
            if let guardName = target.runningGuard, runningNames.contains(guardName.lowercased()) {
                warnings.append("\(guardName) is running. Quit it first to avoid a half-cleaned cache.")
            }
            items += planItems(for: target, scan: scan, policy: policy, warnings: warnings)
        }

        let artifactsByID = Dictionary(artifacts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for id in selection.artifactIDs.sorted() {
            guard let artifact = artifactsByID[id] else { continue }
            var item = pathItem(
                targetID: artifact.kind.targetID, name: "\(artifact.projectName) / \(artifact.kind.displayName)",
                risk: .review, url: artifact.url, bytes: artifact.bytes, method: policy.method(for: .review),
                warnings: [])
            // Shown as blocked, never dropped: a silently missing row made the preview say "nothing to clean".
            if item.refusal == nil, !validArtifact(artifact.url, kind: artifact.kind) {
                item.refusal = "Not a build folder inside one of your projects"
            }
            items.append(item)
        }

        let (deduped, removed) = Self.dropOverlaps(items)
        let plan = CleanPlan(items: deduped, createdAt: clock.now, duplicatesRemoved: removed)
        if issuedPlans.count >= 32 { issuedPlans.removeAll(); planTargets.removeAll() }
        issuedPlans[plan.token] = plan
        planTargets[plan.token] = targets
        return plan
    }

    private func planItems(for target: CleanupTarget, scan: TargetScan, policy: DeletionPolicy,
                           warnings: [String]) -> [CleanPlanItem] {
        // Cached scans supply estimates, never authority. Re-derive paths from trusted registry detection.
        var scan = scan
        switch target.detection {
        case .paths(let paths): scan.resolvedPaths = paths.filter { fs.exists($0) }
        case .matching(let directory, let prefix, let suffix):
            scan.resolvedPaths = ((try? fs.listDirectory(directory)) ?? []).filter {
                !$0.isSymlink && $0.name.hasPrefix(prefix) && $0.name.hasSuffix(suffix)
            }.map(\.url)
        case .command(_, _, let fallback): scan.resolvedPaths = fallback.filter { fs.exists($0) }
        }
        scan.bytes = max(0, scan.bytes)
        let defaultMethod = policy.method(for: target.risk)
        switch target.cleanAction {
        case .none, .custom:
            return []

        case .command(let spec, let fallbackDeletes):
            let fallback = fallbackDeletes ? scan.resolvedPaths : []
            let unsafePath = scan.resolvedPaths.first { (try? safety.validate($0.appendingPathComponent(".storagehub-probe"))) == nil }
            let toolRefusal = runner.cleanupUnavailableReason(for: spec)
            // The tool may not run, but the registry names the cache folder itself: plan that folder's contents
            // for the Trash like any other cache, so the preview lists every path and size it will touch.
            if unsafePath == nil, toolRefusal != nil, fallbackDeletes, !scan.resolvedPaths.isEmpty {
                return scan.resolvedPaths.flatMap {
                    contentsItems(target: target, root: $0, method: defaultMethod, warnings: warnings)
                }
            }
            let refusal = unsafePath.map { reason(for: $0.appendingPathComponent(".storagehub-probe")) } ?? toolRefusal
            return [CleanPlanItem(
                id: "\(target.id)|\(spec.display)", targetID: target.id, name: target.name, risk: target.risk,
                action: .command(spec, fallbackPaths: fallback), method: .command, fallbackMethod: defaultMethod,
                estimatedBytes: scan.bytes, canonicalPath: nil, warnings: warnings, refusal: refusal)]

        case .deletePaths(let scope, let forcePermanent):
            let method: DeletionMethod = forcePermanent ? .permanent : defaultMethod
            var result: [CleanPlanItem] = []
            for path in scan.resolvedPaths {
                switch scope {
                case .itself:
                    let bytes = scan.resolvedPaths.count == 1 ? scan.bytes : fs.allocatedSize(of: path).bytes
                    result.append(pathItem(targetID: target.id, name: target.name, risk: target.risk, url: path,
                                           bytes: bytes, method: method, warnings: warnings))
                case .contents:
                    result += contentsItems(target: target, root: path, method: method, warnings: warnings)
                }
            }
            return result
        }
    }

    private func contentsItems(target: CleanupTarget, root: URL, method: DeletionMethod,
                               warnings: [String]) -> [CleanPlanItem] {
        // Symlinks are left alone: they take no space, and PathSafety refuses them by design.
        guard let children = (try? fs.listDirectory(root))?.filter({ !$0.isSymlink }) else {
            // Unreadable folder: show it blocked rather than silently dropping it.
            return [CleanPlanItem(
                id: "\(target.id)|\(root.path)", targetID: target.id, name: target.name, risk: target.risk,
                action: .removeContents(root, childCount: 0), method: method, fallbackMethod: method,
                estimatedBytes: 0, canonicalPath: nil, warnings: warnings, refusal: "Folder can't be read")]
        }
        if children.isEmpty { return [] }
        // The root is validated through a probe child so protected-folder rules apply to what we'd actually touch.
        let probe = root.appendingPathComponent(".storagehub-probe")
        if children.count > Self.expandLimit {
            let refusal = (try? safety.validate(probe)) == nil ? reason(for: probe) : nil
            return [CleanPlanItem(
                id: "\(target.id)|\(root.path)", targetID: target.id, name: target.name, risk: target.risk,
                action: .removeContents(root, childCount: children.count), method: method, fallbackMethod: method,
                estimatedBytes: fs.allocatedSize(of: root).bytes,
                canonicalPath: refusal == nil ? (try? safety.validate(probe))?.deletingLastPathComponent() : nil,
                previewedChildren: children.map(\.url), warnings: warnings, refusal: refusal)]
        }
        return children.map { child in
            pathItem(targetID: target.id, name: "\(target.name): \(child.name)", risk: target.risk, url: child.url,
                     bytes: fs.allocatedSize(of: child.url).bytes,
                     method: method, warnings: warnings)
        }
    }

    private func pathItem(targetID: String, name: String, risk: RiskTier, url: URL, bytes: Int64,
                          method: DeletionMethod, warnings: [String]) -> CleanPlanItem {
        var canonical: URL?
        var refusal: String?
        do { canonical = try validatedPath(url, targetID: targetID) } catch { refusal = "\(error)" }
        return CleanPlanItem(
            id: "\(targetID)|\(url.path)", targetID: targetID, name: name, risk: risk, action: .removePath(url),
            method: method, fallbackMethod: method, estimatedBytes: bytes, canonicalPath: canonical,
            warnings: warnings, refusal: refusal)
    }

    /// Only project artifacts get the build-folder exception; every other target uses the plain rules.
    private func validatedPath(_ url: URL, targetID: String) throws -> URL {
        guard ArtifactKind.allCases.contains(where: { $0.targetID == targetID }) else { return try safety.validate(url) }
        return try safety.validateBuildFolder(url, projectRoots: projectRoots() ?? [])
    }

    private func reason(for url: URL) -> String {
        do { _ = try safety.validate(url); return "Blocked" } catch { return "\(error)" }
    }

    /// If one selected path contains another, keep only the outer one so nothing is counted or deleted twice.
    static func dropOverlaps(_ items: [CleanPlanItem]) -> ([CleanPlanItem], Int) {
        func root(_ item: CleanPlanItem) -> String? {
            switch item.action {
            case .removePath(let u), .removeContents(let u, _): return u.standardizedFileURL.path
            case .command: return nil
            }
        }
        var kept: [CleanPlanItem] = []
        var removed = 0
        let sorted = items.sorted { (root($0)?.count ?? 0) < (root($1)?.count ?? 0) }
        var claimed: [String] = []
        for item in sorted {
            guard let path = root(item) else { kept.append(item); continue }
            let covered = claimed.contains { path == $0 || path.hasPrefix($0 + "/") }
            // A "contents" row doesn't remove its own folder, so it doesn't cover siblings of the same path.
            if covered { removed += 1; continue }
            kept.append(item)
            if case .removePath = item.action { claimed.append(path) }
            else if case .removeContents = item.action { claimed.append(path) }
        }
        let order = Dictionary(items.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        return (kept.sorted { (order[$0.id] ?? 0) < (order[$1.id] ?? 0) }, removed)
    }

    // MARK: - Execute

    /// Runs a previously built plan. In dry-run mode it reports what would happen and touches nothing.
    public func execute(_ plan: CleanPlan, dryRun: Bool,
                        onEvent: (@Sendable (CleanEvent) -> Void)? = nil) async -> CleanReport {
        let authorized = issuedPlans[plan.token] == plan
        let liveTargets = registry() ?? planTargets[plan.token] ?? []
        if !dryRun { issuedPlans.removeValue(forKey: plan.token); planTargets.removeValue(forKey: plan.token) }
        let started = clock.now
        let freeBefore = try? disk?.current().availableBytes
        var results: [ItemResult] = []
        var entries: [CleanLogEntry] = []
        var loggingError: String?

        for item in plan.items {
            let logID = UUID()
            if !dryRun {
                let intent = CleanLogEntry(id: logID, timestamp: clock.now, targetID: item.targetID,
                                           paths: [item.displayDescription], method: item.method,
                                           bytesEstimated: item.estimatedBytes, bytesReclaimed: 0, success: false,
                                           error: "Action started; completion not recorded")
                do { try await log.append([intent]) } catch {
                    loggingError = "Cleanup stopped because its audit log could not be written. Check disk space and log permissions."
                    let result = makeResult(item, .failed("Audit log unavailable; nothing executed"), reclaimed: 0, paths: [])
                    results.append(result)
                    onEvent?(.finished(result))
                    continue
                }
            }
            onEvent?(.started(item))
            let result: ItemResult
            if !authorized {
                result = makeResult(item, .refused("Unknown or already executed plan"), reclaimed: 0, paths: [])
            } else if !stillRegistered(item, targets: registry() ?? liveTargets) {
                result = makeResult(item, .refused("Target no longer matches the registry or project roots"), reclaimed: 0, paths: [])
            } else if let refusal = item.refusal {
                result = makeResult(item, .refused(refusal), reclaimed: 0, paths: [])
            } else if Task.isCancelled {
                result = makeResult(item, .skipped("Cancelled"), reclaimed: 0, paths: [])
            } else if dryRun {
                result = makeResult(item, .dryRun, reclaimed: 0, paths: [])
            } else {
                result = await run(item)
            }
            if !dryRun { entries.append(logEntry(for: result, at: clock.now, id: logID)) }
            results.append(result)
            onEvent?(.finished(result))
        }

        if !dryRun {
            do { try await log.append(entries) } catch { loggingError = "Cleanup log could not be written. Check available disk space and log permissions." }
        }
        let freeAfter = try? disk?.current().availableBytes
        return CleanReport(results: results, dryRun: dryRun, startedAt: started,
                           loggingError: loggingError, freeSpaceBefore: freeBefore, freeSpaceAfter: freeAfter)
    }

    private func validArtifact(_ url: URL, kind: ArtifactKind) -> Bool {
        guard !fs.isSymlink(url), fs.isDirectory(url) else { return false }
        if let roots = projectRoots() {
            guard roots.contains(where: { root in
                guard !fs.isSymlink(root), let canonical = try? safety.validateBuildFolder(url, projectRoots: roots) else { return false }
                let base = fs.resolvingSymlinks(root).standardizedFileURL.path
                return canonical.path.hasPrefix(base + "/")
            }) else { return false }
        }
        let siblings = Set(((try? fs.listDirectory(url.deletingLastPathComponent())) ?? []).map(\.name))
        return ProjectArtifactScanner.match(FSEntry(url: url, isDirectory: true, isSymlink: false, modified: nil),
                                            siblings: siblings, fs: fs) == kind
    }

    private func stillRegistered(_ item: CleanPlanItem, targets: [CleanupTarget]) -> Bool {
        guard let target = targets.first(where: { $0.id == item.targetID && $0.risk != .manual }) else {
            guard case .removePath(let url) = item.action,
                  let kind = ArtifactKind.allCases.first(where: { $0.targetID == item.targetID }) else { return false }
            return validArtifact(url, kind: kind)
        }
        if case .command(let command, _) = item.action {
            if case .command(let expected, _) = target.cleanAction { return command == expected }
            return false
        }
        let roots: [URL]
        switch target.detection {
        case .paths(let paths): roots = paths
        case .command(_, _, let fallback): roots = fallback
        case .matching(let directory, let prefix, let suffix):
            roots = ((try? fs.listDirectory(directory)) ?? []).filter {
                !$0.isSymlink && $0.name.hasPrefix(prefix) && $0.name.hasSuffix(suffix)
            }.map(\.url)
        }
        let path: URL
        switch item.action {
        case .removePath(let url), .removeContents(let url, _): path = url
        case .command: return false
        }
        let scope: DeleteScope
        switch target.cleanAction {
        case .deletePaths(let s, _): scope = s
        // The planner's fallback for a refused tool: the registry folder's contents, nothing else.
        case .command(let spec, true) where runner.cleanupUnavailableReason(for: spec) != nil: scope = .contents
        default: return false
        }
        return roots.contains { root in
            if scope == .itself { return root.standardizedFileURL.path == path.standardizedFileURL.path }
            return root.standardizedFileURL.path == path.standardizedFileURL.path ||
                   path.deletingLastPathComponent().standardizedFileURL.path == root.standardizedFileURL.path
        }
    }

    private func run(_ item: CleanPlanItem) async -> ItemResult {
        switch item.action {
        case .removePath(let url):
            return removePath(item, url: url)
        case .removeContents(let root, _):
            return removeContents(item, root: root)
        case .command(let spec, let fallback):
            return await runCommand(item, spec: spec, fallback: fallback)
        }
    }

    private func removePath(_ item: CleanPlanItem, url: URL) -> ItemResult {
        // Re-verify: the path may have been swapped (e.g. for a symlink) since the preview was shown.
        guard let planned = item.canonicalPath else {
            return makeResult(item, .refused("No validated path"), reclaimed: 0, paths: [])
        }
        let current: URL
        do { current = try validatedPath(url, targetID: item.targetID) } catch {
            return makeResult(item, .refused("\(error)"), reclaimed: 0, paths: [])
        }
        guard current.path == planned.path else {
            return makeResult(item, .skipped("Path changed since the preview"), reclaimed: 0, paths: [])
        }
        guard fs.exists(url) else {
            return makeResult(item, .skipped("Already gone"), reclaimed: 0, paths: [])
        }
        let before = item.estimatedBytes
        do {
            try remove(url, method: item.method)
            return makeResult(item, .succeeded, reclaimed: before, paths: [url.path])
        } catch {
            let after = fs.exists(url) ? fs.allocatedSize(of: url).bytes : 0
            return makeResult(item, .failed(error.localizedDescription), reclaimed: max(0, before - after), paths: [])
        }
    }

    private func removeContents(_ item: CleanPlanItem, root: URL) -> ItemResult {
        guard let planned = item.canonicalPath else {
            return makeResult(item, .refused("No validated path"), reclaimed: 0, paths: [])
        }
        let probe = root.appendingPathComponent(".storagehub-probe")
        guard let currentProbe = try? safety.validate(probe),
              currentProbe.deletingLastPathComponent().path == planned.path else {
            return makeResult(item, .skipped("Folder changed since the preview"), reclaimed: 0, paths: [])
        }
        let children: [FSEntry]
        do { children = try fs.listDirectory(root) } catch {
            return makeResult(item, .failed(error.localizedDescription), reclaimed: 0, paths: [])
        }
        let before = fs.allocatedSize(of: root).bytes
        var removed: [String] = []
        var errors: [String] = []
        for child in children where item.previewedChildren.contains(child.url) {
            if Task.isCancelled { errors.append("Cancelled"); break }
            do {
                _ = try safety.validate(child.url)
                try remove(child.url, method: item.method)
                removed.append(child.url.path)
            } catch {
                errors.append("\(child.name): \(error.localizedDescription)")
            }
        }
        let after = fs.allocatedSize(of: root).bytes
        let reclaimed = max(0, before - after)
        if errors.isEmpty { return makeResult(item, .succeeded, reclaimed: reclaimed, paths: removed) }
        let summary = "\(errors.count) item(s) not removed: " + errors.joined(separator: "; ")
        return makeResult(item, removed.isEmpty ? .failed(summary) : .partial(summary), reclaimed: reclaimed, paths: removed)
    }

    private func runCommand(_ item: CleanPlanItem, spec: CommandSpec, fallback: [URL]) async -> ItemResult {
        let freeBefore = try? disk?.current().availableBytes
        let result = await runner.runCleanup(spec)
        switch result.status {
        case .exited(0):
            // Prefer the re-measured difference over the pre-clean estimate.
            var reclaimed = item.estimatedBytes
            if let after = await remeasure(item.targetID) { reclaimed = max(0, item.estimatedBytes - after) }
            // Some tools (simctl) finish deleting in the background, so the re-measure can still see the data.
            // Measured free-space growth, capped at the estimate, is then the better number.
            if let before = freeBefore, let after = try? disk?.current().availableBytes {
                reclaimed = max(reclaimed, min(item.estimatedBytes, max(0, after - before)))
            }
            return makeResult(item, .succeeded, reclaimed: reclaimed, paths: [])
        case .notInstalled:
            guard !fallback.isEmpty else {
                return makeResult(item, .failed("\(spec.executable) is not installed"), reclaimed: 0, paths: [])
            }
            return removeFallback(item, paths: fallback)
        case .timedOut:
            return makeResult(item, .failed("\(spec.executable) timed out after \(Int(spec.timeout))s"), reclaimed: 0, paths: [])
        case .failedToLaunch(let reason):
            return makeResult(item, .failed(reason), reclaimed: 0, paths: [])
        case .exited(let code):
            let line = result.stderr.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            return makeResult(item, .failed("\(spec.executable) exited with \(code). \(line)"), reclaimed: 0, paths: [])
        }
    }

    /// The tool isn't installed, so remove its cache folder directly, still through PathSafety.
    private func removeFallback(_ item: CleanPlanItem, paths: [URL]) -> ItemResult {
        var removed: [String] = []
        var errors: [String] = []
        var reclaimed: Int64 = 0
        for path in paths where fs.exists(path) {
            do {
                let probe = path.appendingPathComponent(".storagehub-probe")
                _ = try safety.validate(probe)
                let before = fs.allocatedSize(of: path).bytes
                for child in try fs.listDirectory(path) {
                    _ = try safety.validate(child.url)
                    try remove(child.url, method: item.fallbackMethod)
                    removed.append(child.url.path)
                }
                reclaimed += max(0, before - fs.allocatedSize(of: path).bytes)
            } catch {
                errors.append(error.localizedDescription)
            }
        }
        let outcome: ItemOutcome = errors.isEmpty ? .succeeded : (removed.isEmpty ? .failed(errors[0]) : .partial(errors[0]))
        return ItemResult(itemID: item.id, targetID: item.targetID, name: item.name, method: item.fallbackMethod,
                          outcome: outcome, bytesEstimated: item.estimatedBytes, bytesReclaimed: reclaimed, removedPaths: removed)
    }

    private func remove(_ url: URL, method: DeletionMethod) throws {
        switch method {
        case .trash: _ = try fs.trashItem(at: url)
        case .permanent: try fs.removeItem(at: url)
        case .command: break
        }
    }

    private func makeResult(_ item: CleanPlanItem, _ outcome: ItemOutcome, reclaimed: Int64, paths: [String]) -> ItemResult {
        ItemResult(itemID: item.id, targetID: item.targetID, name: item.name, method: item.method, outcome: outcome,
                   bytesEstimated: item.estimatedBytes, bytesReclaimed: reclaimed, removedPaths: paths)
    }

    private func logEntry(for result: ItemResult, at date: Date, id: UUID) -> CleanLogEntry {
        let error: String?
        switch result.outcome {
        case .failed(let m), .partial(let m), .skipped(let m), .refused(let m): error = m
        case .succeeded, .dryRun: error = nil
        }
        return CleanLogEntry(
            id: id, timestamp: date, targetID: result.targetID, paths: result.removedPaths,
            method: result.method, bytesEstimated: result.bytesEstimated, bytesReclaimed: result.bytesReclaimed,
            success: result.outcome.isSuccess, error: error)
    }
}
