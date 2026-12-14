import Foundation

public struct DiagnosticsInput: Sendable {
    public var appVersion: String
    public var build: String
    public var osVersion: String
    public var architecture: String
    public var flags: [String: String]
    public var permissions: [String: String]
    public var recentErrors: [String]
    public init(appVersion: String, build: String, osVersion: String, architecture: String,
                flags: [String: String] = [:], permissions: [String: String] = [:], recentErrors: [String] = []) {
        self.appVersion = appVersion; self.build = build; self.osVersion = osVersion; self.architecture = architecture
        self.flags = flags; self.permissions = permissions; self.recentErrors = recentErrors
    }
}

/// Identity of the person whose data must not leak into a diagnostics report.
public struct RedactionContext: Sendable {
    public var home: String
    public var userName: String
    public var fullName: String?
    public init(home: String, userName: String, fullName: String? = nil) {
        self.home = home; self.userName = userName; self.fullName = fullName
    }
}

public enum Redactor {
    public static func redact(_ text: String, context: RedactionContext) -> String { text } // stub
}

public enum DiagnosticsReport {
    public static func render(_ input: DiagnosticsInput, context: RedactionContext) -> String { "" } // stub
}
