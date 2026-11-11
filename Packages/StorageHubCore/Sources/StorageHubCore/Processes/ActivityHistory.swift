import Foundation

/// Activity observations are convenience state, never termination authority.
public struct ActivityHistory: Sendable {
    public private(set) var lastUsed: [String: Date]
    private var frontmost: String?
    public init(saved: [String: Date] = [:], now: Date) {
        lastUsed = saved
        prune(now: now)
    }

    public mutating func activate(_ bundleID: String?, at date: Date) {
        guard ProcessNumbers.validDate(date) else { return }
        if let previous = frontmost { lastUsed[previous] = date }
        frontmost = bundleID.flatMap { Self.validID($0) ? $0 : nil }
        if let frontmost { lastUsed[frontmost] = date }
        prune(now: date)
    }

    private static func validID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 255 && !id.unicodeScalars.contains {
            $0.properties.generalCategory == .control || $0.properties.generalCategory == .format
        }
    }

    private mutating func prune(now: Date) {
        guard ProcessNumbers.validDate(now) else { lastUsed = [:]; return }
        lastUsed = lastUsed.filter { Self.validID($0.key) && ProcessNumbers.validDate($0.value) &&
            $0.value <= now && now.timeIntervalSince($0.value) < 30 * 86400 }
        if lastUsed.count > 512 {
            let keep = lastUsed.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(512)
            lastUsed = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
    }
}
