import Foundation

/// Where StorageHub keeps its own files. Injectable so tests write to a temp folder.
public struct AppPaths: Sendable {
    public let supportDirectory: URL

    public init(supportDirectory: URL) {
        self.supportDirectory = supportDirectory
    }

    public static func standard(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> AppPaths {
        AppPaths(supportDirectory: home.appendingPathComponent("Library/Application Support/StorageHub"))
    }

    public var scanCache: URL { supportDirectory.appendingPathComponent("scan-cache.json") }
    public var cleanLog: URL { supportDirectory.appendingPathComponent("clean-log.jsonl") }
    public var actionLog: URL { supportDirectory.appendingPathComponent("action-log.jsonl") }
}
