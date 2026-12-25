import Darwin
import Foundation

/// Opens every parent without following links, then operates relative to held descriptors.
/// This closes the validation/use window left by FileManager's path-based recursive removal.
enum SafeRemoval {
    private struct RecoveryRequired: LocalizedError {
        let url: URL
        var errorDescription: String? { "Trash failed and the original name is occupied. Recover the staged item at " + url.path }
    }
    static func directory(_ url: URL, create: Bool) throws -> Int32 {
        let path = url.path
        guard path.hasPrefix("/"), !path.utf8.contains(0), path.utf8.count < 4096,
              !path.split(separator: "/").contains("..") else { throw POSIXError(.EINVAL) }
        var components = path.split(separator: "/").map(String.init)
        if let first = components.first, ["var", "tmp", "etc"].contains(first) { components.insert("private", at: 0) }
        var fd = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        do {
            for component in components {
                if create && mkdirat(fd, component, 0o700) != 0 && errno != EEXIST { throw POSIXError(.EIO) }
                let next = openat(fd, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard next >= 0 else { throw POSIXError(.ELOOP) }
                close(fd); fd = next
            }
            return fd
        } catch { close(fd); throw error }
    }

    static func parent(of url: URL) throws -> (Int32, String) {
        let path = url.path
        guard path.hasPrefix("/"), !path.utf8.contains(0), path.utf8.count < 4096,
              !path.split(separator: "/").contains("..") else { throw POSIXError(.EINVAL) }
        var components = path.split(separator: "/").map(String.init)
        guard let name = components.popLast(), !name.isEmpty else { throw POSIXError(.EPERM) }
        // macOS's fixed system aliases are outside the target tree. No user-controlled alias is accepted.
        if let first = components.first, ["var", "tmp", "etc"].contains(first) { components.insert("private", at: 0) }
        var fd = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        do {
            for component in components {
                let next = openat(fd, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard next >= 0 else { throw POSIXError(.ELOOP) }
                close(fd)
                fd = next
            }
            return (fd, name)
        } catch { close(fd); throw error }
    }

    static func remove(_ url: URL) throws {
        let (fd, name) = try parent(of: url)
        defer { close(fd) }
        // Bounds the work, not safety (depth, device and inode checks do that). 100,000 left a large Trash or
        // node_modules half-deleted when permanent deletion was on.
        var budget = 10_000_000
        try remove(name, parent: fd, depth: 0, budget: &budget)
    }

    private static func remove(_ name: String, parent: Int32, depth: Int, budget: inout Int) throws {
        guard depth < 128, budget > 0, !Task.isCancelled else { throw POSIXError(.ECANCELED) }
        budget -= 1
        var info = stat()
        guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw POSIXError(.EIO) }
        var parentInfo = stat()
        guard fstat(parent, &parentInfo) == 0, parentInfo.st_dev == info.st_dev else { throw POSIXError(.EXDEV) }
        if (info.st_mode & S_IFMT) != S_IFDIR {
            guard unlinkat(parent, name, 0) == 0 else { throw POSIXError(.EACCES) }
            return
        }
        let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(.ELOOP) }
        defer { close(fd) }
        var opened = stat()
        guard fstat(fd, &opened) == 0, opened.st_dev == info.st_dev, opened.st_ino == info.st_ino else { throw POSIXError(.ESTALE) }
        let duplicate = dup(fd)
        guard duplicate >= 0 else { throw POSIXError(.EMFILE) }
        guard let stream = fdopendir(duplicate) else { close(duplicate); throw POSIXError(.EIO) }
        defer { closedir(stream) }
        while let entry = readdir(stream) {
            let child = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(validatingCString: $0) }
            }
            guard let child else { throw POSIXError(.EILSEQ) }
            if child == "." || child == ".." { continue }
            try remove(child, parent: fd, depth: depth + 1, budget: &budget)
        }
        // If another process renamed or replaced the directory, do not remove its replacement.
        var current = stat()
        guard fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
              current.st_dev == opened.st_dev, current.st_ino == opened.st_ino else { throw POSIXError(.ESTALE) }
        guard unlinkat(parent, name, AT_REMOVEDIR) == 0 else { throw POSIXError(.EACCES) }
    }

    static func trash(_ url: URL, stagingBase: URL, handler: (URL) throws -> URL?) throws -> URL? {
        let (parentFD, name) = try parent(of: url)
        defer { close(parentFD) }
        let baseFD = try directory(stagingBase, create: true)
        defer { close(baseFD) }
        var baseInfo = stat()
        guard fstat(baseFD, &baseInfo) == 0, baseInfo.st_uid == getuid(), fchmod(baseFD, 0o700) == 0 else { throw POSIXError(.EPERM) }
        let stageName = "storagehub-trash-" + UUID().uuidString
        guard mkdirat(baseFD, stageName, 0o700) == 0 else { throw POSIXError(.EIO) }
        let stage = stagingBase.appendingPathComponent(stageName, isDirectory: true)
        let stageFD = openat(baseFD, stageName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard stageFD >= 0 else { throw POSIXError(.EIO) }
        defer { close(stageFD); _ = unlinkat(baseFD, stageName, AT_REMOVEDIR) } // Only removes an empty staging directory.
        guard renameat(parentFD, name, stageFD, name) == 0 else { throw POSIXError(.EXDEV) }
        do {
            return try handler(stage.appendingPathComponent(name))
        } catch {
            // Never overwrite a new item at the old name. Failed recovery remains staged, never deleted.
            if renameatx_np(stageFD, name, parentFD, name, UInt32(RENAME_EXCL)) != 0 {
                throw RecoveryRequired(url: stage.appendingPathComponent(name))
            }
            throw error
        }
    }
}
