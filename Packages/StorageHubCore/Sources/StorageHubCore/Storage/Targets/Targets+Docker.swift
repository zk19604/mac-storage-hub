import Foundation

extension TargetRegistry {
    /// A wedged Docker Desktop accepts the socket connection and never answers; a healthy daemon replies in seconds.
    static let dockerDF = CommandSpec("docker", ["system", "df", "--format", "{{json .}}"], timeout: 20)

    static func dockerTargets(_ c: Context) -> [CleanupTarget] {
        func target(_ id: String, _ name: String, _ resource: DockerResource, _ explanation: String,
                    _ action: CleanAction, risk: RiskTier = .review) -> CleanupTarget {
            CleanupTarget(id: id, name: name, category: .docker, risk: risk, explanation: explanation,
                          detection: .command(dockerDF, parser: .dockerReclaimable(resource), fallbackPaths: []),
                          cleanAction: action)
        }
        return [
            target("docker_dangling_images", "Docker images", .images,
                   "Reclaimable image data. Cleaning removes dangling (untagged) images only, so the real gain can be smaller than shown.",
                   .command(CommandSpec("docker", ["image", "prune", "-f"]), fallbackDeletesPaths: false)),
            target("docker_stopped_containers", "Stopped containers", .containers,
                   "Containers that have exited. Anything stored only inside them is lost.",
                   .command(CommandSpec("docker", ["container", "prune", "-f"]), fallbackDeletesPaths: false)),
            target("docker_build_cache", "Docker build cache", .buildCache,
                   "Layers cached from image builds. The next build is slower.",
                   .command(CommandSpec("docker", ["builder", "prune", "-f"]), fallbackDeletesPaths: false)),
            target("docker_volumes", "Docker volumes", .volumes,
                   "Data stored by containers, often databases. Volumes are never cleaned automatically; inspect them in Docker Desktop.",
                   .none, risk: .manual),
        ]
    }
}
