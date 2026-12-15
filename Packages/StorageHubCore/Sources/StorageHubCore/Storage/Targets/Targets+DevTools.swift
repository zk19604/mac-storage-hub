import Foundation

extension TargetRegistry {
    static func devToolTargets(_ c: Context) -> [CleanupTarget] {
        let cargoHome = c.env["CARGO_HOME"].map { URL(fileURLWithPath: $0) } ?? c.path(".cargo")
        let gradleHome = c.env["GRADLE_USER_HOME"].map { URL(fileURLWithPath: $0) } ?? c.path(".gradle")
        return [
            CleanupTarget(
                id: "homebrew_cleanup", name: "Homebrew cache", category: .devtools, risk: .safe,
                explanation: "Downloaded bottles and old versions of installed formulae (`brew cleanup -s`). Installed software is untouched.",
                detection: .command(CommandSpec("brew", ["--cache"]), parser: .firstLinePath,
                                    fallbackPaths: [c.path("Library/Caches/Homebrew")]),
                cleanAction: .command(CommandSpec("brew", ["cleanup", "-s"]), fallbackDeletesPaths: true)),
            editorCaches(c, id: "vscode_caches", name: "VS Code caches", folder: "Code", process: "Code"),
            editorCaches(c, id: "cursor_caches", name: "Cursor caches", folder: "Cursor", process: "Cursor"),
            CleanupTarget(
                id: "cargo_registry_cache", name: "Cargo registry cache", category: .devtools, risk: .safe,
                explanation: "Downloaded crates and their extracted sources. Re-downloaded on the next build.",
                detection: .paths(["registry/cache", "registry/src"].map { cargoHome.appendingPathComponent($0) }),
                cleanAction: .deletePaths(.contents)),
            CleanupTarget(
                id: "gradle_cache", name: "Gradle caches", category: .devtools, risk: .review,
                explanation: "Downloaded dependencies and build caches. Re-downloaded on the next build, which needs a network connection.",
                detection: .paths([gradleHome.appendingPathComponent("caches")]),
                cleanAction: .deletePaths(.contents)),
            CleanupTarget(
                id: "cocoapods_cache", name: "CocoaPods cache", category: .devtools, risk: .safe,
                explanation: "Downloaded pod sources. Re-downloaded on the next `pod install`.",
                detection: .paths([c.path("Library/Caches/CocoaPods")]),
                cleanAction: .deletePaths(.contents)),
            CleanupTarget(
                id: "go_build_cache", name: "Go build cache", category: .devtools, risk: .safe,
                explanation: "Compiled packages Go reuses between builds. The next build is slower.",
                detection: .command(CommandSpec("go", ["env", "GOCACHE"]), parser: .firstLinePath, fallbackPaths: []),
                cleanAction: .command(CommandSpec("go", ["clean", "-cache"]), fallbackDeletesPaths: false)),
            CleanupTarget(
                id: "go_mod_cache", name: "Go module cache", category: .devtools, risk: .review,
                explanation: "Downloaded Go modules. Re-downloaded when needed, which requires network access.",
                detection: .command(CommandSpec("go", ["env", "GOMODCACHE"]), parser: .firstLinePath, fallbackPaths: []),
                cleanAction: .command(CommandSpec("go", ["clean", "-modcache"]), fallbackDeletesPaths: false)),
        ]
    }

    /// Electron editors keep caches next to settings in Application Support. Only the cache folders are listed;
    /// `User` (settings, snippets, workspace state), `Backups` and extensions are never touched.
    static func editorCaches(_ c: Context, id: String, name: String, folder: String, process: String) -> CleanupTarget {
        let root = c.path("Library/Application Support/\(folder)")
        let caches = ["Cache", "CachedData", "CachedExtensionVSIXs", "Code Cache", "GPUCache", "logs"]
        return CleanupTarget(
            id: id, name: name, category: .devtools, risk: .safe,
            explanation: "Compiled code, downloaded extension installers, GPU caches and logs. \(name.replacingOccurrences(of: " caches", with: "")) rebuilds them; quit it first.",
            detection: .paths(caches.map { root.appendingPathComponent($0) }),
            cleanAction: .deletePaths(.itself), runningGuard: process)
    }
}
