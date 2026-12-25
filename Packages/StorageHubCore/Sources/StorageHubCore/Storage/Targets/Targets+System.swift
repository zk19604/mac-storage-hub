import Foundation

extension TargetRegistry {
    static func systemTargets(_ c: Context) -> [CleanupTarget] {
        [
            CleanupTarget(
                id: "trash", name: "Trash", category: .system, risk: .review,
                explanation: "Items you already deleted. Emptying the Trash is permanent.",
                detection: .paths([c.path(".Trash")]),
                cleanAction: .deletePaths(.contents, forcePermanent: true),
                requiresFullDiskAccess: true),
            CleanupTarget(
                id: "chrome_on_device_model", name: "Chrome on-device AI model", category: .system, risk: .review,
                explanation: "The Gemini Nano and classifier models Chrome downloads for its built-in AI features. Chrome downloads them again unless you turn off on-device AI in Chrome Settings › System. Quit Chrome first.",
                // Chrome has renamed these folders across versions; list every known name, missing ones are skipped.
                detection: .paths(["OptGuideOnDeviceModel", "OptGuideOnDeviceClassifierModel", "optimization_guide_model_store"]
                    .map { c.path("Library/Application Support/Google/Chrome/\($0)") }),
                cleanAction: .deletePaths(.itself), runningGuard: "Google Chrome"),
            CleanupTarget(
                id: "chrome_components", name: "Chrome downloaded components", category: .system, risk: .review,
                explanation: "Component installers, Live Caption language packs, the screen reader OCR model and the read-aloud voice Chrome downloads on its own. Chrome fetches the ones you use again. Quit Chrome first.",
                detection: .paths(["component_crx_cache", "screen_ai", "SODALanguagePacks", "WasmTtsEngine"]
                    .map { c.path("Library/Application Support/Google/Chrome/\($0)") }),
                cleanAction: .deletePaths(.itself), runningGuard: "Google Chrome"),
            CleanupTarget(
                id: "aerial_wallpapers", name: "Downloaded aerial wallpapers", category: .system, risk: .review,
                explanation: "Video wallpapers and screen savers macOS downloaded. The one you use downloads again when shown.",
                detection: .paths([c.path("Library/Application Support/com.apple.wallpaper/aerials/videos")]),
                cleanAction: .deletePaths(.contents)),
            CleanupTarget(
                id: "tm_local_snapshots", name: "Time Machine local snapshots", category: .system, risk: .manual,
                explanation: "Local snapshots macOS keeps and removes on its own when space is needed. Not deleted by this app.",
                detection: .command(CommandSpec("tmutil", ["listlocalsnapshots", "/"]), parser: .localSnapshots, fallbackPaths: []),
                cleanAction: .none),
            CleanupTarget(
                id: "ios_backups", name: "iOS device backups", category: .system, risk: .manual,
                explanation: "Backups of iPhones and iPads made through Finder. May be your only copy, so review them in Finder.",
                detection: .paths([c.path("Library/Application Support/MobileSync/Backup")]),
                cleanAction: .none, requiresFullDiskAccess: true),
            CleanupTarget(
                id: "macos_installers", name: "macOS installers", category: .system, risk: .manual,
                explanation: "Downloaded \"Install macOS\" apps. Safe to remove by hand once you no longer need them.",
                detection: .matching(directory: URL(fileURLWithPath: "/Applications"), prefix: "Install macOS", suffix: ".app"),
                cleanAction: .none),
        ]
    }

    /// Per-app entries in ~/Library/Caches, built at scan time because the folder contents vary.
    public static func libraryCacheTargets(
        context: Context, fs: FileSystem, runningBundleIDs: Set<String>
    ) -> [CleanupTarget] {
        let root = context.path("Library/Caches")
        guard let entries = try? fs.listDirectory(root) else { return [] }
        return entries.compactMap { entry in
            let name = entry.name
            let normalized = name.precomposedStringWithCanonicalMapping.lowercased()
            // Explicit closure, not `disallowed.contains`: Swift 6.4 -O miscompiles `contains(where: set.contains)` on
            // CharacterSet to always true, which silently dropped every per-app cache in Release builds.
            let disallowed = CharacterSet.controlCharacters.union(.init(charactersIn: "\u{202a}\u{202b}\u{202c}\u{202d}\u{202e}\u{2066}\u{2067}\u{2068}\u{2069}"))
            guard entry.isDirectory, !entry.isSymlink, !name.hasPrefix("."),
                  !libraryCacheExclusions.contains(where: { $0.lowercased() == normalized }),
                  name.utf8.count <= 255, !name.unicodeScalars.contains(where: { disallowed.contains($0) }),
                  !normalized.hasPrefix("com.apple."),
                  !runningBundleIDs.contains(where: { $0.lowercased() == normalized }) else { return nil }
            return CleanupTarget(
                id: "user_library_caches.\(name)", name: name, category: .system, risk: .safe,
                explanation: "Cache folder for \(name). Apps rebuild it as needed; the app may be slower the first time it runs again.",
                detection: .paths([entry.url]), cleanAction: .deletePaths(.itself))
        }
    }

