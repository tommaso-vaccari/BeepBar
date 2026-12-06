# 01 · Visual system

Source of truth: `design/source/app.css` (tokens at the top). Machine-readable copy: `spec/tokens.json`. Draft Swift constants: `spec/BeepbarTokens.swift`.

## Layers and materials (as in macOS 26)

| Layer | What | Material | SwiftUI |
|---|---|---|---|
| 1 · Desktop | Colorful gradient wallpaper (only in the mockup, to show translucency) | — | — |
| 2 · Window | Main window and Settings window | Translucent window material that lets the desktop color through (`--win`, blur 40 + saturate 1.5) | Default window background on macOS 26; `.containerBackground(.thickMaterial…)` is **not** needed: keep the system default |
| 3 · Content | Panes (lists, file browser, player area), cards | Near-solid surfaces (`--surface`), 0.5 pt hairline (`--hair`), no highlights | Plain backgrounds; `GroupBox`/rounded rect 14 pt with `.separator` stroke |
| 4 · Navigation and floating controls | Sidebar, toolbar capsules, selection bar, player controls, menus, menu bar panel, toasts | **Liquid Glass** (`.lg`, `.lgm` in CSS) | macOS 26: `.glassEffect(.regular[.interactive()], in: …)` or system toolbar/sidebar. macOS 14–15: system material / quiet fill (`GlassChrome` fallback). Never fake glass on 14–15. |

The faint colored «aura» blobs behind window content (`.aura`) are decorative: drifting blurred circles in the course colors at 60% opacity, 42 s loop. Optional; skip on macOS 14–15 and with Reduce Transparency.

## Color: one color, one meaning

