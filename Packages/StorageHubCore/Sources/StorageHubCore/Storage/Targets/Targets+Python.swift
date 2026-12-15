import Foundation

extension TargetRegistry {
    static func pythonTargets(_ c: Context) -> [CleanupTarget] {
        // Only the hub (downloaded models and datasets). The parent folder also holds `token` and `stored_tokens`.
        let hfHub = c.env["HF_HUB_CACHE"].map { URL(fileURLWithPath: $0) }
            ?? c.env["HF_HOME"].map { URL(fileURLWithPath: $0).appendingPathComponent("hub") }
            ?? c.path(".cache/huggingface/hub")
        return [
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
            CleanupTarget(
                id: "huggingface_hub", name: "Hugging Face models and datasets", category: .python, risk: .review,
                explanation: "Models and datasets downloaded by transformers, diffusers, faster-whisper and similar. They download again the next time code loads them, which can be several GB. Your login token is kept, and anything you uploaded stays on the Hub.",
                detection: .paths([hfHub]),
                cleanAction: .deletePaths(.contents)),
        ]
    }
}
