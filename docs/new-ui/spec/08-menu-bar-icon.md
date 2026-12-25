# 08 · Menu bar icon — how to build it

The status item shows BeepBar's graduation cap («tocco»), not SF Symbols. It changes with the sync state and, while syncing, **fills from bottom to top from 0 to 100%**. This replaces `menuBarSymbol(for:pause:)` (today: `arrow.triangle.2.circlepath`, `arrow.down.circle`, `clock.arrow.circlepath`, `wifi.slash`, `exclamationmark.triangle`, `pause.circle`) in `StatusItemController` (`Sources/BeepbarApp/App/BeepbarApp.swift`).

Files:

- `design/assets/menubar-icon/*.svg` — every state on the real 24×18 pt canvas (the reference for pixel checks).
- `design/assets/menubar-icon/menubar-icon-states.png` — all states, actual size and 2×, light and dark, plus an 8× view on a 1 pt grid.
- `spec/MenuBarIcon.swift.txt` — reference implementation: state mapping, drawing, animation. Not compiled here: adapt it.

![States](../design/assets/menubar-icon/menubar-icon-states.png)

## 1 · The image

| | Value |
|---|---|
| Canvas | **24 × 18 pt**, same size in every state (the item never changes width) |
| Kind | **Template image** (`isTemplate = true`): black + alpha only. macOS tints it for light/dark menu bars, the selected state and «Reduce transparency». Never use color. |
| Drawn as | vector, in code (`NSImage(size:flipped:true, drawingHandler:)`), so it's sharp at any scale and the fill can change every frame. No PNGs, no asset catalog entry. |
| Cap geometry | the app's `tocco` icon (24-unit grid) placed with **x' = 0.75·x + 3, y' = 0.75·y + 0.4** (y down). Paths, in the grid: board `M12 5 L21.5 9.5 L12 14 L2.5 9.5 Z`; skull cap `M6.5 11.6 V15.8 C8 17.3 9.9 18 12 18 C14.1 18 16 17.3 17.5 15.8 V11.6`; tassel `M21.5 9.5 V14.5` |
| Stroke | **1.35 pt** (1.8 in the grid), round caps, round joins |
| Cap bounds incl. stroke | x 4.2 – 19.8, **y 3.475 – 14.575** (the fill runs between these two y values) |
| Badge position | top-right corner of the canvas, **outside the cap** with a 1.5 pt clear gap. Dot: circle in rect (19, 1, 5, 5). Ring: circle in rect (19.5, 1.5, 4, 4), stroke 1 pt. |

