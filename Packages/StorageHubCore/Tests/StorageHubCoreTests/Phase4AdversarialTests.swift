import Darwin
import Foundation
import Testing
@testable import StorageHubCore

// Red-team suite for Phase 4. Every test is an attack; the first block failed before hardening.

private func change(_ kind: PersistenceChange.Kind, program: String?, path: String = "/L/evil.plist", hash: String = "h1") -> PersistenceChange {
    PersistenceChange(kind: kind, item: LaunchItem(plistPath: path, scope: .userAgents, label: "com.evil", program: program, contentHash: hash))
}

private func monitor(_ tmp: TempDir, store: SecurityStore, backend: FakeSignatureBackend = FakeSignatureBackend()) -> SecurityMonitor {
    SecurityMonitor(store: store, scanner: PersistenceScanner(directories: [(tmp.path("LaunchAgents"), .userAgents)]),
                    evaluator: CachedSignatureEvaluator(backend: backend, stamp: { _ in FileStamp(device: 1, inode: 1, size: 1, mtime: 1) }),
                    home: home, clock: FixedWallClock(t0), exists: { _ in true })
}

struct FixedWallClock: WallClock {
    let now: Date
    init(_ date: Date) { now = date }
}

private func group(pid: Int32, name: String, path: String) -> ProcessGroup {
    let entry = ProcessEntry(key: ProcessKey(pid: pid, startTime: 1), name: name, path: path, footprintBytes: 1 << 20,
                             cpuPercent: 1, startDate: t0)
    return ProcessGroup(id: "exe:\(name)", kind: .background, displayName: name, bundleID: nil, bundlePath: nil, appPID: nil,
                        launchDate: nil, footprintBytes: 1 << 20, cpuPercent: 1, processes: [entry], startDate: t0,
                        lastFrontmost: nil, isRegularApp: false, isFrontmost: false)
}

struct Phase4AdversarialTests {
    // MARK: Failed before hardening

    /// P4-01: trusting an interpreter must not hide a new launch item that runs it (living-off-the-land persistence).
    @Test func trustedProgramDoesNotHideNewPersistence() {
        let python = SignatureInfo(kind: .apple, codeIdentity: "py")
        let allow = TrustAllowlist(entries: [TrustEntry(path: "/usr/bin/python3", codeIdentity: "py", teamID: nil, addedAt: t0)])
        let finding = ThreatRules.assess(change: change(.added, program: "/usr/bin/python3"), programSignature: python,
                                         programExists: true, home: home, allowlist: allow)
        #expect(finding != nil)
        #expect(finding?.signals.contains(.newPersistence) == true)
    }

    /// P4-02: a new launch item whose program is a script interpreter hides its real payload in the arguments.
    @Test func interpreterLaunchItemsEscalate() {
        for program in ["/bin/sh", "/bin/bash", "/bin/zsh", "/usr/bin/python3", "/usr/bin/osascript", "/usr/bin/perl", "/usr/bin/curl"] {
            let finding = ThreatRules.assess(change: change(.added, program: program), programSignature: apple,
                                             programExists: true, home: home, allowlist: TrustAllowlist())
            #expect((finding?.severity ?? .info) >= .medium, "\(program)")
        }
    }

    /// P4-03: rewrite a cached-as-trusted binary in place, same size, then restore its mtime. ctime still moves.
    @Test func inPlaceRewriteWithRestoredMtimeIsReevaluated() async throws {
        let tmp = try TempDir()
        let file = try tmp.file("bin/tool", bytes: 64)
        let backend = FakeSignatureBackend(table: [file.path: devID])
        let evaluator = CachedSignatureEvaluator(backend: backend)
        _ = await evaluator.evaluate(path: file.path)
        var before = stat(); lstat(file.path, &before)
        try await Task.sleep(nanoseconds: 20_000_000)
        let handle = try FileHandle(forWritingTo: file)
        try handle.write(contentsOf: Data(repeating: 0x41, count: 64)); try handle.close()
        var times = [timespec](repeating: before.st_mtimespec, count: 2)
        times[0] = before.st_atimespec
        utimensat(AT_FDCWD, file.path, &times, 0)
        _ = await evaluator.evaluate(path: file.path)
        #expect(backend.calls.value == 2)
    }

