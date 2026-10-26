import Foundation

public struct CleanLogEntry: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public let timestamp: Date
    public let targetID: String
    public let paths: [String]
    public let method: DeletionMethod
    public let bytesEstimated: Int64
    public let bytesReclaimed: Int64
    public let success: Bool
    public let error: String?

    public init(id: UUID = UUID(), timestamp: Date, targetID: String, paths: [String], method: DeletionMethod,
                bytesEstimated: Int64, bytesReclaimed: Int64, success: Bool, error: String?) {
        self.id = id
        self.timestamp = timestamp
        self.targetID = targetID
        self.paths = paths
        self.method = method
        self.bytesEstimated = bytesEstimated
        self.bytesReclaimed = bytesReclaimed
        self.success = success
        self.error = error
    }
}

/// Append-only JSONL log of every clean action. One line per item.
public actor CleanLog {
    private let url: URL

    public init(url: URL) { self.url = url }

    public func append(_ entries: [CleanLogEntry]) throws {
        guard !entries.isEmpty else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var blob = Data()
        for entry in entries {
            blob.append(try encoder.encode(entry))
            blob.append(0x0A)
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: blob)
    }

    /// Newest first. Lines that fail to decode are skipped rather than hiding the rest of the history.
    public func read() -> [CleanLogEntry] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return data.split(separator: 0x0A)
            .compactMap { try? decoder.decode(CleanLogEntry.self, from: Data($0)) }
            .reversed()
    }

    /// Bytes removed by successful actions. Includes Trash moves, which free space only once the Trash is emptied.
    public func totalReclaimed() -> Int64 {
        read().filter(\.success).reduce(0) { $0 + $1.bytesReclaimed }
    }
}