- **Course color = identity only**: course tile, abbreviation chip (`cab`), progress bars/histogram, the dot next to a file's course. Never used for generic buttons.
- **Status = green / amber / red, always a dot + a word** («In pari», «Quasi in pari», «Un po' indietro», «Indietro»). Never color alone.
- **Blue = new** (badges «Nuovo», «1 nuova», unread counts).
- **Graphite = action and selection** (primary buttons are near-black in light, near-white in dark).

### Semantic tokens

| Token | Light | Dark | Use |
|---|---|---|---|
| `label` | rgba(0,0,0,.88) | rgba(255,255,255,.93) | primary text |
| `sec` | rgba(0,0,0,.60) | rgba(255,255,255,.66) | secondary text, meta |
| `ter` | rgba(0,0,0,.40) | rgba(255,255,255,.40) | tertiary, checkbox ring at rest |
| `hair` | rgba(0,0,0,.09) | rgba(255,255,255,.10) | 0.5 pt separators |
| `fill` / `fill-2` | rgba(0,0,0,.045) / .08 | rgba(255,255,255,.06) / .10 | quiet fills, buttons, segmented track |
| `sel` / `sel-strong` | rgba(0,0,0,.075) / .11 | rgba(255,255,255,.10) / .15 | row hover / selection |
| `accent` / `on-accent` | #1d1d1f / #fff | #f2f2f7 / #141416 | primary buttons (graphite) |
| `focus` | rgba(10,122,255,.55) | rgba(59,155,255,.70) | focus ring (use system focus ring) |
| `new` / `new-ink` / `new-bg` | #0a7aff / #0059c7 / rgba(10,122,255,.11) | #3b9bff / #8cc4ff / rgba(59,155,255,.20) | «Nuovo» |
| `ok` / `ok-ink` / `ok-bg` | #30a46c / #12703c / rgba(48,164,108,.14) | #3dd68c / #5ad49a / rgba(61,214,140,.16) | done, synced, «In aula» |
| `warn` / `warn-ink` / `warn-bg` | #f2a10d / #8a4b00 / rgba(242,161,13,.17) | #ffb224 / #ffc252 / rgba(255,178,36,.16) | needs your choice, behind |
| `bad` / `bad-ink` / `bad-bg` | #e5484d / #b3261e / rgba(229,72,77,.11) | #ff6369 / #ff8a8f / rgba(255,99,105,.16) | errors, destructive |
| `surface` / `surface-2` | rgba(255,255,255,.62) / #fff | rgba(255,255,255,.05) / .08 | panes / file icons, cards |

Everything else (glass gradients, shadows, scrim) is in `tokens.json`. On macOS 26, prefer the system's semantic colors (`.primary`, `.secondary`, `.tertiary`, `.separator`, `Color.accentColor` set to graphite) and the system glass: the values above are what the mockup uses to imitate them, and the target for macOS 14–15.

Contrast: text ≥ 4.5:1 on its background in both themes (checked on the mockup).

### Course palette (user can change per course: right-click a course › color)

10 colors, each with a light-mode value and a lighter dark-mode value (OKLCH-balanced so no course looks louder than another):

| # | Name | Light | Dark |
|---|---|---|---|
| 0 | Blu | #426DD7 | #95B6FE |
| 1 | Viola | #8756C7 | #C6A3FD |
| 2 | Magenta | #AF4498 | #EC96D6 |
| 3 | Lampone | #C33D57 | #FF93A0 |
| 4 | Arancio | #B75301 | #FA9D69 |
| 5 | Senape | #936E03 | #DDB049 |
| 6 | Oliva | #697F01 | #ABC460 |
| 7 | Smeraldo | #058B54 | #67D096 |
| 8 | Laguna | #0B8584 | #1DD1CE |
| 9 | Cielo | #0280A8 | #49C7F9 |

Derived per course (`cv()` in `logic.js`), keep these ratios — they make the colored areas calm:

| Derived | Light | Dark |
|---|---|---|
| Card tint (gradient 135°) | course @ 8.5% → dark-variant @ 3.5% | course @ 17% → dark-variant @ 4% |
| Chip background (`ct`) | course @ 13% | course @ 30% |
| Chip text (`cink`) | course darkened 22% | dark-variant color |
| Bars, dots, progress | course | dark-variant |

## Typography

SF Pro (system font). Scale: **11 / 12 / 13 / 15 / 17 / 22 pt**; body 13 pt, line height 1.35. Weights: 400 body, 500 buttons, 600 headings/labels/badges, 700 course chips (10.5 pt, tracking +0.02em). Tabular figures for counts and durations. Map to text styles: 13 = `.body` (macOS), 11 = `.caption`/`.footnote` 11, 15 = `.title3`, 17 = `.title2`-ish, 22 = cover title (`.title` bold).

## Spacing and radii

4 pt grid. Common values: 4, 6, 8, 10, 12, 16, 20, 24.

| Element | Radius |
|---|---|
| Main window / Settings window / sheets / alerts | 18 |
| Sidebar (glass) | 16 |
| Panes, course cover | 14 |
| Panel card (`pcard`) | 16 |
| Menu bar panel | 26 |
| Rows (hover/selection) | 8 |
| Buttons / capsules | height ÷ 2 (capsule) |
| Segmented control | 9 (track), 7 (thumb) |
| Course chip | 5 |
| Menus | 12 (items 6) |

Use continuous corners (`RoundedRectangle(cornerRadius:style: .continuous)`).

## Components (sizes in pt)

| Component | Spec |
|---|---|
| Main window | 1280×820 in the mockup; sidebar 232 wide inset 8 pt; toolbar 60 tall |
| Toolbar capsule groups (`cap`) | 36 tall, glass; buttons 28×28 inside (`tbb`) |
| Pane header (`ph`) | min 48 tall; title 15 pt semibold + secondary note |
| Row (lesson/file) | 40 tall, radius 8, padding 0 8, gap 10; actions appear on hover/focus/selection |
| Lesson checkbox | **20 pt circle in a 24 pt hit area**; ring 1.25 pt `ter`; hover ring `sec` + 3 pt faint green halo; checked = `ok` vertical gradient (top 20% lighter) + inner top highlight + hairline + tiny green shadow; check mark 12 pt, white (dark mode: `#06210f`). Reminders-style. |
| Course chip (`cab`) | 18 tall, min 50 wide, radius 5, 10.5 pt bold, course tint bg + ink |
| Badge (`bdg`) | 18 tall, min 18 wide, radius 9, 11 pt semibold |
| Button (`btn`) | 28 tall, radius 14, `fill-2`, 500 weight; primary = graphite |
| Icon button (`icb`) | 28×28, radius 14, `sec` color |
| Big buttons on cover / panel (`cbtn`, `mk` «In aula») | 32 tall, radius 16 |
| Segmented (`seg`) | track `fill-2`, padding 2, gap 2, thumb slides (see motion) |
| Course cover | 124 tall, radius 14, course artwork + gradient, white title 22 pt |
| Menu bar panel | 380 wide, padding 10, radius 26, glass; one card per course |
| Panel card (`pcard`) | padding 12, radius 16, course tint gradient, hairline |
| Lesson histogram (`hist`) | 18 tall, one bar per lesson (radius 2, gap 2) on a `fill-2` track. Each bar fills in the course color to the share watched (done = full; started = partial, min 14%; not started = empty). A newly published lesson is outlined 1.5 pt in `new`. |
| Progress (`prog`) | 44×4, radius 2, course color |
| Toast | 40 tall capsule, bottom center, glass, icon + text + «Annulla» |
| Selection bar (`selbar`) | 48 tall capsule floating at the bottom of the lessons pane, glass |
| File icon (`fi`) | 22×26 page with folded corner, extension label colored by type |
| «Risolvi» / attention row (`calm`) | 36 tall, radius 12, `fill`, amber dot + bold count + secondary text + chevron. Deliberately quiet: no colored banner. |
| Menus (`dd`) | min 236 wide, padding 5, radius 12; items 24 tall, radius 6, shortcut right-aligned in `sec` |

## Icons

Use **SF Symbols** wherever one exists (they get weight/scale and RTL for free). The custom SVGs in `design/assets/icons/` are what the mockup draws; mapping (closest symbol, check in the SF Symbols app):

| Mockup icon | SF Symbol | Mockup icon | SF Symbol |
|---|---|---|---|
| home | `house` | bookmark | `bookmark` / `bookmark.fill` |
| tray | `tray` | gear | `gearshape` |
| search | `magnifyingglass` | sync | `arrow.triangle.2.circlepath` |
| stop | `stop.fill` | play / pause / pauseS | `play.fill` / `pause.fill` |
| playc | `play.circle` | check | `checkmark` |
| eye | `eye` | pencil | `pencil` |
| trash | `trash` | folder | `folder` |
| more | `ellipsis` | chevL / chevR / chevD | `chevron.left` / `.right` / `.down` |
| chevUD | `chevron.up.chevron.down` | plus | `plus` |
| link | `link` | globe | `globe` |
| x | `xmark` | back10 / fwd10 | `gobackward.10` / `goforward.10` |
| wave | `waveform` | pip | `pip` |
| full | `arrow.up.left.and.arrow.down.right` | zoom | `plus.magnifyingglass` |
| keyboard | `keyboard` | person | `person` |
| cloudoff | `icloud.slash` | warn / warnS | `exclamationmark.triangle` / `exclamationmark` |
| columns («Organizza») | `square.split.2x1` | arrowR | `arrow.right` |
| undo | `arrow.uturn.backward` | list / grid | `list.bullet` / `square.grid.2x2` |
| doc | `doc` | power | `power` |
| slider | `slider.horizontal.3` | wifi | (mockup only) |
| **tocco** | custom (see below) | | |

**Menu bar icon («tocco», the graduation cap)**: custom template image, monochrome, 24×18 pt. States: idle (full), needs you (filled dot in the top-right corner, apart from the cap), retries by itself (ring), offline/paused (40%), **syncing = the glyph fills bottom→top from 0 to 100% over a 30%-opacity base, then a small spring «pop» when complete**. No spinner. Full build instructions: spec 08.
