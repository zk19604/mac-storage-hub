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
        false
    }
}

public struct LocalPrivateDirectory: PrivateDirectoryStorage {
    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    public func read(_ name: String, maxBytes: Int) throws -> Data { throw PrivateDirectoryError.io(ENOSYS) }
    public func write(_ name: String, _ data: Data) throws { throw PrivateDirectoryError.io(ENOSYS) }
    public func list() throws -> [String] { [] }
    public func remove(_ name: String) throws { throw PrivateDirectoryError.io(ENOSYS) }
    public func withExclusiveLock<T>(_ body: () throws -> T) throws -> T { try body() }
}
