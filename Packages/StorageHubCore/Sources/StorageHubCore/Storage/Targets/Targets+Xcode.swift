import Foundation

extension TargetRegistry {
    static func xcodeTargets(_ c: Context) -> [CleanupTarget] {
        let dev = c.path("Library/Developer")
        return [
            CleanupTarget(
                id: "xcode_derived_data", name: "Xcode DerivedData", category: .xcode, risk: .safe,
                explanation: "Build products and indexes. Xcode rebuilds them on the next build, so the first build after cleaning is slower.",
                detection: .paths([dev.appendingPathComponent("Xcode/DerivedData")]),
                cleanAction: .deletePaths(.contents), runningGuard: "Xcode"),
            CleanupTarget(
                id: "xcode_archives", name: "Xcode Archives", category: .xcode, risk: .review,
                explanation: "Archived app builds. You need these to symbolicate crash reports for shipped versions, and they can't be rebuilt exactly.",
                detection: .paths([dev.appendingPathComponent("Xcode/Archives")]),
                cleanAction: .deletePaths(.contents), runningGuard: "Xcode"),
            CleanupTarget(
                id: "xcode_device_support", name: "Device support files", category: .xcode, risk: .review,
                explanation: "Debug symbols Xcode copied from devices you connected (iOS, watchOS, tvOS). Re-created the next time that device is connected, which takes a few minutes.",
                detection: .paths(["iOS", "watchOS", "tvOS"].map { dev.appendingPathComponent("Xcode/\($0) DeviceSupport") }),
                cleanAction: .deletePaths(.contents), runningGuard: "Xcode"),
            CleanupTarget(
                id: "xcode_unavailable_simulators", name: "Unavailable simulators", category: .xcode, risk: .review,
                explanation: "Simulators whose runtime is no longer installed. They can't be launched; removing them frees their data.",
                detection: .command(
                    CommandSpec("xcrun", ["simctl", "list", "devices", "unavailable", "-j"]),
                    parser: .simctlUnavailableDevices(devicesRoot: dev.appendingPathComponent("CoreSimulator/Devices")),
                    fallbackPaths: []),
                cleanAction: .command(ToolCleanupPolicy.deleteUnavailableSimulators, fallbackDeletesPaths: false)),
            CleanupTarget(
                id: "simulator_runtimes_unused", name: "Simulator runtimes not used in 30 days", category: .xcode, risk: .review,
                explanation: "Downloaded iOS, watchOS and tvOS simulator runtimes you haven't used for 30 days (`xcrun simctl runtime delete --notUsedSinceDays 30`). Xcode downloads one again from Settings › Components when you need it.",
                detection: .command(CommandSpec("xcrun", ["simctl", "runtime", "list", "-j"]),
                                    parser: .simctlRuntimes(unusedForDays: 30), fallbackPaths: []),
                cleanAction: .command(ToolCleanupPolicy.deleteUnusedRuntimes, fallbackDeletesPaths: false), runningGuard: "Simulator"),
            CleanupTarget(
                id: "xcode_simulator_caches", name: "Simulator caches", category: .xcode, risk: .safe,
                explanation: "Caches kept by the iOS Simulator. Rebuilt on demand.",
                detection: .paths([dev.appendingPathComponent("CoreSimulator/Caches")]),
                cleanAction: .deletePaths(.contents), runningGuard: "Simulator"),
        ]
    }
}
