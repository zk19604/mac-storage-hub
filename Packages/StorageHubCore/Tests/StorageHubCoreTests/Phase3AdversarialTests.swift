import Foundation
import Testing
@testable import StorageHubCore

struct Phase3AdversarialTests {
    // MARK: Storage

    @Test func everyHistoryFileCorruptedWithSeededGarbage() async throws {
        var rng = SeededRandom(seed: 7)
        let mem = MemoryDirectory()
        for i in 0..<60 {
            let d = day("2026-01-01").adding(days: i)
            var bytes = (0..<Int(rng.next() % 2000)).map { _ in UInt8(truncatingIfNeeded: rng.next()) }
            if i.isMultiple(of: 3) { bytes = Array("{\"day\":\"\(d)\",\"freeBytes\":".utf8) + bytes }
            mem.files[FileSnapshotStore.fileName(for: d)] = Data(bytes)
        }
        let store = FileSnapshotStore(storage: mem)
        let all = await store.snapshots(from: day("2026-01-01"), through: day("2026-12-31"))
        #expect(all.isEmpty)
        #expect(await store.skippedFiles == 60)
    }

    @Test func mutatedValidRecordsNeverCrashAndStayBounded() throws {
        var rng = SeededRandom(seed: 99)
        var base = snap("2026-05-04", free: 100 * GB, reclaimed: 2, cats: ["javascript": 5], safe: 1, pressure: 1,
                        apps: [AppUsage(id: "a", name: "A", bundleID: "b", avgBytes: 1, peakBytes: 2)], avgMem: 3, peakMem: 4)
        base.thermal = ThermalSummary(maxLevel: 1, elevatedSeconds: 1, eventCount: 1)
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let valid = Array(try encoder.encode(base))
        let replacements: [[UInt8]] = [Array("-9223372036854775808".utf8), Array("1e400".utf8), Array("null".utf8),
                                       Array("[[[[[[[[".utf8), Array("\"\\u202e\"".utf8), Array("9999999999999999999999".utf8)]
        for _ in 0..<2000 {
            var bytes = valid
            for _ in 0..<(1 + rng.next() % 3) {
                let at = Int(rng.next() % UInt64(bytes.count))
                if rng.next() % 2 == 0 {
                    bytes[at] = UInt8(truncatingIfNeeded: rng.next())
                } else {
                    let r = replacements[Int(rng.next() % UInt64(replacements.count))]
                    bytes.replaceSubrange(at..<min(bytes.count, at + r.count), with: r)
                }
            }
            if let s = try? decoder.decode(DailySnapshot.self, from: Data(bytes)) {
                #expect((s.freeBytes ?? 0) >= 0 && (s.freeBytes ?? 0) <= Bounded.maxBytes)
                #expect(s.cleanCount >= 0 && s.pressureEvents >= 0 && s.topApps.count <= DailySnapshot.maxTopApps)
                #expect((0...3).contains(s.thermal?.maxLevel ?? 0))
            }
        }
    }

    @Test func fileNamesFromAnyDayAreInert() {
        var rng = SeededRandom(seed: 3)
        for _ in 0..<5000 {
            let d = DayKey(date: Date(timeIntervalSince1970: Double(Int64(bitPattern: rng.next()) % 400_000_000_000)), calendar: calendar())
            let name = FileSnapshotStore.fileName(for: d)
            #expect(PrivateFileName.isValid(name) && !name.contains("/") && name.hasPrefix("day-"))
        }
    }

    @Test func writingOverAPlantedSymlinkReplacesTheLinkNotTheTarget() throws {
        let tmp = try TempDir()
        let victim = try tmp.file("Documents/important.txt", bytes: 5)
        let dir = LocalPrivateDirectory(directory: tmp.path("h"))
        try dir.write("seed.json", Data())
        try tmp.symlink("h/day-2026-05-04.json", to: victim)
        try dir.write("day-2026-05-04.json", Data("new".utf8))
        #expect(try Data(contentsOf: victim) == Data(repeating: 0x41, count: 5))
        #expect(try dir.read("day-2026-05-04.json", maxBytes: 10) == Data("new".utf8))
    }

    @Test func hardLinkedRecordIsRefused() throws {
        let tmp = try TempDir()
        let dir = LocalPrivateDirectory(directory: tmp.path("h"))
        try dir.write("day-2026-05-04.json", Data("{}".utf8))
        try FileManager.default.linkItem(at: tmp.path("h/day-2026-05-04.json"), to: tmp.path("elsewhere.json"))
        #expect(throws: PrivateDirectoryError.notRegularFile) { try dir.read("day-2026-05-04.json", maxBytes: 100) }
    }

    @Test func foreignAndTemporaryNamesAreNeitherListedNorRemovable() throws {
        let tmp = try TempDir()
        let dir = LocalPrivateDirectory(directory: tmp.path("h"))
        try dir.write("day-2026-05-04.json", Data())
        try tmp.file("h/.tmp-123", bytes: 1)
        try tmp.file("h/évil.json", bytes: 1)
        #expect(try dir.list() == ["day-2026-05-04.json"])
        #expect(throws: PrivateDirectoryError.invalidName) { try dir.remove("../h/évil.json") }
    }

