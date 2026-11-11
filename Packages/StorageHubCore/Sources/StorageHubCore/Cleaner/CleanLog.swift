import Foundation
import Darwin

public struct CleanLogEntry: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public let timestamp: Date
    public let targetID: String
    public let paths: [String]
    public let method: DeletionMethod
    public let bytesEstimated: Int64
    public let bytesReclaimed: Int64
    public let success: Bool
    public let error: String?

    public init(id: UUID = UUID(), timestamp: Date, targetID: String, paths: [String], method: DeletionMethod,
                bytesEstimated: Int64, bytesReclaimed: Int64, success: Bool, error: String?) {
        self.id = id
        self.timestamp = timestamp
        self.targetID = targetID
        self.paths = paths
        self.method = method
        self.bytesEstimated = bytesEstimated
        self.bytesReclaimed = bytesReclaimed
        self.success = success
        self.error = error
    }
}

/// Append-only JSONL log of every clean action. One line per item.
public actor CleanLog {
    private let url: URL
    private let storage: CleanLogStorage

    public init(url: URL, storage: CleanLogStorage = LocalCleanLogStorage()) {
        self.url = url
        self.storage = storage
    }

    public func append(_ entries: [CleanLogEntry]) throws {
        guard !entries.isEmpty else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var blob = Data()
        for entry in entries {
            blob.append(try encoder.encode(entry))
            blob.append(0x0A)
        }
        try storage.append(blob, to: url)
    }

    /// Newest first. A malformed/truncated record does not hide earlier history.
    public func read() -> [CleanLogEntry] {
        guard let data = try? storage.read(url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var seen = Set<UUID>()
        return data.split(separator: 0x0A).compactMap {
            try? decoder.decode(CleanLogEntry.self, from: Data($0))
        }.reversed().filter { seen.insert($0.id).inserted }
    }

    /// Bytes removed by successful actions. Includes Trash moves, which free space only once the Trash is emptied.
    public func totalReclaimed() -> Int64 {
        read().filter(\.success).reduce(0) { total, entry in
            let (sum, overflow) = total.addingReportingOverflow(max(0, entry.bytesReclaimed))
            return overflow ? Int64.max : sum
        }
    }
}

/// Filesystem boundary for the audit log. Locks span distinct CleanLog instances and processes.
public protocol CleanLogStorage: Sendable {
    func append(_ data: Data, to url: URL) throws
    func read(_ url: URL) throws -> Data
}

public struct LocalCleanLogStorage: CleanLogStorage {
    // Bound descriptors during concurrent audit bursts; flock still protects distinct processes.
    private static let operationLock = NSLock()
    public init() {}
    private func openLog(_ url: URL, writing: Bool) throws -> Int32 {
        let parentFD = try SafeRemoval.directory(url.deletingLastPathComponent(), create: writing)
        let name = url.lastPathComponent
        defer { close(parentFD) }
        let fd = openat(parentFD, name, (writing ? O_RDWR | O_CREAT | O_APPEND : O_RDONLY) | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1,
              info.st_uid == getuid(), flock(fd, writing ? LOCK_EX : LOCK_SH) == 0 else {
            close(fd); throw POSIXError(.EPERM)
        }
        if writing && fchmod(fd, 0o600) != 0 { close(fd); throw POSIXError(.EPERM) }
        return fd
    }

    public func append(_ data: Data, to url: URL) throws {
        try Self.operationLock.withLock { try appendLocked(data, to: url) }
    }

    private func appendLocked(_ data: Data, to url: URL) throws {
        guard data.count <= 16_777_216 else { throw POSIXError(.EFBIG) }
        let fd = try openLog(url, writing: true)
        defer { flock(fd, LOCK_UN); close(fd) }
        // A crash may have left a partial last line. Terminate it before adding a new record.
        var info = stat(), last: UInt8 = 10
        guard fstat(fd, &info) == 0 else { throw POSIXError(.EIO) }
        if info.st_size > 0 {
            guard pread(fd, &last, 1, info.st_size - 1) == 1 else { throw POSIXError(.EIO) }
        }
        var blob = Data()
        if last != 10 { blob.append(10) }
        blob.append(data)
        try blob.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.write(fd, base.advanced(by: offset), buffer.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw POSIXError(.EIO) }
                offset += count
            }
        }
        guard fsync(fd) == 0 else { throw POSIXError(.EIO) }
    }

    public func read(_ url: URL) throws -> Data {
        try Self.operationLock.withLock { try readLocked(url) }
    }

    private func readLocked(_ url: URL) throws -> Data {
        let fd = try openLog(url, writing: false)
        defer { flock(fd, LOCK_UN); close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_size <= 16_777_216 else { throw POSIXError(.EFBIG) }
        var result = Data(), buffer = [UInt8](repeating: 0, count: 16384)
        while result.count <= 16_777_216 {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0 else { throw POSIXError(.EIO) }
            if count == 0 { return result }
            result.append(contentsOf: buffer.prefix(count))
        }
        throw POSIXError(.EFBIG)
    }
}
