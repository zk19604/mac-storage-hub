import CryptoKit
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
    case unsigned, unsignedPackage, adHoc, invalidSignature
    case sustainedCPU, highMemory
    case newPersistence, changedPersistence, removedPersistence, persistenceTargetMissing, relativeProgramPath
    case scriptInterpreter

    /// 1 weak, 2 moderate, 3 strong.
    public var weight: Int {
        switch self {
        case .hiddenDirectory, .randomAppSupport, .adHoc, .unsignedPackage, .sustainedCPU, .highMemory, .relativeProgramPath,
             .persistenceTargetMissing, .removedPersistence, .changedPersistence: 1
        case .tempLocation, .unsigned, .deletedExecutable, .newPersistence, .scriptInterpreter: 2
        case .masquerade, .invalidSignature: 3
        }
    }

    public var phrase: String {
        switch self {
        case .tempLocation: "runs from a temporary folder"
        case .hiddenDirectory: "runs from a hidden folder"
        case .randomAppSupport: "lives in a randomly named Application Support folder"
        case .masquerade: "uses the name of a macOS system process outside the system folders"
        case .deletedExecutable: "its program file has been deleted while it runs"
        case .unsigned: "is not code-signed"
        case .unsignedPackage: "is unsigned, as package-manager builds often are"
        case .adHoc: "is only ad-hoc signed (no developer identity)"
        case .invalidSignature: "has a broken code signature"
        case .sustainedCPU: "has used a lot of CPU for several minutes"
        case .highMemory: "is using a lot of memory"
        case .newPersistence: "was added as a launch item since your reviewed baseline"
        case .changedPersistence: "changed since your reviewed baseline"
        case .removedPersistence: "was removed since your reviewed baseline"
        case .persistenceTargetMissing: "points at a program that does not exist"
        case .relativeProgramPath: "uses a relative or ~ path, which launchd does not expand"
        case .scriptInterpreter: "runs a shell or script interpreter, so the real program is in its arguments"
        }
    }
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
    /// Dot-folders used by common developer tools; running from them is normal.
    static let knownDevDotDirectories: Set<String> = [
        ".cargo", ".rustup", ".nvm", ".npm", ".pnpm", ".bun", ".deno", ".volta", ".fnm", ".pyenv", ".rbenv", ".rvm",
        ".sdkman", ".gradle", ".m2", ".local", ".vscode", ".vscode-insiders", ".cursor", ".windsurf", ".docker",
        ".orbstack", ".colima", ".ollama", ".claude", ".codex", ".asdf", ".mise", ".gem", ".go", ".kube", ".dotnet",
        ".swiftpm", ".pub-cache", ".conda", ".pixi", ".rye", ".uv", ".juliaup", ".ghcup", ".cabal", ".stack", ".nix-profile",
        ".zed", ".oh-my-zsh", ".fig", ".warp", ".tmux", ".terraform.d",
    ]

    public static let systemNames: Set<String> = [
        "launchd", "kernel_task", "windowserver", "loginwindow", "finder", "dock", "systemuiserver", "mds", "mds_stores",
        "mdworker", "mdworker_shared", "cfprefsd", "trustd", "syslogd", "sharingd", "coreaudiod", "configd", "distnoted",
        "securityd", "opendirectoryd", "notifyd", "usereventagent", "bluetoothd", "airportd", "powerd", "hidd", "sshd",
        "cron", "softwareupdated", "xprotect", "xprotectservice", "mrt", "nsurlsessiond", "rapportd", "apsd", "locationd",
        "fseventsd", "diskarbitrationd", "coreservicesd", "lsd", "secd", "tccd", "amfid", "syspolicyd", "taskgated", "kextd",
    ]

    static let systemPrefixes = ["/System/", "/usr/bin/", "/usr/sbin/", "/usr/libexec/", "/usr/lib/", "/bin/", "/sbin/",
                                 "/Library/Apple/", "/private/var/db/", "/Library/Developer/CommandLineTools/"]

    public static func signals(path: String, home: String) -> Set<ThreatSignal> {
        guard path.hasPrefix("/") else { return [] }
        var signals: Set<ThreatSignal> = []
        let lower = path.lowercased()
        if ["/tmp/", "/private/tmp/", "/var/tmp/", "/private/var/tmp/"].contains(where: lower.hasPrefix) {
            signals.insert(.tempLocation)
        }
        // Per-user temporary folders: /private/var/folders/xx/yyyy/T/...
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if parts.count > 5, (parts[0] == "private" && parts[1] == "var" && parts[2] == "folders" && parts[5] == "T") {
            signals.insert(.tempLocation)
        } else if parts.count > 4, parts[0] == "var", parts[1] == "folders", parts[4] == "T" {
            signals.insert(.tempLocation)
        }
        // Hidden folders (not the executable's own name, and not known developer tool folders).
        for component in parts.dropLast() where component.hasPrefix(".") && component.count > 1 {
            if !knownDevDotDirectories.contains(component.lowercased()) { signals.insert(.hiddenDirectory); break }
        }
        for base in [home + "/Library/Application Support/", "/Library/Application Support/"] where path.hasPrefix(base) {
            if let folder = path.dropFirst(base.count).split(separator: "/").first, looksRandom(String(folder)) {
                signals.insert(.randomAppSupport)
            }
        }
        if let name = parts.last?.lowercased(), systemNames.contains(name),
           !systemPrefixes.contains(where: path.hasPrefix) {
            signals.insert(.masquerade)
        }
        return signals
    }

    /// UUIDs, long hex, or long mixed alphanumerics with few vowels: the shape of generated names.
    public static func looksRandom(_ component: String) -> Bool {
        let scalars = Array(component.unicodeScalars)
        guard scalars.count >= 8, scalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || $0 == "-" }) else { return false }
        let hex = CharacterSet(charactersIn: "0123456789abcdefABCDEF-")
        if scalars.count >= 12, scalars.allSatisfy({ hex.contains($0) }), scalars.contains(where: { CharacterSet.decimalDigits.contains($0) }) {
            return true
        }
        let letters = scalars.filter { CharacterSet.letters.contains($0) }
        let digits = scalars.filter { CharacterSet.decimalDigits.contains($0) }.count
        let vowels = letters.filter { "aeiouAEIOU".unicodeScalars.contains($0) }.count
        let upper = letters.filter { CharacterSet.uppercaseLetters.contains($0) }.count
        let mixedCase = upper > 0 && upper < letters.count
        // Real words have vowels; generated tokens mix case and digits.
        return scalars.count >= 10 && digits >= 2 && mixedCase && Double(vowels) / Double(max(1, letters.count)) < 0.25
    }
}

