import Foundation
import Darwin

public struct CommandSpec: Sendable, Hashable {
    public var executable: String
    public var arguments: [String]
    public var timeout: TimeInterval

    public init(_ executable: String, _ arguments: [String] = [], timeout: TimeInterval = 120) {
        self.executable = executable
        self.arguments = arguments
        self.timeout = timeout
    }

    public var display: String {
        ([executable] + arguments).joined(separator: " ")
    }
}

public enum CommandStatus: Sendable, Equatable {
    case exited(Int32)
    case notInstalled
    case timedOut
    case failedToLaunch(String)
}

public struct CommandResult: Sendable, Equatable {
    public var status: CommandStatus
    public var stdout: String
    public var stderr: String

    public init(status: CommandStatus, stdout: String = "", stderr: String = "") {
        self.status = status
        self.stdout = stdout
        self.stderr = stderr
    }

    public var succeeded: Bool { status == .exited(0) }
}

/// Boundary for every shell-out (docker, brew, xcrun, ...). Never throws: callers must handle
/// "not installed" and non-zero exits explicitly.
public protocol ProcessRunner: Sendable {
    func run(_ spec: CommandSpec) async -> CommandResult
    /// Cleanup is a separate capability: live adapters must constrain tool-owned deletion.
    func runCleanup(_ spec: CommandSpec) async -> CommandResult
    var cleanupUnavailableReason: String? { get }
    /// Why this particular cleanup command may not run, or nil if it may.
    func cleanupUnavailableReason(for spec: CommandSpec) -> String?
}

/// Tool-run cleanup is off by default: a tool's own configuration (npm's cache setting, say) can point it at
/// something other than the folder the preview showed. These commands are the exceptions. Each acts only on
/// storage Apple's tool manages itself, takes no paths or identifiers from tool output, and selects with the same
/// rule the preview measured (unavailable devices; runtimes unused for 30 days).
public enum ToolCleanupPolicy {
    public static let deleteUnavailableSimulators = CommandSpec("xcrun", ["simctl", "delete", "unavailable"])
    public static let deleteUnusedRuntimes = CommandSpec("xcrun", ["simctl", "runtime", "delete", "--notUsedSinceDays", "30"], timeout: 900)
    public static let boundCommands: Set<CommandSpec> = [deleteUnavailableSimulators, deleteUnusedRuntimes]
}

extension ProcessRunner {
    public func cleanupUnavailableReason(for spec: CommandSpec) -> String? { cleanupUnavailableReason }
    public var cleanupUnavailableReason: String? { nil }
    public func runCleanup(_ spec: CommandSpec) async -> CommandResult { await run(spec) }
}

/// Resolves tools only in explicit installation directories. Never consults inherited PATH or a shell.
public final class LocalProcessRunner: ProcessRunner, @unchecked Sendable {
    private let searchDirectories: [String]

