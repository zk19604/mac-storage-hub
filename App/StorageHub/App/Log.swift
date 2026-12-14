import Foundation
import os

/// One logger per area. Messages never include paths or names as public data: interpolations are
/// private by default in os.Logger, and nothing here marks them public.
enum Log {
    private static let subsystem = Bundle.main.bundleIdentifier ?? "com.storagehub.app"
    static let storage = Logger(subsystem: subsystem, category: "storage")
    static let memory = Logger(subsystem: subsystem, category: "memory")
    static let history = Logger(subsystem: subsystem, category: "history")
    static let security = Logger(subsystem: subsystem, category: "security")
    static let sensors = Logger(subsystem: subsystem, category: "sensors")
    static let update = Logger(subsystem: subsystem, category: "update")
}

/// The last few errors, for "Copy diagnostics". In memory only; redacted again when rendered.
@MainActor
enum RecentErrors {
    private(set) static var items: [String] = []
    static func record(_ message: String) {
        items.append(String(message.prefix(500)))
        if items.count > 20 { items.removeFirst(items.count - 20) }
    }
}