public enum ThreatAssessor {
    /// One signal is always `info`. Escalation needs signals to combine.
    public static func severity(_ signals: Set<ThreatSignal>) -> FindingSeverity {
        guard signals.count >= 2 else { return .info }
        // CPU and memory are one dimension ("heavy"); together they still weigh 1.
        let heavy = signals.contains(.sustainedCPU) && signals.contains(.highMemory) ? 1 : 0
        let score = signals.reduce(0) { $0 + $1.weight } - heavy
        switch score {
        case 6...: return .high
        case 4...: return .medium
        case 3...: return .low
        default: return .info
        }
    }

    /// Package managers install unsigned or linker-signed binaries routinely. These folders are user-writable,
    /// so the signal is weakened, not dropped.
    static let packagePrefixes = ["/opt/homebrew/", "/usr/local/Cellar/", "/usr/local/opt/", "/usr/local/Caskroom/",
                                  "/opt/local/", "/nix/store/", "/opt/pkg/"]

    public static func signals(for signature: SignatureInfo, path: String) -> Set<ThreatSignal> {
        var result = signals(for: signature)
        if result.contains(.unsigned), packagePrefixes.contains(where: path.hasPrefix) {
            result.remove(.unsigned)
            result.insert(.unsignedPackage)
        }
        return result
    }

