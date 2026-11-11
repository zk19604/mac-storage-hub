import Foundation

public enum ActionKind: String, Codable, Sendable {
    case quit, forceQuit
}

public enum ActionOutcome: String, Codable, Sendable {
    case succeeded
    /// Graceful quit was sent but the app is still running (often a "save changes?" dialog).
    case stillRunning
    /// The pid no longer belonged to the app we meant, or it had already exited.
    case notRunning
    case failed
}

/// One user-initiated action on a running app. Clean actions keep their own `CleanLog`.
public struct ActionLogEntry: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public let timestamp: Date
    public let kind: ActionKind
    public let name: String
    public let bundleID: String?
    public let pid: Int32
    /// Footprint when the action was taken: what we expected to free.
    public let footprintBytes: UInt64
    public let outcome: ActionOutcome
    public let detail: String?

    public init(id: UUID = UUID(), timestamp: Date, kind: ActionKind, name: String, bundleID: String?, pid: Int32,
                footprintBytes: UInt64, outcome: ActionOutcome, detail: String? = nil) {
        self.id = id
        self.timestamp = timestamp
        self.kind = kind
        self.name = name
        self.bundleID = bundleID
        self.pid = pid
        self.footprintBytes = footprintBytes
        self.outcome = outcome
        self.detail = detail
    }
}

/// Append-only JSONL, same format conventions as `CleanLog`.
public actor ActionLog {
    private let url: URL

    public init(url: URL, storage: CleanLogStorage = LocalCleanLogStorage()) { self.url = url }

    public func append(_ entry: ActionLogEntry) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var line = try encoder.encode(entry)
        line.append(0x0A)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: line)
    }

    /// Newest first; undecodable lines are skipped.
    public func read() -> [ActionLogEntry] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return data.split(separator: 0x0A)
            .compactMap { try? decoder.decode(ActionLogEntry.self, from: Data($0)) }
            .reversed()
    }
}
