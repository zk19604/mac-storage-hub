import Foundation
import Darwin

public struct ScanProgress: Sendable, Equatable {
    public let completed: Int
    public let total: Int
    public let lastFinished: String?
}

/// Counts finished targets across the scan's task groups so progress stays monotonic.
final class ProgressCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var completed = 0
    private let total: Int
    private let onProgress: (@Sendable (ScanProgress) -> Void)?

    init(total: Int, onProgress: (@Sendable (ScanProgress) -> Void)?) {
        self.total = total
        self.onProgress = onProgress
    }

    func finished(_ id: String) {
        guard let onProgress else { return }
        let progress = lock.withLock { () -> ScanProgress in
            completed += 1
            return ScanProgress(completed: completed, total: total, lastFinished: id)
        }
        onProgress(progress)
    }
}

/// Runs each distinct command once per scan, even when several targets share it (docker system df).
final class CommandMemo: @unchecked Sendable {
    private let runner: ProcessRunner
    private let lock = NSLock()
    private var tasks: [CommandSpec: Task<CommandResult, Never>] = [:]

    init(runner: ProcessRunner) { self.runner = runner }

    func result(for spec: CommandSpec) async -> CommandResult {
        let runner = self.runner
        let task = lock.withLock { () -> Task<CommandResult, Never> in
            if let existing = tasks[spec] { return existing }
            let created = Task { await runner.run(spec) }
            tasks[spec] = created
            return created
        }
        return await task.value
    }
}

