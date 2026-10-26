import AppKit
import StorageHubCore

/// NSWorkspace is main-thread territory, so we snapshot it there and hand Core a plain value.
final class RunningApps: RunningProcessProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var bundleIDs: Set<String> = []
    private var names: Set<String> = []

    @MainActor
    func refresh() {
        let apps = NSWorkspace.shared.runningApplications
        let ids = Set(apps.compactMap(\.bundleIdentifier))
        let appNames = Set(apps.compactMap(\.localizedName))
        lock.withLock { bundleIDs = ids; names = appNames }
    }

    func runningBundleIdentifiers() -> Set<String> { lock.withLock { bundleIDs } }
    func runningNames() -> Set<String> { lock.withLock { names } }
}