    public static func signals(for signature: SignatureInfo) -> Set<ThreatSignal> {
        switch signature.kind {
        case .unsigned: [.unsigned]
        case .adHoc: [.adHoc]
        case .invalid: [.invalidSignature]
        case .apple, .appStore, .developerID, .otherCertificate, .unknown: []
        }
    }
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
    public init(entries: [TrustEntry] = []) { self.entries = Array(entries.prefix(Self.maxEntries)) }

    public func trusts(path: String, signature: SignatureInfo?) -> Bool {
        guard let signature else { return false }
        return entries.contains { entry in
            guard entry.path == path else { return false }
            if let identity = entry.codeIdentity, let current = signature.codeIdentity, identity == current { return true }
            if let team = entry.teamID, team == signature.teamID, [.developerID, .appStore, .apple].contains(signature.kind) { return true }
            return false
        }
    }

    /// Prefers team identity for properly signed code (survives updates), else the exact code identity.
    public static func entry(path: String, signature: SignatureInfo, now: Date) -> TrustEntry? {
        if let team = signature.teamID, [.developerID, .appStore].contains(signature.kind) {
            return TrustEntry(path: path, codeIdentity: signature.codeIdentity, teamID: team, addedAt: now)
        }
        guard let identity = signature.codeIdentity, !identity.isEmpty else { return nil }
        return TrustEntry(path: path, codeIdentity: identity, teamID: nil, addedAt: now)
    }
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
    static let disclaimer = "This is a heuristic, not an antivirus verdict."

    /// Programs whose real payload is an argument (P4-02).
    static let interpreters: Set<String> = ["sh", "bash", "zsh", "dash", "ksh", "csh", "tcsh", "fish", "python", "python2", "python3",
                                            "perl", "ruby", "php", "node", "osascript", "curl", "wget", "env", "tclsh", "lua", "pwsh",
                                            "swift", "open"]

    static func isInterpreter(_ program: String) -> Bool {
        let name = (program as NSString).lastPathComponent.lowercased()
        if interpreters.contains(name) { return true }
        // python3.12, perl5.34 and similar versioned names.
        return ["python", "perl", "ruby", "php", "node"].contains { name.hasPrefix($0) && name.dropFirst($0.count).allSatisfy { $0.isNumber || $0 == "." } }
    }

    static func text(_ s: String, _ limit: Int = 300) -> String { Bounded.string(DisplayText.escaped(s), limit) }

