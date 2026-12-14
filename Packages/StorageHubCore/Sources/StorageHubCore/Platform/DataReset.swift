import Foundation

/// "Reset all data": removes only StorageHub's own folders. Never anything the user made.
public enum DataReset {
    public struct Outcome: Sendable, Equatable {
        public var path: String
        public var removed: Bool
        public var error: String?
    }

    /// Bundle ids are reverse-DNS; anything else contributes no folders.
    static func isValidBundleID(_ id: String) -> Bool {
        (3...155).contains(id.count) && id.contains(".") && !id.hasPrefix(".") && !id.hasSuffix(".") && !id.contains("..")
            && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }
    }

    /// The exact folders that would be removed, for the confirmation sheet.
    public static func targets(home: URL, bundleID: String) -> [URL] {
        let library = home.appendingPathComponent("Library")
        var result = [library.appendingPathComponent("Application Support/StorageHub"),
                      library.appendingPathComponent("Logs/StorageHub")]
        if isValidBundleID(bundleID) {
            result += [library.appendingPathComponent("Caches/\(bundleID)"),
                       library.appendingPathComponent("HTTPStorages/\(bundleID)")]
        }
        return result
    }

    /// Every target goes through PathSafety. A target that is itself a symlink is unlinked, never followed.
    public static func run(home: URL, bundleID: String, fs: FileSystem) -> [Outcome] {
        let safety = PathSafety(home: home, fs: fs)
        return targets(home: home, bundleID: bundleID).compactMap { url in
            if fs.isSymlink(url) {
                // A planted link: remove the link only (unlink doesn't touch its target).
                return Outcome(path: url.path, removed: unlink(url.path) == 0, error: nil)
            }
            guard fs.exists(url) else { return nil }
            do {
                let safe = try safety.validate(url)
                guard safe.standardizedFileURL.path == url.standardizedFileURL.path else {
                    return Outcome(path: url.path, removed: false, error: "Resolved somewhere else; left alone.")
                }
                try fs.removeItem(at: safe)
                return Outcome(path: url.path, removed: true, error: nil)
            } catch {
                return Outcome(path: url.path, removed: false, error: "\(error)")
            }
        }
    }
}
