import Foundation

/// A local calendar day, `YYYY-MM-DD`. File names are built only from this type.
public struct DayKey: Hashable, Comparable, Codable, Sendable, CustomStringConvertible {
    public let year: Int
    public let month: Int
    public let day: Int

    private static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 0)!
        return c
    }()

    public init?(year: Int, month: Int, day: Int) {
        guard (1900...9999).contains(year), (1...12).contains(month), (1...31).contains(day),
              let date = Self.utc.date(from: DateComponents(year: year, month: month, day: day)),
              Self.utc.component(.day, from: date) == day, Self.utc.component(.month, from: date) == month else { return nil }
        self.year = year; self.month = month; self.day = day
    }

    /// Strict `YYYY-MM-DD`, ASCII digits only.
    public init?(_ string: String) {
        let bytes = Array(string.utf8)
        guard bytes.count == 10, bytes[4] == 0x2D, bytes[7] == 0x2D else { return nil }
        func number(_ range: Range<Int>) -> Int? {
            var value = 0
            for i in range { guard (0x30...0x39).contains(bytes[i]) else { return nil }; value = value * 10 + Int(bytes[i] - 0x30) }
            return value
        }
        guard let y = number(0..<4), let m = number(5..<7), let d = number(8..<10) else { return nil }
        self.init(year: y, month: m, day: d)
    }

    public init(date: Date, calendar: Calendar) {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        if let y = c.year, let m = c.month, let d = c.day, let key = DayKey(year: y, month: m, day: d) {
            self = key
        } else {
            // Outside 1900...9999: clamp rather than crash; such clocks are broken anyway.
            self = (c.year ?? 1900) < 1900 ? DayKey(year: 1900, month: 1, day: 1)! : DayKey(year: 9999, month: 12, day: 31)!
        }
    }

    public var description: String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    private var date: Date { Self.utc.date(from: DateComponents(year: year, month: month, day: day))! }

    /// Days since 1970-01-01.
    public var ordinal: Int { Int((date.timeIntervalSince1970 / 86400).rounded(.down)) }

    public func adding(days: Int) -> DayKey {
        let shifted = Self.utc.date(byAdding: .day, value: max(-4_000_000, min(4_000_000, days)), to: date) ?? date
        return DayKey(date: shifted, calendar: Self.utc)
    }

    public func days(to other: DayKey) -> Int { other.ordinal - ordinal }

    public var weekday: Int { Self.utc.component(.weekday, from: date) }

    public static func < (lhs: DayKey, rhs: DayKey) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let key = DayKey(raw) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid day"))
        }
        self = key
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(description)
    }
}

public struct AppUsage: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var bundleID: String?
    public var avgBytes: Int64
    public var peakBytes: Int64

    public init(id: String, name: String, bundleID: String?, avgBytes: Int64, peakBytes: Int64) {
        self.id = Bounded.string(id, 1024)
        self.name = Bounded.string(name, 256)
        self.bundleID = bundleID.map { Bounded.string($0, 256) }
        self.avgBytes = Bounded.bytes(avgBytes) ?? 0
        self.peakBytes = Bounded.bytes(peakBytes) ?? 0
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(String.self, forKey: .id), name: (try? c.decode(String.self, forKey: .name)) ?? "",
                  bundleID: try? c.decodeIfPresent(String.self, forKey: .bundleID),
                  avgBytes: (try? c.decode(Int64.self, forKey: .avgBytes)) ?? 0,
                  peakBytes: (try? c.decode(Int64.self, forKey: .peakBytes)) ?? 0)
    }
}

/// Limits applied to every value read from, or written to, history.
enum Bounded {
    /// 1 EB: larger byte counts are corrupt or hostile.
    static let maxBytes: Int64 = 1 << 60

    static func bytes(_ value: Int64?) -> Int64? {
        guard let value, value >= 0, value <= maxBytes else { return nil }
        return value
    }

