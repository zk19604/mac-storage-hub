import Foundation
import Testing
@testable import StorageHubCore

let home = "/Users/alex"

func plistData(_ object: Any, format: PropertyListSerialization.PropertyListFormat = .xml) -> Data {
    try! PropertyListSerialization.data(fromPropertyList: object, format: format, options: 0)
}

struct FakeSignatureBackend: SignatureBackend {
    var table: [String: SignatureInfo] = [:]
    var delay: TimeInterval = 0
    let calls = Counter()
    func evaluate(path: String) -> SignatureInfo {
        calls.increment()
        if delay > 0 { Thread.sleep(forTimeInterval: delay) }
        return table[path] ?? SignatureInfo(kind: .unsigned)
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func increment() { lock.withLock { n += 1 } }
    var value: Int { lock.withLock { n } }
}

let apple = SignatureInfo(kind: .apple, codeIdentity: "aa")
let devID = SignatureInfo(kind: .developerID, teamID: "TEAM123456", codeIdentity: "dd")
let adHoc = SignatureInfo(kind: .adHoc, codeIdentity: "ad")
let unsigned = SignatureInfo(kind: .unsigned, codeIdentity: "un")

// MARK: - Thermal

struct ThermalTests {
    @Test func mapsProcessInfoStates() {
        #expect(ThermalLevel(.nominal) == .nominal && ThermalLevel(.critical) == .critical)
        #expect(ThermalLevel.serious > .fair)
    }

    @Test func summaryCountsElevatedTimeWithinTheDay() {
        var log = ThermalLog()
        let cal = calendar()
        log.append(.init(date: local(2026, 5, 3, 23, 50), level: .serious))   // carried into the 4th
        log.append(.init(date: local(2026, 5, 4, 0, 10), level: .nominal))
        log.append(.init(date: local(2026, 5, 4, 12), level: .critical))
        log.append(.init(date: local(2026, 5, 4, 12, 30), level: .fair))
        let s = log.summary(for: day("2026-05-04"), calendar: cal, now: local(2026, 5, 4, 18))
        #expect(s.maxLevel == 3)
        #expect(s.elevatedSeconds == 600 + 1800)
        #expect(s.eventCount == 3)
    }

    @Test func ongoingElevatedStateCountsUntilNowOnly() {
        var log = ThermalLog()
        log.append(.init(date: local(2026, 5, 4, 10), level: .serious))
        let s = log.summary(for: day("2026-05-04"), calendar: calendar(), now: local(2026, 5, 4, 11))
        #expect(s.elevatedSeconds == 3600)
    }

