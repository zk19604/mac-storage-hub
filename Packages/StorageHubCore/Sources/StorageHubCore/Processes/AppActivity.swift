import Foundation

public enum ActivationPolicy: String, Codable, Sendable {
    /// Dock icon and menu bar: a normal GUI app.
    case regular
    /// Menu bar or UI element app, no Dock icon.
    case accessory
    /// Background-only (helpers, agents).
    case prohibited
}

/// What the window server knows about a running app. Built from `NSRunningApplication` in the app layer.
public struct AppActivity: Codable, Sendable, Equatable {
    public let pid: Int32
    public let bundleID: String?
    public let name: String
    /// The `.app` bundle path, used to match processes to apps.
    public let bundlePath: String?
    public let launchDate: Date?
    public let isFrontmost: Bool
    public let policy: ActivationPolicy
    /// Last time this app became frontmost while we were watching. Nil if never seen frontmost.
    public let lastActivated: Date?

    public init(pid: Int32, bundleID: String?, name: String, bundlePath: String?, launchDate: Date?,
                isFrontmost: Bool = false, policy: ActivationPolicy = .regular, lastActivated: Date? = nil) {
        self.pid = pid
        self.bundleID = bundleID
        self.name = name
        self.bundlePath = bundlePath
        self.launchDate = launchDate
        self.isFrontmost = isFrontmost
        self.policy = policy
        self.lastActivated = lastActivated
    }
}

public protocol AppActivityProvider: Sendable {
    func runningApps() -> [AppActivity]
    /// When frontmost tracking began. "Unused since" can't be known before this, so it bounds the claim.
    var trackingSince: Date { get }
}

public struct NoAppActivity: AppActivityProvider {
    public let trackingSince: Date
    public init(trackingSince: Date = Date()) { self.trackingSince = trackingSince }
    public func runningApps() -> [AppActivity] { [] }
}
