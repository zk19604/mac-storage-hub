import Foundation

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
}

/// Runs real processes. GUI apps don't inherit the shell PATH, so executables are resolved
/// against a fixed list of common tool locations, then via a login shell as a fallback.
public final class LocalProcessRunner: ProcessRunner, @unchecked Sendable {
    private let searchDirectories: [String]
    private let lock = NSLock()
    private var resolved: [String: String?] = [:]

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        let h = home.path
        let inherited = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":").map(String.init)
        var dirs = [
            "/opt/homebrew/bin", "/usr/local/bin", "\(h)/.cargo/bin", "\(h)/.bun/bin",
            "\(h)/.local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin",
        ]
        for dir in inherited where !dirs.contains(dir) { dirs.append(dir) }
        searchDirectories = dirs
    }

    public func run(_ spec: CommandSpec) async -> CommandResult {
        guard let executable = resolve(spec.executable) else {
            return CommandResult(status: .notInstalled)
        }
        // Tools like npm are shebang scripts that need `node` on PATH, which may live beside them.
        var dirs = searchDirectories
        let toolDir = (executable as NSString).deletingLastPathComponent
        if !dirs.contains(toolDir) { dirs.insert(toolDir, at: 0) }
        let path = dirs.joined(separator: ":")

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: Self.execute(
                    executable: executable, arguments: spec.arguments,
                    timeout: spec.timeout, path: path
                ))
            }
        }
    }

    // MARK: - Resolution

    func resolve(_ name: String) -> String? {
        if name.contains("/") {
            return FileManager.default.isExecutableFile(atPath: name) ? name : nil
        }
        lock.lock()
        if let cached = resolved[name] { lock.unlock(); return cached }
        lock.unlock()

        var found = searchDirectories
            .map { "\($0)/\(name)" }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
        if found == nil { found = loginShellLookup(name) }

        lock.lock()
        resolved[name] = found
        lock.unlock()
        return found
    }

    /// Picks up tools installed by nvm, asdf, etc. that only exist on the user's shell PATH.
    private func loginShellLookup(_ name: String) -> String? {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._+-"))
        guard name.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        let result = Self.execute(
            executable: "/bin/zsh", arguments: ["-ilc", "command -v \(name)"],
            timeout: 5, path: searchDirectories.joined(separator: ":")
        )
        guard result.succeeded else { return nil }
        let line = result.stdout.split(separator: "\n").last.map(String.init)?
            .trimmingCharacters(in: .whitespaces)
        guard let line, line.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: line) else { return nil }
        return line
    }

    // MARK: - Execution

    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var _timedOut = false
        private var _out = Data()
        private var _err = Data()
        func markTimedOut() { lock.lock(); _timedOut = true; lock.unlock() }
        var timedOut: Bool { lock.lock(); defer { lock.unlock() }; return _timedOut }
        func setOut(_ d: Data) { lock.lock(); _out = d; lock.unlock() }
        func setErr(_ d: Data) { lock.lock(); _err = d; lock.unlock() }
        var out: Data { lock.lock(); defer { lock.unlock() }; return _out }
        var err: Data { lock.lock(); defer { lock.unlock() }; return _err }
    }

    private static func execute(executable: String, arguments: [String], timeout: TimeInterval, path: String) -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = path
        process.environment = env
        process.standardInput = FileHandle.nullDevice
        let outPipe = Pipe(), errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        do { try process.run() } catch {
            return CommandResult(status: .failedToLaunch(error.localizedDescription))
        }

        let box = Box()
        let readers = DispatchGroup()
        for (pipe, isStdout) in [(outPipe, true), (errPipe, false)] {
            readers.enter()
            DispatchQueue.global().async {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                if isStdout { box.setOut(data) } else { box.setErr(data) }
                readers.leave()
            }
        }
        let killer = DispatchWorkItem {
            box.markTimedOut()
            process.terminate()
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        process.waitUntilExit()
        killer.cancel()
        readers.wait()

        let stdout = String(decoding: box.out, as: UTF8.self)
        let stderr = String(decoding: box.err, as: UTF8.self)
        if box.timedOut { return CommandResult(status: .timedOut, stdout: stdout, stderr: stderr) }
        return CommandResult(status: .exited(process.terminationStatus), stdout: stdout, stderr: stderr)
    }
}
