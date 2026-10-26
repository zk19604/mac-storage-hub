import Foundation

public enum FullDiskAccessStatus: Sendable, Equatable {
    case granted, denied
    /// None of the probe folders exist, so we can't tell.
    case unknown
}

public enum FullDiskAccess {
    public static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!

    /// macOS has no API for this. The usual trick is listing a TCC-protected folder and watching for a permission error.
    public static func check(fs: FileSystem, home: URL) -> FullDiskAccessStatus {
        let probes = ["Library/Safari", "Library/Mail", "Library/Messages"].map { home.appendingPathComponent($0) }
        var sawReadable = false
        for probe in probes {
            switch fs.readAccess(probe) {
            case .denied: return .denied
            case .readable: sawReadable = true
            case .missing: continue
            }
        }
        return sawReadable ? .granted : .unknown
    }
}
