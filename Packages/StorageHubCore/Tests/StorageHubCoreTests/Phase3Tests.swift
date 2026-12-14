import Foundation
import Testing
@testable import StorageHubCore

// MARK: - Helpers

final class MutableClock: WallClock, @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    init(_ date: Date) { value = date }
    var now: Date { lock.withLock { value } }
    func set(_ date: Date) { lock.withLock { value = date } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value = value.addingTimeInterval(seconds) } }
}

func calendar(_ tz: String = "Europe/London") -> Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: tz)!
    return c
}

/// Local wall-clock date in `tz`.
func local(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 9, _ min: Int = 0, tz: String = "Europe/London") -> Date {
    calendar(tz).date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
}

func day(_ s: String) -> DayKey { DayKey(s)! }

/// In-memory storage with fault injection.
final class MemoryDirectory: PrivateDirectoryStorage, @unchecked Sendable {
    private let lock = NSRecursiveLock()
    var files: [String: Data] = [:]
    var failWrites = false
    var reads = 0
    func read(_ name: String, maxBytes: Int) throws -> Data {
        try lock.withLock {
            reads += 1
            guard PrivateFileName.isValid(name) else { throw PrivateDirectoryError.invalidName }
            guard let data = files[name] else { throw PrivateDirectoryError.io(ENOENT) }
            guard data.count <= maxBytes else { throw PrivateDirectoryError.tooLarge }
            return data
        }
    }
    func write(_ name: String, _ data: Data) throws {
        try lock.withLock {
            guard PrivateFileName.isValid(name) else { throw PrivateDirectoryError.invalidName }
            if failWrites { throw PrivateDirectoryError.io(ENOSPC) }
            files[name] = data
        }
    }
    func list() throws -> [String] { lock.withLock { Array(files.keys) } }
    func remove(_ name: String) throws { _ = lock.withLock { files.removeValue(forKey: name) } }
    func withExclusiveLock<T>(_ body: () throws -> T) throws -> T { try lock.withLock { try body() } }
}

func snap(_ d: String, free: Int64? = nil, reclaimed: Int64 = 0, cats: [String: Int64] = [:], safe: Int64? = nil,
          pressure: Int = 0, apps: [AppUsage] = [], avgMem: Int64? = nil, peakMem: Int64? = nil) -> DailySnapshot {
    var s = DailySnapshot(day: day(d), updatedAt: local(2026, 1, 1))
    s.freeBytes = free
    s.bytesReclaimed = reclaimed
    s.reclaimableByCategory = cats
    s.safeReclaimableBytes = safe
    s.pressureEvents = pressure
    s.topApps = apps
    s.avgMemoryBytes = avgMem
    s.peakMemoryBytes = peakMem
    return s
}

let GB: Int64 = 1_000_000_000

// MARK: - DayKey

struct DayKeyTests {
    @Test func parsesAndFormatsStrictly() {
        #expect(DayKey("2026-03-09")?.description == "2026-03-09")
        for bad in ["", "2026-3-09", "2026-02-30", "2026-13-01", "../../etc", "2026-03-09\0", "2026-03-09/x",
                    "٢٠٢٦-٠٣-٠٩", "+2026-03-09", "2026-03-09 ", "99999-01-01"] {
            #expect(DayKey(bad) == nil, "\(bad)")
        }
    }

    @Test func arithmeticAndWeekday() {
        let d = day("2026-02-27")
        #expect(d.adding(days: 2).description == "2026-03-01")
        #expect(d.days(to: day("2026-03-06")) == 7)
        #expect(day("2026-03-06").days(to: d) == -7)
        #expect(day("2026-12-13").weekday == 1) // Sunday
        #expect(day("2026-01-01") < day("2026-01-02"))
    }

    @Test func localDayFollowsCalendarTimezone() {
        let instant = local(2026, 6, 1, 23, 30)
        #expect(DayKey(date: instant, calendar: calendar()).description == "2026-06-01")
        #expect(DayKey(date: instant, calendar: calendar("Asia/Tokyo")).description == "2026-06-02")
    }

    @Test func codableAsStringAndRejectsGarbage() throws {
        let data = try JSONEncoder().encode([day("2026-01-05")])
        #expect(String(decoding: data, as: UTF8.self) == "[\"2026-01-05\"]")
        #expect(throws: (any Error).self) { try JSONDecoder().decode([DayKey].self, from: Data("[\"../x\"]".utf8)) }
    }
}

// MARK: - Policies

struct GreetingPolicyTests {
    let cal = calendar()
    let on = GreetingSettings()

    @Test func firstUnlockOfDayGreetsOnce() {
        let s1 = GreetingPolicy.evaluate(now: local(2026, 5, 4, 8), monotonic: 10_000, state: .init(), settings: on, calendar: cal)
        #expect(s1?.lastDay == day("2026-05-04"))
        // Second unlock a minute later: no greeting.
        #expect(GreetingPolicy.evaluate(now: local(2026, 5, 4, 8, 1), monotonic: 10_060, state: s1!, settings: on, calendar: cal) == nil)
    }