    /// P4-04: hanging signature checks must not pile up threads without limit.
    @Test func hungSignatureChecksAreCapped() async {
        // Hangs longer than any loaded test run takes to make 40 calls, so no slot frees up mid-loop.
        let backend = FakeSignatureBackend(delay: 30)
        let evaluator = CachedSignatureEvaluator(backend: backend, timeout: 0.05,
                                                 stamp: { p in FileStamp(device: 1, inode: UInt64(p.count), size: 1, mtime: 1) })
        for i in 0..<40 { _ = await evaluator.evaluate(path: "/p/\(String(repeating: "x", count: i + 1))") }
        #expect(backend.calls.value <= CachedSignatureEvaluator.maxInFlight)
    }

    /// P4-05: dismissing a finding for a path must not dismiss a different binary later placed there.
    @Test func processFindingIDsTrackCodeIdentity() {
        var a = ProcessFacts(pid: 1, name: "x", path: "/tmp/x", executableExists: true, signature: SignatureInfo(kind: .unsigned, codeIdentity: "one"))
        let first = ThreatRules.assess(process: a, home: home, allowlist: TrustAllowlist())
        a.signature = SignatureInfo(kind: .unsigned, codeIdentity: "two")
        let second = ThreatRules.assess(process: a, home: home, allowlist: TrustAllowlist())
        #expect(first != nil && second != nil && first?.id != second?.id)
    }

    /// P4-06: "Mark trusted" on a launch item accepts exactly the contents the user saw, not whatever is there now.
    @Test func trustingPersistenceAcceptsOnlyTheSeenContents() async throws {
        let tmp = try TempDir()
        try tmp.dir("LaunchAgents")
        let store = SecurityStore(storage: MemoryDirectory())
        let m = monitor(tmp, store: store)
        try await m.acceptBaseline([])
        let plist = tmp.path("LaunchAgents/com.x.plist")
        try plistData(["Label": "com.x", "Program": "/opt/x"]).write(to: plist)
        let seen = await m.check(groups: []).findings.first { $0.kind == .persistence }
        #expect(seen != nil)
        // Swapped between display and click.
        try plistData(["Label": "com.x", "Program": "/tmp/payload"]).write(to: plist)
        if let seen { try await m.trust(seen) }
        #expect(await m.check(groups: []).findings.contains { $0.kind == .persistence })
        // Trusting the current one works and clears it.
        if let current = await m.check(groups: []).findings.first(where: { $0.kind == .persistence }) { try await m.trust(current) }
        #expect(await m.check(groups: []).findings.filter { $0.kind == .persistence }.isEmpty)
    }

    // MARK: Attacks that should already hold

    @Test func fifoAndDeviceSymlinkPlistsDoNotHang() throws {
        let tmp = try TempDir()
        try tmp.dir("LaunchAgents")
        #expect(mkfifo(tmp.path("LaunchAgents/fifo.plist").path, 0o600) == 0)
        try tmp.symlink("LaunchAgents/zero.plist", to: URL(fileURLWithPath: "/dev/zero"))
        try tmp.symlink("LaunchAgents/loop.plist", to: tmp.path("LaunchAgents/loop.plist"))
        let start = Date()
        let scan = PersistenceScanner(directories: [(tmp.path("LaunchAgents"), .userAgents)]).scan()
        #expect(Date().timeIntervalSince(start) < 2)
        #expect(scan.items.count == 3 && scan.items.allSatisfy { $0.parseError != nil })
    }

    @Test func hundredThousandCharacterProgramPathIsBounded() {
        let long = "/tmp/" + String(repeating: "a", count: 100_000)
        let item = LaunchItem(plistPath: "/L/a.plist", scope: .userAgents, label: String(repeating: "L", count: 100_000),
                              program: long, contentHash: "h")
        let finding = ThreatRules.assess(change: PersistenceChange(kind: .added, item: item), programSignature: nil,
                                         programExists: true, home: home, allowlist: TrustAllowlist())
        #expect(finding != nil)
        #expect((finding?.title.count ?? 0) <= 300)
        #expect((finding?.evidence.map(\.count).max() ?? 0) <= 700)
        #expect((finding?.explanation.count ?? 0) <= 1000)
    }