    static func stableID(_ kind: Finding.Kind, _ subject: String) -> String {
        kind.rawValue + ":" + SHA256.hash(data: Data(subject.utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
    }

    static func persistenceID(_ kind: PersistenceChange.Kind, _ item: LaunchItem) -> String {
        stableID(.persistence, kind.rawValue + item.plistPath + item.contentHash)
    }

    static func explanation(_ subject: String, _ signals: [ThreatSignal]) -> String {
        let phrases = signals.map(\.phrase)
        let list = phrases.count <= 1 ? phrases.joined() : phrases.dropLast().joined(separator: ", ") + " and " + phrases.last!
        return text("\(subject) \(list). \(disclaimer)", 1000)
    }

    public static func assess(process: ProcessFacts, home: String, allowlist: TrustAllowlist) -> Finding? {
        guard !process.path.isEmpty, !allowlist.trusts(path: process.path, signature: process.signature) else { return nil }
        var signals = PathClassifier.signals(path: process.path, home: home)
        if let signature = process.signature { signals.formUnion(ThreatAssessor.signals(for: signature, path: process.path)) }
        if !process.executableExists { signals.insert(.deletedExecutable) }
        if process.sustainedHighCPUSeconds >= sustainedCPUSeconds { signals.insert(.sustainedCPU) }
        if process.footprintBytes >= highMemoryBytes { signals.insert(.highMemory) }
        // Resource use alone is Phase 2's business, not a security finding.
        guard !signals.subtracting([.sustainedCPU, .highMemory, .adHoc, .unsignedPackage]).isEmpty else { return nil }
        let ordered = ThreatSignal.allCases.filter(signals.contains)
        let name = text(process.name.isEmpty ? (process.path as NSString).lastPathComponent : process.name, 120)
        var evidence = ["Path: " + text(process.path, 600), "PID: \(process.pid)"]
        if let signature = process.signature {
            evidence.append("Signature: " + signature.kind.label + (signature.teamID.map { " (team " + text($0, 40) + ")" } ?? ""))
        }
        if signals.contains(.sustainedCPU) { evidence.append("High CPU for \(Int(process.sustainedHighCPUSeconds / 60)) min") }
        if signals.contains(.highMemory) { evidence.append("Memory: \(ByteFormat.memory(process.footprintBytes))") }
        var actions: [FindingAction] = [.revealInFinder, .quit]
        if let signature = process.signature, TrustAllowlist.entry(path: process.path, signature: signature, now: Date()) != nil {
            actions.append(.markTrusted)
        }
        // Identity is part of the ID so dismissing one binary doesn't silence a different one at the same path (P4-05).
        return Finding(id: stableID(.process, process.path + "\u{0}" + (process.signature?.codeIdentity ?? "")), kind: .process, severity: ThreatAssessor.severity(signals),
                       title: text("\(name): " + ordered.first!.phrase, 300), explanation: explanation(name, ordered),
                       evidence: evidence, actions: actions, subjectPath: process.path, programPath: process.path,
                       signals: ordered, signature: process.signature, pid: process.pid)
    }

    public static func assess(change: PersistenceChange, programSignature: SignatureInfo?, programExists: Bool,
                              home: String, allowlist: TrustAllowlist) -> Finding? {
        let item = change.item
        // Trusting a program never hides a launch item that runs it: a new agent running a trusted
        // interpreter or helper is exactly how living-off-the-land persistence looks (P4-01).
        let programTrusted = item.program.map { item.programIsAbsolute && allowlist.trusts(path: $0, signature: programSignature) } ?? false
        var signals: Set<ThreatSignal>
        switch change.kind {
        case .added: signals = [.newPersistence]
        case .modified: signals = [.changedPersistence]
        case .removed: signals = [.removedPersistence]
        }
        if change.kind != .removed {
            if let program = item.program {
                if item.programIsAbsolute {
                    if !programTrusted {
                        signals.formUnion(PathClassifier.signals(path: program, home: home))
                        if let signature = programSignature { signals.formUnion(ThreatAssessor.signals(for: signature, path: program)) }
                    }
                    if !programExists { signals.insert(.persistenceTargetMissing) }
                    if ThreatRules.isInterpreter(program) { signals.insert(.scriptInterpreter) }
                } else {
                    signals.insert(.relativeProgramPath)
                }
            }
            // A plist can also be planted with a launchd-ish file name; the masquerade check uses the program.
            signals.remove(.deletedExecutable)
        }
        let ordered = ThreatSignal.allCases.filter(signals.contains)
        let label = text(item.label ?? (item.plistPath as NSString).lastPathComponent, 160)
        var evidence = ["Plist: " + text(item.plistPath, 600), "Location: " + item.scope.label]
        if let program = item.program { evidence.append("Program: " + text(program, 600)) }
        if let signature = programSignature { evidence.append("Signature: " + signature.kind.label) }
        if let error = item.parseError { evidence.append("Note: " + text(error, 200)) }
        // "Mark trusted" on a launch item accepts it into the baseline (exact contents only).
        let actions: [FindingAction] = change.kind == .removed ? [.markTrusted] : [.openPlist, .revealInFinder, .markTrusted]
        let verb = change.kind == .added ? "New launch item" : change.kind == .modified ? "Changed launch item" : "Removed launch item"
        return Finding(id: persistenceID(change.kind, item), kind: .persistence,
                       severity: ThreatAssessor.severity(signals), title: text("\(verb): \(label)", 300),
                       explanation: explanation("This launch item", ordered), evidence: evidence, actions: actions,
                       subjectPath: item.plistPath, programPath: item.program, signals: ordered, signature: programSignature, pid: nil)
    }
}
