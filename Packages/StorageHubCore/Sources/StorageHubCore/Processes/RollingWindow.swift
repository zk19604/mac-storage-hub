import Foundation

/// Fixed-size time buckets over a sliding window. Memory stays constant whatever the sampling rate,
/// and averages weight every bucket equally, so minutes sampled every 3 s (window open) don't
/// drown out minutes sampled once (window closed).
public struct RollingWindow: Sendable, Equatable {
    public struct Bucket: Sendable, Equatable {
        public let start: Date
        public var sum: Double
        public var count: Int
        public var peak: Double
        public var mean: Double { count > 0 ? sum / Double(count) : 0 }
    }

    public let duration: TimeInterval
    public let bucketWidth: TimeInterval
    public private(set) var buckets: [Bucket] = []

    public init(duration: TimeInterval = 3600, bucketWidth: TimeInterval = 60) {
        self.duration = max(bucketWidth, duration)
        self.bucketWidth = max(1, bucketWidth)
    }

    public var isEmpty: Bool { buckets.isEmpty }

    public mutating func add(_ value: Double, at date: Date) {
        let start = Date(timeIntervalSince1970: (date.timeIntervalSince1970 / bucketWidth).rounded(.down) * bucketWidth)
        if let last = buckets.last, last.start == start {
            buckets[buckets.count - 1].sum += value
            buckets[buckets.count - 1].count += 1
            buckets[buckets.count - 1].peak = max(last.peak, value)
        } else if buckets.last.map({ start > $0.start }) ?? true {
            buckets.append(Bucket(start: start, sum: value, count: 1, peak: value))
        }
        // Samples older than the newest bucket (clock went backwards) are dropped rather than reordered.
        trim(now: date)
    }

    public mutating func trim(now: Date) {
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
        return recent.reduce(0) { $0 + $1.mean } / Double(recent.count)
    }

    public var peak: Double { buckets.map(\.peak).max() ?? 0 }
}
