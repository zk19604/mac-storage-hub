import Foundation

public enum DurationFormat {
    /// Two largest units, for table columns: "6d 4h", "3h 12m", "45m", "<1m".
    public static func compact(_ seconds: TimeInterval) -> String {
        let total = seconds.isFinite ? Int(min(Double(Int.max / 2), max(0, seconds))) : 0
        let days = total / 86_400, hours = total % 86_400 / 3600, minutes = total % 3600 / 60
        if days > 0 { return hours > 0 ? "\(days)d \(hours)h" : "\(days)d" }
        if hours > 0 { return minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h" }
        return minutes > 0 ? "\(minutes)m" : "<1m"
    }

    /// One unit in words, rounded down, for sentences: "6 days", "2 hours", "1 minute".
    public static func words(_ seconds: TimeInterval) -> String {
        let total = seconds.isFinite ? Int(min(Double(Int.max / 2), max(0, seconds))) : 0
        func unit(_ n: Int, _ name: String) -> String { "\(n) \(name)\(n == 1 ? "" : "s")" }
        if total >= 86_400 { return unit(total / 86_400, "day") }
        if total >= 3600 { return unit(total / 3600, "hour") }
        return unit(max(1, total / 60), "minute")
    }

    /// "2h ago", "just now".
    public static func ago(_ seconds: TimeInterval) -> String {
        seconds < 60 ? "just now" : "\(compact(seconds)) ago"
    }
}