    @Test func earlyWakeDoesNotConsumeTheDay() {
        #expect(GreetingPolicy.evaluate(now: local(2026, 5, 4, 2), monotonic: 1, state: .init(), settings: on, calendar: cal) == nil)
        #expect(GreetingPolicy.evaluate(now: local(2026, 5, 4, 5), monotonic: 20_000, state: .init(), settings: on, calendar: cal) != nil)
    }

    @Test func midnightRollover() {
        let s1 = GreetingPolicy.evaluate(now: local(2026, 5, 4, 23, 50), monotonic: 0, state: .init(),
                                         settings: .init(earliestHour: 0), calendar: cal)!
        // Ten minutes later is a new day but too little real time has passed.
        #expect(GreetingPolicy.evaluate(now: local(2026, 5, 5, 0, 0), monotonic: 600, state: s1,
                                        settings: .init(earliestHour: 0), calendar: cal) == nil)
        #expect(GreetingPolicy.evaluate(now: local(2026, 5, 5, 8), monotonic: 8 * 3600, state: s1,
                                        settings: .init(earliestHour: 0), calendar: cal) != nil)
    }

    @Test func dstTransitionsUseLocalHour() {
        // London springs forward 2026-03-29 01:00 -> 02:00, falls back 2026-10-25.
        #expect(GreetingPolicy.evaluate(now: local(2026, 3, 29, 4, 30), monotonic: 0, state: .init(), settings: on, calendar: cal) == nil)
        #expect(GreetingPolicy.evaluate(now: local(2026, 3, 29, 5, 0), monotonic: 0, state: .init(), settings: on, calendar: cal) != nil)
        #expect(GreetingPolicy.evaluate(now: local(2026, 10, 25, 5, 0), monotonic: 0, state: .init(), settings: on, calendar: cal) != nil)
    }

    @Test func timezoneChangeUsesNewLocalDay() {
        let greeted = GreetingState(lastDay: day("2026-05-04"), lastMonotonic: 0)
        // Flying east: in Tokyo it is already the 5th.
        let tokyo = calendar("Asia/Tokyo")
        #expect(GreetingPolicy.evaluate(now: local(2026, 5, 4, 23, tz: "Europe/London"), monotonic: 5 * 3600,
                                        state: greeted, settings: on, calendar: tokyo) != nil)
    }

    @Test func clockSetBackwardsOrFlippingCannotSpamGreetings() {
        var state = GreetingPolicy.evaluate(now: local(2026, 5, 4, 9), monotonic: 100_000, state: .init(), settings: on, calendar: cal)!
        var greetings = 0
        // An attacker or a broken clock flips the date every minute for 50 minutes.
        for i in 1...50 {
            let date = i.isMultiple(of: 2) ? local(2025, 5, 4, 9) : local(2036, 5, 4, 9)
            if let next = GreetingPolicy.evaluate(now: date, monotonic: 100_000 + Double(i) * 60, state: state, settings: on, calendar: cal) {
                greetings += 1; state = next
            }
        }
        #expect(greetings == 0)
        // After enough real time, a backwards clock can greet once for its day.
        #expect(GreetingPolicy.evaluate(now: local(2025, 5, 4, 9), monotonic: 100_000 + 7200, state: state, settings: on, calendar: cal) != nil)
    }

    @Test func rebootResetsMonotonicButDayStillGuards() {
        let s = GreetingState(lastDay: day("2026-05-04"), lastMonotonic: 900_000)
        #expect(GreetingPolicy.evaluate(now: local(2026, 5, 4, 10), monotonic: 50, state: s, settings: on, calendar: cal) == nil)
        #expect(GreetingPolicy.evaluate(now: local(2026, 5, 5, 10), monotonic: 50, state: s, settings: on, calendar: cal) != nil)
    }

    @Test func sleepingForDaysStillGreets() {
        let s = GreetingState(lastDay: day("2026-05-01"), lastMonotonic: 10)
        #expect(GreetingPolicy.evaluate(now: local(2026, 5, 9, 7), monotonic: 8 * 86400, state: s, settings: on, calendar: cal) != nil)
    }

    @Test func masterSwitchAndHourBounds() {
        #expect(GreetingPolicy.evaluate(now: local(2026, 5, 4, 9), monotonic: 0, state: .init(),
                                        settings: .init(enabled: false), calendar: cal) == nil)
        // Out-of-range settings are clamped, not trusted.
        #expect(GreetingPolicy.evaluate(now: local(2026, 5, 4, 23), monotonic: 0, state: .init(),
                                        settings: .init(earliestHour: 99), calendar: cal) != nil)
        #expect(GreetingPolicy.evaluate(now: local(2026, 5, 4, 0, 1), monotonic: 0, state: .init(),
                                        settings: .init(earliestHour: -5), calendar: cal) != nil)
    }

    @Test func nonFiniteMonotonicNeverGreetsTwice() {
        let s = GreetingState(lastDay: day("2026-05-04"), lastMonotonic: .nan)
        #expect(GreetingPolicy.evaluate(now: local(2026, 5, 4, 10), monotonic: .infinity, state: s, settings: on, calendar: cal) == nil)
        #expect(GreetingPolicy.evaluate(now: local(2026, 5, 5, 10), monotonic: .nan, state: s, settings: on, calendar: cal) != nil)
    }
}

