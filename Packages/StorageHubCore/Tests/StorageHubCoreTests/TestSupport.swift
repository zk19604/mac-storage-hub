import Foundation
@testable import StorageHubCore

/// A throwaway directory tree. Tests never touch the real home directory.
final class TempDir {
    let url: URL

    init() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("storagehub-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        // Resolve /var -> /private/var so path comparisons behave like production.
        url = base.resolvingSymlinksInPath()
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    func path(_ relative: String) -> URL { url.appendingPathComponent(relative) }

    @discardableResult
    func dir(_ relative: String) throws -> URL {
        let u = path(relative)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    @discardableResult
    func file(_ relative: String, bytes: Int = 0, modified: Date? = nil) throws -> URL {
        let u = path(relative)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: bytes).write(to: u)
        if let modified {
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: u.path)
        }
        return u
    }

    func symlink(_ relative: String, to target: URL) throws {
        let u = path(relative)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: u, withDestinationURL: target)
    }
}

/// Returns canned results keyed by the command line, and records what was run.
final class FakeProcessRunner: ProcessRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var responses: [String: CommandResult]
    private var _calls: [CommandSpec] = []
    /// What to return for commands with no canned response.
    var fallback = CommandResult(status: .notInstalled)
    /// Mirrors LocalProcessRunner: set to refuse tool-run cleanup the way the live adapter does.
    var refuseCleanup: String?
    var boundCleanup: Set<CommandSpec> = []

    var cleanupUnavailableReason: String? { refuseCleanup }
    func cleanupUnavailableReason(for spec: CommandSpec) -> String? {
        boundCleanup.contains(spec) ? nil : refuseCleanup
    }
    func runCleanup(_ spec: CommandSpec) async -> CommandResult {
        if let reason = cleanupUnavailableReason(for: spec) { return CommandResult(status: .failedToLaunch(reason)) }
        return await run(spec)
    }

    init(_ responses: [String: CommandResult] = [:]) { self.responses = responses }

    func set(_ line: String, _ result: CommandResult) {
        lock.lock(); responses[line] = result; lock.unlock()
    }

    var calls: [CommandSpec] { lock.lock(); defer { lock.unlock() }; return _calls }

    func run(_ spec: CommandSpec) async -> CommandResult {
        lock.withLock {
            _calls.append(spec)
            return responses[spec.display] ?? fallback
        }
    }
}

/// Real temp-dir filesystem with overridable read access, to simulate TCC denials.
struct AccessOverrideFS: FileSystem {
    let base = LocalFileSystem()
    var access: [String: ReadAccess] = [:]

    func exists(_ url: URL) -> Bool { base.exists(url) }
    func isDirectory(_ url: URL) -> Bool { base.isDirectory(url) }
    func isSymlink(_ url: URL) -> Bool { base.isSymlink(url) }
    func modificationDate(_ url: URL) -> Date? { base.modificationDate(url) }
    func listDirectory(_ url: URL) throws -> [FSEntry] { try base.listDirectory(url) }
    func resolvingSymlinks(_ url: URL) -> URL { base.resolvingSymlinks(url) }
    func allocatedSize(of url: URL) -> SizeResult { base.allocatedSize(of: url) }
    func readAccess(_ url: URL) -> ReadAccess { access[url.path] ?? base.readAccess(url) }
    func trashItem(at url: URL) throws -> URL? { try base.trashItem(at: url) }
    func removeItem(at url: URL) throws { try base.removeItem(at: url) }
}
