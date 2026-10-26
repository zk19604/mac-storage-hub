import Foundation

extension TargetRegistry {
    static func pythonTargets(_ c: Context) -> [CleanupTarget] {
        [
            CleanupTarget(
                id: "pip_cache", name: "pip cache", category: .python, risk: .safe,
                explanation: "Downloaded wheels pip keeps for faster installs. Re-downloaded when needed.",
                detection: .command(CommandSpec("pip3", ["cache", "dir"]), parser: .firstLinePath,
                                    fallbackPaths: [c.path("Library/Caches/pip")]),
                cleanAction: .command(CommandSpec("pip3", ["cache", "purge"]), fallbackDeletesPaths: true)),
            CleanupTarget(
                id: "uv_cache", name: "uv cache", category: .python, risk: .safe,
                explanation: "Packages and built wheels uv keeps. Re-downloaded or rebuilt when needed.",
                detection: .command(CommandSpec("uv", ["cache", "dir"]), parser: .firstLinePath,
                                    fallbackPaths: [c.path(".cache/uv"), c.path("Library/Caches/uv")]),
                cleanAction: .command(CommandSpec("uv", ["cache", "clean"]), fallbackDeletesPaths: true)),
            CleanupTarget(
                id: "poetry_cache", name: "Poetry cache", category: .python, risk: .safe,
                explanation: "Packages and virtualenvs Poetry caches. Virtualenvs are rebuilt with `poetry install`.",
                detection: .paths([c.path("Library/Caches/pypoetry")]),
                cleanAction: .deletePaths(.contents)),
        ]
    }
}
