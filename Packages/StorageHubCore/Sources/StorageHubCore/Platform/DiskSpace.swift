import Foundation

public struct DiskSpace: Sendable, Equatable {
    public let totalBytes: Int64
    /// "Important usage" capacity: includes purgeable space, matches what Finder reports as available.
    public let availableBytes: Int64

    public init(totalBytes: Int64, availableBytes: Int64) {
        self.totalBytes = totalBytes
        self.availableBytes = availableBytes
    }

    public var usedBytes: Int64 { max(0, totalBytes - availableBytes) }

    public var usedFraction: Double {
        totalBytes > 0 ? min(1, Double(usedBytes) / Double(totalBytes)) : 0
    }
}

public enum DiskSpaceError: Error, Equatable {
    case unavailable
}

public protocol DiskSpaceService: Sendable {
    func current() throws -> DiskSpace
}

public struct VolumeDiskSpaceService: DiskSpaceService {
    private let volume: URL

    public init(volume: URL = URL(fileURLWithPath: "/")) {
        self.volume = volume
    }

    public func current() throws -> DiskSpace {
        let values = try volume.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeTotalCapacityKey,
        ])
        guard let available = values.volumeAvailableCapacityForImportantUsage,
              let total = values.volumeTotalCapacity else {
            throw DiskSpaceError.unavailable
        }
        return DiskSpace(totalBytes: Int64(total), availableBytes: available)
    }
}

public enum ByteFormat {
    /// Matches Finder (decimal units), e.g. "42 GB".
    public static func string(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    /// Binary units, matching Activity Monitor's Memory column (its "GB" is GiB).
    public static func memory(_ bytes: UInt64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .memory
        return formatter.string(fromByteCount: Int64(clamping: bytes))
    }
}