    /// Per-profile Chrome caches, built at scan time because profiles come and go ("Profile 1" ... "Profile 22").
    /// Only cache folders are listed; History, cookies, IndexedDB, extensions and settings are never touched.
    public static func chromeProfileCacheTargets(context: Context, fs: FileSystem) -> [CleanupTarget] {
        let root = context.path("Library/Application Support/Google/Chrome")
        guard !fs.isSymlink(root), let entries = try? fs.listDirectory(root) else { return [] }
        let caches = ["Service Worker/CacheStorage", "Code Cache", "GPUCache", "DawnGraphiteCache", "DawnWebGPUCache"]
        let profiles = entries.filter { entry in
            entry.isDirectory && !entry.isSymlink
                && (entry.name == "Default" || entry.name == "Guest Profile" || entry.name.hasPrefix("Profile "))
        }
        let found = profiles.prefix(200).flatMap { profile in caches.map { profile.url.appendingPathComponent($0) } }
            .filter { fs.isDirectory($0) && !fs.isSymlink($0) }
            .sorted { $0.path < $1.path }
        guard !found.isEmpty else { return [] }
        return [CleanupTarget(
            id: "chrome_profile_caches", name: "Chrome site caches (all profiles)", category: .system, risk: .review,
            explanation: "Offline copies sites stored through service workers, plus compiled script and GPU caches, for every Chrome profile. Sites download what they need again; a web app you use offline may need to be opened online once. Quit Chrome first.",
            detection: .paths(found), cleanAction: .deletePaths(.itself), runningGuard: "Google Chrome")]
    }

    /// Space inside other apps' containers. macOS can ask before an app reads another app's container, so these
    /// are only scanned with Full Disk Access or after the user chose to include protected folders.
    public static func containerTargets(_ c: Context) -> [CleanupTarget] {
        [
            CleanupTarget(
                id: "docker_disk_image", name: "Docker Desktop disk image", category: .docker, risk: .manual,
                explanation: "Docker Desktop's virtual disk. Finder may show it as huge because it is a sparse file; this is the space it really uses. It shrinks when you remove images, containers and build cache in Docker Desktop, or when you lower the disk limit under Settings › Resources.",
                detection: .paths([c.path("Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw")]),
                cleanAction: .none),
            CleanupTarget(
                id: "aerial_wallpaper_downloads", name: "Unfinished aerial wallpaper downloads", category: .system, risk: .review,
                explanation: "Partial downloads macOS's aerial wallpaper extension left in its temporary folder. They are restarted if still needed.",
                detection: .paths([c.path("Library/Containers/com.apple.wallpaper.extension.aerials/Data/tmp")]),
                cleanAction: .deletePaths(.contents)),
        ]
    }

    static let installerSuffixes = [".dmg", ".pkg", ".mpkg", ".xip"]

    /// Installers and app bundles sitting in ~/Downloads, built at scan time. Downloads is privacy-protected:
    /// the app only calls this with Full Disk Access or after the user chose to include protected folders.
    /// Review tier, so nothing here is ever pre-selected; each file is listed in the preview.
    public static func downloadsTargets(context: Context, fs: FileSystem) -> [CleanupTarget] {
        let root = context.path("Downloads")
        guard !fs.isSymlink(root), let entries = try? fs.listDirectory(root) else { return [] }
        let found = entries.prefix(10_000).filter { entry in
            let name = entry.name.lowercased()
            guard !entry.isSymlink, !name.hasPrefix(".") else { return false }
            if entry.isDirectory { return name.hasSuffix(".app") }
            return installerSuffixes.contains(where: name.hasSuffix)
        }
        guard !found.isEmpty else { return [] }
        return [CleanupTarget(
            id: "downloads_installers", name: "Installers in Downloads", category: .system, risk: .review,
            explanation: "Disk images, installer packages and apps left in Downloads after installing. Check you no longer need them; they go to the Trash.",
            detection: .paths(found.map(\.url).sorted { $0.path < $1.path }),
            cleanAction: .deletePaths(.itself))]
    }

    /// Folders covered by dedicated targets (so they aren't counted twice) or owned by StorageHub.
    static let libraryCacheExclusions: Set<String> = [
        "Homebrew", "pip", "uv", "pypoetry", "CocoaPods", "Yarn", "next-swc", "turborepo",
        "com.storagehub.app", "StorageHub",
    ]
}
