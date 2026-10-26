import Foundation
import Testing
@testable import StorageHubCore

struct PathSafetyTests {
    let sandbox: TempDir
    let home: URL
    let safety: PathSafety

    init() throws {
        sandbox = try TempDir()
        home = try sandbox.dir("home")
        safety = PathSafety(home: home, fs: LocalFileSystem())
    }

    private func refuses(_ path: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(throws: PathSafetyError.self, sourceLocation: sourceLocation) { try safety.validate(path: path) }
    }

    @Test func allowsNormalCachePath() throws {
        let cache = try sandbox.dir("home/Library/Caches/com.example.app")
        let resolved = try safety.validate(cache)
        #expect(resolved.path == cache.path)
        _ = try safety.validate(sandbox.path("home/.npm/_cacache"))
        _ = try safety.validate(sandbox.path("home/Developer/app/node_modules"))
    }

    @Test func refusesHomeAndTopLevelFolders() throws {
        refuses(home.path)
        for name in ["Documents", "Desktop", "Downloads", "Pictures", "Movies", "Music", "Library", ".ssh", ".npm"] {
            refuses(sandbox.path("home/\(name)").path)
        }
        // Case-insensitive volumes: ~/documents is ~/Documents.
        refuses(sandbox.path("home/documents").path)
    }

    @Test func refusesDirectChildrenOfLibrary() {
        refuses(sandbox.path("home/Library/Caches").path)
        refuses(sandbox.path("home/Library/Application Support").path)
    }

    @Test func refusesProtectedLibrarySubtrees() {
        refuses(sandbox.path("home/Library/Keychains/login.keychain-db").path)
        refuses(sandbox.path("home/Library/Mobile Documents/com~apple~CloudDocs/x").path)
        refuses(sandbox.path("home/Library/Application Support/MobileSync/Backup/abc").path)
    }

    @Test func refusesSystemLocations() {
        for path in ["/", "/System", "/System/Library", "/Library", "/Applications", "/usr", "/bin", "/private", "/private/etc", "/Users"] {
            refuses(path)
        }
    }

    @Test func refusesEmptyAndRelativePaths() {
        #expect(throws: PathSafetyError.emptyPath) { try safety.validate(path: "") }
        #expect(throws: PathSafetyError.emptyPath) { try safety.validate(path: "   ") }
        #expect(throws: PathSafetyError.relativePath) { try safety.validate(path: "Library/Caches/foo") }
        #expect(throws: PathSafetyError.relativePath) { try safety.validate(path: "../etc") }
        #expect(throws: PathSafetyError.relativePath) { try safety.validate(path: "~/Library/Caches/foo") }
    }

    @Test func dotDotCannotClimbOutOfASafePath() throws {
        try sandbox.dir("home/Library/Caches/app")
        refuses(sandbox.path("home/Library/Caches/app/../../..").path)
        refuses(sandbox.path("home/Library/Caches/../../../..").path)
    }

    @Test func refusesSymlinkEscapingToOutside() throws {
        let outside = try sandbox.dir("outside/precious")
        try sandbox.symlink("home/Library/Caches/link", to: outside)
        #expect(throws: PathSafetyError.symlinkEscapesAllowedRoots) {
            try safety.validate(sandbox.path("home/Library/Caches/link"))
        }
    }

    @Test func refusesSymlinkLandingOnProtectedFolderInsideHome() throws {
        let docs = try sandbox.dir("home/Documents")
        try sandbox.symlink("home/Library/Caches/sneaky", to: docs)
        refuses(sandbox.path("home/Library/Caches/sneaky").path)
    }

    @Test func similarPrefixIsNotInsideHome() throws {
        // "/…/home-other" must not count as inside "/…/home".
        try sandbox.dir("home-other/Library/Caches/x")
        #expect(throws: PathSafetyError.outsideAllowedRoots) {
            try safety.validate(sandbox.path("home-other/Library/Caches/x"))
        }
    }

    @Test func allowlistedRootWorksButNotTheRootItself() throws {
        let extra = try sandbox.dir("extra")
        let withExtra = PathSafety(home: home, extraAllowedRoots: [extra], fs: LocalFileSystem())
        _ = try withExtra.validate(sandbox.path("extra/cache/thing"))
        #expect(throws: PathSafetyError.self) { try withExtra.validate(extra) }
        #expect(throws: PathSafetyError.self) { try safety.validate(sandbox.path("extra/cache/thing")) }
    }
}
