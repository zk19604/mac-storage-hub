import Darwin
import Foundation

/// A folder StorageHub owns (history, baselines, allowlists). Every file name is validated and every
/// read is bounded, so a hostile or corrupt file cannot redirect writes or exhaust memory.
public protocol PrivateDirectoryStorage: Sendable {
    /// Reads `name`, refusing anything that is not a small regular file owned by the user.
    func read(_ name: String, maxBytes: Int) throws -> Data
    /// Atomic replace (temp file + fsync + rename). The previous file stays valid if this fails.
    func write(_ name: String, _ data: Data) throws
    /// File names only; entries that are not valid names are omitted.
    func list() throws -> [String]
    func remove(_ name: String) throws
    /// Runs `body` under an exclusive cross-process lock for read-modify-write sequences.
    func withExclusiveLock<T>(_ body: () throws -> T) throws -> T
}

public enum PrivateDirectoryError: Error, Equatable {
    case invalidName
    case tooLarge
    case notRegularFile
    case io(Int32)
}

public enum PrivateFileName {
    /// `[A-Za-z0-9._-]`, 1...128 bytes, no leading dot, never `.` or `..`.
    public static func isValid(_ name: String) -> Bool {
        let bytes = Array(name.utf8)
        guard (1...128).contains(bytes.count), bytes[0] != 0x2E else { return false }
        return bytes.allSatisfy { b in
            (0x30...0x39).contains(b) || (0x41...0x5A).contains(b) || (0x61...0x7A).contains(b) || b == 0x2E || b == 0x2D || b == 0x5F
        }
    }
}

/// Descriptor-relative, no-follow access to one directory created 0700. A symlink anywhere in the
/// path (for example the history folder replaced by a link to ~/Documents) makes every call fail.
public struct LocalPrivateDirectory: PrivateDirectoryStorage {
    public let directory: URL
    private static let lockName = ".lock"

    public init(directory: URL) { self.directory = directory }

    private func openDirectory() throws -> Int32 {
        let fd: Int32
        do { fd = try SafeRemoval.directory(directory, create: true) } catch { throw PrivateDirectoryError.io(ELOOP) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid() else { close(fd); throw PrivateDirectoryError.io(EPERM) }
        if info.st_mode & 0o077 != 0 { _ = fchmod(fd, 0o700) }
        return fd
    }

    /// Concurrent first creation of one name can fail with a spurious ENOENT even though the directory
    /// exists (observed under load on APFS). Retry a few times; any other error is returned at once.
    static func create(_ dir: Int32, _ name: String, _ flags: Int32) -> Int32 {
        for attempt in 0..<8 {
            let fd = openat(dir, name, flags, 0o600)
            if fd >= 0 || errno != ENOENT { return fd }
            if attempt > 2 { usleep(useconds_t(1000 * attempt)) }
        }
        return -1
    }

    public func read(_ name: String, maxBytes: Int) throws -> Data {
        guard PrivateFileName.isValid(name) else { throw PrivateDirectoryError.invalidName }
        let dir = try openDirectory()
        defer { close(dir) }
        // O_NONBLOCK so a FIFO planted under our name cannot hang the open.
        let fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw PrivateDirectoryError.io(errno) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw PrivateDirectoryError.io(errno) }
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1, info.st_uid == getuid() else {
            throw PrivateDirectoryError.notRegularFile
        }
        guard info.st_size >= 0, info.st_size <= Int64(maxBytes) else { throw PrivateDirectoryError.tooLarge }
        var result = Data(), buffer = [UInt8](repeating: 0, count: 16384)
        while true {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0 else { throw PrivateDirectoryError.io(errno) }
            if count == 0 { return result }
            result.append(contentsOf: buffer.prefix(count))
            // The file may grow after fstat; the bound is on what we read.
            guard result.count <= maxBytes else { throw PrivateDirectoryError.tooLarge }
        }
    }

    public func write(_ name: String, _ data: Data) throws {
        guard PrivateFileName.isValid(name) else { throw PrivateDirectoryError.invalidName }
        let dir = try openDirectory()
        defer { close(dir) }
        let temporary = ".tmp-" + UUID().uuidString
        let fd = Self.create(dir, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw PrivateDirectoryError.io(errno) }
        var renamed = false
        defer {
            close(fd)
            if !renamed { _ = unlinkat(dir, temporary, 0) }
        }
        try data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.write(fd, base.advanced(by: offset), buffer.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw PrivateDirectoryError.io(errno == 0 ? EIO : errno) }
                offset += count
            }
        }
        guard fsync(fd) == 0 else { throw PrivateDirectoryError.io(errno) }
        guard renameat(dir, temporary, dir, name) == 0 else { throw PrivateDirectoryError.io(errno) }
        renamed = true
        _ = fsync(dir)
    }

    public func list() throws -> [String] {
        let dir = try openDirectory()
        // fdopendir takes ownership of a dup so our close stays balanced.
        let dup = Darwin.dup(dir)
        close(dir)
        guard dup >= 0, let stream = fdopendir(dup) else { if dup >= 0 { close(dup) }; throw PrivateDirectoryError.io(errno) }
        defer { closedir(stream) }
        var names: [String] = []
        while let entry = readdir(stream), names.count < 100_000 {
            let name = withUnsafeBytes(of: entry.pointee.d_name) { raw in
                String(decoding: raw.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
            }
            if PrivateFileName.isValid(name) { names.append(name) }
        }
        return names.sorted()
    }

    public func remove(_ name: String) throws {
        guard PrivateFileName.isValid(name) else { throw PrivateDirectoryError.invalidName }
        let dir = try openDirectory()
        defer { close(dir) }
        guard unlinkat(dir, name, 0) == 0 || errno == ENOENT else { throw PrivateDirectoryError.io(errno) }
    }

    public func withExclusiveLock<T>(_ body: () throws -> T) throws -> T {
        let dir = try openDirectory()
        defer { close(dir) }
        let fd = Self.create(dir, Self.lockName, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw PrivateDirectoryError.io(errno) }
        defer { close(fd) }
        while flock(fd, LOCK_EX) != 0 {
            guard errno == EINTR else { throw PrivateDirectoryError.io(errno) }
        }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }
}
