import Foundation

public struct FSEntry: Sendable, Equatable {
    public let url: URL
    public let isDirectory: Bool
    public let isSymlink: Bool
    public let modified: Date?

    public var name: String { url.lastPathComponent }

    public init(url: URL, isDirectory: Bool, isSymlink: Bool, modified: Date?) {
        self.url = url
        self.isDirectory = isDirectory
        self.isSymlink = isSymlink
        self.modified = modified
    }
}

public struct SizeResult: Sendable, Equatable, Codable {
    public var bytes: Int64 = 0
    public var fileCount: Int = 0
    /// True if any file or folder could not be read. Used to tell "empty" from "needs Full Disk Access".
    public var hadPermissionErrors = false

    public init(bytes: Int64 = 0, fileCount: Int = 0, hadPermissionErrors: Bool = false) {
        self.bytes = bytes
        self.fileCount = fileCount
        self.hadPermissionErrors = hadPermissionErrors
    }
}

public enum ReadAccess: Sendable, Equatable {
    case readable, denied, missing
}

/// Every filesystem touch in Core goes through this so tests can run against temp directories.
public protocol FileSystem: Sendable {
    func exists(_ url: URL) -> Bool
    func isDirectory(_ url: URL) -> Bool
    func isSymlink(_ url: URL) -> Bool
    func modificationDate(_ url: URL) -> Date?
    func listDirectory(_ url: URL) throws -> [FSEntry]
    func resolvingSymlinks(_ url: URL) -> URL
    /// Sum of allocated size on disk. Never follows symlinks; counts hard links once.
    func allocatedSize(of url: URL) -> SizeResult
    func readAccess(_ url: URL) -> ReadAccess
    /// Returns the item's new location in the Trash when the system reports one.
    func trashItem(at url: URL) throws -> URL?
    func removeItem(at url: URL) throws
}

public struct LocalFileSystem: FileSystem {
    public typealias TrashHandler = @Sendable (URL) throws -> URL?

    private let trashHandler: TrashHandler?

    /// `trashHandler` lets tests redirect "Trash" into a temp folder instead of the real ~/.Trash.
    public init(trashHandler: TrashHandler? = nil) {
        self.trashHandler = trashHandler
    }

    private var fm: FileManager { .default }

    public func exists(_ url: URL) -> Bool {
        // fileExists follows symlinks; a dangling link should still count as present.
        fm.fileExists(atPath: url.path) || isSymlink(url)
    }

    public func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return fm.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    public func isSymlink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) ?? false
    }

    public func modificationDate(_ url: URL) -> Date? {
        (try? fm.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
    }

    public func listDirectory(_ url: URL) throws -> [FSEntry] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]
        let children = try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: [])
        return children.map { child in
            let values = try? child.resourceValues(forKeys: Set(keys))
            return FSEntry(
                url: child,
                isDirectory: values?.isDirectory ?? false,
                isSymlink: values?.isSymbolicLink ?? false,
                modified: values?.contentModificationDate
            )
        }
    }

    public func resolvingSymlinks(_ url: URL) -> URL {
        url.resolvingSymlinksInPath()
    }

    public func allocatedSize(of url: URL) -> SizeResult {
        var result = SizeResult()
        let rootValues = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        if rootValues?.isSymbolicLink == true { return result }

        if rootValues?.isDirectory != true {
            if fm.fileExists(atPath: url.path) { addFile(url, to: &result, seen: nil) }
            return result
        }

        let keys: [URLResourceKey] = [
            .totalFileAllocatedSizeKey, .fileAllocatedSizeKey,
            .isSymbolicLinkKey, .isRegularFileKey, .linkCountKey,
        ]
        // Errors are recorded and enumeration continues, so one locked folder doesn't sink the scan.
        let denied = DeniedFlag()
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: keys,
            options: [],
            errorHandler: { _, error in
                if Self.isPermissionError(error) { denied.set() }
                return true
            }
        ) else {
            result.hadPermissionErrors = true
            return result
        }

        var seenHardLinks = Set<FileID>()
        var visited = 0
        for case let child as URL in enumerator {
            visited += 1
            if visited & 0x3FF == 0, Task.isCancelled { break }
            addFile(child, to: &result, seen: &seenHardLinks)
        }
        result.hadPermissionErrors = denied.value
        return result
    }

    public func readAccess(_ url: URL) -> ReadAccess {
        guard fm.fileExists(atPath: url.path) else { return .missing }
        do {
            _ = try fm.contentsOfDirectory(atPath: url.path)
            return .readable
        } catch {
            return Self.isPermissionError(error) ? .denied : .missing
        }
    }

    public func trashItem(at url: URL) throws -> URL? {
        if let trashHandler { return try trashHandler(url) }
        var resulting: NSURL?
        try fm.trashItem(at: url, resultingItemURL: &resulting)
        return resulting as URL?
    }

    public func removeItem(at url: URL) throws {
        try fm.removeItem(at: url)
    }

    // MARK: - Helpers

    private struct FileID: Hashable {
        let device: dev_t
        let inode: ino_t
    }

    private final class DeniedFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var flag = false
        func set() { lock.lock(); flag = true; lock.unlock() }
        var value: Bool { lock.lock(); defer { lock.unlock() }; return flag }
    }

    private func addFile(_ url: URL, to result: inout SizeResult, seen: UnsafeMutablePointer<Set<FileID>>?) {
        guard let values = try? url.resourceValues(forKeys: [
            .totalFileAllocatedSizeKey, .fileAllocatedSizeKey,
            .isSymbolicLinkKey, .isRegularFileKey, .linkCountKey,
        ]) else { return }
        if values.isSymbolicLink == true || values.isRegularFile != true { return }

        if let seen, (values.linkCount ?? 1) > 1 {
            var st = stat()
            if lstat(url.path, &st) == 0,
               !seen.pointee.insert(FileID(device: st.st_dev, inode: st.st_ino)).inserted {
                return
            }
        }
        result.bytes += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        result.fileCount += 1
    }

    private func addFile(_ url: URL, to result: inout SizeResult, seen: inout Set<FileID>) {
        withUnsafeMutablePointer(to: &seen) { addFile(url, to: &result, seen: $0) }
    }

    static func isPermissionError(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain, ns.code == NSFileReadNoPermissionError { return true }
        if ns.domain == NSPOSIXErrorDomain, ns.code == Int(EPERM) || ns.code == Int(EACCES) { return true }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error { return isPermissionError(underlying) }
        return false
    }
}
