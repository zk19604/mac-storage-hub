import Foundation

/// Fixed-size time buckets over a sliding window. Memory stays constant whatever the sampling rate,
/// and averages weight every bucket equally, so minutes sampled every 3 s (window open) don't
/// drown out minutes sampled once (window closed).
public struct RollingWindow: Sendable, Equatable {
    public struct Bucket: Sendable, Equatable {
        public let start: Date
        public var mean: Double
        public var sum: Double { mean * Double(count) }
        public var count: Int
        public var peak: Double
    }

    public let duration: TimeInterval
    public let bucketWidth: TimeInterval
    public private(set) var buckets: [Bucket] = []

    public init(duration: TimeInterval = 3600, bucketWidth: TimeInterval = 60) {
        let width = bucketWidth.isFinite ? min(3600, max(1, bucketWidth)) : 60
        self.bucketWidth = width
        self.duration = duration.isFinite ? min(86_400, max(width, duration)) : 3600
    }

    public var isEmpty: Bool { buckets.isEmpty }

    public mutating func add(_ value: Double, at date: Date) {
        guard value.isFinite, value >= 0, ProcessNumbers.validDate(date) else { return }
        let start = Date(timeIntervalSince1970: (date.timeIntervalSince1970 / bucketWidth).rounded(.down) * bucketWidth)
        if let last = buckets.last, last.start == start {
            let count = min(last.count, 1_000_000)
            buckets[buckets.count - 1].mean = last.mean + (value - last.mean) / Double(count + 1)
            buckets[buckets.count - 1].count = count + 1
            buckets[buckets.count - 1].peak = max(last.peak, value)
        } else if buckets.last.map({ start > $0.start }) ?? true {
            buckets.append(Bucket(start: start, mean: value, count: 1, peak: value))
        }
        // Samples older than the newest bucket (clock went backwards) are dropped rather than reordered.
        trim(now: date)
        let cap = min(1441, Int(ceil(duration / bucketWidth)) + 1)
        if buckets.count > cap { buckets.removeFirst(buckets.count - cap) }
    }

    public mutating func trim(now: Date) {
        guard ProcessNumbers.validDate(now) else { return }
        let cutoff = now.addingTimeInterval(-duration)
        if let firstKept = buckets.firstIndex(where: { $0.start.addingTimeInterval(bucketWidth) > cutoff }) {
            if firstKept > 0 { buckets.removeFirst(firstKept) }
        } else {
            buckets.removeAll()
        }
    }

    /// Mean of bucket means over the whole window.
    public var average: Double { average(since: .distantPast) }

    public func average(since date: Date) -> Double {
        let recent = buckets.filter { $0.start.addingTimeInterval(bucketWidth) > date }
        guard !recent.isEmpty else { return 0 }
        return recent.reduce(0) { $0 + $1.mean / Double(recent.count) }
    }

    public var peak: Double { buckets.map(\.peak).max() ?? 0 }
}
