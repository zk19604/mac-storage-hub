import Darwin
import Foundation

/// Bounded descriptor-relative traversal. No directory or file link is followed, including parents.
enum SafeSizing {
    private struct Identity: Hashable { let device: dev_t; let inode: ino_t }
    private struct State {
        var result = SizeResult()
        var remaining: Int
        var seen = Set<Identity>()
    }

    /// Big enough for real caches and node_modules (a few hundred thousand entries); still bounded so a hostile
    /// tree can't pin a core forever. Cancellation stops the walk sooner.
    static let defaultEntryBudget = 3_000_000

    static func measure(_ url: URL, entryBudget: Int = defaultEntryBudget) -> SizeResult {
        var state = State(remaining: max(1, entryBudget))
        do {
            let (fd, name) = try SafeRemoval.parent(of: url)
            defer { close(fd) }
            visit(name, parent: fd, depth: 0, state: &state)
        } catch { state.result.hadPermissionErrors = true }
        return state.result
    }

    private static func visit(_ name: String, parent: Int32, depth: Int, state: inout State) {
        guard depth <= 64, state.remaining > 0, !Task.isCancelled else {
            state.result.truncated = true; return
        }
        state.remaining -= 1
        var info = stat()
        guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            noteFailure(errno, &state); return
        }
        let type = info.st_mode & S_IFMT
        if type == S_IFREG {
            if info.st_nlink > 1, !state.seen.insert(Identity(device: info.st_dev, inode: info.st_ino)).inserted { return }
            let (bytes, overflow) = Int64(info.st_blocks).multipliedReportingOverflow(by: 512)
            let (total, sumOverflow) = state.result.bytes.addingReportingOverflow(max(0, bytes))
            guard !overflow, !sumOverflow else { state.result.hadPermissionErrors = true; return }
            state.result.bytes = total
            state.result.fileCount += 1
        } else if type == S_IFDIR {
            let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { noteFailure(errno, &state); return }
            guard let stream = fdopendir(fd) else { close(fd); state.result.hadPermissionErrors = true; return }
            defer { closedir(stream) }
            while let entry = readdir(stream) {
                let child = withUnsafePointer(to: &entry.pointee.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(validatingCString: $0) }
                }
                guard let child else { state.result.hadPermissionErrors = true; continue }
                if child == "." || child == ".." { continue }
                visit(child, parent: fd, depth: depth + 1, state: &state)
                if state.remaining == 0 || Task.isCancelled { state.result.truncated = true; break }
            }
        }
    }

    /// Files vanish mid-walk in live caches (Chrome, Spotify). That is not a permission problem, and counting it
    /// as one flagged busy caches "Needs Full Disk Access", which also made them unselectable.
    private static func noteFailure(_ code: Int32, _ state: inout State) {
        if code == ENOENT || code == ENOTDIR { return }
        state.result.hadPermissionErrors = true
    }
}
