import Foundation

public enum SignatureKind: String, Codable, Sendable {
    case apple, appStore, developerID, otherCertificate, adHoc, unsigned, invalid, unknown

    public var label: String {
        switch self {
        case .apple: "Apple"
        case .appStore: "App Store"
        case .developerID: "Developer ID"
        case .otherCertificate: "Signed (other certificate)"
        case .adHoc: "Ad-hoc signed"
        case .unsigned: "Unsigned"
        case .invalid: "Invalid signature"
        case .unknown: "Not checked"
        }
    }
}

public struct SignatureInfo: Codable, Sendable, Equatable {
    public var kind: SignatureKind
    public var teamID: String?
    /// Hex cdhash for signed code; for unsigned files, a SHA-256 of the content when small enough.
    public var codeIdentity: String?
    public var identifier: String?

    public init(kind: SignatureKind, teamID: String? = nil, codeIdentity: String? = nil, identifier: String? = nil) {
        self.kind = kind; self.teamID = teamID; self.codeIdentity = codeIdentity; self.identifier = identifier
    }

    public static let unknown = SignatureInfo(kind: .unknown)
}

/// Synchronous system check; may be slow. Wrapped by `CachedSignatureEvaluator` for timeouts and caching.
public protocol SignatureBackend: Sendable {
    func evaluate(path: String) -> SignatureInfo
}

/// ctime is included because a user can reset mtime (utimes) but not ctime (P4-03).
public struct FileStamp: Hashable, Sendable {
    public var device: UInt64, inode: UInt64, size: Int64, mtime: Int64, ctime: Int64
    public init(device: UInt64, inode: UInt64, size: Int64, mtime: Int64, ctime: Int64 = 0) {
        self.device = device; self.inode = inode; self.size = size; self.mtime = mtime; self.ctime = ctime
    }
}

public protocol CodeSignatureEvaluator: Sendable {
    func evaluate(path: String) async -> SignatureInfo
}

/// Caches by path + (device, inode, size, mtime); enforces a timeout and a size limit; never blocks the caller beyond the timeout.
public actor CachedSignatureEvaluator: CodeSignatureEvaluator {
    public static let maxEntries = 2000
    /// Most backend calls allowed to run at once, including ones that already timed out.
    public static let maxInFlight = 4

    private let backend: SignatureBackend
    private let timeout: TimeInterval
    private let maxFileBytes: Int64
    private let stamp: @Sendable (String) -> FileStamp?
    private var cache: [String: (FileStamp, SignatureInfo)] = [:]
    private let inFlight = InFlightCounter()
    private var order: [String] = []

    public init(backend: SignatureBackend, timeout: TimeInterval = 5, maxFileBytes: Int64 = 1 << 30,
                stamp: @escaping @Sendable (String) -> FileStamp? = CachedSignatureEvaluator.lstatStamp) {
        self.backend = backend
        self.timeout = timeout.isFinite ? min(60, max(0.05, timeout)) : 5
        self.maxFileBytes = maxFileBytes
        self.stamp = stamp
    }

    public var cacheCount: Int { cache.count }

    public func evaluate(path: String) async -> SignatureInfo {
        guard path.hasPrefix("/"), !path.utf8.contains(0), path.utf8.count < 4096,
              let current = stamp(path), current.size <= maxFileBytes else { return .unknown }
        if let (cached, info) = cache[path], cached == current { return info }
        // Timed-out work keeps running (Security.framework can't be cancelled). Cap it so a hanging
        // file system can't pile up threads (P4-04); over the cap the answer is simply unknown.
        guard inFlight.tryAcquire(Self.maxInFlight) else { return .unknown }
        let info = await Self.withTimeout(timeout) { [backend, inFlight] in
            defer { inFlight.release() }
            return backend.evaluate(path: path)
        } ?? .unknown
        // Re-stat after evaluation: if the file changed meanwhile, don't cache a result for the wrong file.
        guard stamp(path) == current else { return .unknown }
        if info.kind != .unknown { store(path, current, info) }
        return info
    }

    private func store(_ path: String, _ stamp: FileStamp, _ info: SignatureInfo) {
        if cache[path] == nil { order.append(path) }
        cache[path] = (stamp, info)
        while cache.count > Self.maxEntries, !order.isEmpty {
            cache.removeValue(forKey: order.removeFirst())
        }
    }

    /// Runs blocking work on its own thread; returns nil if it takes longer than `seconds`.
    /// The work itself cannot be cancelled (Security.framework calls are synchronous) and finishes in the background.
    static func withTimeout<T: Sendable>(_ seconds: TimeInterval, _ work: @escaping @Sendable () -> T) async -> T? {
        let box = OnceBox<T?>()
        return await withCheckedContinuation { continuation in
            box.set(continuation)
            // A dedicated thread, not a GCD queue: GCD's shared pool is slow to grow while its threads are blocked
            // in hung checks, so a quick check could wait past its timeout. `maxInFlight` bounds the threads.
            let thread = Thread { box.resume(work()) }
            thread.qualityOfService = .utility
            thread.start()
            timerQueue.asyncAfter(deadline: .now() + seconds) { box.resume(nil) }
        }
    }

    /// Timeouts fire from their own queue: on the shared utility queue they could wait behind the very checks
    /// that are hanging, since GCD is slow to add threads when its workers are blocked (few-core machines).
    private static let timerQueue = DispatchQueue(label: "StorageHub.signature-timeout", qos: .userInitiated)

    public static let lstatStamp: @Sendable (String) -> FileStamp? = { path in
        var info = stat()
        guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        return FileStamp(device: UInt64(bitPattern: Int64(info.st_dev)), inode: info.st_ino, size: info.st_size,
                         mtime: Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec),
                         ctime: Int64(info.st_ctimespec.tv_sec) * 1_000_000_000 + Int64(info.st_ctimespec.tv_nsec))
    }
}

final class InFlightCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func tryAcquire(_ limit: Int) -> Bool { lock.withLock { guard count < limit else { return false }; count += 1; return true } }
    func release() { lock.withLock { count = max(0, count - 1) } }
}

/// Resumes a continuation exactly once.
final class OnceBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Never>?
    private var pending: T?
    private var done = false
    func set(_ c: CheckedContinuation<T, Never>) {
        lock.withLock {
            if done, let value = pending { c.resume(returning: value) } else { continuation = c }
        }
    }
    func resume(_ value: T) {
        lock.withLock {
            guard !done else { return }
            done = true
            if let c = continuation { c.resume(returning: value); continuation = nil } else { pending = value }
        }
    }
}

/// Optional Gatekeeper opinion via `spctl --assess`. Paths are passed after `--`.
public enum GatekeeperAssessment {
    public static func command(for path: String) -> CommandSpec {
        CommandSpec("/usr/sbin/spctl", ["--assess", "--type", "execute", "--", path], timeout: 20)
    }

    /// true accepted, false rejected, nil unknown (not installed, timed out, crashed).
    public static func accepted(_ result: CommandResult) -> Bool? {
        switch result.status {
        case .exited(0): true
        case .exited(let code) where code > 0 && code < 128: false
        default: nil
        }
    }
}