    // MARK: Clock attacks

    @Test func clockForwardTenYearsDoesNotDestroyHistory() async throws {
        let mem = MemoryDirectory()
        let clock = MutableClock(local(2026, 5, 4, 9))
        let recorder = SnapshotRecorder(store: FileSnapshotStore(storage: mem), clock: clock, calendar: calendar())
        for i in 0..<30 {
            clock.set(local(2026, 4, 1, 9).addingTimeInterval(Double(i) * 86400))
            await recorder.record(.init(freeBytes: Int64(i)))
        }
        clock.set(local(2036, 5, 4, 9))
        await recorder.record(.init(freeBytes: 1))
        #expect(mem.files.count == 31)
    }

    @Test func fakeUnlockFloodGreetsAtMostOncePerRealHour() {
        var rng = SeededRandom(seed: 11)
        var state = GreetingState()
        var greetings = 0
        for second in 0..<10_000 {
            let date = local(2026, 5, 1, 9).addingTimeInterval(Double(rng.next() % (86400 * 30)))
            if let next = GreetingPolicy.evaluate(now: date, monotonic: 50_000 + Double(second), state: state,
                                                  settings: .init(), calendar: calendar()) {
                greetings += 1; state = next
            }
        }
        #expect(greetings <= 3)
    }

    @Test func reportPolicyFuzzNeverReportsTheFuture() {
        var rng = SeededRandom(seed: 5)
        for _ in 0..<3000 {
            let now = Date(timeIntervalSince1970: Double(rng.next() % 4_000_000_000))
            let anchor = DayKey(date: Date(timeIntervalSince1970: Double(rng.next() % 4_000_000_000)), calendar: calendar())
            let settings = ReportSettings(enabled: true, weekday: Int(rng.next() % 12) - 2)
            let today = DayKey(date: now, calendar: calendar())
            if case .due(let end) = ReportPolicy.evaluate(now: now, state: .init(anchorDay: anchor), settings: settings, calendar: calendar()) {
                #expect(end < today && anchor <= today)
            }
        }
    }

    // MARK: Concurrency

    @Test func twoInstancesRecordingConcurrentlyLoseNoPressureEvents() async throws {
        let tmp = try TempDir()
        let clock = MutableClock(local(2026, 5, 4, 9))
        let a = SnapshotRecorder(store: FileSnapshotStore(storage: LocalPrivateDirectory(directory: tmp.path("h"))), clock: clock, calendar: calendar())
        let b = SnapshotRecorder(store: FileSnapshotStore(storage: LocalPrivateDirectory(directory: tmp.path("h"))), clock: clock, calendar: calendar())
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<40 {
                group.addTask { await (i.isMultiple(of: 2) ? a : b).record(.init(newPressureEvents: 1), force: true) }
            }
        }
        let store = FileSnapshotStore(storage: LocalPrivateDirectory(directory: tmp.path("h")))
        #expect(await store.snapshot(for: day("2026-05-04"))?.pressureEvents == 40)
    }

    // MARK: Composition limits

    @Test func thousandsOfHostileSnapshotsComposeQuickly() {
        var rng = SeededRandom(seed: 17)
        let hostile: [DailySnapshot] = (0..<4000).map { i in
            var s = snap(day("2026-05-04").adding(days: i % 7).description, free: Int64(bitPattern: rng.next()), reclaimed: Int64(bitPattern: rng.next()),
                         cats: Dictionary(uniqueKeysWithValues: (0..<40).map { ("c\($0)\u{202E}", Int64(bitPattern: rng.next())) }),
                         pressure: Int(truncatingIfNeeded: rng.next()))
            s.topApps = (0..<20).map { AppUsage(id: "\($0)", name: String(repeating: "\u{200F}", count: 300), bundleID: nil,
                                                 avgBytes: Int64(bitPattern: rng.next()), peakBytes: 0) }
            s.updatedAt = Date(timeIntervalSince1970: Double(i))
            return s
        }
        let start = Date()
        let r = ReportComposer.compose(current: hostile, previous: hostile, endingOn: day("2026-05-10"))
        #expect(Date().timeIntervalSince(start) < 2)
        #expect(r.summary.daysRecorded <= 7 && r.insights.count <= ReportComposer.maxInsights)
        #expect(r.categories.count <= DailySnapshot.maxCategories)
        #expect(r.insights.allSatisfy { !$0.title.unicodeScalars.contains { $0.properties.generalCategory == .format } })
    }

    @Test func greetingFromDeepFutureOrPastClockDoesNotCrash() {
        for date in [Date.distantPast, Date.distantFuture, Date(timeIntervalSince1970: -1e12), Date(timeIntervalSince1970: 1e12)] {
            _ = GreetingPolicy.evaluate(now: date, monotonic: 1, state: .init(), settings: .init(), calendar: calendar())
            _ = ReportPolicy.evaluate(now: date, state: .init(anchorDay: day("2026-01-01")), settings: .init(), calendar: calendar())
            _ = GreetingComposer.compose(.init(now: date), calendar: calendar())
        }
    }
}