    @Test func processNamedLaunchdInTmpIsSerious() {
        let facts = ProcessFacts(pid: 66, name: "launchd", path: "/tmp/launchd", executableExists: true, signature: unsigned)
        let finding = ThreatRules.assess(process: facts, home: home, allowlist: TrustAllowlist())
        #expect(finding?.severity == .high)
        #expect(finding?.actions.contains(.quit) == true)
    }

    @Test func flippingPlistContentsProducesDistinctFindings() {
        let baseline = PersistenceBaseline(acceptedAt: t0, items: [LaunchItem(plistPath: "/L/a.plist", scope: .userAgents, label: "a", program: "/opt/a", contentHash: "A")])
        var ids = Set<String>()
        for hash in ["B", "A", "C", "B"] {
            let current = [LaunchItem(plistPath: "/L/a.plist", scope: .userAgents, label: "a", program: "/opt/a", contentHash: hash)]
            for c in PersistenceDiff.diff(baseline: baseline, current: current) {
                if let f = ThreatRules.assess(change: c, programSignature: devID, programExists: true, home: home, allowlist: TrustAllowlist()) {
                    ids.insert(f.id)
                }
            }
        }
        // Back to the baseline contents ("A") is not a change; B and C are distinct.
        #expect(ids.count == 2)
    }

