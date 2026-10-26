import Foundation
import Observation
import StorageHubCore

/// User preferences. Nothing secret lives here (secrets go in the Keychain).
@MainActor
@Observable
final class AppSettings {
    private enum Key {
        static let roots = "projectRoots"
        static let staleDays = "staleDays"
        static let dryRun = "dryRun"
        static let safePermanent = "safeTierPermanent"
        static let reviewPermanent = "reviewTierPermanent"
        static let onboarded = "onboardingCompleted"
    }

    static let staleOptions = [14, 30, 60, 90]

    @ObservationIgnored private let defaults: UserDefaults

    var projectRoots: [String] { didSet { defaults.set(projectRoots, forKey: Key.roots) } }
    var staleDays: Int { didSet { defaults.set(staleDays, forKey: Key.staleDays) } }
    /// When on, "Clean" only builds and reports the plan.
    var dryRun: Bool { didSet { defaults.set(dryRun, forKey: Key.dryRun) } }
    var safeTierPermanent: Bool { didSet { defaults.set(safeTierPermanent, forKey: Key.safePermanent) } }
    var reviewTierPermanent: Bool { didSet { defaults.set(reviewTierPermanent, forKey: Key.reviewPermanent) } }
    var onboardingCompleted: Bool { didSet { defaults.set(onboardingCompleted, forKey: Key.onboarded) } }

    init(defaults: UserDefaults = .standard, fs: FileSystem = LocalFileSystem()) {
        self.defaults = defaults
        if let saved = defaults.array(forKey: Key.roots) as? [String] {
            projectRoots = saved
        } else {
            let home = FileManager.default.homeDirectoryForCurrentUser
            projectRoots = ArtifactScanConfig.defaultRoots(home: home, fs: fs).map(\.path)
        }
        let days = defaults.integer(forKey: Key.staleDays)
        staleDays = Self.staleOptions.contains(days) ? days : 30
        dryRun = defaults.bool(forKey: Key.dryRun)
        safeTierPermanent = defaults.bool(forKey: Key.safePermanent)
        reviewTierPermanent = defaults.bool(forKey: Key.reviewPermanent)
        onboardingCompleted = defaults.bool(forKey: Key.onboarded)
    }

    var deletionPolicy: DeletionPolicy {
        DeletionPolicy(safeTier: safeTierPermanent ? .permanent : .trash,
                       reviewTier: reviewTierPermanent ? .permanent : .trash)
    }
}
