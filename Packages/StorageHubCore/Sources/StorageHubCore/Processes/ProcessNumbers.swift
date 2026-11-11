import Foundation

/// Saturate counters instead of trapping at untrusted numeric boundaries.
enum ProcessNumbers {
    static func add(_ a: UInt64, _ b: UInt64) -> UInt64 {
        let (value, overflow) = a.addingReportingOverflow(b)
        return overflow ? .max : value
    }
    static func multiply(_ a: UInt64, _ b: UInt64) -> UInt64 {
        let (value, overflow) = a.multipliedReportingOverflow(by: b)
        return overflow ? .max : value
    }
    static func bytes(_ value: Double) -> UInt64 {
        guard value.isFinite, value > 0 else { return 0 }
        return value >= Double(UInt64.max) ? .max : UInt64(value)
    }
    static func validDate(_ date: Date) -> Bool { date.timeIntervalSince1970.isFinite }
}

/// Lexical validation only. This never authorizes a filesystem action or resolves a link.
enum ProcessPath {
    static func valid(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.utf8.contains(0) && path.utf8.count < 4096 &&
        !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." || $0.utf8.count > 255 })
    }
    static func normalized(_ path: String) -> String {
        path.precomposedStringWithCanonicalMapping.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
}