struct ReportPolicyTests {
    let cal = calendar()

    @Test func firstRunAnchorsThenDueAfterSevenDays() {
        #expect(ReportPolicy.evaluate(now: local(2026, 5, 4), state: .init(), settings: .init(), calendar: cal) == .rebaseline(day("2026-05-04")))
        let s = ReportState(anchorDay: day("2026-05-04"))
        #expect(ReportPolicy.evaluate(now: local(2026, 5, 10), state: s, settings: .init(), calendar: cal) == .notDue)
        #expect(ReportPolicy.evaluate(now: local(2026, 5, 11), state: s, settings: .init(), calendar: cal) == .due(endingOn: day("2026-05-10")))
    }

    @Test func chosenWeekday() {
        let s = ReportState(anchorDay: day("2026-12-08")) // Tuesday
        let monday = ReportSettings(weekday: 2)
        #expect(ReportPolicy.evaluate(now: local(2026, 12, 13), state: s, settings: monday, calendar: cal) == .notDue)
        #expect(ReportPolicy.evaluate(now: local(2026, 12, 14), state: s, settings: monday, calendar: cal) == .due(endingOn: day("2026-12-13")))
        // Same day as the anchor never re-reports.
        #expect(ReportPolicy.evaluate(now: local(2026, 12, 14), state: .init(anchorDay: day("2026-12-14")), settings: monday, calendar: cal) == .notDue)
        // Missed the weekday (asleep for a week+): still due.
        #expect(ReportPolicy.evaluate(now: local(2026, 12, 17), state: .init(anchorDay: day("2026-12-01")), settings: monday, calendar: cal) != .notDue)
    }

    @Test func clockBackwardsRebaselinesInsteadOfStalling() {
        let s = ReportState(anchorDay: day("2036-01-01"))
        #expect(ReportPolicy.evaluate(now: local(2026, 5, 4), state: s, settings: .init(), calendar: cal) == .rebaseline(day("2026-05-04")))
    }

    @Test func disabledAndInvalidWeekday() {
        let s = ReportState(anchorDay: day("2026-01-01"))
        #expect(ReportPolicy.evaluate(now: local(2026, 5, 4), state: s, settings: .init(enabled: false), calendar: cal) == .notDue)
        // Weekday 42 is nonsense; fall back to every seven days.
        #expect(ReportPolicy.evaluate(now: local(2026, 5, 4), state: s, settings: .init(weekday: 42), calendar: cal) != .notDue)
    }
}

// MARK: - Private directory

struct PrivateDirectoryTests {
    @Test func namesAreStrict() {
        #expect(PrivateFileName.isValid("day-2026-01-01.json"))
        for bad in ["", ".", "..", ".hidden", "a/b", "../x", "a\0b", String(repeating: "a", count: 129), "é.json", "a b"] {
            #expect(!PrivateFileName.isValid(bad), "\(bad)")
        }
    }

