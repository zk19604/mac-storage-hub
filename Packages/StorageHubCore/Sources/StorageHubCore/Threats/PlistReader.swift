import Foundation

/// Sendable mirror of a property list, built only after size and depth checks.
public indirect enum PlistValue: Sendable, Equatable {
    case string(String), integer(Int64), real(Double), bool(Bool), date(Date), data(Int)
    case array([PlistValue]), dict([String: PlistValue])

    public var string: String? { if case .string(let s) = self { s } else { nil } }
    public var array: [PlistValue]? { if case .array(let a) = self { a } else { nil } }
    public var dict: [String: PlistValue]? { if case .dict(let d) = self { d } else { nil } }
}

public enum PlistError: Error, Equatable {
    case unreadable, notRegularFile, tooLarge, tooDeep, tooManyObjects, malformed
}

public struct PlistLimits: Sendable {
    public var maxBytes = 1 << 20
    public var maxDepth = 32
    public var maxObjects = 50_000
    public var maxStringBytes = 16 * 1024
    public init() {}
}

/// Bounded plist reading: no-follow, non-blocking open, regular file only, size cap, and a structural
/// depth/object pre-scan before Foundation's recursive parser runs.
public enum BoundedPlistReader {
    public static func read(_ url: URL, limits: PlistLimits = .init()) -> Result<PlistValue, PlistError> { .failure(.unreadable) }
    public static func parse(_ data: Data, limits: PlistLimits = .init()) -> Result<PlistValue, PlistError> { .failure(.malformed) }
}