    @Test func boundedDuplicateAndOutOfOrderEventsIgnored() {
        var log = ThermalLog()
        for i in 0..<(ThermalLog.capacity * 2) {
            log.append(.init(date: t0.addingTimeInterval(Double(i)), level: i.isMultiple(of: 2) ? .fair : .nominal))
        }
        #expect(log.events.count <= ThermalLog.capacity)
        let count = log.events.count
        log.append(.init(date: t0, level: .critical))                       // older than the last: ignored
        log.append(log.events.last!)                                          // same level again: ignored
        #expect(log.events.count == count)
    }
}

// MARK: - Sensors

struct SensorTests {
    @Test func nullProviderReturnsNil() async { #expect(await NullSensorProvider().read() == nil) }

    @Test func parsesValidHelperOutput() {
        let json = #"{"cpuCelsius":61.5,"batteryCelsius":31,"fanRPM":[1200,0],"sensors":[{"name":"PMU tdie1","kind":"cpu","value":61.5}]}"#
        let r = SensorOutputParser.parse(json)
        #expect(r?.cpuCelsius == 61.5 && r?.batteryCelsius == 31 && r?.fanRPM == [1200, 0] && r?.sensors.count == 1)
    }

    @Test func garbageAndOutOfRangeValuesAreDropped() {
        #expect(SensorOutputParser.parse("") == nil)
        #expect(SensorOutputParser.parse("\u{0}\u{1}not json") == nil)
        #expect(SensorOutputParser.parse(String(repeating: "x", count: SensorOutputParser.maxBytes + 1)) == nil)
        let r = SensorOutputParser.parse(#"{"cpuCelsius":9999,"gpuCelsius":-400,"batteryCelsius":1e308,"fanRPM":[-5,1e9,1500],"sensors":[{"name":"‮evil\n","kind":"cpu","value":50}]}"#)
        #expect(r?.cpuCelsius == nil && r?.gpuCelsius == nil && r?.batteryCelsius == nil)
        #expect(r?.fanRPM == [1500])
        #expect(r?.sensors.first.map { !$0.name.contains("\u{202E}") && !$0.name.contains("\n") } == true)
        let many = (0..<1000).map { #"{"name":"s\#($0)","kind":"other","value":40}"# }.joined(separator: ",")
        #expect((SensorOutputParser.parse(#"{"fanRPM":[],"sensors":[\#(many)]}"#)?.sensors.count ?? 0) <= SensorOutputParser.maxSensors)
    }

    @Test func helperThatHangsCrashesOrIsMissingYieldsNil() async {
        let runner = FakeProcessRunner()
        runner.set("/Applications/StorageHub.app/Contents/MacOS/storagehub-sensors --read", CommandResult(status: .timedOut))
        let provider = HelperSensorProvider(helperPath: "/Applications/StorageHub.app/Contents/MacOS/storagehub-sensors", runner: runner)
        #expect(await provider.read() == nil)
        runner.set("/Applications/StorageHub.app/Contents/MacOS/storagehub-sensors --read", CommandResult(status: .exited(139), stdout: #"{"cpuCelsius":50"#))
        #expect(await provider.read() == nil)
        runner.set("/Applications/StorageHub.app/Contents/MacOS/storagehub-sensors --read", CommandResult(status: .exited(0), stdout: #"{"cpuCelsius":50,"fanRPM":[],"sensors":[]}"#))
        #expect(await provider.read()?.cpuCelsius == 50)
        #expect(runner.calls.last?.timeout ?? 99 <= 5)
    }
}

// MARK: - Plists

struct PlistReaderTests {
    @Test func readsNormalXMLAndBinary() throws {
        let tmp = try TempDir()
        let obj: [String: Any] = ["Label": "com.example.agent", "ProgramArguments": ["/usr/bin/true", "-x"], "RunAtLoad": true]
        try plistData(obj).write(to: tmp.path("a.plist"))
        try plistData(obj, format: .binary).write(to: tmp.path("b.plist"))
        for name in ["a.plist", "b.plist"] {
            let value = try BoundedPlistReader.read(tmp.path(name)).get()
            #expect(value.dict?["Label"]?.string == "com.example.agent")
            #expect(value.dict?["ProgramArguments"]?.array?.first?.string == "/usr/bin/true")
        }
    }

    @Test func malformedInputsFailBoundedly() throws {
        let tmp = try TempDir()
        try Data().write(to: tmp.path("empty.plist"))
        #expect(throws: (any Error).self) { try BoundedPlistReader.read(tmp.path("empty.plist")).get() }
        var rng = SeededRandom(seed: 1)
        try Data("bplist00".utf8 + (0..<4096).map { _ in UInt8(truncatingIfNeeded: rng.next()) }).write(to: tmp.path("garbage.plist"))
        #expect(throws: (any Error).self) { try BoundedPlistReader.read(tmp.path("garbage.plist")).get() }
        try Data(count: 50 << 20).write(to: tmp.path("huge.plist"))
        #expect(BoundedPlistReader.read(tmp.path("huge.plist")) == .failure(.tooLarge))
    }

    @Test func deeplyNestedXMLAndBinaryAreRejectedWithoutRecursingTheParser() throws {
        let depth = 20_000
        let xml = "<?xml version=\"1.0\"?><plist version=\"1.0\">" + String(repeating: "<array>", count: depth)
            + String(repeating: "</array>", count: depth) + "</plist>"
        #expect(BoundedPlistReader.parse(Data(xml.utf8)) == .failure(.tooDeep))
        // Binary: each array holds one reference to the next.
        var nested: Any = [Int]()
        for _ in 0..<200 { nested = [nested] }
        #expect(BoundedPlistReader.parse(plistData(nested, format: .binary)) == .failure(.tooDeep))
    }

    @Test func handCraftedBinaryCycleAndHugeCountsAreRejected() {
        // Two arrays referencing each other: a cycle Foundation may not expect.
        var bytes: [UInt8] = Array("bplist00".utf8)
        let obj0 = bytes.count; bytes += [0xA1, 0x01]  // array [obj1]
        let obj1 = bytes.count; bytes += [0xA1, 0x00]  // array [obj0]
        let offsets = bytes.count; bytes += [UInt8(obj0), UInt8(obj1)]
        bytes += [0, 0, 0, 0, 0, 0, 1, 1] + be64(2) + be64(0) + be64(UInt64(offsets))
        #expect(BoundedPlistReader.parse(Data(bytes)).isFailure)
        // Array claiming 2^40 elements.
        var big: [UInt8] = Array("bplist00".utf8)
        let o = big.count; big += [0xAF, 0x13] + be64(1 << 40)
        let off = big.count; big += [UInt8(o)]
        big += [0, 0, 0, 0, 0, 0, 1, 1] + be64(1) + be64(0) + be64(UInt64(off))
        #expect(BoundedPlistReader.parse(Data(big)).isFailure)
    }

    @Test func hugeStringsAndDuplicateKeysAreHandled() {
        let s = String(repeating: "A", count: 600_000)
        let r = BoundedPlistReader.parse(plistData(["Program": s]))
        if case .success(let v) = r { #expect((v.dict?["Program"]?.string?.utf8.count ?? 0) <= PlistLimits().maxStringBytes) }
        let dup = #"<?xml version="1.0"?><plist version="1.0"><dict><key>Program</key><string>/a</string><key>Program</key><string>/b</string></dict></plist>"#
        #expect((try? BoundedPlistReader.parse(Data(dup.utf8)).get())?.dict?["Program"]?.string != nil)
    }

    @Test func symlinksToDevZeroFifosAndDirectoriesNeverHang() throws {
        let tmp = try TempDir()
        try tmp.symlink("zero.plist", to: URL(fileURLWithPath: "/dev/zero"))
        #expect(mkfifo(tmp.path("fifo.plist").path, 0o600) == 0)
        try tmp.dir("dir.plist")
        let start = Date()
        for name in ["zero.plist", "fifo.plist", "dir.plist", "missing.plist"] {
            #expect(BoundedPlistReader.read(tmp.path(name)).isFailure)
        }
        #expect(Date().timeIntervalSince(start) < 1)
    }
}

func be64(_ v: UInt64) -> [UInt8] { (0..<8).reversed().map { UInt8(truncatingIfNeeded: v >> (UInt64($0) * 8)) } }

extension Result {
    var isFailure: Bool { if case .failure = self { true } else { false } }
}

// MARK: - Persistence

struct PersistenceTests {
    func scanner(_ tmp: TempDir) -> PersistenceScanner {
        PersistenceScanner(directories: [(tmp.path("LaunchAgents"), .userAgents), (tmp.path("Daemons"), .globalDaemons)])
    }

    @Test func resolvesProgramAndProgramArguments() throws {
        let tmp = try TempDir()
        try tmp.dir("LaunchAgents"); try tmp.dir("Daemons")
        try plistData(["Label": "a", "Program": "/opt/a"]).write(to: tmp.path("LaunchAgents/a.plist"))
        try plistData(["Label": "b", "ProgramArguments": ["/opt/b", "--flag"]]).write(to: tmp.path("LaunchAgents/b.plist"))
        try plistData(["Label": "c"]).write(to: tmp.path("Daemons/c.plist"))
        try plistData(["Label": "d", "Program": "~/bin/d"]).write(to: tmp.path("LaunchAgents/d.plist"))
        try plistData(["Label": "e", "Program": "relative/e"]).write(to: tmp.path("LaunchAgents/e.plist"))
        try Data("not a plist".utf8).write(to: tmp.path("LaunchAgents/f.plist"))
        try Data("x".utf8).write(to: tmp.path("LaunchAgents/readme.txt"))
        let scan = scanner(tmp).scan()
        let byLabel = Dictionary(uniqueKeysWithValues: scan.items.compactMap { i in i.label.map { ($0, i) } })
        #expect(byLabel["a"]?.program == "/opt/a")
        #expect(byLabel["b"]?.program == "/opt/b")
        #expect(byLabel["c"]?.program == nil && byLabel["c"]?.scope == .globalDaemons)
        #expect(byLabel["d"]?.program == "~/bin/d" && byLabel["d"]?.programIsAbsolute == false)
        #expect(byLabel["e"]?.programIsAbsolute == false)
        #expect(scan.items.contains { $0.plistPath.hasSuffix("f.plist") && $0.parseError != nil })
        #expect(!scan.items.contains { $0.plistPath.hasSuffix("readme.txt") })
        #expect(scan.items.allSatisfy { $0.contentHash.count == 64 })
    }

    @Test func diffAddedModifiedRemovedUnchanged() {
        let a = LaunchItem(plistPath: "/L/a.plist", scope: .userAgents, label: "a", program: "/a", contentHash: "1")
        let b = LaunchItem(plistPath: "/L/b.plist", scope: .userAgents, label: "b", program: "/b", contentHash: "2")
        let c = LaunchItem(plistPath: "/L/c.plist", scope: .userAgents, label: "c", program: "/c", contentHash: "3")
        let baseline = PersistenceBaseline(acceptedAt: t0, items: [a, b])
        var b2 = b; b2.contentHash = "changed"
        let changes = PersistenceDiff.diff(baseline: baseline, current: [b2, c])
        #expect(Set(changes.map { "\($0.kind.rawValue):\($0.item.label ?? "")" }) == ["modified:b", "added:c", "removed:a"])
        #expect(PersistenceDiff.diff(baseline: baseline, current: [a, b]).isEmpty)
    }

    @Test func missingDirectoriesAndSymlinkedPlistsAreHandled() throws {
        let tmp = try TempDir()
        try tmp.dir("LaunchAgents")
        let outside = try tmp.file("outside/secret.plist", bytes: 10)
        try tmp.symlink("LaunchAgents/link.plist", to: outside)
        let scan = scanner(tmp).scan()
        // The link is reported (it is persistence) but its target is never read through.
        #expect(scan.items.count == 1 && scan.items[0].parseError != nil)
    }

    @Test func securityStoreRejectsTamperedFiles() async throws {
        let mem = MemoryDirectory()
        let store = SecurityStore(storage: mem)
        guard case .missing = await store.baseline() else { Issue.record("expected missing"); return }
        let baseline = PersistenceBaseline(acceptedAt: t0, items: [LaunchItem(plistPath: "/a", scope: .userAgents, label: nil, program: nil, contentHash: "h")])
        try await store.saveBaseline(baseline)
        guard case .loaded(let back) = await store.baseline() else { Issue.record("expected loaded"); return }
        #expect(back == baseline)
        for name in mem.files.keys { mem.files[name] = Data("{\"items\":".utf8) }
        guard case .corrupt = await store.baseline() else { Issue.record("expected corrupt"); return }
        mem.files["allowlist.json"] = Data(#"{"entries":[{"path":"/x","addedAt":0}"#.utf8)
        guard case .corrupt = await store.allowlist() else { Issue.record("expected corrupt allowlist"); return }
    }
}

// MARK: - Signatures

struct SignatureTests {
    @Test func cachesByIdentityAndReevaluatesWhenTheFileChanges() async {
        let backend = FakeSignatureBackend(table: ["/x": devID])
        let stamp = StampBox(FileStamp(device: 1, inode: 2, size: 3, mtime: 4))
        let evaluator = CachedSignatureEvaluator(backend: backend, stamp: { _ in stamp.value })
        #expect(await evaluator.evaluate(path: "/x") == devID)
        #expect(await evaluator.evaluate(path: "/x") == devID)
        #expect(backend.calls.value == 1)
        stamp.value = FileStamp(device: 1, inode: 9, size: 3, mtime: 4)     // replaced binary
        _ = await evaluator.evaluate(path: "/x")
        #expect(backend.calls.value == 2)
    }

    @Test func timeoutsAndSizeLimitsReturnUnknown() async {
        // The check hangs far longer than the bound below, so passing proves the caller isn't held for it.
        // The bound is loose because a loaded test run (3-core CI) can take seconds just to resume the caller.
        let slow = CachedSignatureEvaluator(backend: FakeSignatureBackend(table: ["/x": devID], delay: 30), timeout: 0.2,
                                            stamp: { _ in FileStamp(device: 1, inode: 1, size: 1, mtime: 1) })
        let start = Date()
        #expect(await slow.evaluate(path: "/x").kind == .unknown)
        #expect(Date().timeIntervalSince(start) < 10)
        let huge = CachedSignatureEvaluator(backend: FakeSignatureBackend(), maxFileBytes: 100,
                                            stamp: { _ in FileStamp(device: 1, inode: 1, size: 101, mtime: 1) })
        #expect(await huge.evaluate(path: "/big").kind == .unknown)
        let gone = CachedSignatureEvaluator(backend: FakeSignatureBackend(), stamp: { _ in nil })
        #expect(await gone.evaluate(path: "/missing").kind == .unknown)
    }

    @Test func cacheIsBounded() async {
        let evaluator = CachedSignatureEvaluator(backend: FakeSignatureBackend(), stamp: { p in FileStamp(device: 1, inode: UInt64(p.count), size: 1, mtime: 1) })
        for i in 0..<(CachedSignatureEvaluator.maxEntries + 500) { _ = await evaluator.evaluate(path: "/p\(i)") }
        #expect(await evaluator.cacheCount <= CachedSignatureEvaluator.maxEntries)
    }

    @Test func spctlArgumentsStayArguments() {
        for path in ["-rf", "/tmp/a b", "/tmp/\"q\"", "/tmp/new\nline", "--", "; rm -rf ~"] {
            let spec = GatekeeperAssessment.command(for: path)
            #expect(spec.executable == "/usr/sbin/spctl")
            #expect(spec.arguments.suffix(2) == ["--", path])
            #expect(spec.timeout <= 30)
        }
        #expect(GatekeeperAssessment.accepted(CommandResult(status: .exited(0))) == true)
        #expect(GatekeeperAssessment.accepted(CommandResult(status: .exited(3))) == false)
        #expect(GatekeeperAssessment.accepted(CommandResult(status: .timedOut)) == nil)
        #expect(GatekeeperAssessment.accepted(CommandResult(status: .notInstalled)) == nil)
    }
}

final class StampBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stamp: FileStamp
    init(_ s: FileStamp) { stamp = s }
    var value: FileStamp { get { lock.withLock { stamp } } set { lock.withLock { stamp = newValue } } }
}

// MARK: - Heuristics

struct HeuristicTests {
    @Test func pathAnomalies() {
        #expect(PathClassifier.signals(path: "/tmp/x/run", home: home).contains(.tempLocation))
        #expect(PathClassifier.signals(path: "/private/var/tmp/run", home: home).contains(.tempLocation))
        #expect(PathClassifier.signals(path: "/private/var/folders/ab/cd/T/run", home: home).contains(.tempLocation))
        #expect(PathClassifier.signals(path: "\(home)/.hidden/run", home: home).contains(.hiddenDirectory))
        #expect(!PathClassifier.signals(path: "\(home)/.cargo/bin/rustc", home: home).contains(.hiddenDirectory))
        #expect(PathClassifier.signals(path: "\(home)/Library/Application Support/x7Kq9ZpL2wRt/agent", home: home).contains(.randomAppSupport))
        #expect(PathClassifier.signals(path: "\(home)/Library/Application Support/3F2504E0-4F89-11D3-9A0C-0305E82C3301/a", home: home).contains(.randomAppSupport))
        #expect(!PathClassifier.signals(path: "\(home)/Library/Application Support/Google/GoogleUpdater/updater", home: home).contains(.randomAppSupport))
        #expect(PathClassifier.signals(path: "/tmp/launchd", home: home).contains(.masquerade))
        #expect(PathClassifier.signals(path: "\(home)/Library/WindowServer", home: home).contains(.masquerade))
        #expect(PathClassifier.signals(path: "/Applications/kernel_task.app/Contents/MacOS/kernel_task", home: home).contains(.masquerade))
        #expect(!PathClassifier.signals(path: "/sbin/launchd", home: home).contains(.masquerade))
        #expect(!PathClassifier.signals(path: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder", home: home).contains(.masquerade))
        #expect(PathClassifier.signals(path: "", home: home).isEmpty)
    }

    @Test func singleSignalsStayInfoAndCombinationsEscalate() {
        for signal in ThreatSignal.allCases {
            #expect(ThreatAssessor.severity([signal]) == .info, "\(signal)")
        }
        #expect(ThreatAssessor.severity([]) == .info)
        #expect(ThreatAssessor.severity([.unsigned, .sustainedCPU]) == .low)
        #expect(ThreatAssessor.severity([.tempLocation, .unsigned]) == .medium)
        #expect(ThreatAssessor.severity([.masquerade, .unsigned]) == .medium)
        #expect(ThreatAssessor.severity([.masquerade, .unsigned, .tempLocation]) == .high)
        #expect(ThreatAssessor.severity([.newPersistence, .unsigned, .tempLocation]) == .high)
    }

    @Test func signatureSignals() {
        #expect(ThreatAssessor.signals(for: unsigned) == [.unsigned])
        #expect(ThreatAssessor.signals(for: adHoc) == [.adHoc])
        #expect(ThreatAssessor.signals(for: SignatureInfo(kind: .invalid)) == [.invalidSignature])
        #expect(ThreatAssessor.signals(for: devID).isEmpty && ThreatAssessor.signals(for: apple).isEmpty)
        #expect(ThreatAssessor.signals(for: .unknown).isEmpty)
    }

    @Test func processFindingsCarryEvidenceAndSafeActions() throws {
        let f = try #require(ThreatRules.assess(process: ProcessFacts(pid: 42, name: "launchd", path: "/tmp/.x/launchd",
                                                                      sustainedHighCPUSeconds: 900, signature: unsigned),
                                                home: home, allowlist: .init()))
        #expect(f.severity == .high)
        #expect(f.kind == .process && f.pid == 42)
        #expect(Set(f.actions).isSubset(of: [.revealInFinder, .quit, .markTrusted]))
        #expect(!f.evidence.isEmpty && f.explanation.contains("heuristic"))
        // Stable id across calls for the same subject.
        #expect(f.id == ThreatRules.assess(process: ProcessFacts(pid: 43, name: "launchd", path: "/tmp/.x/launchd",
                                                                 sustainedHighCPUSeconds: 900, signature: unsigned), home: home, allowlist: .init())?.id)
    }

    @Test func cleanProcessesProduceNoFinding() {
        #expect(ThreatRules.assess(process: ProcessFacts(pid: 1, name: "Safari", path: "/Applications/Safari.app/Contents/MacOS/Safari",
                                                         signature: apple), home: home, allowlist: .init()) == nil)
    }