    @Test func roundTripAndPermissions() throws {
        let tmp = try TempDir()
        let dir = LocalPrivateDirectory(directory: tmp.path("support/history"))
        try dir.write("a.json", Data("hello".utf8))
        #expect(try dir.read("a.json", maxBytes: 100) == Data("hello".utf8))
        #expect(try dir.list() == ["a.json"])
        let attrs = try FileManager.default.attributesOfItem(atPath: tmp.path("support/history/a.json").path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let dirAttrs = try FileManager.default.attributesOfItem(atPath: tmp.path("support/history").path)
        #expect((dirAttrs[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        try dir.remove("a.json")
        #expect(try dir.list().isEmpty)
    }

    @Test func refusesOversizedSymlinkedAndSpecialFiles() throws {
        let tmp = try TempDir()
        let dir = LocalPrivateDirectory(directory: tmp.path("h"))
        try dir.write("big.json", Data(count: 2000))
        #expect(throws: PrivateDirectoryError.tooLarge) { try dir.read("big.json", maxBytes: 1000) }
        let secret = try tmp.file("secret.txt", bytes: 10)
        try tmp.symlink("h/link.json", to: secret)
        #expect(throws: (any Error).self) { try dir.read("link.json", maxBytes: 1000) }
        #expect(mkfifo(tmp.path("h/fifo.json").path, 0o600) == 0)
        #expect(throws: (any Error).self) { try dir.read("fifo.json", maxBytes: 1000) } // must not hang
        #expect(throws: PrivateDirectoryError.invalidName) { try dir.write("../escape.json", Data()) }
    }

    @Test func symlinkedFolderIsNeverWrittenThrough() throws {
        let tmp = try TempDir()
        let documents = try tmp.dir("Documents")
        try tmp.dir("support")
        try tmp.symlink("support/history", to: documents)
        let dir = LocalPrivateDirectory(directory: tmp.path("support/history"))
        #expect(throws: (any Error).self) { try dir.write("day-2026-01-01.json", Data("x".utf8)) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: documents.path).isEmpty)
    }

    @Test func writeReplacesAtomicallyAndLeavesNoTemporaries() throws {
        let tmp = try TempDir()
        let dir = LocalPrivateDirectory(directory: tmp.path("h"))
        for i in 0..<20 { try dir.write("x.json", Data("\(i)".utf8)) }
        #expect(try dir.read("x.json", maxBytes: 10) == Data("19".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: tmp.path("h").path).filter { !$0.hasPrefix(".lock") } == ["x.json"])
    }

    @Test func concurrentWritersNeverProduceTornFiles() async throws {
        let tmp = try TempDir()
        let a = LocalPrivateDirectory(directory: tmp.path("h"))
        let b = LocalPrivateDirectory(directory: tmp.path("h"))
        let payloadA = Data(repeating: 0x41, count: 100_000), payloadB = Data(repeating: 0x42, count: 100_000)
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<40 {
                group.addTask { try? (i.isMultiple(of: 2) ? a : b).write("s.json", i.isMultiple(of: 2) ? payloadA : payloadB) }
            }
        }
        let final = try a.read("s.json", maxBytes: 200_000)
        #expect(final == payloadA || final == payloadB)
    }
}

// MARK: - Snapshot store

struct SnapshotStoreTests {
    @Test func roundTripAndFileNamesFromDatesOnly() async throws {
        let mem = MemoryDirectory()
        let store = FileSnapshotStore(storage: mem)
        var s = snap("2026-05-04", free: 100 * GB, reclaimed: 3 * GB, cats: ["javascript": 4 * GB], safe: 2 * GB, pressure: 2,
                     apps: [AppUsage(id: "/Applications/Slack.app", name: "Slack", bundleID: "com.tinyspeck.slackmacgap", avgBytes: 1, peakBytes: 2)])
        s.thermal = ThermalSummary(maxLevel: 2, elevatedSeconds: 60, eventCount: 1)
        try await store.save(s, today: day("2026-05-04"))
        #expect(mem.files.keys.sorted() == ["day-2026-05-04.json"])
        #expect(FileSnapshotStore.fileName(for: day("2026-05-04")) == "day-2026-05-04.json")
        #expect(await store.snapshot(for: day("2026-05-04")) == s)
    }

