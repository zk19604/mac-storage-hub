# DESIGN.md

Product and UX design. Architecture lives in `ARCHITECTURE.md`.

Visual direction: a **printed technical sheet** (ADR 039). Paper or carbon plate, hairline grid cells, mono uppercase captions in the corners, one wide heavy numeral per screen, `/asides in slashes/`, and a single signal red asterisk. Structure is drawn with strokes, not fills, colour or shadow (the thin-line idea started from [Hairline](https://github.com/lucasmarkes/hairline)). Information first, ornament never. `App/StorageHub/Design/Theme.swift` is the single source for every token below.

## 1. Principles
1. **Lines, not surfaces.** Structure comes from hairline strokes and whitespace. No cards with fills, no shadows, no gradients.
2. **Ink and one signal red.** One neutral ramp plus `signal` red, reserved for the asterisk mark, warnings and high severity, and the destructive confirm. Red never carries meaning alone: there is always a glyph or a word. No green/amber.
3. **Calm utility.** A menu bar tool that earns its place. No nagging, no dashboards for their own sake.
4. **Trust over cleverness.** Always show exactly what will happen first: real paths, real sizes, plain language.
5. **Honest.** Heuristics are labeled as heuristics. The AI suggests; the user decides.
6. **Reversible by default.** Trash first. Permanent delete is a deliberate act.
7. **Light.** Few views, little motion, nothing that costs CPU while idle.

## 2. Tokens

### Stroke
| Token | Value | Use |
|---|---|---|
| `stroke.hairline` | 1 device pixel (0.5 pt @2x) | dividers, row separators, popover border, input outlines |
| `stroke.line` | 0.9 pt | charts, glyphs, gauges, focus rings |
| `stroke.strong` | 1.5 pt | selected state, destructive confirmation outline |

Strokes stay thin at every size; never scale stroke width with the container.

### Palette (light / dark)
| Token | Light | Dark | Role |
|---|---|---|---|
| `paper` | `#E6E6E3` | `#0F0F10` | window, popover and sheet background (opaque) |
| `sheet` | `#EFEFEC` | `#171718` | header bands, the index rail, footers |
| `ink` | `#111111` | `#ECECE8` | primary text, key numbers, active strokes, selected rail item fill |
| `graphite` | `#4E4E4C` | `#A3A3A0` | secondary text and captions (≥ 4.5:1 on paper) |
| `rule` | `#9C9C98` | `#3C3C3E` | grid lines, dividers, cell frames |
| `faint` | `#CFCFCB` | `#262628` | row separators, chart gridlines, disabled outlines |
| `signal` | `#E5412D` | `#FF523B` | the asterisk, warnings/high severity, the destructive confirm |
| `onInk` | `#F4F4F1` | `#0F0F10` | text on `ink` or `signal` fills |

Appearance follows the system, or Settings › General › Appearance (system / light / dark).

### Type
- Captions: SF Mono medium, UPPERCASE, tracked ~12% (`MonoLabel`), like the sheet's corner labels.
- The one numeral per screen and page titles: SF Pro **Expanded Black/Bold** (`Theme.display`, `Theme.title`).
- Prose: SF Pro (system), regular and semibold.
- Numbers, sizes, paths, IDs: SF Mono, tabular digits, so columns align.
- Scale: 11 / 12 / 13 / 15 / 20 pt. One large numeral allowed per screen (free space, report headline).
- Case: sentence case. Small uppercase labels with letter-spacing for section headers only.

### Space
4 pt base grid: 4, 8, 12, 16, 24. Rows 32 pt. Generous padding around destructive actions. Align everything to the grid so lines meet cleanly.

### Motion
Near none. Values update in place; scans show a thin progress line along the bottom edge of the row. Honor Reduce Motion (no animation at all). No springs, no bounces, no idle animation.

## 3. Components

### Line structure
- Sections separated by `stroke.hairline` in `mid`; no boxes around groups unless the box is the point (preview, finding).
- Boxes are 1 hairline outline, square or 4 pt radius max, transparent fill.
- Rows: label left, value right in mono, hairline beneath.

### Buttons
| Kind | Look |
|---|---|
| Primary | outline `hi`, text `hi`, transparent fill; hover inverts (fill `hi`, text `plate`) |
| Secondary | outline `edge`, text `edge` |
| Text | no outline, underline on hover |
| Destructive confirm | the only solid element in the app: fill `hi`, text `plate`, `stroke.strong` outline, label includes count and size |
Cancel is the default focus in every destructive dialog.

### Checkboxes and toggles
Square 14 pt outline; checked = inner filled square in `hi`. Toggles are a hairline pill with a line-drawn knob; on = knob filled `hi`.

### Risk marks (no color)
| Tier | Glyph | Extra |
|---|---|---|
| Safe | `○` hollow circle | label "safe" |
| Review | `◐` half circle | label "review", unchecked by default |
| Never automatic | `●` filled circle + lock | row not selectable, label "manual only" |
Unavailable (tool missing, FDA needed): `lo` text, dashed hairline under the row, one-line reason.

### Severity marks (findings)
Low `·`, medium `··`, high `···` (dot count), plus the word. Never color-coded.

### Charts (Swift Charts)
- Line marks only, `stroke.line`, `hi` for the current series, `edge` for comparison, dashed `mid` for baseline or previous period.
- Axes and gridlines in `lo`; ticks as hairlines; labels mono 11 pt.
- No area fills, no gradients, no legends boxes: label lines directly at their endpoints.
- Bar-style data is drawn as outlined bars (hairline rectangles) or thin rules with a terminal dot.
- Capacity gauge: one horizontal hairline rail, used portion drawn as a `stroke.strong` segment, free-space tick at the end.

### Icons
SF Symbols in `ultralight`/`thin` weight, monochrome rendering. Menu bar glyph is a template image (system tints it).

## 4. Surfaces
| Surface | Purpose |
|---|---|
| Menu bar item | Glanceable free space |
| Popover | Storage, Apps, Health |
| Greeting panel | Once-a-day summary and one-click safe clean |
| Report window | Weekly report with line charts |
| Settings | Preferences, project roots, AI, privacy |
| Onboarding | FDA explainer, optional AI step |

All surfaces use `plate` with a 1-hairline `mid` outline. No window shadow beyond the system default for the popover.

## 5. Menu bar item
- Default: monochrome template glyph + free space in mono, e.g. `212 GB`. Options (built): free space, free space + RAM % (`212 GB · 62% RAM`), icon only. Later: hidden when healthy.
- States via glyph, not color: normal, low space (glyph gains an inner dash), thermal serious+ (glyph with a tick mark), finding present (small dot).
- Click opens the popover. Right-click: Refresh, Settings, Quit.

## 6. Popover (360 pt wide)
Header band: `storagehub` wordmark, a rule, then three tabs as mono text separated by slashes: **STORAGE / APPS / HEALTH**. Active tab is `ink` with a 1 pt underline; others `graphite`. A red asterisk appears in the band when there are unseen medium/high findings. Footer: Open · Settings · Quit.

### Storage tab
- "FREE SPACE" caption, free space as the display numeral, a capacity rail (hairline track, ink fill, ruler ticks every 10%, red fill above 90% used), then "SAFE TO CLEAN" and **Quick clean**, which always opens the preview.
- The main window's Clean page has the full list:
- Rows grouped by category with small-caps section headers (Dev tools, Xcode, Docker, Python, System, Stale projects). Each row: checkbox, name, risk glyph, size in mono right-aligned.
- Primary action **Review & clean…** opens the preview sheet; it never cleans directly.
- **Select safe items** ticks every safe row, then still goes through the preview.
- Unavailable rows dimmed with reason and a text link to fix.

### Preview sheet (the trust moment)
- Scrollable tree: target → exact paths → sizes, hairline-indented. Total pinned at the bottom with a `stroke.strong` rule above it.
- Mode, two-option segmented outline: **Move to Trash** (default) / **Delete permanently** (requires a second confirmation).
- Docker volumes in their own section, unchecked, each individually tickable with a one-line warning.
- Buttons: **Cancel** (default focus) · **Move to Trash 23 items · 14.2 GB**, solid `signal` red: the only red-filled control in the app.
- After: result sheet with reclaimed bytes, failures listed, "Items are in Trash" hint.

### Apps tab
- Header "MEMORY" with the pressure mark on the right: `○` normal, `◐` warning, `●` critical, plus the word.
- Stacked memory bar (no legend), "9.8 GB used of 16 GB" in mono.
- Top three apps by memory: name, footprint in mono, **Quit** (graceful). In flight: "Quitting…"; if still running after 10 s: **Force Quit…**, which opens the confirmation.
- One link line when there are suggestions: "3 apps could be quit to free ~4.1 GB", opening Apps & Memory.

### Apps & Memory (main window section)
- Header: used/total as the screen's large numeral, pressure mark, swap used, stacked bar of apps / wired / compressed / cached files / free (tones of one neutral, named in a legend), and a one-hour line chart (used memory, dashed rule at total, avg/peak labelled in text).
- "Suggested to quit" outlined box: dot marks (`·` memory, `···` runaway CPU), the reason sentence, **Quit**. Footnote that it is a heuristic.
- Table: monochrome icon, name (with process count), memory, CPU, uptime ("6d 4h"), last used ("2h ago", "now"), outlined badge ("could quit", "high CPU"). Sortable columns, toolbar search. App rows expand to helper processes; a "System & background" row holds non-app processes grouped by executable. Context menu: Quit, Never suggest quitting, Reveal in Finder.
- Footer: process count, how many processes could not be inspected (permissions, exits or malformed metadata), StorageHub's own memory and 5-minute CPU, current sampling interval.
- Force quit confirmation: "Force quit Slack?" / "…didn't quit within 10 seconds. It may be waiting for you to save. Force quitting closes it immediately and any unsaved work will be lost." Buttons **Cancel** (default) and **Force Quit Slack**.

### Health tab (popover) and Health page (main window)
- Thermal state as the display word plus a 4-step bar (nominal / fair / serious / critical; serious and above in red with an asterisk); plain-language meaning beneath; minutes elevated today.
- Optional temperatures (experimental) as mono readouts; Diagnostics sheet lists raw sensors.
- Startup-item baseline: a one-line banner until reviewed; review sheet lists every item with signature and preliminary severity.
- Findings: severity as three bars plus the word (high in red), title, subject path in mono, "Why?" expands the explanation and evidence; **Reveal**, **Open plist**, **Quit…** (confirmation), **Mark trusted** / **Accept change**, **Dismiss**.
- Persistent footnote: "/heuristics, not antivirus/" with pointers to KnockKnock, BlockBlock and XProtect.

## 6b. Main window
An index rail on the left (`sheet` band): wordmark, then numbered sections `01 Overview`, `02 Clean`, `03 Projects`, `04 Apps & Memory`, `05 Health`, `06 History`, each with a mono caption ("DISK / RECLAIMABLE"); the selected section is an `ink` block with `onInk` text. ⌘1–⌘6 switch sections. Footer: update banner (when one exists), battery-saver marker, Empty trash (with its size; opens the preview), Weekly report, Settings. Each page starts with a sheet header: `storagehub ——— PAGE / PART ——— 2026`.

## 7. Morning greeting
- Small panel near the menu bar (or a notification, user setting). Hairline outline, `plate` fill, auto-dismiss after about 20 s unless hovered.
- Content: one greeting line, free space and change since yesterday as mono numerals, thermal note only if not nominal, top memory user, **Select safe items** (leading to the usual preview), **Not now**, **Don't greet me**.
- Rules: once per day, first unlock, not before the earliest-hour setting, skipped when a presentation or screen share is detected where feasible.
- Tone: short and plain. Example: "Good morning. 212 GB free (−3 GB since yesterday). Slack is using 1.8 GB."

## 8. Weekly report
- Notification on the first wake of the week opens the report window.
- Layout is a single column with hairline-separated sections, like a printed page: headline numeral ("14 GB reclaimed"), free-space trend line, category growth as outlined bars, clean log table, RAM trend and top apps, thermal events, flagged items, suggested actions.
- **No-AI mode:** template sentences built from numbers. **AI mode:** adds a short narrative labeled "AI-generated, suggestions only"; each suggestion links into the normal preview flow.
- Export later: copy as text, save PDF (black on white).

## 9. Settings
Single scrolling page, sections divided by hairlines.
- General: launch at login, menu bar label, battery-saver mode.
- Apps and memory: keep monitoring when closed, check interval (30 s-5 min), check less often on battery, StorageHub's own cost.
- Quit suggestions: on/off, minimum memory, minimum time unused, never-suggest list.
- Storage: project roots, staleness days, visible tiers, default Trash vs delete (delete requires per-run opt-in).
- Greeting and report: enable, earliest hour, delivery style.
- Health: sensors toggle, suspicious-process checks, re-baseline persistence.
- AI: provider, model name (free text), API key (Keychain), Ollama endpoint, **What gets sent** preview, redaction toggles.
- History: clean log viewer, clear history.

## 10. Onboarding (three short steps)
1. **Welcome:** what it does, what it never does (no auto-delete, no telemetry).
2. **Full Disk Access:** why, screenshot-guided steps to System Settings, "Skip for now" with consequences listed.
3. **Optional AI:** prominent **Skip**; choosing it explains privacy and shows the sample payload.
Notification permission is asked later, when first relevant. Step progress is shown as three hairline segments, current one `stroke.strong`.

## 11. Copy
- Say what and how much: "Xcode DerivedData · 8.4 GB · rebuilt automatically".
- Every destructive button includes count and size.
- Errors: what happened, what it means, what to do.
- Findings describe evidence, not verdicts: "Unsigned app using 90% CPU from /tmp".
- No emoji, no exclamation marks, no marketing voice.

## 12. Accessibility
- VoiceOver labels for every glyph (risk and severity are read as words).
- Meaning never depends on color; it is already colorless by design.
- Contrast: `hi` on `plate` and `edge` on `plate` meet 4.5:1; `mid` and `lo` are for lines and decoration only, never essential text.
- Hairlines are decoration; focus rings use `stroke.line` in `hi` so focus remains visible.
- Full keyboard navigation in popover and preview; Dynamic Type respected where SwiftUI allows; Reduce Motion removes all animation.

## 13. Empty and edge states
- Nothing reclaimable: "Nothing to clean." with the last-cleaned date.
- First scan: rows appear immediately with a thin progress line; sizes fill in live.
- FDA denied: a one-line outlined banner at the top of Storage, never a modal.
- AI error or offline: silent fallback to the template report with a small note.

## 14. Do and don't
| Do | Don't |
|---|---|
| Hairline dividers and outlines | Filled cards, shadows, gradients |
| Mono numerals, tabular alignment | Proportional digits in columns |
| Glyph + word for state | Color-only state |
| One solid element: the destructive confirm | Multiple competing primary buttons |
| Label chart lines directly | Legends, area fills |

## Phase 1.5 safety presentation
Safe-tier permanent deletion remains an explicit Settings toggle, off by default. Settings explains that Trash frees no space until emptied. Every new plan resets the permanent-delete acknowledgement; the destructive button names the count and estimated size. Bulk-content previews list the exact children authorized for removal. Tool-backed cleanup is visibly blocked until its adapter can constrain deletion to the preview. Audit-log failures are shown in results. Local names, paths and errors display control/bidi scalars as visible escapes; filesystem identities retain their original bytes.


### Phase 2 input and lifecycle safeguards
App/process names, suggestions, confirmation titles and never-suggest labels render as bounded plain text through `DisplayText`. Control and bidi scalars appear as visible escapes. The underlying bundle paths and process keys are unchanged. Unknown last-use information stays blank and never authorizes a suggestion; activity predating the current launch is also insufficient. High CPU badges require a continuous measured interval, not a high rolling average alone. A background collection preference is an explicit sampling subscriber; with it off and both surfaces hidden, the Core scheduler has no timer. Quit identity failures disable the action until fresh data is available; audit failures are shown as errors, never hidden.

### Projects page
Two tabs: **Projects** and **Clean up · <size>**. Projects shows "Your projects" (tracked: name, kinds in mono caps, `~/path`, last activity, stale badge, reclaimable size, Reveal, Stop tracking for exact roots) and "Found on this Mac" (same row with **Add**, plus **Add all**). A banner offers "Search them too" when Desktop, Documents or Downloads were skipped. Searching shows a small spinner in the tab bar, never above the list. Clean up is the artifact list with sort and selection. The Clean page shows the same build output as its first section, **Projects**, grouped under the outermost project ("Cambridge-Assistant", not its "web" subfolder), sharing one selection with this tab; nothing in it is pre-selected.