    static func count(_ value: Int?, max: Int = 100_000) -> Int {
        guard let value, value > 0 else { return 0 }
        return Swift.min(value, max)
    }

    /// Truncates on a character boundary to at most `limit` UTF-8 bytes.
    static func string(_ value: String, _ limit: Int) -> String {
        guard value.utf8.count > limit else { return value }
        var result = "", used = 0
        for ch in value {
            let n = ch.utf8.count
            if used + n > limit { break }
            result.append(ch); used += n
        }
        return result
    }

    static func saturatingSum<S: Sequence>(_ values: S) -> Int64 where S.Element == Int64 {
        values.reduce(Int64(0)) { total, v in
            let (sum, overflow) = total.addingReportingOverflow(max(0, v))
            return overflow ? Int64.max : sum
        }
    }
}

/// Filled by Phase 4. Optional so older records stay readable.
public struct ThermalSummary: Codable, Sendable, Equatable {
    /// 0 nominal, 1 fair, 2 serious, 3 critical.
    public var maxLevel: Int
    public var elevatedSeconds: Int
    public var eventCount: Int

    public init(maxLevel: Int, elevatedSeconds: Int, eventCount: Int) {
        self.maxLevel = min(3, max(0, maxLevel))
        self.elevatedSeconds = Bounded.count(elevatedSeconds, max: 86_400 * 2)
        self.eventCount = Bounded.count(eventCount)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(maxLevel: (try? c.decode(Int.self, forKey: .maxLevel)) ?? 0,
                  elevatedSeconds: (try? c.decode(Int.self, forKey: .elevatedSeconds)) ?? 0,
                  eventCount: (try? c.decode(Int.self, forKey: .eventCount)) ?? 0)
    }
}

public struct SecuritySummary: Codable, Sendable, Equatable {
    public var newFindings: Int
    /// 0 info, 1 low, 2 medium, 3 high.
    public var highestSeverity: Int

    public init(newFindings: Int, highestSeverity: Int) {
        self.newFindings = Bounded.count(newFindings)
        self.highestSeverity = min(3, max(0, highestSeverity))
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(newFindings: (try? c.decode(Int.self, forKey: .newFindings)) ?? 0,
                  highestSeverity: (try? c.decode(Int.self, forKey: .highestSeverity)) ?? 0)
    }
}