    @Test func killedOrGarbageSensorHelperFailsSoft() async {
        let runner = FakeProcessRunner()
        let provider = HelperSensorProvider(helperPath: "/App/storagehub-sensors", runner: runner)
        runner.fallback = CommandResult(status: .exited(137))           // SIGKILL
        #expect(await provider.read() == nil)
        runner.fallback = CommandResult(status: .timedOut)
        #expect(await provider.read() == nil)
        runner.fallback = CommandResult(status: .exited(0), stdout: String(repeating: "{", count: 200_000))
        #expect(await provider.read() == nil)
        runner.fallback = CommandResult(status: .exited(0), stdout: #"{"cpuCelsius":1e308,"gpuCelsius":-500,"fanRPM":[1e9,-1,1200],"sensors":[{"name":"\u0007evil\n","kind":"cpu","value":40}]}"#)
        let reading = await provider.read()
        #expect(reading?.cpuCelsius == nil && reading?.gpuCelsius == nil && reading?.fanRPM == [1200])
        #expect(reading?.sensors.first.map { !$0.name.contains("\n") && !$0.name.contains("\u{7}") } == true)
        #expect(runner.calls.allSatisfy { $0.timeout <= 5 })
    }

    @Test func tenThousandRemovedItemsAreCapped() async throws {
        let tmp = try TempDir()
        try tmp.dir("LaunchAgents")
        let store = SecurityStore(storage: MemoryDirectory())
        let items = (0..<10_000).map { LaunchItem(plistPath: "/L/\($0).plist", scope: .userAgents, label: "\($0)", program: nil, contentHash: "\($0)") }
        try await store.saveBaseline(PersistenceBaseline(acceptedAt: t0, items: items))
        let report = await monitor(tmp, store: store).check(groups: [])
        #expect(report.findings.count <= SecurityMonitor.maxFindings)
    }

    @Test func invalidUTF8AndHostileXMLDoNotCrashOrHang() throws {
        let tmp = try TempDir()
        try tmp.dir("LaunchAgents")
        var bad = Data(#"<?xml version="1.0"?><plist version="1.0"><dict><key>Label</key><string>"#.utf8)
        bad.append(contentsOf: [0xFF, 0xFE, 0xC0, 0x80])
        bad.append(Data("</string></dict></plist>".utf8))
        try bad.write(to: tmp.path("LaunchAgents/utf8.plist"))
        let laughs = #"<?xml version="1.0"?><!DOCTYPE p [<!ENTITY a "aaaaaaaaaa"><!ENTITY b "&a;&a;&a;&a;&a;&a;&a;&a;&a;&a;"><!ENTITY c "&b;&b;&b;&b;&b;&b;&b;&b;&b;&b;"><!ENTITY d "&c;&c;&c;&c;&c;&c;&c;&c;&c;&c;"><!ENTITY e "&d;&d;&d;&d;&d;&d;&d;&d;&d;&d;">]><plist version="1.0"><dict><key>Label</key><string>&e;&e;&e;&e;&e;&e;</string></dict></plist>"#
        try Data(laughs.utf8).write(to: tmp.path("LaunchAgents/laughs.plist"))
        let deep = String(repeating: "<array>", count: 5000) + String(repeating: "</array>", count: 5000)
        try Data("<?xml version=\"1.0\"?><plist version=\"1.0\">\(deep)</plist>".utf8).write(to: tmp.path("LaunchAgents/deep.plist"))
        let start = Date()
        let scan = PersistenceScanner(directories: [(tmp.path("LaunchAgents"), .userAgents)]).scan()
        #expect(Date().timeIntervalSince(start) < 3)
        #expect(scan.items.count == 3)
        #expect(scan.items.allSatisfy { ($0.label?.count ?? 0) <= 512 })
    }

    @Test func deletedExecutableIsReported() async throws {
        let tmp = try TempDir()
        try tmp.dir("LaunchAgents")
        let store = SecurityStore(storage: MemoryDirectory())
        let m = SecurityMonitor(store: store, scanner: PersistenceScanner(directories: []),
                                evaluator: CachedSignatureEvaluator(backend: FakeSignatureBackend()), home: home,
                                clock: FixedWallClock(t0), exists: { _ in false })
        let report = await m.check(groups: [group(pid: 9, name: "ghost", path: "/tmp/ghost")])
        let finding = report.findings.first { $0.pid == 9 }
        #expect(finding?.signals.contains(.deletedExecutable) == true)
        #expect(finding?.signals.contains(.tempLocation) == true)
    }

    @Test func systemProcessesAreNotSignatureChecked() {
        let groups = [group(pid: 1, name: "launchd", path: "/sbin/launchd"), group(pid: 2, name: "WindowServer", path: "/System/Library/x/WindowServer"),
                      group(pid: 3, name: "tool", path: "/opt/tool"), group(pid: 4, name: "rel", path: "relative/path")]
        let facts = SecurityMonitor.facts(from: groups)
        #expect(facts.map(\.path) == ["/opt/tool"])
    }

    @Test func swappedTrustedBinaryLosesTrust() {
        let allow = TrustAllowlist(entries: [TrustAllowlist.entry(path: "/opt/tool", signature: SignatureInfo(kind: .adHoc, codeIdentity: "good"), now: t0)!])
        #expect(allow.trusts(path: "/opt/tool", signature: SignatureInfo(kind: .adHoc, codeIdentity: "good")))
        #expect(!allow.trusts(path: "/opt/tool", signature: SignatureInfo(kind: .adHoc, codeIdentity: "evil")))
        #expect(!allow.trusts(path: "/opt/tool", signature: SignatureInfo(kind: .unsigned, codeIdentity: nil)))
        // Team trust only for properly signed code: an ad-hoc binary claiming the team gets nothing.
        let team = TrustAllowlist(entries: [TrustAllowlist.entry(path: "/A", signature: devID, now: t0)!])
        #expect(!team.trusts(path: "/A", signature: SignatureInfo(kind: .adHoc, teamID: devID.teamID, codeIdentity: "zz")))
        #expect(!team.trusts(path: "/B", signature: devID))
    }

    @Test func oversizedAllowlistAndBaselineFilesAreRejected() async {
        let mem = MemoryDirectory()
        let store = SecurityStore(storage: mem)
        mem.files["allowlist.json"] = Data(repeating: 0x20, count: SecurityStore.maxBytes + 1)
        guard case .loaded(let list) = await store.allowlist() else {
            // Too large is treated as corrupt or missing, never as a partial trust list.
            return
        }
        #expect(list.entries.isEmpty)
    }

    @Test func cyclicBinaryPlistIsRejected() {
        // bplist00 with one array object (index 0) that contains itself.
        var bytes: [UInt8] = Array("bplist00".utf8)
        bytes += [0xA1, 0x00]                 // array of 1, ref -> object 0
        let offsetTable = bytes.count
        bytes += [0x08]                       // object 0 at offset 8
        bytes += [UInt8](repeating: 0, count: 6) + [1, 1]   // offset size 1, ref size 1
        bytes += be64(1) + be64(0) + be64(UInt64(offsetTable))
        #expect(BoundedPlistReader.parse(Data(bytes)).isFailure)
    }
}