    @Test func schemaToleranceOldNewUnknownAndMissingFields() async throws {
        let mem = MemoryDirectory()
        // Minimal old record: only day.
        mem.files["day-2026-05-01.json"] = Data(#"{"day":"2026-05-01"}"#.utf8)
        // Newer record with fields we don't know.
        mem.files["day-2026-05-02.json"] = Data(#"{"schemaVersion":7,"day":"2026-05-02","freeBytes":5,"quantumFlux":{"a":[1,2]},"cleanCount":2}"#.utf8)
        let store = FileSnapshotStore(storage: mem)
        let all = await store.snapshots(from: day("2026-05-01"), through: day("2026-05-03"))
        #expect(all.map(\.day.description) == ["2026-05-01", "2026-05-02"])
        #expect(all[1].freeBytes == 5 && all[1].cleanCount == 2 && all[1].schemaVersion == 7)
        #expect(all[0].topApps.isEmpty && all[0].freeBytes == nil)
    }

    @Test func corruptEmptyTruncatedAndMismatchedFilesAreSkipped() async throws {
        let mem = MemoryDirectory()
        mem.files["day-2026-05-01.json"] = Data()
        mem.files["day-2026-05-02.json"] = Data(#"{"day":"2026-05-02","freeBy"#.utf8)
        mem.files["day-2026-05-03.json"] = Data([0xFF, 0xFE, 0x00])
        // A file claiming a different day than its name is not trusted.
        mem.files["day-2026-05-04.json"] = Data(#"{"day":"2026-05-09"}"#.utf8)
        mem.files["day-2026-05-05.json"] = Data(#"{"day":"2026-05-05","freeBytes":1}"#.utf8)
        let store = FileSnapshotStore(storage: mem)
        let all = await store.snapshots(from: day("2026-05-01"), through: day("2026-05-07"))
        #expect(all.map(\.day.description) == ["2026-05-05"])
        #expect(await store.skippedFiles == 4)
    }

    @Test func extremeValuesAreRejectedOrCapped() async throws {
        let mem = MemoryDirectory()
        let apps = (0..<500).map { #"{"id":"a\#($0)","name":"n","avgBytes":1,"peakBytes":1}"# }.joined(separator: ",")
        let cats = (0..<200).map { #""c\#($0)":1"# }.joined(separator: ",")
        mem.files["day-2026-05-01.json"] = Data(
            #"{"day":"2026-05-01","freeBytes":-5,"totalBytes":9223372036854775807,"bytesReclaimed":-1,"cleanCount":-3,"pressureEvents":99999999,"avgMemoryBytes":-1,"topApps":[\#(apps)],"reclaimableByCategory":{\#(cats),"neg":-4}}"#.utf8)
        let store = FileSnapshotStore(storage: mem)
        let s = try #require(await store.snapshot(for: day("2026-05-01")))
        #expect(s.freeBytes == nil)
        #expect(s.totalBytes == nil)
        #expect(s.bytesReclaimed == 0 && s.cleanCount == 0 && s.avgMemoryBytes == nil)
        #expect(s.pressureEvents <= 100_000)
        #expect(s.topApps.count == DailySnapshot.maxTopApps)
        #expect(s.reclaimableByCategory.count <= DailySnapshot.maxCategories)
        #expect(s.reclaimableByCategory["neg"] == nil)
    }

    @Test func hugeFilesAreRejectedBeforeDecoding() async throws {
        let mem = MemoryDirectory()
        mem.files["day-2026-05-01.json"] = Data(count: FileSnapshotStore.maxFileBytes + 1)
        let store = FileSnapshotStore(storage: mem)
        #expect(await store.snapshot(for: day("2026-05-01")) == nil)
        #expect(await store.skippedFiles == 1)
    }

    @Test func saveRefusesOversizedRecordsAndHostileStrings() async throws {
        let mem = MemoryDirectory()
        let store = FileSnapshotStore(storage: mem)
        var s = snap("2026-05-01")
        s.topApps = (0..<50).map { AppUsage(id: String(repeating: "x", count: 100_000) + "\($0)", name: "\u{202E}evil\n",
                                             bundleID: nil, avgBytes: 1, peakBytes: 1) }
        try await store.save(s, today: day("2026-05-01"))
        let back = try #require(await store.snapshot(for: day("2026-05-01")))
        #expect(back.topApps.count == DailySnapshot.maxTopApps)
        #expect(back.topApps.allSatisfy { $0.id.utf8.count <= 1024 && $0.name.utf8.count <= 256 })
        #expect(mem.files.values.allSatisfy { $0.count <= FileSnapshotStore.maxFileBytes })
    }

    @Test func retentionPrunesOldDaysOnWriteOnlyOwnFiles() async throws {
        let mem = MemoryDirectory()
        mem.files["day-2024-01-01.json"] = Data(#"{"day":"2024-01-01"}"#.utf8)
        mem.files["day-2026-04-30.json"] = Data(#"{"day":"2026-04-30"}"#.utf8)
        mem.files["notes.txt"] = Data("mine".utf8)
        let store = FileSnapshotStore(storage: mem, retentionDays: 400)
        try await store.save(snap("2026-05-04"), today: day("2026-05-04"))
        #expect(mem.files["day-2024-01-01.json"] == nil)
        #expect(mem.files["day-2026-04-30.json"] != nil)
        #expect(mem.files["notes.txt"] != nil)
    }

    @Test func diskFullSurfacesErrorAndKeepsPrevious() async throws {
        let mem = MemoryDirectory()
        let store = FileSnapshotStore(storage: mem)
        try await store.save(snap("2026-05-04", free: 1), today: day("2026-05-04"))
        mem.failWrites = true
        await #expect(throws: (any Error).self) { try await store.save(snap("2026-05-04", free: 2), today: day("2026-05-04")) }
        #expect(await store.snapshot(for: day("2026-05-04"))?.freeBytes == 1)
    }

    @Test func rangeIsBoundedAndResetOnlyRemovesOwnFiles() async throws {
        let mem = MemoryDirectory()
        mem.files["other.json"] = Data()
        let store = FileSnapshotStore(storage: mem)
        try await store.save(snap("2026-05-04"), today: day("2026-05-04"))
        // A gigantic range reads at most retention-many files, not millions.
        _ = await store.snapshots(from: day("1900-01-01"), through: day("9999-12-31"))
        #expect(mem.reads <= 2 * FileSnapshotStore.retentionDays)
        try await store.reset()
        #expect(mem.files.keys.sorted() == ["other.json"])
    }

    @Test func realFolderDeletedWhileRunningIsRecreated() async throws {
        let tmp = try TempDir()
        let store = FileSnapshotStore(storage: LocalPrivateDirectory(directory: tmp.path("s/history")))
        try await store.save(snap("2026-05-04"), today: day("2026-05-04"))
        try FileManager.default.removeItem(at: tmp.path("s"))
        #expect(await store.snapshot(for: day("2026-05-04")) == nil)
        try await store.save(snap("2026-05-05"), today: day("2026-05-05"))
        #expect(await store.snapshot(for: day("2026-05-05")) != nil)
    }
}

// MARK: - Recorder

struct SnapshotRecorderTests {
    func stats(avg: UInt64, peak: UInt64, apps: [(String, UInt64)] = []) -> MemoryStats {
        MemoryStats(windowStart: nil, windowEnd: nil, totalBytes: 16 << 30, avgUsedBytes: avg, peakUsedBytes: peak, timeline: [],
                    topGroups: apps.map { GroupMemoryStat(id: $0.0, displayName: $0.0, bundleID: nil, avgFootprintBytes: $0.1, peakFootprintBytes: $0.1) })
    }

    func entry(_ date: Date, bytes: Int64, success: Bool = true) -> CleanLogEntry {
        CleanLogEntry(timestamp: date, targetID: "npm_cache", paths: [], method: .trash, bytesEstimated: bytes,
                      bytesReclaimed: bytes, success: success, error: nil)
    }

    @Test func oneRecordPerDayAtMostHourly() async throws {
        let mem = MemoryDirectory()
        let clock = MutableClock(local(2026, 5, 4, 9))
        let recorder = SnapshotRecorder(store: FileSnapshotStore(storage: mem), clock: clock, calendar: calendar())
        #expect(await recorder.record(.init(freeBytes: 10)) != nil)
        clock.advance(600)
        #expect(await recorder.record(.init(freeBytes: 11)) == nil)
        clock.advance(3000)
        let s = await recorder.record(.init(freeBytes: 12))
        #expect(s?.freeBytes == 12)
        #expect(mem.files.count == 1)
        clock.set(local(2026, 5, 5, 0, 5))
        #expect(await recorder.record(.init(freeBytes: 13))?.day == day("2026-05-05"))
        #expect(mem.files.count == 2)
    }

    @Test func forcedWritesBypassRateLimitAndPressureAccumulates() async throws {
        let clock = MutableClock(local(2026, 5, 4, 9))
        let recorder = SnapshotRecorder(store: FileSnapshotStore(storage: MemoryDirectory()), clock: clock, calendar: calendar())
        await recorder.record(.init(newPressureEvents: 2))
        clock.advance(60)
        #expect(await recorder.record(.init(newPressureEvents: 1)) == nil)
        clock.advance(60)
        let s = await recorder.record(.init(newPressureEvents: 0), force: true)
        #expect(s?.pressureEvents == 3)
    }

    @Test func memoryAveragesAreWeightedAndPeaksKept() async throws {
        let clock = MutableClock(local(2026, 5, 4, 9))
        let recorder = SnapshotRecorder(store: FileSnapshotStore(storage: MemoryDirectory()), clock: clock, calendar: calendar())
        await recorder.record(.init(memory: stats(avg: 4_000, peak: 9_000, apps: [("Slack", 100)])))
        clock.advance(3700)
        let s = try #require(await recorder.record(.init(memory: stats(avg: 8_000, peak: 5_000, apps: [("Slack", 300), ("Xcode", 50)]))))
        #expect(s.avgMemoryBytes == 6_000)
        #expect(s.peakMemoryBytes == 9_000)
        #expect(s.topApps.first { $0.id == "Slack" }?.avgBytes == 200)
        #expect(s.topApps.first { $0.id == "Slack" }?.peakBytes == 300)
        #expect(s.topApps.contains { $0.id == "Xcode" })
    }

    @Test func cleanBytesCountOnlyTodaySuccesses() async throws {
        let clock = MutableClock(local(2026, 5, 4, 15))
        let recorder = SnapshotRecorder(store: FileSnapshotStore(storage: MemoryDirectory()), clock: clock, calendar: calendar())
        let s = await recorder.record(.init(cleanEntries: [
            entry(local(2026, 5, 4, 10), bytes: 5), entry(local(2026, 5, 4, 11), bytes: 7),
            entry(local(2026, 5, 3, 23), bytes: 100), entry(local(2026, 5, 4, 12), bytes: 50, success: false),
            entry(local(2026, 5, 4, 12), bytes: Int64.max), entry(local(2026, 5, 4, 12), bytes: -10),
        ]))
        #expect(s?.cleanCount == 4)
        #expect(s?.bytesReclaimed == Int64.max) // saturates instead of overflowing
    }

    @Test func clockJumpsNeitherCrashNorStall() async throws {
        let mem = MemoryDirectory()
        let clock = MutableClock(local(2026, 5, 4, 9))
        let recorder = SnapshotRecorder(store: FileSnapshotStore(storage: mem), clock: clock, calendar: calendar())
        await recorder.record(.init(freeBytes: 1))
        clock.set(local(2025, 5, 4, 9))         // back a year
        #expect(await recorder.record(.init(freeBytes: 2)) != nil)
        clock.set(local(2036, 5, 4, 9))         // forward ten
        #expect(await recorder.record(.init(freeBytes: 3)) != nil)
        // One write under a far-future clock must not prune real history (ADR 038).
        #expect(mem.files.keys.sorted() == ["day-2025-05-04.json", "day-2026-05-04.json", "day-2036-05-04.json"])
        clock.set(local(2026, 5, 4, 10))        // back again: the earlier same-day record is merged, no crash
        #expect(await recorder.record(.init(freeBytes: 4)) != nil)
    }
}

// MARK: - Report composer

struct ReportComposerTests {
    let end = day("2026-05-10")

    func week(_ build: (Int) -> DailySnapshot?) -> [DailySnapshot] {
        (0..<7).compactMap { build($0) }
    }

    func ids(_ r: WeeklyReport) -> [String] { r.insights.map(\.id) }

    @Test func periodIsSevenDaysInclusive() {
        let p = ReportComposer.period(endingOn: end)
        #expect(p.start.description == "2026-05-04" && p.end == end)
    }

    @Test func emptyHistoryIsNothingNotable() {
        let r = ReportComposer.compose(current: [], previous: [], endingOn: end)
        #expect(ids(r) == ["nothing_notable"])
        #expect(r.summary.daysRecorded == 0 && r.freeSpace.isEmpty)
    }

    @Test func oneDayHistoryDoesNotInventTrends() {
        let r = ReportComposer.compose(current: [snap("2026-05-10", free: 50 * GB)], previous: [], endingOn: end)
        #expect(!ids(r).contains("free_space_drop"))
        #expect(r.freeSpace.count == 1)
    }

    @Test func freeSpaceDrop() {
        let current = week { i in snap(day("2026-05-04").adding(days: i).description, free: (100 - Int64(i) * 2) * GB) }
        let r = ReportComposer.compose(current: current, previous: [], endingOn: end)
        #expect(ids(r).contains("free_space_drop"))
        #expect(r.insights.first { $0.id == "free_space_drop" }?.severity == .warning)
        #expect(r.summary.freeStart == 100 * GB && r.summary.freeEnd == 88 * GB)
    }

    @Test func categoryGrowthAndSafeReclaimable() {
        let r = ReportComposer.compose(current: [
            snap("2026-05-04", cats: ["javascript": 1 * GB, "docker": 5 * GB]),
            snap("2026-05-10", cats: ["javascript": 7 * GB, "docker": 5 * GB], safe: 9 * GB),
        ], previous: [], endingOn: end)
        #expect(ids(r).contains("category_growth:javascript"))
        #expect(!ids(r).contains("category_growth:docker"))
        #expect(ids(r).contains("safe_reclaimable"))
        #expect(r.categories.first { $0.category == "javascript" } == CategoryChange(category: "javascript", start: 1 * GB, end: 7 * GB))
    }

    @Test func longRunningAppPressureAndReclaimed() {
        let slack = AppUsage(id: "slack", name: "Slack", bundleID: nil, avgBytes: 2 * GB, peakBytes: 3 * GB)
        let current = week { i in snap(day("2026-05-04").adding(days: i).description, reclaimed: i == 3 ? 4 * GB : 0,
                                       pressure: 1, apps: i < 6 ? [slack] : []) }
        let r = ReportComposer.compose(current: current, previous: [snap("2026-05-01", reclaimed: 1 * GB)], endingOn: end)
        #expect(ids(r).contains("long_running_app:slack"))
        #expect(ids(r).contains("memory_pressure"))
        #expect(ids(r).contains("bytes_reclaimed"))
        #expect(!ids(r).contains("nothing_notable"))
        #expect(r.summary.bytesReclaimed == 4 * GB && r.summary.previousBytesReclaimed == 1 * GB)
        #expect(r.topApps.first?.days == 6)
        // Highest severity first.
        #expect(r.insights.map(\.severity) == r.insights.map(\.severity).sorted(by: >))
    }

    @Test func gapsAreNotFilled() {
        let r = ReportComposer.compose(current: [snap("2026-05-04", free: 10), snap("2026-05-09", free: 20)], previous: [], endingOn: end)
        #expect(r.freeSpace.map(\.day.description) == ["2026-05-04", "2026-05-09"])
    }

    @Test func flappingValuesProduceNoDuplicateInsights() {
        let current = week { i in snap(day("2026-05-04").adding(days: i).description,
                                       free: (i.isMultiple(of: 2) ? 100 : 10) * GB, cats: ["javascript": (i.isMultiple(of: 2) ? 1 : 9) * GB]) }
        let r = ReportComposer.compose(current: current + current, previous: [], endingOn: end)
        #expect(Set(ids(r)).count == ids(r).count)
    }

    @Test func outOfPeriodAndHostileValuesIgnored() {
        var evil = snap("2026-05-05", free: 10 * GB)
        evil.topApps = [AppUsage(id: "x", name: "\u{202E}gnp.exe\n" + String(repeating: "A", count: 10_000), bundleID: nil,
                                 avgBytes: Int64.max, peakBytes: -1)]
        evil.bytesReclaimed = Int64.max
        let r = ReportComposer.compose(current: [snap("2020-01-01", free: 1), evil, snap("2026-05-06", reclaimed: Int64.max)],
                                       previous: [], endingOn: end)
        #expect(r.freeSpace.map(\.day.description) == ["2026-05-05"])
        #expect(r.summary.bytesReclaimed == Int64.max)
        #expect(r.insights.allSatisfy { !$0.title.contains("\u{202E}") && !$0.detail.contains("\n") && $0.title.utf8.count < 600 })
        #expect(r.insights.count <= ReportComposer.maxInsights)
    }

    @Test func seededFourteenDayFixtureProducesExpectedReport() {
        var rng = SeededRandom(seed: 42)
        let all: [DailySnapshot] = (0..<14).map { i in
            let d = day("2026-04-27").adding(days: i)
            var s = snap(d.description, free: 200 * GB - Int64(i) * GB - Int64(rng.next() % 100_000_000),
                         reclaimed: i == 10 ? 6 * GB : 0, cats: ["javascript": Int64(i) * GB / 2, "xcode": 3 * GB],
                         safe: Int64(i) * GB, pressure: i >= 7 && i.isMultiple(of: 3) ? 2 : 0,
                         apps: [AppUsage(id: "chrome", name: "Chrome", bundleID: nil, avgBytes: 3 * GB, peakBytes: 4 * GB)],
                         avgMem: 9 * GB, peakMem: 14 * GB)
            s.cleanCount = i == 10 ? 3 : 0
            return s
        }
        let r = ReportComposer.compose(current: Array(all[7...]), previous: Array(all[..<7]), endingOn: day("2026-05-10"))
        #expect(r.start.description == "2026-05-04")
        #expect(r.summary.daysRecorded == 7 && r.summary.cleanCount == 3 && r.summary.bytesReclaimed == 6 * GB)
        #expect(r.summary.pressureEvents == 4) // days 9 and 12, two each
        #expect(Set(ids(r)) == ["free_space_drop", "category_growth:javascript", "safe_reclaimable", "long_running_app:chrome",
                                "memory_pressure", "bytes_reclaimed"])
        #expect(r.memoryPeak.count == 7)
    }

    @Test func reportIsJSONSerializable() throws {
        let r = ReportComposer.compose(current: [snap("2026-05-10", free: 1)], previous: [], endingOn: end)
        let data = try JSONEncoder().encode(r)
        #expect(try JSONDecoder().decode(WeeklyReport.self, from: data) == r)
    }
}

struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E3779B97F4A7C15 | 1 }
    mutating func next() -> UInt64 {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17
        return state
    }
}

// MARK: - Greeting content

struct GreetingComposerTests {
    let cal = calendar()

    @Test func morningLinesWithDelta() {
        let c = GreetingComposer.compose(.init(now: local(2026, 5, 4, 8), freeBytes: 212 * GB, yesterdayFreeBytes: 215 * GB,
                                               topAppName: "Slack", topAppBytes: 1_932_735_283, safeReclaimableBytes: 14 * GB), calendar: cal)
        #expect(c.salutation == "Good morning.")
        #expect(c.lines.count == 3)
        #expect(c.lines[0].contains("212 GB free") && c.lines[0].contains("since yesterday"))
        #expect(c.lines[1].hasPrefix("Slack is using"))
        #expect(c.hasSafeReclaimable)
    }

    @Test func timeOfDayAndMissingData() {
        #expect(GreetingComposer.compose(.init(now: local(2026, 5, 4, 14)), calendar: cal).salutation == "Good afternoon.")
        #expect(GreetingComposer.compose(.init(now: local(2026, 5, 4, 20)), calendar: cal).salutation == "Good evening.")
        let bare = GreetingComposer.compose(.init(now: local(2026, 5, 4, 3)), calendar: cal)
        #expect(bare.salutation == "Hello." && bare.lines.isEmpty && !bare.hasSafeReclaimable)
    }

    @Test func thermalLineOnlyWhenElevated() {
        #expect(GreetingComposer.compose(.init(now: local(2026, 5, 4, 9), thermalLevel: 0), calendar: cal).lines.isEmpty)
        #expect(GreetingComposer.compose(.init(now: local(2026, 5, 4, 9), thermalLevel: 2), calendar: cal).lines.count == 1)
    }

    @Test func hostileAppNamesRenderInert() {
        let c = GreetingComposer.compose(.init(now: local(2026, 5, 4, 9), topAppName: "\u{202E}kcals\n\u{0007}" + String(repeating: "x", count: 50_000),
                                               topAppBytes: UInt64.max), calendar: cal)
        #expect(c.lines.allSatisfy { !$0.contains("\u{202E}") && !$0.contains("\n") && $0.utf8.count < 400 })
    }

    @Test func negativeOrAbsurdNumbersAreHidden() {
        let c = GreetingComposer.compose(.init(now: local(2026, 5, 4, 9), freeBytes: -1, yesterdayFreeBytes: Int64.max,
                                               safeReclaimableBytes: -5), calendar: cal)
        #expect(c.lines.isEmpty && !c.hasSafeReclaimable)
    }
}
