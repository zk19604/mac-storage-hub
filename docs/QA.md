# QA matrix

Honest status: **verified** means it was run and observed on this development Mac (Apple Silicon, macOS 26 / Darwin 25.6, Xcode installed) on 2026-12-14. **Unverified** means nobody has checked it yet; the "How" column is the manual test.

| Area | Item | Status | How / evidence |
|---|---|---|---|
| Build | Core tests (370), app type-check, script tests (34) | verified | `scripts/test-core.sh`, `scripts/typecheck-app.sh`, `tests/scripts/test-scripts.sh` |
| Build | Debug build | verified | `xcodebuild -scheme StorageHub -configuration Debug build` |
| Build | Release DMG, signature verified inside the DMG, SHA-256 | verified | `scripts/build-dmg.sh` → `dist/StorageHub-<version>.dmg` |
| Build | Universal (arm64 + x86_64) DMG | unverified | `UNIVERSAL=1 scripts/build-dmg.sh`, then `lipo -info dist/…/StorageHub.app/Contents/MacOS/StorageHub` |
| Install | Second Mac / fresh account, from the README alone | unverified | Copy the DMG, follow README "Install" exactly; note every place the text was wrong |
| Install | Gatekeeper "Open Anyway" flow on macOS 15 and 26 | unverified | As above; confirm right-click → Open does not bypass |
| Install | `xattr -dr com.apple.quarantine` fallback | unverified | As above |
| Onboarding | First run without Full Disk Access | unverified | New user account → onboarding shows "Not granted", Clean shows "Needs Full Disk Access" rows, nothing crashes |
| Onboarding | Granting FDA and coming back | unverified | Grant in System Settings, return: status flips to "Access granted" |
| Updates | FDA / login item after installing build B over build A (ad-hoc) | unverified | Expect re-approval; record what happens in docs/DISTRIBUTION.md |
| Updates | Same with a self-signed identity | unverified | `SIGN_IDENTITY=… scripts/build-dmg.sh` twice; record |
| Hardware | Apple Silicon: thermal state, CPU/battery temperatures | verified (helper only) | `storagehub-sensors --list` printed CPU die and battery sensors; the Health page with the toggle on was not looked at |
| Hardware | Intel: SMC fans and temperatures | unverified | Run on an Intel Mac with "Show temperatures" on; Diagnostics sheet |
| OS | Oldest supported (macOS 14) | unverified | Install on macOS 14; smoke-test each window |
| OS | Newest available (macOS 26) | verified (build and launch) | Release build launched for the idle audit |
| Appearance | Main window pages in light and dark | verified (screenshots) | Debug build with `-open-section <page> -force-appearance light\|dark -onboardingCompleted YES`, captured with `screencapture -l`: Overview, Clean, Apps & Memory, Health, History. Found and fixed: truncated page headers, truncated "MANUAL ONLY" badge, unequal side-by-side cells, a contradictory "Not checked yet" subtitle |
| Appearance | Popover, Settings, weekly report, preview sheet, onboarding, greeting | unverified (visual) | Open each in both appearances |
| Accessibility | VoiceOver labels on rail, risk marks, severity, capacity rail, charts | unverified | ⌘F5, walk Overview, Clean, Health, report |
| Accessibility | Keyboard: ⌘1–⌘6 sections, Tab through Settings, Esc cancels sheets | unverified | |
| Accessibility | Reduce Motion, Increase Contrast | unverified | |
| Notifications | Greeting as notification; denied → panel fallback | unverified | Settings › Notifications › Simulate first unlock |
| Notifications | Weekly report notification | unverified | Needs 7 days of history, or set the report day to yesterday |
| Security | New LaunchAgent detected after baseline | unverified | Copy a harmless plist into `~/Library/LaunchAgents`, Check now, remove it |
| Security | Menu bar warning glyph until Health is opened | unverified | Same |
| Cleaning | Real clean of a safe cache, items in the Trash, logged | verified in tests only | Fixtures in temp folders; do a real one on a cache you don't need |
| Battery | Battery saver on battery / Low Power Mode | unverified | Unplug; Settings shows "saving power"; rail shows the leaf marker |
| Performance | 30-minute idle, popover closed | verified | `docs/PERFORMANCE.md` |
| Network | No traffic with update checks off | unverified | Little Snitch / `nettop -p StorageHub` for an hour |
| Projects | Auto-discovery finds real projects, Add tracks them | verified (screenshots, read-only) | Debug build found 20 projects on this Mac in both appearances; Add / Add all / Search them too were not clicked |
| Projects | Added projects' build output appears on the Clean page | verified (screenshots) | Real settings, 10 tracked projects: Clean page lists them under Projects grouped by project; ticking and cleaning not exercised on real files (Core tests cover it) |
| Reset | Reset all data removes exactly the listed folders | verified in tests only | Temp-home tests; on a real Mac, check the four folders and `defaults read com.storagehub.app` afterwards |
