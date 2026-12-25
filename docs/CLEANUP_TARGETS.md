# CLEANUP_TARGETS.md

Specification of the target registry. Targets are data. IDs are a stable contract (history DB + AI layer). Paths below are indicative and must be verified per macOS/tool version before implementing.

## Target schema
| Field | Description |
|---|---|
| `id` | Stable `snake_case` identifier |
| `displayName` | UI label |
| `category` | xcode, js, python, docker, devtools, system, stale_projects |
| `locations` | Paths/globs, or a tool probe |
| `risk` | safe / review / never_automatic |
| `measure` | filesystem size, or tool command (e.g. `docker system df`) |
| `clean` | trash paths, or tool command (e.g. `npm cache clean --force`) |
| `requiresFDA` | bool |
| `requiresTool` | binary name or nil |
| `runningGuard` | process/app name to warn about, or nil |
| `explanation` | one-line "what happens if deleted" |

## Initial targets
| ID | Category | Risk | Clean method |
|---|---|---|---|
| `xcode_derived_data` | xcode | safe | trash `~/Library/Developer/Xcode/DerivedData` contents |
| `xcode_archives` | xcode | review | trash selected archives |
| `xcode_ios_device_support` | xcode | review | trash old versions |
| `xcode_unavailable_simulators` | xcode | review | `xcrun simctl delete unavailable` |
| `npm_cache` | js | safe | `npm cache clean --force` or trash `~/.npm/_cacache` |
| `pnpm_store` | js | safe | `pnpm store prune` |
| `yarn_cache` | js | safe | `yarn cache clean` |
| `stale_node_modules` | stale_projects | review | trash per-project folders |
| `stale_next_cache` / `stale_turbo` | stale_projects | safe | trash per-project |
| `stale_rust_target` / `stale_venv` | stale_projects | review | trash per-project |
| `pip_cache` | python | safe | `pip cache purge` |
| `uv_cache` | python | safe | `uv cache clean` |
| `docker_dangling_images` | docker | review | `docker image prune` |
| `docker_stopped_containers` | docker | review | `docker container prune` |
| `docker_build_cache` | docker | review | `docker builder prune` |
| `docker_volumes` | docker | never_automatic | per-volume, individually ticked |
| `homebrew_cleanup` | devtools | safe | `brew cleanup` |
| `cargo_registry_cache` | devtools | safe | trash cache dirs |
| `gradle_cache` | devtools | review | trash caches |
| `cocoapods_cache` | devtools | safe | `pod cache clean --all` |
| `go_mod_cache` | devtools | safe | `go clean -modcache` |
| `user_library_caches` | system | safe (per-app, excluding allowlist) | trash app cache subfolders |
| `trash` | system | review | empty Trash (explicit) |
| `ios_backups` | system | review | list, individually chosen |
| `tm_local_snapshots` | system | review | `tmutil thinlocalsnapshots` |
| `macos_update_downloads` | system | review | may need privileged helper (deferred) |

## Stale project finder
- Roots: user-configured (default none; onboarding suggests `~/Developer`, `~/Projects`, `~/Desktop`).
- Artifact names: `node_modules`, `.next`, `.turbo`, `target`, `venv`, `.venv`, `build`, `dist`.
- Stale if the parent project has no user-modified file or git activity for N days (default 30).
- A `target`/`build`/`dist` match requires a sibling project marker (`Cargo.toml`, `package.json`, etc.) to avoid false positives.
- Reference tools: npkill, kondo.

## Rules for adding a target
1. Verify the path and clean command on a current macOS/tool version.
2. Pick the lowest-trust tier when unsure.
3. Add containment tests and a fake-runner test.
4. Add `explanation` text a non-expert understands.
5. Never rename a shipped ID without a migration.

## Implementation notes (as built)
- The registry lives in `Packages/StorageHubCore/Sources/StorageHubCore/Storage/Targets/`, one file per category.
- IDs differ from the table above in places: `xcode_device_support`, `xcode_simulator_caches`, `docker_*`, `homebrew_cleanup`, `go_build_cache`, `go_mod_cache`, `js_framework_caches`, `macos_installers`, `poetry_cache`, `bun_cache`. Stale artifacts use `stale_node_modules`, `stale_next_cache`, `stale_turbo`, `stale_nuxt_cache`, `stale_dist_output`, `stale_build_output`, `stale_rust_target`, `stale_venv`, `stale_pycache`, `stale_pods`, all review tier.
- Report-only (`manual`, never cleaned): `docker_volumes`, `tm_local_snapshots`, `ios_backups`, `macos_installers`.
- `xcode_unavailable_simulators` measures only the simulators `simctl` lists as unavailable, not the whole Devices folder.
- `docker_dangling_images` measures all reclaimable image data, but `docker image prune -f` removes dangling images only, so the real gain can be smaller.
- `pnpm_store` cleans with `pnpm store prune`, which removes unreferenced packages only.
- `js_framework_caches` (`~/Library/Caches/next-swc`, `turborepo`) is unverified on a current install; it simply shows nothing if the folders are absent.
- Env overrides honoured: `NPM_CONFIG_CACHE`, `CARGO_HOME`, `GRADLE_USER_HOME`, `BUN_INSTALL`. Tools that report their own path (pnpm, yarn, pip, uv, brew, go) are asked first.