    /// `extraTrustedDirectories` lets the app run its own bundled helpers by absolute path
    /// (Contents/MacOS); they are not added to the child's PATH.
    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser, extraTrustedDirectories: [String] = []) {
        searchDirectories = ["/usr/bin", "/bin", "/usr/sbin", "/sbin", "/opt/homebrew/bin", "/usr/local/bin",
                             home.path + "/.cargo/bin", home.path + "/.bun/bin", home.path + "/.local/bin"]
        trustedAbsoluteDirectories = extraTrustedDirectories.filter { $0.hasPrefix("/") && !$0.split(separator: "/").contains("..") }
    }

    private let trustedAbsoluteDirectories: [String]

    func resolve(_ name: String) -> String? {
        guard !name.isEmpty, !name.utf8.contains(0) else { return nil }
        if name.contains("/") {
            guard name.hasPrefix("/"), !name.split(separator: "/").contains(".."),
                  (searchDirectories + trustedAbsoluteDirectories).contains((name as NSString).deletingLastPathComponent) else { return nil }
            return FileManager.default.isExecutableFile(atPath: name) ? name : nil
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._+-"))
        guard name.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return searchDirectories.map { $0 + "/" + name }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    public var cleanupUnavailableReason: String? {
        "Tool cleanup is disabled: its configuration cannot be bound to the previewed paths."
    }

    public func cleanupUnavailableReason(for spec: CommandSpec) -> String? {
        ToolCleanupPolicy.boundCommands.contains(spec) ? nil : cleanupUnavailableReason
    }

    public func runCleanup(_ spec: CommandSpec) async -> CommandResult {
        if let reason = cleanupUnavailableReason(for: spec) { return CommandResult(status: .failedToLaunch(reason)) }
        return await run(spec)
    }

    public func run(_ spec: CommandSpec) async -> CommandResult {
        guard spec.timeout.isFinite, spec.timeout > 0, spec.timeout <= 3600,
              spec.arguments.count <= 4096,
              spec.arguments.allSatisfy({ !$0.utf8.contains(0) && $0.utf8.count <= 131072 }) else {
            return CommandResult(status: .failedToLaunch("Invalid command limits"))
        }
        guard let executable = resolve(spec.executable) else { return CommandResult(status: .notInstalled) }
        let path = searchDirectories.joined(separator: ":")
        let cancellation = CancellationFlag()
        // Cancelling the calling task (a cancelled scan, a closed window) kills the process group instead of
        // leaving a hung tool such as a wedged `docker system df` to run out its full timeout.
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(returning: Self.execute(executable, spec: spec, path: path, cancellation: cancellation))
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    /// Set from any thread; the execute loop polls it every few milliseconds and does the kill itself, so the
    /// pid is never signalled after it has been reaped.
    private final class CancellationFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        func cancel() { lock.withLock { cancelled = true } }
        var isCancelled: Bool { lock.withLock { cancelled } }
    }

    private static func execute(_ executable: String, spec: CommandSpec, path: String,
                                cancellation: CancellationFlag) -> CommandResult {
        if cancellation.isCancelled { return CommandResult(status: .failedToLaunch("Cancelled")) }
        // posix_spawn creates the process group before exec; a timeout can kill descendants even when
        // the original tool has already exited and a descendant still holds a pipe open.
        var outFD: [Int32] = [-1, -1], errFD: [Int32] = [-1, -1]
        guard pipe(&outFD) == 0 else { return CommandResult(status: .failedToLaunch("Pipe failed")) }
        guard pipe(&errFD) == 0 else {
            close(outFD[0]); close(outFD[1])
            return CommandResult(status: .failedToLaunch("Pipe failed"))
        }
        defer { for fd in outFD + errFD { close(fd) } }
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else {
            return CommandResult(status: .failedToLaunch("Spawn actions failed"))
        }
        defer { posix_spawn_file_actions_destroy(&actions) }
        guard posix_spawnattr_init(&attributes) == 0 else {
            return CommandResult(status: .failedToLaunch("Spawn attributes failed"))
        }
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, outFD[1], 1)
        posix_spawn_file_actions_adddup2(&actions, errFD[1], 2)
        for fd in outFD + errFD { posix_spawn_file_actions_addclose(&actions, fd) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
        posix_spawnattr_setpgroup(&attributes, 0)
        // Explicit element types: older compilers (Xcode 16 in CI) can't infer `map(strdup) + [nil]`.
        let argv: [UnsafeMutablePointer<CChar>?] = ([executable] + spec.arguments).map { strdup($0) } + [nil]
        // No DYLD_*, shell startup variables, language loaders, credentials, or cache overrides.
        let envStrings: [String] = ["PATH=" + path, "LANG=C", "LC_ALL=C"]
        let env: [UnsafeMutablePointer<CChar>?] = envStrings.map { strdup($0) } + [nil]
        defer { for value in argv + env { if let value { free(value) } } }
        var pid: pid_t = 0
        let error = argv.withUnsafeBufferPointer { args in
            env.withUnsafeBufferPointer { environment in
                guard let argsBase = args.baseAddress, let envBase = environment.baseAddress else { return Int32(EINVAL) }
                return posix_spawn(&pid, executable, &actions, &attributes,
                                   UnsafeMutablePointer(mutating: argsBase), UnsafeMutablePointer(mutating: envBase))
            }
        }
        guard error == 0 else { return CommandResult(status: .failedToLaunch("Spawn failed (\(error))")) }
        close(outFD[1]); outFD[1] = -1
        close(errFD[1]); errFD[1] = -1
        for fd in [outFD[0], errFD[0]] { _ = fcntl(fd, F_SETFL, O_NONBLOCK) }
        var out = Data(), err = Data()
        var openStreams = Set([outFD[0], errFD[0]])
        var buffer = [UInt8](repeating: 0, count: 16384)
        var status: Int32 = 0
        var exited = false, timedOut = false, cancelled = false
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(spec.timeout * 1_000_000_000)
        while !exited || !openStreams.isEmpty {
            if cancellation.isCancelled { cancelled = true }
            if cancelled || DispatchTime.now().uptimeNanoseconds >= deadline {
                timedOut = !cancelled
                kill(-pid, SIGKILL)
                if !exited { while waitpid(pid, &status, 0) < 0 && errno == EINTR {} }
                break
            }
            for fd in Array(openStreams) {
                let count = read(fd, &buffer, buffer.count)
                if count > 0 {
                    let remaining = 1_048_576 - (fd == outFD[0] ? out.count : err.count)
                    if remaining > 0 {
                        let data = buffer.prefix(min(count, remaining))
                        if fd == outFD[0] { out.append(contentsOf: data) } else { err.append(contentsOf: data) }
                    }
                } else if count == 0 || (errno != EAGAIN && errno != EINTR) { openStreams.remove(fd) }
            }
            if !exited { exited = waitpid(pid, &status, WNOHANG) == pid }
            var pollFDs = openStreams.map { pollfd(fd: $0, events: Int16(POLLIN), revents: 0) }
            _ = poll(&pollFDs, nfds_t(pollFDs.count), 5)
        }
        if cancelled { return CommandResult(status: .failedToLaunch("Cancelled")) }
        let code: Int32 = (status & 0x7f) == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
        return CommandResult(status: timedOut ? .timedOut : .exited(code),
                             stdout: String(decoding: out, as: UTF8.self), stderr: String(decoding: err, as: UTF8.self))
    }
}
