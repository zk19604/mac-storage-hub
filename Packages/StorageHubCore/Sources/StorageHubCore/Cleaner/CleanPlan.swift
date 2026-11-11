import Foundation

public enum DeletionMethod: String, Codable, Sendable, Equatable {
    case trash, permanent, command

    public var label: String {
        switch self {
        case .trash: "Move to Trash"
        case .permanent: "Delete permanently"
        case .command: "Run command"
        }
    }
}

/// How each tier is removed. Trash is the default everywhere; permanent delete is an explicit opt-in.
public struct DeletionPolicy: Sendable, Equatable {
    public enum Method: String, Codable, Sendable { case trash, permanent }
    public var safeTier: Method
    public var reviewTier: Method

    public init(safeTier: Method = .trash, reviewTier: Method = .trash) {
        self.safeTier = safeTier
        self.reviewTier = reviewTier
    }

    func method(for risk: RiskTier) -> DeletionMethod {
        let chosen = risk == .safe ? safeTier : reviewTier
        return chosen == .trash ? .trash : .permanent
    }
}

public struct CleanSelection: Sendable, Equatable {
    public var targetIDs: Set<String>
    public var artifactIDs: Set<String>

    public init(targetIDs: Set<String> = [], artifactIDs: Set<String> = []) {
        self.targetIDs = targetIDs
        self.artifactIDs = artifactIDs
    }
}

public struct CleanPlanItem: Identifiable, Sendable, Equatable {
    public enum Action: Sendable, Equatable {
        case removePath(URL)
        /// Everything inside a folder, kept as one row when it has too many children to list.
        case removeContents(URL, childCount: Int)
        case command(CommandSpec, fallbackPaths: [URL])
    }

    public let id: String
    public let targetID: String
    public let name: String
    public let risk: RiskTier
    public let action: Action
    public let method: DeletionMethod
    /// How a path is removed if a command's tool isn't installed and the target allows the fallback.
    public let fallbackMethod: DeletionMethod
    public let estimatedBytes: Int64
    /// Canonical path validated by PathSafety at plan time; re-checked at execute time.
    public let canonicalPath: URL?
    public var previewedChildren: [URL] = []
    public var warnings: [String]
    /// Set when PathSafety blocked the item. It stays visible in the preview but never runs.
    public var refusal: String?

    public var isRunnable: Bool { refusal == nil }

    public var displayDescription: String {
        switch action {
        case .removePath(let url): url.path
        case .removeContents(let url, let count): "\(url.path)  (contents, \(count) items)" + previewedChildren.map { "\n" + $0.path }.joined()
        case .command(let spec, _): spec.display
        }
    }
}

public struct CleanPlan: Sendable, Equatable, Identifiable {
    public let id = UUID()
    var token: UUID { id }
    public let items: [CleanPlanItem]
    public let createdAt: Date
    /// Items dropped because another selected item already covers the same path.
    public let duplicatesRemoved: Int

    public var runnableItems: [CleanPlanItem] { items.filter(\.isRunnable) }
    public var estimatedBytes: Int64 { runnableItems.reduce(0) { $0 + $1.estimatedBytes } }
    public var isEmpty: Bool { runnableItems.isEmpty }
    public var usesPermanentDelete: Bool {
        runnableItems.contains { item in
            if item.method == .permanent { return true }
            // A command's fallback deletes paths directly, using the tier's method.
            if case .command(_, let fallback) = item.action, !fallback.isEmpty { return item.fallbackMethod == .permanent }
            return false
        }
    }
    public var usesTrash: Bool { runnableItems.contains { $0.method == .trash } }
}

// MARK: - Results

public enum ItemOutcome: Sendable, Equatable {
    case succeeded
    case partial(String)
    case failed(String)
    case skipped(String)
    case refused(String)
    case dryRun

    public var isSuccess: Bool { self == .succeeded }
}

public struct ItemResult: Sendable, Identifiable, Equatable {
    public var id: String { itemID }
    public let itemID: String
    public let targetID: String
    public let name: String
    public let method: DeletionMethod
    public let outcome: ItemOutcome
    public let bytesEstimated: Int64
    public let bytesReclaimed: Int64
    public let removedPaths: [String]
}

public struct CleanReport: Sendable {
    public let results: [ItemResult]
    public let dryRun: Bool
    public let startedAt: Date
    public let loggingError: String?
    public let freeSpaceBefore: Int64?
    public let freeSpaceAfter: Int64?

    /// Sum of what the items report removed (estimates verified by re-measuring).
    public var reclaimedBytes: Int64 { results.reduce(0) { $0 + $1.bytesReclaimed } }

    /// Measured change in free space. This is the honest number; Trash moves show ~0 here.
    public var freeSpaceDelta: Int64? {
        guard let before = freeSpaceBefore, let after = freeSpaceAfter else { return nil }
        return after - before
    }

    public var bytesAwaitingTrashEmpty: Int64 {
        results.filter { $0.method == .trash }.reduce(0) { $0 + $1.bytesReclaimed }
    }

    public var failureCount: Int {
        results.filter { if case .failed = $0.outcome { true } else if case .partial = $0.outcome { true } else { false } }.count
    }
}

public enum CleanEvent: Sendable {
    case started(CleanPlanItem)
    case finished(ItemResult)
}
