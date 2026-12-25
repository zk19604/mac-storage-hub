import Foundation

public enum PathSafetyError: Error, Equatable, CustomStringConvertible {
    case invalidPath
    case emptyPath
    case relativePath
    case outsideAllowedRoots
    case protectedLocation(String)
    case symlinkEscapesAllowedRoots

    public var description: String {
        switch self {
        case .invalidPath: "Malformed path"
        case .emptyPath: "Empty path"
        case .relativePath: "Path is not absolute"
        case .outsideAllowedRoots: "Path is outside the home folder and the allowed roots"
        case .protectedLocation(let what): "Protected location: \(what)"
        case .symlinkEscapesAllowedRoots: "Symlink resolves outside the allowed roots"
        }
    }
}

/// Gatekeeper for every delete. It is deliberately strict: when in doubt it refuses.
public struct PathSafety: Sendable {
    private let fs: FileSystem
    private let homeComponents: [String]
    private let allowedRoots: [[String]]

    /// Subtrees of ~/Library that hold user data or credentials, never cleanable even though they sit below the depth guard.
    private static let protectedLibrarySubtrees = [
        "Keychains", "Mobile Documents", "CloudStorage", "Mail", "Messages", "Safari",
        "Application Support/AddressBook", "Application Support/MobileSync",
    ]

    /// - Parameter extraAllowedRoots: Explicit allowlist outside home. Empty by default.
    public init(home: URL, extraAllowedRoots: [URL] = [], fs: FileSystem) {
        self.fs = fs
        self.homeComponents = Self.components(fs.resolvingSymlinks(home.standardizedFileURL).path)
        self.allowedRoots = [homeComponents] + extraAllowedRoots.compactMap {
            let parts = Self.components(fs.resolvingSymlinks($0.standardizedFileURL).path)
            let path = "/" + parts.joined(separator: "/").lowercased()
            guard parts.count >= 2, path != "/private", !["/system", "/library", "/applications", "/usr", "/bin", "/sbin"].contains(where: {
                path == $0 || path.hasPrefix($0 + "/")
            }) else { return nil }
            return parts
        }
    }

    public func validate(_ url: URL) throws -> URL {
        try validate(path: url.path)
    }

    /// For project build folders only. Same checks as `validate`, plus one exception: inside Desktop, Documents and
    /// Downloads a recognised build folder (`node_modules`, `.next`, ...) is allowed when it sits within one of
    /// `projectRoots`. The caller still has to confirm the folder really is that kind of artifact.
    func validateBuildFolder(_ url: URL, projectRoots: [URL]) throws -> URL {
        try validate(path: url.path, projectRoots: projectRoots)
    }

    /// Returns the canonical (symlink-resolved) URL when the path is safe to delete.
    public func validate(path: String) throws -> URL {
        try validate(path: path, projectRoots: [])
    }

