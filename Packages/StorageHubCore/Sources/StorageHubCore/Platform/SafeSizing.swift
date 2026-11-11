import Darwin
import Foundation

/// Bounded descriptor-relative traversal. No directory or file link is followed, including parents.
enum SafeSizing {
    private struct Identity: Hashable { let device: dev_t; let inode: ino_t }
    private struct State {
        var result = SizeResult()
        var remaining = 100_000
        var seen = Set<Identity>()
    }

    static func measure(_ url: URL) -> SizeResult {
        var state = State()
        do {
            let (fd, name) = try SafeRemoval.parent(of: url)
            defer { close(fd) }
            visit(name, parent: fd, depth: 0, state: &state)
        } catch { state.result.hadPermissionErrors = true }
        return state.result
    }

    private static func visit(_ name: String, parent: Int32, depth: Int, state: inout State) {
        guard depth <= 32, state.remaining > 0, !Task.isCancelled else {
            state.result.hadPermissionErrors = true; return
        }
        state.remaining -= 1
        var info = stat()
        guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            state.result.hadPermissionErrors = true; return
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
            guard fd >= 0 else { state.result.hadPermissionErrors = true; return }
            guard let stream = fdopendir(fd) else { close(fd); state.result.hadPermissionErrors = true; return }
            defer { closedir(stream) }
            while let entry = readdir(stream) {
                let child = withUnsafePointer(to: &entry.pointee.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(validatingCString: $0) }
                }
                guard let child else { state.result.hadPermissionErrors = true; continue }
                if child == "." || child == ".." { continue }
                visit(child, parent: fd, depth: depth + 1, state: &state)
                if state.remaining == 0 || Task.isCancelled { state.result.hadPermissionErrors = true; break }
            }
        }
    }
}
