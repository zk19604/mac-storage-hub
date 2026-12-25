import Foundation

extension TargetRegistry {
    static func javascriptTargets(_ c: Context) -> [CleanupTarget] {
        let npmHome = c.env["NPM_CONFIG_CACHE"].map { URL(fileURLWithPath: $0) } ?? c.path(".npm")
        let bunHome = c.env["BUN_INSTALL"].map { URL(fileURLWithPath: $0) } ?? c.path(".bun")
        return [
            CleanupTarget(
                id: "npm_cache", name: "npm cache", category: .javascript, risk: .safe,
                explanation: "Downloaded packages npm keeps for offline installs. Re-downloaded when needed.",
                detection: .paths([npmHome.appendingPathComponent("_cacache")]),
                cleanAction: .command(CommandSpec("npm", ["cache", "clean", "--force"]), fallbackDeletesPaths: true)),
            CleanupTarget(
                id: "npx_cache", name: "npx package cache", category: .javascript, risk: .safe,
                explanation: "Packages `npx` downloaded to run one-off commands. Downloaded again the next time you run them.",
                detection: .paths([npmHome.appendingPathComponent("_npx")]),
                cleanAction: .deletePaths(.contents)),
            CleanupTarget(
                id: "pnpm_store", name: "pnpm store", category: .javascript, risk: .safe,
                explanation: "Shared package store. Cleaning runs `pnpm store prune`, which removes only packages no project references, so it may free less than shown.",
                detection: .command(CommandSpec("pnpm", ["store", "path"]), parser: .firstLinePath,
                                    fallbackPaths: [c.path("Library/pnpm/store")]),
                cleanAction: .command(CommandSpec("pnpm", ["store", "prune"]), fallbackDeletesPaths: false)),
            CleanupTarget(
                id: "yarn_cache", name: "Yarn cache", category: .javascript, risk: .safe,
                explanation: "Downloaded packages Yarn keeps for offline installs. Re-downloaded when needed.",
                detection: .command(CommandSpec("yarn", ["cache", "dir"]), parser: .firstLinePath,
                                    fallbackPaths: [c.path("Library/Caches/Yarn")]),
                cleanAction: .command(CommandSpec("yarn", ["cache", "clean"]), fallbackDeletesPaths: true)),
            CleanupTarget(
                id: "bun_cache", name: "Bun cache", category: .javascript, risk: .safe,
                explanation: "Packages Bun has downloaded. Re-downloaded when needed.",
                detection: .paths([bunHome.appendingPathComponent("install/cache")]),
                cleanAction: .deletePaths(.contents)),
            CleanupTarget(
                id: "js_framework_caches", name: "Next.js / Turborepo global caches", category: .javascript, risk: .safe,
                explanation: "Compiler binaries and task caches kept outside your projects. Re-created on the next build.",
                detection: .paths(["next-swc", "turborepo"].map { c.path("Library/Caches/\($0)") }),
                cleanAction: .deletePaths(.itself)),
        ]
    }
}