/// One record per local day. Every field is optional or defaulted so old and newer files decode.
public struct DailySnapshot: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1
    public static let maxTopApps = 10
    public static let maxCategories = 32

    public var schemaVersion: Int
    public var day: DayKey
    public var updatedAt: Date
    public var freeBytes: Int64?
    public var totalBytes: Int64?
    /// Category raw value -> reclaimable bytes from the last scan.
    public var reclaimableByCategory: [String: Int64]
    public var safeReclaimableBytes: Int64?
    public var bytesReclaimed: Int64
    public var cleanCount: Int
    public var avgMemoryBytes: Int64?
    public var peakMemoryBytes: Int64?
    public var totalMemoryBytes: Int64?
    /// How many memory samples the averages are built from, so later merges weight correctly.
    public var memorySamples: Int
    public var pressureEvents: Int
    public var topApps: [AppUsage]
    public var thermal: ThermalSummary?
    public var security: SecuritySummary?

    public init(day: DayKey, updatedAt: Date) {
        schemaVersion = Self.currentSchemaVersion
        self.day = day
        self.updatedAt = updatedAt
        reclaimableByCategory = [:]
        bytesReclaimed = 0
        cleanCount = 0
        memorySamples = 0
        pressureEvents = 0
        topApps = []
    }

    /// Clamps every field to sane bounds. Applied on decode and before encode.
    public func sanitized() -> DailySnapshot {
        var s = self
        s.schemaVersion = max(0, min(schemaVersion, 1_000))
        s.freeBytes = Bounded.bytes(freeBytes)
        s.totalBytes = Bounded.bytes(totalBytes)
        s.safeReclaimableBytes = Bounded.bytes(safeReclaimableBytes)
        s.avgMemoryBytes = Bounded.bytes(avgMemoryBytes)
        s.peakMemoryBytes = Bounded.bytes(peakMemoryBytes)
        s.totalMemoryBytes = Bounded.bytes(totalMemoryBytes)
        s.bytesReclaimed = Bounded.bytes(bytesReclaimed) ?? (bytesReclaimed > 0 ? Int64.max : 0)
        s.cleanCount = Bounded.count(cleanCount)
        s.memorySamples = Bounded.count(memorySamples, max: 1_000_000)
        s.pressureEvents = Bounded.count(pressureEvents)
        var categories: [String: Int64] = [:]
        for key in reclaimableByCategory.keys.sorted() where categories.count < Self.maxCategories {
            guard key.utf8.count <= 64, let value = Bounded.bytes(reclaimableByCategory[key]) else { continue }
            categories[key] = value
        }
        s.reclaimableByCategory = categories
        s.topApps = Array(topApps.prefix(Self.maxTopApps)).map {
            AppUsage(id: $0.id, name: $0.name, bundleID: $0.bundleID, avgBytes: $0.avgBytes, peakBytes: $0.peakBytes)
        }
        return s
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, day, updatedAt, freeBytes, totalBytes, reclaimableByCategory, safeReclaimableBytes, bytesReclaimed,
             cleanCount, avgMemoryBytes, peakMemoryBytes, totalMemoryBytes, memorySamples, pressureEvents, topApps, thermal, security
    }

    /// Tolerant: unknown keys ignored, missing or mistyped optional fields fall back, values clamped.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let day = try c.decode(DayKey.self, forKey: .day)
        self.init(day: day, updatedAt: (try? c.decode(Date.self, forKey: .updatedAt)) ?? .distantPast)
        schemaVersion = (try? c.decode(Int.self, forKey: .schemaVersion)) ?? 0
        freeBytes = try? c.decode(Int64.self, forKey: .freeBytes)
        totalBytes = try? c.decode(Int64.self, forKey: .totalBytes)
        reclaimableByCategory = (try? c.decode([String: Int64].self, forKey: .reclaimableByCategory)) ?? [:]
        safeReclaimableBytes = try? c.decode(Int64.self, forKey: .safeReclaimableBytes)
        bytesReclaimed = (try? c.decode(Int64.self, forKey: .bytesReclaimed)) ?? 0
        cleanCount = (try? c.decode(Int.self, forKey: .cleanCount)) ?? 0
        avgMemoryBytes = try? c.decode(Int64.self, forKey: .avgMemoryBytes)
        peakMemoryBytes = try? c.decode(Int64.self, forKey: .peakMemoryBytes)
        totalMemoryBytes = try? c.decode(Int64.self, forKey: .totalMemoryBytes)
        memorySamples = (try? c.decode(Int.self, forKey: .memorySamples)) ?? 0
        pressureEvents = (try? c.decode(Int.self, forKey: .pressureEvents)) ?? 0
        topApps = (try? c.decode(LossyArray<AppUsage>.self, forKey: .topApps).items) ?? []
        thermal = try? c.decodeIfPresent(ThermalSummary.self, forKey: .thermal)
        security = try? c.decodeIfPresent(SecuritySummary.self, forKey: .security)
        self = sanitized()
    }
}

/// Decodes what it can, stopping after a fixed number of elements.
struct LossyArray<Element: Decodable>: Decodable {
    var items: [Element] = []
    private struct Skip: Decodable { init(from decoder: Decoder) {} }
    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        while !c.isAtEnd, items.count < 64 {
            if let item = try? c.decode(Element.self) { items.append(item) } else if (try? c.decode(Skip.self)) == nil { break }
        }
    }
}
