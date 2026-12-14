import Foundation

public enum FindingSeverity: Int, Codable, Sendable, Comparable, CaseIterable {
    case info = 0, low = 1, medium = 2, high = 3
    public static func < (a: FindingSeverity, b: FindingSeverity) -> Bool { a.rawValue < b.rawValue }
    public var word: String { ["info", "low", "medium", "high"][rawValue] }
}

public enum FindingAction: String, Codable, Sendable {
    case revealInFinder, quit, openPlist, markTrusted
}

public enum ThreatSignal: String, Codable, Sendable, CaseIterable {
    case tempLocation, hiddenDirectory, randomAppSupport, masquerade, deletedExecutable
    case unsigned, adHoc, invalidSignature
    case sustainedCPU, highMemory
    case newPersistence, changedPersistence, removedPersistence, persistenceTargetMissing, relativeProgramPath

    /// 1 weak, 2 moderate, 3 strong.
    public var weight: Int { 0 }
}

public struct Finding: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable { case process, persistence }
    public var id: String
    public var kind: Kind
    public var severity: FindingSeverity
    public var title: String
    public var explanation: String
    public var evidence: [String]
    public var actions: [FindingAction]
    /// Executable (process) or plist (persistence); used for Reveal in Finder and trust.
    public var subjectPath: String
    public var programPath: String?
    public var signals: [ThreatSignal]
    public var signature: SignatureInfo?
    public var pid: Int32?
}

public enum PathClassifier {
    public static func signals(path: String, home: String) -> Set<ThreatSignal> { [] }
    public static func looksRandom(_ component: String) -> Bool { false }
    public static let systemNames: Set<String> = []
}

public enum ThreatAssessor {
    /// One signal is always `info`. Escalation needs signals to combine.
    public static func severity(_ signals: Set<ThreatSignal>) -> FindingSeverity { .info }
    public static func signals(for signature: SignatureInfo) -> Set<ThreatSignal> { [] }
}

public struct TrustEntry: Codable, Sendable, Equatable, Hashable {
    public var path: String
    public var codeIdentity: String?
    public var teamID: String?
    public var addedAt: Date
    public init(path: String, codeIdentity: String?, teamID: String?, addedAt: Date) {
        self.path = path; self.codeIdentity = codeIdentity; self.teamID = teamID; self.addedAt = addedAt
    }
}

/// Trust is path AND code identity. A replaced binary at the same path is no longer trusted.
public struct TrustAllowlist: Codable, Sendable, Equatable {
    public static let maxEntries = 1000
    public var entries: [TrustEntry] = []
    public init(entries: [TrustEntry] = []) { self.entries = entries }

    public func trusts(path: String, signature: SignatureInfo?) -> Bool { false }
    public static func entry(path: String, signature: SignatureInfo, now: Date) -> TrustEntry? { nil }
}

/// Inputs for process checks: plain values gathered from Phase 2 samples.
public struct ProcessFacts: Sendable {
    public var pid: Int32
    public var name: String
    public var path: String
    public var footprintBytes: UInt64
    public var sustainedHighCPUSeconds: TimeInterval
    public var executableExists: Bool
    public var signature: SignatureInfo?

    public init(pid: Int32, name: String, path: String, footprintBytes: UInt64 = 0, sustainedHighCPUSeconds: TimeInterval = 0,
                executableExists: Bool = true, signature: SignatureInfo? = nil) {
        self.pid = pid; self.name = name; self.path = path; self.footprintBytes = footprintBytes
        self.sustainedHighCPUSeconds = sustainedHighCPUSeconds; self.executableExists = executableExists; self.signature = signature
    }
}

public enum ThreatRules {
    public static let highMemoryBytes: UInt64 = 2 << 30
    public static let sustainedCPUSeconds: TimeInterval = 300

    public static func assess(process: ProcessFacts, home: String, allowlist: TrustAllowlist) -> Finding? { nil }
    public static func assess(change: PersistenceChange, programSignature: SignatureInfo?, programExists: Bool,
                              home: String, allowlist: TrustAllowlist) -> Finding? { nil }
}
