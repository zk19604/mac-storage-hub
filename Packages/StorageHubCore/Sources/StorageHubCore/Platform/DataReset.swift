import Foundation

/// "Reset all data": removes only StorageHub's own folders. Never anything the user made.
public enum DataReset {
    public struct Outcome: Sendable, Equatable {
        public var path: String
        public var removed: Bool
        public var error: String?
    }

    /// The exact folders that would be removed, for the confirmation sheet.
    public static func targets(home: URL, bundleID: String) -> [URL] { [] } // stub

    public static func run(home: URL, bundleID: String, fs: FileSystem) -> [Outcome] { [] } // stub
}
