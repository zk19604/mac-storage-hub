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
    /// The walk stopped at its entry or depth bound, so `bytes` is a lower bound. Not a permission problem:
    /// reporting it as one made big caches (Chrome's is 130k+ files) show "Needs Full Disk Access" and unselectable.
    public var truncated = false

    public init(bytes: Int64 = 0, fileCount: Int = 0, hadPermissionErrors: Bool = false, truncated: Bool = false) {
        self.bytes = bytes
        self.fileCount = fileCount
        self.hadPermissionErrors = hadPermissionErrors
        self.truncated = truncated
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
    /// A wider folder fails closed instead of allocating without bound. 10,000 was far too low for real Macs:
    /// ~/.Trash, Downloads and big caches pass it, and every caller treated the error as "skip this folder".
    private let maxDirectoryEntries: Int

    /// `trashHandler` lets tests redirect "Trash" into a temp folder instead of the real ~/.Trash.
    public init(trashHandler: TrashHandler? = nil, maxDirectoryEntries: Int = 250_000) {
        self.trashHandler = trashHandler
        self.maxDirectoryEntries = max(1, maxDirectoryEntries)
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
        // Stream directory names so a hostile wide tree cannot allocate an unbounded URL array.
        let (parentFD, name) = try SafeRemoval.parent(of: url)
        defer { close(parentFD) }
        let fd = openat(parentFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(.EACCES) }
        guard let stream = fdopendir(fd) else { close(fd); throw POSIXError(.EIO) }
        defer { closedir(stream) }
        var result: [FSEntry] = []
        while let entry = readdir(stream) {
            if Task.isCancelled { throw POSIXError(.ECANCELED) }
            let childName = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(validatingCString: $0) }
            }
            guard let childName else { throw POSIXError(.EILSEQ) }
            if childName == "." || childName == ".." { continue }
            guard result.count < maxDirectoryEntries else { throw POSIXError(.EFBIG) }
            var info = stat()
            guard fstatat(fd, childName, &info, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
            result.append(FSEntry(url: url.appendingPathComponent(childName),
                                  isDirectory: (info.st_mode & S_IFMT) == S_IFDIR,
                                  isSymlink: (info.st_mode & S_IFMT) == S_IFLNK,
                                  modified: Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec))))
        }
        return result
    }

    public func resolvingSymlinks(_ url: URL) -> URL {
        url.resolvingSymlinksInPath()
    }

    public func allocatedSize(of url: URL) -> SizeResult {
        SafeSizing.measure(url)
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
        // Real staging is durable so an interrupted Trash operation remains recoverable.
        // Injected Trash handlers use disposable staging and never touch the actual home.
        let staging = trashHandler == nil
            ? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/StorageHub/Trash Staging")
            : url.deletingLastPathComponent()
        return try SafeRemoval.trash(url, stagingBase: staging) { staged in
            if let trashHandler { return try trashHandler(staged) }
            var resulting: NSURL?
            try fm.trashItem(at: staged, resultingItemURL: &resulting)
            return resulting as URL?
        }
    }

    public func removeItem(at url: URL) throws {
        try SafeRemoval.remove(url)
    }

    // MARK: - Helpers

    static func isPermissionError(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain, ns.code == NSFileReadNoPermissionError { return true }
        if ns.domain == NSPOSIXErrorDomain, ns.code == Int(EPERM) || ns.code == Int(EACCES) { return true }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error { return isPermissionError(underlying) }
        return false
    }
}