## Phase 1.5 safety restriction
Live tool-backed cleanup is disabled because tool configuration cannot be bound to the preview's path allowlist (ADR 029). Such targets still measure and show a blocked preview; no prune, cache-purge or simctl-delete command executes. Filesystem targets remain available through descriptor-relative validation and removal. Dynamic Library cache exclusions compare case-insensitively and reject control/bidi names. Env overrides never bypass PathSafety; user-data subtrees remain protected even when a tool or environment points there.

## Tool fallback and space-hog targets (ADR 048)
Tool-run cleanup stays off (ADR 029) with two exact exceptions in `ToolCleanupPolicy.boundCommands`: `xcrun simctl delete unavailable` and `xcrun simctl runtime delete --notUsedSinceDays 30`. Both act only on storage Apple's tool manages, take no arguments from tool output, and select with the rule the preview measured.

When a tool may not run but the target allows a fallback (`npm_cache`, `yarn_cache`, `pip_cache`, `uv_cache`, and now `homebrew_cleanup`), the plan moves the **contents of the registry's own cache folder** to the Trash, listed path by path in the preview, instead of showing a blocked command. Targets that can neither run their tool nor fall back (`pnpm_store`, `docker_*`, `go_*`) can't be selected, aren't counted in "selected", and show the command to run by hand.

| ID | Tier | Paths | Action |
|---|---|---|---|
| `huggingface_hub` | review | `$HF_HUB_CACHE`, else `$HF_HOME/hub`, else `~/.cache/huggingface/hub` | Trash contents. Never the parent (it holds `token`, `stored_tokens`) |
| `chrome_on_device_model` | review | `OptGuideOnDeviceModel`, `OptGuideOnDeviceClassifierModel`, `optimization_guide_model_store` under `~/Library/Application Support/Google/Chrome` | Trash each; warns if Chrome runs |
| `chrome_components` | review | `component_crx_cache`, `screen_ai`, `SODALanguagePacks`, `WasmTtsEngine` under the same folder | Trash each; warns if Chrome runs |
| `chrome_profile_caches` | review | `Service Worker/CacheStorage`, `Code Cache`, `GPUCache`, `DawnGraphiteCache`, `DawnWebGPUCache` in every `Default`, `Profile N` and `Guest Profile` folder. Built at scan time | Trash each; warns if Chrome runs. Never History, cookies, IndexedDB, extensions |
| `npx_cache` | safe | `~/.npm/_npx` (or `$NPM_CONFIG_CACHE/_npx`) | Trash contents |
| `docker_disk_image` | manual | `~/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw`, allocated size (it is sparse) | Report only. Built only with Full Disk Access or after "Search them too" |
| `aerial_wallpaper_downloads` | review | `~/Library/Containers/com.apple.wallpaper.extension.aerials/Data/tmp` (abandoned `CFNetworkDownload_*.tmp`) | Trash contents. Same gate as `docker_disk_image` |
| `vscode_caches`, `cursor_caches` | safe | `Cache`, `CachedData`, `CachedExtensionVSIXs`, `Code Cache`, `GPUCache`, `logs` under the editor's Application Support folder | Trash each; never `User`, `Backups`, extensions |
| `aerial_wallpapers` | review | `~/Library/Application Support/com.apple.wallpaper/aerials/videos` | Trash contents |
| `simulator_runtimes_unused` | review | `xcrun simctl runtime list -j`: deletable runtimes last used over 30 days ago | `xcrun simctl runtime delete --notUsedSinceDays 30` |
| `downloads_installers` | review | `.dmg`, `.pkg`, `.mpkg`, `.xip` files and `.app` bundles at the top of `~/Downloads` (no links, no hidden) | Trash each. Built at scan time, only with Full Disk Access or after "Search them too" |

Not added: Chrome profiles themselves (only Chrome can remove one safely; only their cache folders are listed), cleaning Docker's disk image (it shrinks only through Docker, so it is report-only), `.nvm` versions and AI tool folders (`.claude`, `.codex`, `.cursor`), which hold settings and history.
