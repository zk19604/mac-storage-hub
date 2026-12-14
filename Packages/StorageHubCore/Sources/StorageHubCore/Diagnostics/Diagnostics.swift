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

/// Removes paths, personal names, emails and anything key-shaped. Errs towards over-redaction:
/// a diagnostics report is pasted into public issues.
public enum Redactor {
    private static let patterns: [(NSRegularExpression, String)] = [
        // Emails.
        (#"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, "<email>"),
        // Known token shapes, then any long opaque run (hex, base64-ish).
        (#"\b(sk-ant-[A-Za-z0-9_-]+|sk-[A-Za-z0-9_-]{20,}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|xox[abposr]-[A-Za-z0-9-]{10,}|AKIA[A-Z0-9]{16}|AIza[A-Za-z0-9_-]{30,})"#, "<key>"),
        (#"[A-Za-z0-9_\-+/=]{24,}"#, "<token>"),
        // Absolute and home-relative paths, including ones with spaces up to the next separator-ish character.
        (#"(~|/)(?:[^\s:;,"'()<>\[\]{}]+)(?:/[^\s:;,"'()<>\[\]{}]*)*"#, "<path>"),
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

    public static func redact(_ text: String, context: RedactionContext) -> String {
        var s = text
        // Literal identity first (case-insensitive), longest first so the home path goes before the user name.
        let literals = [context.home, context.fullName ?? "", context.userName]
            + (context.fullName ?? "").split(separator: " ").map(String.init).filter { $0.count >= 3 }
        for literal in literals.filter({ $0.count >= 2 }).sorted(by: { $0.count > $1.count }) {
            s = s.replacingOccurrences(of: literal, with: "<user>", options: [.caseInsensitive, .literal])
        }
        for (regex, replacement) in patterns {
            s = regex.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: replacement)
        }
        return s
    }
}

public enum DiagnosticsReport {
    public static let maxBytes = 16_384
    static let maxErrors = 20
    static let maxLine = 300

    public static func render(_ input: DiagnosticsInput, context: RedactionContext) -> String {
        func clean(_ s: String) -> String {
            let flat = s.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
            return Bounded.string(DisplayText.escaped(Redactor.redact(flat, context: context)), maxLine)
        }
        var lines = ["StorageHub diagnostics (paths, names, emails and keys redacted)",
                     "version: \(clean(input.appVersion)) (\(clean(input.build)))",
                     "os: \(clean(input.osVersion)) · \(clean(input.architecture))", "", "flags:"]
        lines += input.flags.sorted { $0.key < $1.key }.prefix(64).map { "  \(clean($0.key)): \(clean($0.value))" }
        lines += ["", "permissions:"]
        lines += input.permissions.sorted { $0.key < $1.key }.prefix(32).map { "  \(clean($0.key)): \(clean($0.value))" }
        lines += ["", "recent errors (\(min(input.recentErrors.count, maxErrors)) of \(input.recentErrors.count)):"]
        lines += input.recentErrors.prefix(maxErrors).map { "  - " + clean($0) }
        var out = ""
        for line in lines {
            guard out.utf8.count + line.utf8.count + 1 <= maxBytes else { break }
            out += line + "\n"
        }
        return out
    }
}