public actor StorageScanner {
    private let fs: FileSystem
    private let runner: ProcessRunner
    private let clock: WallClock
    private let home: URL
    private let maxConcurrent: Int

    public init(fs: FileSystem, runner: ProcessRunner, clock: WallClock = SystemWallClock(),
                home: URL = FileManager.default.homeDirectoryForCurrentUser, maxConcurrent: Int = 4) {
        self.fs = fs
        self.runner = runner
        self.clock = clock
        self.home = home
        self.maxConcurrent = max(1, maxConcurrent)
    }

    /// Scans with bounded task groups. Cancelling the calling task stops promptly and returns what finished.
    /// Tool-backed targets get their own slots: they mostly wait on a subprocess, and a hung one (Docker Desktop
    /// with a wedged daemon) used to occupy every slot until its timeout, stalling all folder measurements.
    public func scan(_ targets: [CleanupTarget],
                     onProgress: (@Sendable (ScanProgress) -> Void)? = nil) async -> [TargetScan] {
        let fda = FullDiskAccess.check(fs: fs, home: home)
        let memo = CommandMemo(runner: runner)
        let fs = self.fs, clock = self.clock, limit = maxConcurrent
        let counter = ProgressCounter(total: targets.count, onProgress: onProgress)
        func isCommand(_ target: CleanupTarget) -> Bool {
            if case .command = target.detection { return true }
            return false
        }
        let commands = targets.filter(isCommand)
        let folders = targets.filter { !isCommand($0) }

        @Sendable func run(_ batch: [CleanupTarget]) async -> [TargetScan] {
            var results: [TargetScan] = []
            var next = 0
            await withTaskGroup(of: TargetScan.self) { group in
                func addNext() {
                    guard next < batch.count, !Task.isCancelled else { return }
                    let target = batch[next]
                    next += 1
                    group.addTask {
                        await Self.measure(target, fs: fs, memo: memo, fda: fda, now: clock.now)
                    }
                }
                for _ in 0..<min(limit, batch.count) { addNext() }
                while let scan = await group.next() {
                    results.append(scan)
                    counter.finished(scan.id)
                    if Task.isCancelled { group.cancelAll() } else { addNext() }
                }
            }
            return results
        }

        async let toolResults = run(commands)
        let folderResults = await run(folders)
        let all = Dictionary((folderResults + (await toolResults)).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return targets.compactMap { all[$0.id] }
    }

    /// Re-measure one target, e.g. after cleaning it.
    public func measure(_ target: CleanupTarget) async -> TargetScan {
        await Self.measure(target, fs: fs, memo: CommandMemo(runner: runner),
                           fda: FullDiskAccess.check(fs: fs, home: home), now: clock.now)
    }

    // MARK: - Measurement

    static func measure(_ target: CleanupTarget, fs: FileSystem, memo: CommandMemo,
                        fda: FullDiskAccessStatus, now: Date) async -> TargetScan {
        func scan(_ paths: [URL], detail: String? = nil) -> TargetScan {
            measurePaths(target, paths, fs: fs, fda: fda, now: now, detail: detail)
        }

        switch target.detection {
        case .paths(let paths):
            return scan(paths)

        case .matching(let directory, let prefix, let suffix):
            guard let entries = try? fs.listDirectory(directory) else {
                return TargetScan(id: target.id, state: .notFound("Nothing found"), scannedAt: now)
            }
            let matches = entries.filter { $0.name.hasPrefix(prefix) && $0.name.hasSuffix(suffix) }.map(\.url)
            return scan(matches)

        case .command(let spec, let parser, let fallback):
            let result = await memo.result(for: spec)
            switch result.status {
            case .exited(0):
                guard let parsed = parser.parse(result.stdout, now: now) else {
                    if !fallback.isEmpty { return scan(fallback) }
                    return TargetScan(id: target.id, state: .failed("Unexpected output from \(spec.executable)"), scannedAt: now)
                }
                if let bytes = parsed.bytes {
                    return TargetScan(id: target.id, bytes: bytes, detail: parsed.detail, scannedAt: now)
                }
                if parsed.paths.isEmpty {
                    return TargetScan(id: target.id, detail: parsed.detail, scannedAt: now)
                }
                return scan(parsed.paths, detail: parsed.detail)

            case .notInstalled:
                if !fallback.isEmpty { return scan(fallback) }
                return TargetScan(id: target.id, state: .notFound("\(spec.executable) is not installed"), scannedAt: now)

            case .exited, .timedOut, .failedToLaunch:
                if !fallback.isEmpty { return scan(fallback) }
                // `docker system df` fails when Docker Desktop isn't running; that's expected, not an error.
                // A timeout means it is running but wedged, which the user fixes differently (restart Docker).
                if spec.executable == "docker" {
                    let reason = result.status == .timedOut ? "Docker isn't responding" : "Docker not running"
                    return TargetScan(id: target.id, state: .unavailable(reason), scannedAt: now)
                }
                // Without Xcode, /usr/bin/xcrun exists but can't find simctl. That means "no Xcode", not a fault.
                if spec.executable == "xcrun" {
                    return TargetScan(id: target.id, state: .notFound("Xcode is not installed"), scannedAt: now)
                }
                let reason = result.stderr.split(whereSeparator: \.isNewline).first.map(String.init) ?? "\(spec.executable) failed"
                return TargetScan(id: target.id, state: .failed(reason), scannedAt: now)
            }
        }
    }

    private static func measurePaths(_ target: CleanupTarget, _ paths: [URL], fs: FileSystem,
                                     fda: FullDiskAccessStatus, now: Date, detail: String?) -> TargetScan {
        let existing = paths.filter { fs.exists($0) }
        if existing.isEmpty {
            return TargetScan(id: target.id, state: .notFound("Not found on this Mac"), detail: detail, scannedAt: now)
        }
        var total = SizeResult()
        for url in existing {
            if Task.isCancelled { break }
            if target.requiresFullDiskAccess, fs.readAccess(url) == .denied {
                total.hadPermissionErrors = true
                continue
            }
            let size = fs.allocatedSize(of: url)
            total.bytes += size.bytes
            total.fileCount += size.fileCount
            total.hadPermissionErrors = total.hadPermissionErrors || size.hadPermissionErrors
            total.truncated = total.truncated || size.truncated
        }
        // With Full Disk Access granted, leftover permission errors are ordinary (root-owned files);
        // without it, they almost always mean macOS is hiding the folder from us.
        let state: TargetState = total.hadPermissionErrors && fda != .granted ? .needsFullDiskAccess : .ok
        let note = total.truncated && !Task.isCancelled ? "Too many files to count them all; at least this much" : nil
        return TargetScan(id: target.id, bytes: total.bytes, state: state, resolvedPaths: existing,
                          detail: detail ?? note, scannedAt: now)
    }
}

// MARK: - Cache

public struct ScanSnapshot: Codable, Sendable, Equatable {
    public var date: Date
    public var targets: [TargetScan]
    public var artifacts: [ProjectArtifact]

    public init(date: Date, targets: [TargetScan], artifacts: [ProjectArtifact] = []) {
        self.date = date
        self.targets = targets
        self.artifacts = artifacts
    }

    // Older cache files have no artifacts key.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        date = try c.decode(Date.self, forKey: .date)
        targets = try c.decode([TargetScan].self, forKey: .targets)
        artifacts = try c.decodeIfPresent([ProjectArtifact].self, forKey: .artifacts) ?? []
    }
}