    @Test func plantedLaunchAgentToUnsignedTempBinaryRaisesFinding() throws {
        let item = LaunchItem(plistPath: "\(home)/Library/LaunchAgents/com.update.helper.plist", scope: .userAgents,
                              label: "com.update.helper", program: "/private/tmp/.u/helper", contentHash: "x")
        let f = try #require(ThreatRules.assess(change: .init(kind: .added, item: item), programSignature: unsigned,
                                                programExists: true, home: home, allowlist: .init()))
        #expect(f.severity >= .medium && f.kind == .persistence)
        #expect(f.actions.contains(.openPlist) && !f.actions.contains(.quit))
        #expect(f.subjectPath == item.plistPath && f.programPath == "/private/tmp/.u/helper")
    }

    @Test func removedAndMissingTargetsAreLowKey() throws {
        let item = LaunchItem(plistPath: "/Library/LaunchAgents/a.plist", scope: .globalAgents, label: "a", program: "/opt/gone", contentHash: "x")
        let removed = try #require(ThreatRules.assess(change: .init(kind: .removed, item: item), programSignature: nil,
                                                      programExists: false, home: home, allowlist: .init()))
        #expect(removed.severity == .info)
        let missing = try #require(ThreatRules.assess(change: .init(kind: .added, item: item), programSignature: nil,
                                                      programExists: false, home: home, allowlist: .init()))
        #expect(missing.severity <= .low && missing.signals.contains(.persistenceTargetMissing))
    }

    // False-positive budget: a realistic benign corpus produces zero medium/high findings.
    @Test func benignCorpusHasNoMediumOrHighFindings() {
        let gb: UInt64 = 1 << 30
        let processes: [ProcessFacts] = [
            .init(pid: 1, name: "Finder", path: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder", signature: apple),
            .init(pid: 2, name: "WindowServer", path: "/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/Resources/WindowServer", footprintBytes: 3 * gb, sustainedHighCPUSeconds: 900, signature: apple),
            .init(pid: 3, name: "mds_stores", path: "/System/Library/Frameworks/CoreServices.framework/Frameworks/Metadata.framework/Versions/A/Support/mds_stores", sustainedHighCPUSeconds: 1200, signature: apple),
            .init(pid: 4, name: "node", path: "/opt/homebrew/Cellar/node/22.1.0/bin/node", footprintBytes: 3 * gb, sustainedHighCPUSeconds: 900, signature: adHoc),
            .init(pid: 5, name: "python3.12", path: "/opt/homebrew/Cellar/python@3.12/3.12.4/Frameworks/Python.framework/Versions/3.12/Resources/Python.app/Contents/MacOS/Python", sustainedHighCPUSeconds: 900, signature: adHoc),
            .init(pid: 6, name: "com.docker.backend", path: "/Applications/Docker.app/Contents/MacOS/com.docker.backend", footprintBytes: 4 * gb, sustainedHighCPUSeconds: 600, signature: devID),
            .init(pid: 7, name: "docker", path: "/usr/local/bin/docker", signature: devID),
            .init(pid: 8, name: "SourceKitService", path: "/Applications/Xcode.app/Contents/SharedFrameworks/SourceKit.framework/Versions/A/XPCServices/SourceKitService.xpc/Contents/MacOS/SourceKitService", footprintBytes: 3 * gb, sustainedHighCPUSeconds: 900, signature: apple),
            .init(pid: 9, name: "MyApp", path: "\(home)/Library/Developer/Xcode/DerivedData/MyApp-abcdefghijklmnop/Build/Products/Debug/MyApp.app/Contents/MacOS/MyApp", sustainedHighCPUSeconds: 900, signature: adHoc),
            .init(pid: 10, name: "GoogleUpdater", path: "\(home)/Library/Application Support/Google/GoogleUpdater/138.0.7194.0/GoogleUpdater.app/Contents/MacOS/GoogleUpdater", signature: devID),
            .init(pid: 11, name: "Google Chrome Helper (Renderer)", path: "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/138.0.7204.0/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)", footprintBytes: 2 * gb, sustainedHighCPUSeconds: 900, signature: devID),
            .init(pid: 12, name: "ShipIt", path: "\(home)/Library/Caches/com.tinyspeck.slackmacgap.ShipIt/update.abc/Slack.app/Contents/Frameworks/Squirrel.framework/Resources/ShipIt", signature: devID),
            .init(pid: 13, name: "Code Helper (Plugin)", path: "/Applications/Visual Studio Code.app/Contents/Frameworks/Code Helper (Plugin).app/Contents/MacOS/Code Helper (Plugin)", sustainedHighCPUSeconds: 900, signature: devID),
            .init(pid: 14, name: "pet", path: "\(home)/.vscode/extensions/ms-python.python-2025.6.0-darwin-arm64/python-env-tools/bin/pet", sustainedHighCPUSeconds: 600, signature: adHoc),
            .init(pid: 15, name: "idea", path: "/Applications/IntelliJ IDEA.app/Contents/MacOS/idea", footprintBytes: 5 * gb, sustainedHighCPUSeconds: 900, signature: devID),
            .init(pid: 16, name: "jetbrains-toolbox", path: "\(home)/Library/Application Support/JetBrains/Toolbox/bin/jetbrains-toolbox", signature: devID),
            .init(pid: 17, name: "rust-analyzer", path: "\(home)/.rustup/toolchains/stable-aarch64-apple-darwin/bin/rust-analyzer", footprintBytes: 3 * gb, sustainedHighCPUSeconds: 900, signature: adHoc),
            .init(pid: 18, name: "node", path: "\(home)/.nvm/versions/node/v20.11.0/bin/node", footprintBytes: 2 * gb, sustainedHighCPUSeconds: 900, signature: adHoc),
            .init(pid: 19, name: "claude", path: "\(home)/.local/share/claude/versions/2.1.3", sustainedHighCPUSeconds: 900, signature: adHoc),
            .init(pid: 20, name: "Translocated", path: "/private/var/folders/xy/abc123/T/AppTranslocation/0A1B2C3D-0000-0000-0000-000000000000/d/Tool.app/Contents/MacOS/Tool", signature: devID),
            .init(pid: 21, name: "XProtect", path: "/Library/Apple/System/Library/CoreServices/XProtect.app/Contents/MacOS/XProtect", signature: apple),
            .init(pid: 22, name: "postgres", path: "/opt/homebrew/Cellar/postgresql@16/16.3/bin/postgres", footprintBytes: 1 * gb, signature: adHoc),
            .init(pid: 23, name: "ollama", path: "/Applications/Ollama.app/Contents/Resources/ollama", footprintBytes: 8 * gb, sustainedHighCPUSeconds: 1800, signature: devID),
            .init(pid: 24, name: "go", path: "/opt/homebrew/Cellar/go/1.22.0/libexec/bin/go", sustainedHighCPUSeconds: 900, signature: unsigned),
            .init(pid: 25, name: "language_server_macos_arm", path: "\(home)/.cursor/extensions/codeium/bin/language_server_macos_arm", footprintBytes: 2 * gb, sustainedHighCPUSeconds: 900, signature: unsigned),
        ]
        let persistence: [(LaunchItem, SignatureInfo?)] = [
            (LaunchItem(plistPath: "/Library/LaunchDaemons/com.docker.vmnetd.plist", scope: .globalDaemons, label: "com.docker.vmnetd", program: "/Library/PrivilegedHelperTools/com.docker.vmnetd", contentHash: "1"), devID),
            (LaunchItem(plistPath: "\(home)/Library/LaunchAgents/homebrew.mxcl.postgresql@16.plist", scope: .userAgents, label: "homebrew.mxcl.postgresql@16", program: "/opt/homebrew/opt/postgresql@16/bin/postgres", contentHash: "2"), adHoc),
            (LaunchItem(plistPath: "\(home)/Library/LaunchAgents/com.google.keystone.agent.plist", scope: .userAgents, label: "com.google.keystone.agent", program: "\(home)/Library/Google/GoogleSoftwareUpdate/GoogleSoftwareUpdate.bundle/Contents/Resources/GoogleSoftwareUpdateAgent.app/Contents/MacOS/GoogleSoftwareUpdateAgent", contentHash: "3"), devID),
            (LaunchItem(plistPath: "/Library/LaunchAgents/com.jetbrains.toolbox.plist", scope: .globalAgents, label: "com.jetbrains.toolbox", program: "\(home)/Library/Application Support/JetBrains/Toolbox/bin/jetbrains-toolbox", contentHash: "4"), devID),
            (LaunchItem(plistPath: "\(home)/Library/LaunchAgents/homebrew.mxcl.ollama.plist", scope: .userAgents, label: "homebrew.mxcl.ollama", program: "/opt/homebrew/opt/ollama/bin/ollama", contentHash: "5"), unsigned),
        ]
        var findings = processes.compactMap { ThreatRules.assess(process: $0, home: home, allowlist: .init()) }
        for kind in [PersistenceChange.Kind.added, .modified] {
            findings += persistence.compactMap { ThreatRules.assess(change: .init(kind: kind, item: $0.0), programSignature: $0.1,
                                                                    programExists: true, home: home, allowlist: .init()) }
        }
        let loud = findings.filter { $0.severity >= .medium }
        #expect(loud.isEmpty, "\(loud.map { "\($0.subjectPath) \($0.signals)" })")
    }

    @Test func allowlistMatchesPathAndIdentityOnly() throws {
        let entry = try #require(TrustAllowlist.entry(path: "/opt/x", signature: unsigned, now: t0))
        let list = TrustAllowlist(entries: [entry])
        #expect(list.trusts(path: "/opt/x", signature: unsigned))
        #expect(!list.trusts(path: "/opt/x", signature: SignatureInfo(kind: .unsigned, codeIdentity: "replaced")))
        #expect(!list.trusts(path: "/opt/y", signature: unsigned))
        #expect(!list.trusts(path: "/opt/x", signature: nil))
        // Team trust holds across updates, but only for valid Developer ID / App Store / Apple code.
        let team = TrustAllowlist(entries: [TrustEntry(path: "/A.app/x", codeIdentity: nil, teamID: "TEAM123456", addedAt: t0)])
        #expect(team.trusts(path: "/A.app/x", signature: SignatureInfo(kind: .developerID, teamID: "TEAM123456", codeIdentity: "new")))
        #expect(!team.trusts(path: "/A.app/x", signature: SignatureInfo(kind: .adHoc, teamID: "TEAM123456", codeIdentity: "new")))
        // Nothing to bind to: no entry.
        #expect(TrustAllowlist.entry(path: "/opt/x", signature: SignatureInfo(kind: .unsigned), now: t0) == nil)
        #expect(TrustAllowlist(entries: [TrustEntry(path: "/opt/x", codeIdentity: nil, teamID: nil, addedAt: t0)])
                    .trusts(path: "/opt/x", signature: unsigned) == false)
        // A trusted process produces no finding.
        #expect(ThreatRules.assess(process: ProcessFacts(pid: 1, name: "x", path: "/tmp/x", signature: unsigned), home: home,
                                   allowlist: TrustAllowlist(entries: [TrustEntry(path: "/tmp/x", codeIdentity: "un", teamID: nil, addedAt: t0)])) == nil)
    }

    @Test func findingTextIsSafeToRender() throws {
        let evil = "/tmp/\u{202E}gnp.exe\n\u{0007}" + String(repeating: "z", count: 100_000)
        let f = try #require(ThreatRules.assess(process: ProcessFacts(pid: 1, name: "\u{202E}launchd\n", path: evil, signature: unsigned),
                                                home: home, allowlist: .init()))
        for text in [f.title, f.explanation] + f.evidence {
            #expect(!text.unicodeScalars.contains { $0.properties.generalCategory == .control || $0.properties.generalCategory == .format })
            #expect(text.utf8.count <= 1200)
        }
        #expect(f.subjectPath == evil) // identity untouched for Reveal in Finder
    }
}

// MARK: - Report mentions

struct Phase4ReportTests {
    @Test func reportMentionsHotDaysAndSecurityFindings() {
        var hot = snap("2026-05-08"); hot.thermal = ThermalSummary(maxLevel: 2, elevatedSeconds: 1800, eventCount: 3)
        var flagged = snap("2026-05-09"); flagged.security = SecuritySummary(newFindings: 2, highestSeverity: 3)
        let r = ReportComposer.compose(current: [hot, flagged], previous: [], endingOn: day("2026-05-10"))
        #expect(r.insights.contains { $0.id == "thermal_elevated" && $0.severity == .notice })
        #expect(r.insights.contains { $0.id == "security_findings" && $0.severity == .warning })
        // Info-only findings and fair thermal state stay quiet.
        var mild = snap("2026-05-09"); mild.thermal = ThermalSummary(maxLevel: 1, elevatedSeconds: 60, eventCount: 1)
        mild.security = SecuritySummary(newFindings: 0, highestSeverity: 0)
        let quiet = ReportComposer.compose(current: [mild], previous: [], endingOn: day("2026-05-10"))
        #expect(!quiet.insights.contains { $0.id == "thermal_elevated" || $0.id == "security_findings" })
    }
}
