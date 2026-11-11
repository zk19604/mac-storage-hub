import Foundation

public enum ActionKind: String, Codable, Sendable {
    case quit, forceQuit
}

public enum ActionOutcome: String, Codable, Sendable {
    case pending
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
    private let storage: CleanLogStorage

    public init(url: URL, storage: CleanLogStorage = LocalCleanLogStorage()) { self.url = url; self.storage = storage }

    public func append(_ entry: ActionLogEntry) throws {
        guard entry.name.utf8.count <= 8192, (entry.bundleID?.utf8.count ?? 0) <= 255,
              (entry.detail?.utf8.count ?? 0) <= 8192, entry.timestamp.timeIntervalSince1970.isFinite else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var line = try encoder.encode(entry)
        line.append(0x0A)
        try storage.append(line, to: url)
    }

    /// Newest first; undecodable lines are skipped.
    public func read() -> [ActionLogEntry] {
        guard let data = try? storage.read(url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var seen = Set<UUID>()
        return data.split(separator: 0x0A)
            .compactMap { try? decoder.decode(ActionLogEntry.self, from: Data($0)) }
            .reversed().filter { seen.insert($0.id).inserted }
    }
}