**What was wrong before** (the dot overlapping the cap's corner, with a light halo around it): a template image can't have a colored halo, so the dot has to sit apart from the glyph. The badge is now in the free corner above the tassel. Nothing is cut out of the cap and it stays whole in every state.

## 2 · States

Three problem levels, as decided in #271 (what to do about it), each with its own look:

| State | Look | When (`AppSyncState`, Data Saver) |
|---|---|---|
| **Idle** | full cap | `.starting`, `.readyUnchecked`, `.synced` |
| **Syncing** | cap at **30%** + full-opacity copy clipped from the bottom up to the progress | `.syncing` (progress = `completed / total` from `SyncProgressStore`), `.checking` (total unknown → shows a **4% sliver**) |
| **Cancelling** | fill drains back to 0, no pop | `.cancelling` |
| **Needs you** | full cap + **filled dot** | Conflicts or remote changes waiting for a choice, `.conflicts`, `.recoveryBlocked`, `.loginRequired`, `.needsFolder`, `.failed(.authenticationExpired / .incompatibleResponse / .credentialUnavailable / .local)`, Polimi sign-in for recordings expired |
| **Retries by itself** | full cap + **ring** | `.partial`, `.failed(.serviceUnavailable / .partialSync)` |
| **Offline / paused** | cap at **40%** | `.failed(.connectivity)`, Data Saver pause shown |

Keep the switch exhaustive with no `default` (same rule as today): a new state must be placed on a level.

When several apply, highest first: a visible Data Saver pause (dimmed, also over a run); a check or sync in progress; a waiting choice (also over ring and offline); the last state's own level; an expired Polimi sign-in (only where the icon would be idle). `MenuBarIconState.from` is the only place that decides this.

## 3 · Animation

| Moment | Motion |
|---|---|
| Progress step | the fill eases from its current height to the new one in **0.32 s** (curve cubic-bezier(.2,.8,.2,1); `1 − (1 − t)³` is close enough). Progress arrives throttled (200 ms manual, 1 s automatic), so the icon moves smoothly between updates. |
| Sync starts | the fill starts empty and goes to 4% until the total is known |
| Sync ends without problems | the fill completes to 100% (≤ 0.32 s), then the full cap **pops**: scale **1.18× at 40% of 0.5 s**, then back to 1×, scaled around the canvas center (12, 9) |
| Sync ends with a problem | no pop: the problem state appears directly |
| Stop pressed | the fill drains to 0 in 0.32 s, then idle |
| Badge appears | none in the status item (the panel animates its own) |
| Reduce Motion | no easing and no pop: draw the current state at once |

Implementation notes:

- Redraw only while something moves (a `Timer` at 30 fps for 0.32–0.5 s). At rest nothing runs, in line with «quiet at rest».
- Drawing a 24×18 template vector image is cheap. Don't cache bitmaps for each %.
- Set the image from the main actor only, as today with `onMenuBarSymbolChange`. Rename it to `onMenuBarIconChange(MenuBarIconState)`, called when `syncState`, the pending choices, the visible Data Saver pause, the recordings sign-in or `progressStore.progress` change.

## 4 · Status item

```swift
statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength) // not squareLength: the image is 24 pt wide
statusItem.button?.imagePosition = .imageOnly
```

- The menu/panel behavior doesn't change.
- **Accessibility**: set `button.setAccessibilityLabel(…)` and `toolTip` to the state text, for example «BeepBar · sincronizzazione in corso, 64%» or «BeepBar · serve una tua scelta». The bilingual strings are in `MenuBarIconState.accessibilityText` in the reference file. VoiceOver must hear the state, because the badge is only visual.

## 5 · Checks before merging

1. Compare at 1× and 2× with `design/assets/menubar-icon/menubar-icon-states.png`: light and dark menu bar, with a light and a dark wallpaper (the bar is translucent), and with the item highlighted (panel open).
2. Turn on **Increase contrast** and **Reduce transparency**. The template image has to stay readable, and the 30% and 40% states must still read as the cap.
3. Turn on **Reduce Motion** and check that there is no pop and no easing.
4. On a MacBook with a notch the menu bar is taller. The image must stay 18 pt tall and centered, not scaled.
5. Run a sync with the panel closed and watch the fill end at 100% and pop. Then start a sync and press Stop: the fill should drain, with no pop.
6. Update the tests that check SF Symbol names (`Tests/BeepbarAppTests/App/LanguageResolutionTests.swift`, `menuBarSymbol(for:)`) so they check `MenuBarIconState.from(…)` for every `AppSyncState` and `AppFailure` instead.

## Owner size exception (#335)

The app keeps the owner-approved 13.3 pt cap ink height. It scales cap geometry and stroke uniformly by 13.3 / 11.1, preserves the badge’s 1.5 pt separation and relative corner placement, and uses one fixed 31 × 22 pt canvas for every state, including the completion pop. The image is centered without scaling in taller notch menu bars.

## Harness and verification handoff

Build with `swift build --product Beepbar`. In a restricted sandbox, place the module cache inside `.build` and use `--disable-sandbox` for SwiftPM's nested sandbox. Only launch the isolated `BeepbarGlass` harness with `--ui-preview --shell-preview --menubar-icon-states --language=it`. This DEBUG-only flag shows native, 2× and 3× vector images on light/dark backgrounds: idle, 0%, unknown total (4%), 25%, 50%, 75%, 100%, cancellation mid-drain, dot, ring, dimmed and pop peak.

The app uses spec 08's 30 fps during animation (the older ≤10 fps note in spec 04 is superseded). Known progress can reach a true 0%; the 4% sliver is reserved for an unknown total. Returning to a restored earlier result never authorizes a completion pop.

The build passed. Window capture was blocked in the restricted environment: LaunchServices/HIServices connections failed before the harness produced a window. Visual comparison, highlighted status item, notch placement, accessibility display settings and live fill/drain/pop remain to be checked on the desktop. Existing SF Symbol tests were left unchanged and were not run, following the task brief's explicit instruction not to write, fix or run tests.
