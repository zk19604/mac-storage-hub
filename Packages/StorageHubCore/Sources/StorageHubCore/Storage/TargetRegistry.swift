import Foundation

/// Cleanup targets are data. Adding one means adding an entry here, never touching the Cleaner.
public enum TargetRegistry {
    public struct Context: Sendable {
        public let home: URL
        public let env: [String: String]

        public init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                    env: [String: String] = ProcessInfo.processInfo.environment) {
            self.home = home
            self.env = env
        }

        func path(_ relative: String) -> URL { home.appendingPathComponent(relative) }
    }

    public static func staticTargets(_ context: Context = Context()) -> [CleanupTarget] {
        xcodeTargets(context) + javascriptTargets(context) + pythonTargets(context)
            + dockerTargets(context) + devToolTargets(context) + systemTargets(context)
    }
}
