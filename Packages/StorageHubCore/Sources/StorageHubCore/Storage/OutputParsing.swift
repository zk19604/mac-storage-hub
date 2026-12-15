import Foundation

public struct ParsedOutput: Sendable, Equatable {
    public var bytes: Int64?
    public var paths: [URL] = []
    public var detail: String?
}

extension OutputParser {
    /// Returns nil when the output isn't in the expected shape.
    public func parse(_ stdout: String, now: Date = Date()) -> ParsedOutput? {
        guard stdout.utf8.count <= 1_048_576 else { return nil }
        switch self {
        case .firstLinePath:
            guard let line = stdout.split(whereSeparator: \.isNewline)
                .map({ $0.trimmingCharacters(in: .whitespaces) })
                .first(where: { !$0.isEmpty }) else { return nil }
            let path = (line as NSString).expandingTildeInPath
            guard path.hasPrefix("/") else { return nil }
            return ParsedOutput(paths: [URL(fileURLWithPath: path)])

        case .dockerReclaimable(let resource):
            return DockerDF.reclaimable(resource, from: stdout)

        case .localSnapshots:
            // Lines look like "com.apple.TimeMachine.2026-01-01-120000.local".
            let count = stdout.split(whereSeparator: \.isNewline)
                .filter { $0.contains("com.apple.TimeMachine") }.count
            return ParsedOutput(bytes: nil, detail: count == 1 ? "1 local snapshot" : "\(count) local snapshots")

        case .simctlUnavailableDevices(let root):
            guard let data = stdout.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let runtimes = json["devices"] as? [String: [[String: Any]]] else { return nil }
            let udids = runtimes.values.flatMap { $0 }.compactMap { $0["udid"] as? String }
            // UDIDs become path components; reject anything that isn't a plain identifier.
            let safe = Set(udids.filter { value in
                !value.isEmpty && value.utf8.count <= 128 && value.utf8.allSatisfy {
                    (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45
                }
            })
            return ParsedOutput(paths: safe.sorted().map { root.appendingPathComponent($0) })
        case .simctlRuntimes(let days):
            return SimulatorRuntimes.unused(forDays: days, from: stdout, now: now)
        }
    }
}

public enum DockerDF {
    /// Parses `docker system df --format '{{json .}}'` (one JSON object per line).
    public static func reclaimable(_ resource: DockerResource, from output: String) -> ParsedOutput? {
        guard output.utf8.count <= 1_048_576 else { return nil }
        var found: ParsedOutput?
        for line in output.split(whereSeparator: \.isNewline) {
            guard let data = line.data(using: .utf8),
                  let row = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  (row["Type"] as? String) == resource.rawValue else { continue }
            let text = row["Reclaimable"] as? String ?? row["Size"] as? String ?? ""
            guard let bytes = parseSize(text) else { return nil }
            found = ParsedOutput(bytes: bytes)
            if resource == .volumes, let total = row["TotalCount"] as? String {
                found?.detail = "\(total) volumes. Never cleaned automatically."
            }
        }
        return found
    }

    /// Docker prints decimal units: "1.2GB", "800MB (66%)", "12.5kB", "0B".
    public static func parseSize(_ text: String) -> Int64? {
        let token = text.split(separator: " ").first.map(String.init) ?? ""
        let units: [(String, Double)] = [
            ("TB", 1e12), ("GB", 1e9), ("MB", 1e6), ("kB", 1e3), ("KB", 1e3), ("B", 1),
        ]
        for (suffix, factor) in units where token.hasSuffix(suffix) {
            guard let value = Double(token.dropLast(suffix.count)) else { return nil }
            let bytes = value * factor
            guard bytes.isFinite, bytes >= 0, bytes <= 1_125_899_906_842_624 else { return nil }
            return Int64(bytes)
        }
        return nil
    }
}

public enum SimulatorRuntimes {
    /// Parses `xcrun simctl runtime list -j`. Counts what `simctl runtime delete --notUsedSinceDays <days>`
    /// removes: deletable runtimes last used more than `days` ago. Never-used runtimes aren't counted (simctl's
    /// rule for them isn't documented), so the estimate can only be low, never high.
    public static func unused(forDays days: Int, from output: String, now: Date) -> ParsedOutput? {
        guard let data = output.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let cutoff = now.addingTimeInterval(-TimeInterval(max(1, days)) * 86_400)
        let iso = ISO8601DateFormatter()
        var total: Int64 = 0
        var names: [String] = []
        for value in json.values.prefix(200) {
            // A runtime simctl is already deleting ("Deleting") is space that's on its way out, not reclaimable.
            guard let runtime = value as? [String: Any], runtime["deletable"] as? Bool == true,
                  (runtime["state"] as? String).map({ $0 == "Ready" }) ?? true,
                  let used = (runtime["lastUsedAt"] as? String).flatMap(iso.date(from:)), used < cutoff else { continue }
            let size = (runtime["sizeBytes"] as? NSNumber)?.int64Value ?? 0
            total += min(max(0, size), 1 << 40)
            names.append(label(runtime))
        }
        let detail = names.isEmpty ? nil : Bounded.string(names.sorted().joined(separator: ", "), 200)
        return ParsedOutput(bytes: total, detail: detail)
    }

    /// "iOS 26.5" from `com.apple.CoreSimulator.SimRuntime.iOS-26-5` and `version`. Tool output: escaped, bounded.
    static func label(_ runtime: [String: Any]) -> String {
        let identifier = runtime["runtimeIdentifier"] as? String ?? ""
        let platform = identifier.split(separator: ".").last.map { String($0.split(separator: "-").first ?? "") } ?? ""
        let version = runtime["version"] as? String ?? "?"
        return Bounded.string(DisplayText.escaped(platform.isEmpty ? version : "\(platform) \(version)"), 40)
    }
}