    private func validate(path: String, projectRoots: [URL]) throws -> URL {
        if path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw PathSafetyError.emptyPath }
        guard path.hasPrefix("/") else { throw PathSafetyError.relativePath }
        guard !path.utf8.contains(0), path.utf8.count < 4096,
              !path.split(separator: "/").contains(".."),
              path.split(separator: "/").allSatisfy({ $0.utf8.count <= 255 }) else {
            throw PathSafetyError.invalidPath
        }
        let trimmed = path
        if trimmed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw PathSafetyError.emptyPath }
        guard trimmed.hasPrefix("/") else { throw PathSafetyError.relativePath }

        let lexical = URL(fileURLWithPath: trimmed).standardizedFileURL
        // Check every component: Foundation resolution of a missing leaf may leave a symlink parent unresolved.
        var ancestor = lexical
        while let root = containing(Self.components(ancestor.path)), Self.components(ancestor.path).count > root.count {
            if fs.isSymlink(ancestor) { throw PathSafetyError.symlinkEscapesAllowedRoots }
            ancestor.deleteLastPathComponent()
        }
        let resolved = fs.resolvingSymlinks(lexical)
        let lexicalParts = Self.components(lexical.path)
        let resolvedParts = Self.components(resolved.path)

        // The home folder can itself be reached through a symlink (/var -> /private/var), so a
        // lexical path is "inside" if it matches the resolved root, or the resolved path does.
        let resolvedInside = containing(resolvedParts)
        guard let root = resolvedInside else {
            if containing(lexicalParts) != nil { throw PathSafetyError.symlinkEscapesAllowedRoots }
            throw PathSafetyError.outsideAllowedRoots
        }

        if root == homeComponents {
            try checkHomeRules(Array(resolvedParts.dropFirst(root.count)), projectRoots: projectRoots)
        } else if resolvedParts.count == root.count {
            throw PathSafetyError.protectedLocation("an allowlisted root itself")
        }
        // A symlink that stays within home but lands somewhere protected is caught above on the resolved path.
        return resolved
    }

    private func containing(_ parts: [String]) -> [String]? {
        allowedRoots.first { root in
            parts.count >= root.count && zip(root, parts).allSatisfy { $0.caseInsensitiveCompare($1) == .orderedSame }
        }
    }

    private func checkHomeRules(_ relative: [String], projectRoots: [URL]) throws {
        if relative.isEmpty { throw PathSafetyError.protectedLocation("the home folder") }
        // Every top-level folder (Documents, Desktop, Library, .ssh, ...) is off limits as a whole.
        if relative.count == 1 { throw PathSafetyError.protectedLocation("~/\(relative[0])") }

        // One narrow exception: an installer or app bundle directly inside ~/Downloads (the downloads_installers
        // target). Anything nested, hidden or of another type in Downloads stays protected.
        if relative.count == 2, relative[0].caseInsensitiveCompare("Downloads") == .orderedSame,
           Self.isDownloadedInstaller(relative[1]) { return }

        if isProjectBuildFolder(relative, projectRoots: projectRoots) { return }

        if ["Documents", "Desktop", "Downloads", "Pictures", "Movies", "Music", ".ssh", ".gnupg"].contains(where: {
            relative[0].caseInsensitiveCompare($0) == .orderedSame
        }) { throw PathSafetyError.protectedLocation("user data or credentials") }

        if relative[0].caseInsensitiveCompare("Library") == .orderedSame {
            if relative.count == 2 { throw PathSafetyError.protectedLocation("~/Library/\(relative[1])") }
            let inLibrary = relative.dropFirst().joined(separator: "/").lowercased()
            for subtree in Self.protectedLibrarySubtrees {
                let s = subtree.lowercased()
                if inLibrary == s || inLibrary.hasPrefix(s + "/") {
                    throw PathSafetyError.protectedLocation("~/Library/\(subtree)")
                }
            }
        }
    }

    /// Needs a project folder in between: ~/Desktop/node_modules stays protected, ~/Desktop/app/node_modules doesn't.
    private func isProjectBuildFolder(_ relative: [String], projectRoots: [URL]) -> Bool {
        guard relative.count >= 3, let leaf = relative.last, ArtifactKind.folderNames.contains(leaf),
              ["Desktop", "Documents", "Downloads"].contains(where: { relative[0].caseInsensitiveCompare($0) == .orderedSame })
        else { return false }
        let full = homeComponents + relative
        return projectRoots.contains { root in
            guard !fs.isSymlink(root) else { return false }
            let parts = Self.components(fs.resolvingSymlinks(root.standardizedFileURL).path)
            return parts.count > homeComponents.count && full.count > parts.count
                && zip(parts, full).allSatisfy { $0.caseInsensitiveCompare($1) == .orderedSame }
        }
    }

    static func isDownloadedInstaller(_ name: String) -> Bool {
        let lower = name.lowercased()
        guard !lower.hasPrefix(".") else { return false }
        return (TargetRegistry.installerSuffixes + [".app"]).contains { lower.hasSuffix($0) && lower.count > $0.count }
    }

    private static func components(_ path: String) -> [String] {
        path.precomposedStringWithCanonicalMapping.split(separator: "/").map(String.init)
    }
}
