# StorageHub

**Free up disk space safely, see what's using your memory, and keep an eye on your Mac's health, all from the menu bar.**

[mac-os-storage-hub.vercel.app](https://mac-os-storage-hub.vercel.app/) · [Download](https://github.com/zk19604/mac-storage-hub/releases/latest/download/StorageHub.dmg)

StorageHub is a native macOS menu bar app. It finds the caches, build folders and leftovers that quietly fill your disk, shows you exactly what it will remove before it touches anything, and moves it to the Trash so nothing is lost by mistake. It also tracks per-app memory and CPU, watches thermal state, flags unusual processes and startup items, and sends you a short weekly report. Light and dark appearance, styled after a printed technical sheet.

## Screenshots
| | |
|---|---|
| ![Overview, light](docs/screenshots/overview-light.png) | ![Overview, dark](docs/screenshots/overview-dark.png) |
| **Overview**: free space and what can be reclaimed, by category | The same screen in dark mode |
| ![Apps & Memory](docs/screenshots/apps-dark.png) | ![Health](docs/screenshots/health-light.png) |
| **Apps & Memory**: per-app memory, CPU, uptime and last used | **Health**: thermal state and security checks |

## Features
### Storage
- **Scan**: Xcode (DerivedData, device support, simulators and unused simulator runtimes), JavaScript, Python, Docker, Homebrew, Cargo, Gradle, CocoaPods, Go, per-app caches in `~/Library/Caches`, VS Code and Cursor caches, Hugging Face models, Chrome's on-device AI model, aerial wallpapers, installers left in Downloads and the Trash. Time Machine snapshots, iOS backups, macOS installers and Docker volumes are reported, never cleaned automatically.
- **Projects**: finds your project folders automatically (Git, Node, Deno, Swift, Xcode, Python, Rust, Go, Ruby, Java, PHP, CocoaPods), shows the ones you track and offers to add the rest. It finds `node_modules`, `.next`, `.turbo`, `.nuxt`, `dist`/`build`, `target`, virtual environments, `__pycache__` and `Pods`, grouped by project, and marks projects untouched for 14, 30, 60 or 90 days.
- **Clean**: every cleanup shows the exact paths and sizes first, waits for your confirmation, then moves items to the Trash. Permanent delete is opt-in in Settings, with an extra confirmation. A dry run is always available, and every action is logged.

### Apps & Memory
- Per-app memory (the same figure as Activity Monitor's Memory column), CPU, uptime and time since last used, with helper processes grouped under their app.
- Memory pressure, swap, a breakdown of system memory and a one-hour chart.
- "Should I quit this?" suggestions based on memory, idle time, uptime and runaway CPU. Suggestions never act on their own. Quit is graceful; force quit is offered only after 10 seconds, behind a confirmation.

### Health
- Thermal state from macOS, with optional CPU, GPU and battery temperatures and fan speeds (off by default).
- Security checks: new or changed startup items, and running programs in unusual locations, with look-alike names, deleted executables or signature problems. These are heuristics, not antivirus: StorageHub alerts and never removes or stops anything by itself. See [docs/SECURITY_CHECKS.md](docs/SECURITY_CHECKS.md).

### History and reports
- A small record per day: free space, what's reclaimable, memory, thermal and security summaries, kept for 90, 180 or 400 days.
- A greeting on the first unlock of the day and a weekly report with charts, built on your Mac.

### Light on your Mac
- Uses about 0.7% CPU and 24 MB of memory when idle ([measured](docs/PERFORMANCE.md)).
- Polls slowly while the popover is closed. Battery saver slows it further on battery or in Low Power Mode.

## Safety and privacy
- **Preview first, Trash by default.** Nothing is removed without a preview of exact paths and sizes and your confirmation. Personal folders such as Documents, Desktop, Pictures, Mail and Keychains are off limits, except for rebuildable folders like `node_modules` inside your projects, and installers in Downloads. See [docs/SAFETY.md](docs/SAFETY.md).
- **Docker volumes are never removed** unless you tick that volume yourself.
- **No telemetry.** Everything stays on your Mac. The only network call is an optional update check against GitHub Releases, off by default.
- **No admin rights.** StorageHub runs entirely as your user: no helper with root access, no password prompts.

## Install
1. Download `StorageHub-<version>.dmg` from the [latest release](https://github.com/zk19604/mac-storage-hub/releases/latest). Optionally check it: `shasum -a 256 StorageHub-<version>.dmg` and compare with the `.sha256` file on the release.
2. Open the DMG and drag **StorageHub** onto **Applications**.
3. Open StorageHub from Applications. Because the app isn't notarized by Apple, macOS says it "can't be opened" or "Apple could not verify…". Click **Done**.
4. Open **System Settings → Privacy & Security**, scroll down to the message about StorageHub and click **Open Anyway**. Confirm with your password or Touch ID.
5. StorageHub appears in the menu bar (a drive icon). It shows a Dock icon only while one of its windows is open.

If **Open Anyway** doesn't appear, run this in Terminal. It only removes the download quarantine flag from this one app:
```bash
xattr -dr com.apple.quarantine /Applications/StorageHub.app
```

After an update, macOS may ask again, and Full Disk Access or the login item may need to be approved again. See [docs/DISTRIBUTION.md](docs/DISTRIBUTION.md).

### Permissions
- **Full Disk Access is optional.** Without it StorageHub works, but protected locations (the Trash, iOS backups, some app caches, Downloads) show "Needs Full Disk Access". Grant it in System Settings → Privacy & Security → Full Disk Access; the welcome screen links there.
- Apps & Memory needs no permission. macOS doesn't let a normal app read the memory of system processes, so those are counted but not measured.

### Uninstall
In Settings → General, choose **Reset all data** to remove StorageHub's history, logs, caches and settings (optional). Then quit StorageHub and drag it from Applications to the Trash.

## Requirements
macOS 14 or later, Apple Silicon or Intel.

## Build from source
Requires Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen).
```bash
brew install xcodegen
xcodegen                                    # generates StorageHub.xcodeproj from project.yml
xcodebuild -scheme StorageHub -configuration Release build

scripts/test-core.sh                        # unit tests (works with Command Line Tools only)
scripts/typecheck-app.sh                    # type-checks the app sources without Xcode
scripts/build-dmg.sh                        # builds, signs and packs dist/StorageHub-<version>.dmg
```

| Document | Contents |
|---|---|
| [ARCHITECTURE.md](ARCHITECTURE.md) | Modules, data, concurrency, testing |
| [DESIGN.md](DESIGN.md) | Screens, copy, accessibility |
| [docs/SAFETY.md](docs/SAFETY.md) | Deletion rules |
| [docs/CLEANUP_TARGETS.md](docs/CLEANUP_TARGETS.md) | Everything StorageHub can clean |
| [docs/SECURITY_CHECKS.md](docs/SECURITY_CHECKS.md) | What the security checks do and don't do |
| [docs/DISTRIBUTION.md](docs/DISTRIBUTION.md) | Signing, DMG, Gatekeeper |
| [docs/PERFORMANCE.md](docs/PERFORMANCE.md) | Measured resource use |
| [CHANGELOG.md](CHANGELOG.md) | Release notes |
| [THIRD_PARTY.md](THIRD_PARTY.md) | Credits |

The website's source is in [frontend/](frontend/).