/// Last scan on disk so the UI can show something instantly and rescan in the background.
public actor ScanCacheStore {
    private let url: URL
    private var memory: ScanSnapshot?
    private let storage: ScanCacheStorage

    public init(url: URL, storage: ScanCacheStorage = LocalScanCacheStorage()) { self.url = url; self.storage = storage }

    public func load() -> ScanSnapshot? {
        if let memory { return memory }
        guard let data = try? storage.read(url), data.count <= 16_777_216 else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode(ScanSnapshot.self, from: data), Self.valid(decoded) else { return nil }
        memory = decoded
        return memory
    }

    public func save(_ snapshot: ScanSnapshot) {
        guard Self.valid(snapshot) else { return }
        memory = snapshot
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(snapshot), data.count <= 16_777_216 else { return }
        try? storage.write(data, to: url)
    }
}


extension ScanCacheStore {
    private static func valid(_ snapshot: ScanSnapshot) -> Bool {
        guard snapshot.targets.count <= 1000, snapshot.artifacts.count <= 10_000 else { return false }
        var total: Int64 = 0
        for bytes in snapshot.targets.map(\.bytes) + snapshot.artifacts.map(\.bytes) {
            let (sum, overflow) = total.addingReportingOverflow(bytes)
            guard bytes >= 0, !overflow else { return false }
            total = sum
        }
        return snapshot.targets.allSatisfy { $0.id.utf8.count <= 1024 && $0.resolvedPaths.count <= 10_000 }
    }
}

public protocol ScanCacheStorage: Sendable {
    func read(_ url: URL) throws -> Data
    func write(_ data: Data, to url: URL) throws
}

public struct LocalScanCacheStorage: ScanCacheStorage {
    public init() {}
    public func read(_ url: URL) throws -> Data { try LocalCleanLogStorage().read(url) }
    public func write(_ data: Data, to url: URL) throws {
        let parentFD = try SafeRemoval.directory(url.deletingLastPathComponent(), create: true)
        let name = url.lastPathComponent
        defer { close(parentFD) }
        let temporaryName = ".storagehub-cache-" + UUID().uuidString
        let fd = openat(parentFD, temporaryName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        defer { close(fd); _ = unlinkat(parentFD, temporaryName, 0) }
        try data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.write(fd, base.advanced(by: offset), buffer.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw POSIXError(.EIO) }
                offset += count
            }
        }
        guard fsync(fd) == 0, renameat(parentFD, temporaryName, parentFD, name) == 0 else { throw POSIXError(.EIO) }
        guard fsync(parentFD) == 0 else { throw POSIXError(.EIO) }
    }
}
