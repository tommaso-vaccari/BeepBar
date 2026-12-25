# UI fidelity reference harness

The reference renderer uses macOS AppKit and WKWebView, compiled with the Xcode
command line tools. It runs offline, uses an ephemeral WebKit data store, and
does not launch BeepBar. No Swift package, Python package, npm, or Chrome is
required. Run it in a logged-in macOS desktop session where WebKit child
processes are permitted. Rendering through a restrictive execution sandbox can
fail with `WebKit content process terminated` before any page is loaded.

From the repository root:

```sh
scripts/fidelity/render-reference.sh --out FidelityReports/local
scripts/fidelity/render-motion.sh --out FidelityReports/local

# Smaller runs; board names may also include the .dc.html suffix.
scripts/fidelity/render-reference.sh --boards AppHome,AppHomeDark,MenuPanel --scale 2 --out FidelityReports/smoke
scripts/fidelity/render-motion.sh --motions sheet-add-open,rolling-digits --scale 1 --out FidelityReports/smoke
```

`--out` is the run directory, **not** its `reference` subdirectory. Omit it to
create a UTC timestamped directory under `FidelityReports/`. `--scale` accepts
1 or 2 and defaults to 2. Motion captures are 60 fps, including zero and the
exact final time. Each invocation exits nonzero if any requested item fails,
continues with the other items, and writes a machine-readable failure report.
The wrapper caches its compiled tool in the system temporary directory.

## Output contract

```text
FidelityReports/<run>/
  reference/
    AppHome.png
    AppHomeDark.png
    MenuPanel.png
    manifest.json
  reference-motion/
    <Motion>/
      0.000.png
      16.667.png
      33.333.png
      ...
      timing.json
  reference-report.json
  reference-motion-report.json
```

Board filenames remove `.dc.html`. The manifest is a JSON array with exactly
these fields per successfully rendered board:

```json
[{"board":"AppHome","title":"Home — metà lezioni, metà materiali","width":1440,"height":900,"scale":2,"dark":false}]
```

Width and height are canvas CSS pixels; PNG pixel dimensions are width × scale
and height × scale. App boards are 1440 × 900; panel and standalone boards keep
their individual canvas sizes. Dark appearance follows the resolved `dark`
prop, including states such as `MenuPanel3` whose name does not end in `Dark`.
The native window uses the matching AppKit appearance too.

The manifest describes the successful selections from the **latest static
invocation**. Use a fresh run directory for a full comparison; do not infer
membership from a directory glob after multiple subset runs. Retrying an item
removes its previous image or motion directory before rendering. Failed motion
captures may contain partial frames; only entries in the report's `completed`
array, with `timing.json`, are complete.

Frame filenames are milliseconds with three decimal places. Sort them
numerically. The sampling clock uses the unrounded `frameIndex * 1000 / 60`;
filenames alone are rounded. Motion frame crops, when requested, are recorded
in CSS pixels in `timing.json`; consumers must apply that crop and scale to app
captures as well. Without a selector, a motion captures the entire board.

`timing.json` contains `motion`, `board`, `fps`, capture-window `duration`,
`scale`, `crop`, `frames`, and an `animations` array. Each animation has:

- `target`: a unique structural CSS selector within `x-dc`.
- `pseudoElement`: the effect's pseudo-element when WebKit exposes it.
- `kind`: `CSSAnimation`, `CSSTransition`, or the engine's animation class.
- `animation`: the animation name or transitioned property.
- `start`: milliseconds relative to the interaction, including timer-driven work.
- `timing`: the original `effect.getTiming()` result, including duration, delay,
  iterations, direction, fill, and easing.
- `keyframes`: the original `effect.getKeyframes()` result, including property
  values, offsets and per-keyframe easing.

CSS animations can report `timing.easing = "linear"` while their effective CSS
curve is in each keyframe's `easing`; retain both. Infinite values are encoded
as the string `"Infinity"`, so the file remains valid JSON. The top-level
`duration` is the sampling window, not a replacement for individual animation
durations or delays. Targets can be removed later in the interaction; their
recorded keyframes remain in the file.

## How the export is rendered

Since the 18 Dec export, every board is also a standalone `.dc.html` (including the 95 Windows `Win*` boards,
which link `win.css`), `canvas.json` lists boards under `artboards`, and the editor runtime ships in `_runtime/`.
The renderer accepts both `canvas.json` formats, drops `_runtime/` (replaced by `reference/runtime.js`), inlines
`app.css` or `win.css`, and takes a standalone board's state from its own `data-props` defaults; `boards.json` and
`reference/states.json` still apply on top. The standalone boards added by the 18 Dec export and the Windows reference set (`docs/windows/parity/reference/`) live on the `design` branch: `git worktree add .design origin/design` (ignored by Git), or set `BEEPBAR_DESIGN_DIR` to its `docs/new-ui/design`. Without it the renderer falls back to the prototype mappings.

The current export has no query/hash board selector and no separate app-board
HTML files. `Prototipo.dc.html` contains a `Component extends DCLogic`, a
`renderVals()` method, and `x-dc` templates with `sc-if`, `sc-for`, `{{…}}`
bindings and event handlers. Its referenced `support.js` is absent.

`reference/runtime.js` supplies just that template/runtime adapter. It evaluates
the original component logic and keeps DOM nodes stable by template path and
list item identity, so CSS transitions survive state updates. It does not
recreate the screens or motion curves. `canvas.json` determines the board list,
title and dimensions; `boards.json` supplies the original state props and
prototype defaults. `reference/states.json` supplies the additional December 7
states absent from the older `boards.json`. Existing standalone `.dc.html`
files use their own original templates and logic.

Fonts, image decoding and two layout frames complete before snapshots. Static
animations are paused at their end; an infinite animation is sampled at the
end of its first cycle. Prototype timers stay virtual, so a static toast does
not disappear while the renderer waits for fonts. Motion baselines advance
through pending setup work, finish their animations, and reset the clock.

Motion triggers execute against this settled baseline. The adapter flushes
layout, collects Web Animations (including CSS transitions), pauses them, and
seeks their `currentTime` before every snapshot. Prototype `setTimeout`
callbacks execute on the same virtual clock, so delayed Watchlist removal and
exit phases are captured without wall-clock sleeps. Newly created animations
are collected after each callback. Baseline animations are excluded from the
motion inventory. This harness supports the exported prototype's timeout-based
scheduler; a future prototype using intervals or animation-frame callbacks for
state changes will need equivalent virtual-clock support.

Motion preference is forced to `no-preference` in the local CSS and component
media queries, independently of the desktop's Reduce Motion setting. Synthetic
hover/press classes match the original `:hover`/`:active` rules in the in-memory
stylesheet. Native display scaling is normalized through `snapshotWidth` and
PNG dimensions are checked; the renderer never silently resizes a snapshot.
Network access is blocked by a content security policy in the generated page.
Navigation, layout and snapshot operations each have a 30-second timeout.

## Element geometry for the Windows parity check

`render-reference.sh --boards WinHome --boxes` also writes `<Board>.boxes.json` next to each PNG: the board name and
size plus the boxes (`name`, `selector`, `x`, `y`, `w`, `h`, CSS pixels, 0.5 rounding) of the elements listed in
`scripts/windows/parity-elements.json` (`--elements FILE` to use another list). Without `--boxes` the output is
unchanged. An entry is `{name, selector, boards?, each?, modalHides?}`; `each: N` measures the first N matches as
`name[0..N-1]`; `boards` takes globs (`!` excludes); hidden, fully clipped and (with `modalHides`) modal-covered
matches are omitted. Render at `--scale 2` (scale 1 fails on a few fractional-height tray boards). The committed
results are in `docs/windows/parity/reference/`; `scripts/windows/gen-parity-boards.py` builds the board map from them.

## Add a board

1. Add its entry to `docs/new-ui/design/canvas.json` with the exact title and size.
2. For a prototype state, add its props to `reference/states.json` (or the design
   export's `boards.json`). Props merge over `prototypeDefaults`. Use the
   prototype's actual `data-props` and `initial()` logic; do not infer a state
   merely from its title. For a standalone board, supply `<Board>.dc.html`.
3. Run the board subset, inspect its PNG alongside the supplied board WebP, and
   then run all boards. The prototype wins when older WebPs disagree.

Unavailable sources produce explicit failures. They are never substituted with
a different screen or an older WebP, which would hide missing design evidence.

## Add a motion

Add a named entry to `scripts/fidelity/motions.json`:

```json
{
  "sheet-add-open": {
    "board": "AppWatchlist",
    "trigger": "f.action('openAdd')",
    "duration": 600
  }
}
```

`board` selects the starting state; optional `props` overrides it. `duration`
is a positive sampling window in milliseconds, at most 30000. Optional
`selector` crops to the union of the target's initial/final bounds, expanded by
`padding` (default 20 CSS pixels) and clipped to the board. Leave the crop out
for effects that remove their target or move far beyond these bounds.

Trigger helpers are `f.action(renderValsActionName)`, `f.click(selector)` and
`f.class(selector, className)`. The original component is available through
`f.component`; direct state changes are useful for class-driven demo states.
`fid-hover` and `fid-active` exercise the source hover/press rules. Triggers
are trusted repository JavaScript. Keep names limited to letters, digits,
underscores and hyphens because names become output paths.

Capture long enough for the final delayed exit. For example, Watchlist done
uses a 650 ms pause before its 320 ms collapse and a 1000 ms state removal.
Inspect `timing.json` for actual targets and keyframes; a trigger that creates
no animations fails instead of producing an empty timing file.

The supplied list covers organize/add/shortcuts sheet entry and exit, alerts,
toasts, context menus, dropdowns, press, segmented/selection indicators,
sidebar selection, row hover, page cascades, Watchlist done/removal, In aula,
menu panel/rows, icon fill/pop, onboarding, skeleton pulse and rolling digits.
The source's loading treatment is a pulse, not a moving shimmer.

## Current export and verification status

Verified on a real macOS desktop session (run outside any sandbox). The canvas
has 167 boards. All 82 macOS app and menu-panel boards render from
`Prototipo.dc.html` plus a state (props from `boards.json` and
`reference/states.json`). The other 85 have no exported source: the Windows
boards (`Win*`), `AIMap`, `Account`, `Activity`, `AppIcon`, `AppIconOptions`,
`Courses`, `Main`, `MenuBar`, `Settings`. They fail explicitly. The repository
has no `.webp` for them either (`boards/` only holds the 63 macOS boards, all
of which render from the prototype, so no static fallback is needed; the
renderer still converts a board's `boards/<Board>.webp` to PNG, flagged
`"source": "static-webp"` in the manifest, if a board lacks a prototype state
but has a webp). `AIMap.png` exists only outside the repository.

Known differences from the WebPs, which are older: the prototype wins. The
Organize sheet shows page content through its glass because WKWebView snapshots
do not apply `backdrop-filter` blur (cancelling the animation or removing its
clip-path does not change this); compare sheets with that in mind.

Five `app.css` course covers use `/_blob/<id>` URLs whose assets are absent, so
course cover artwork renders as a flat colour tile. The report warns about this.

### Why the first attempt hung

WebKit only delivers `requestAnimationFrame` to a window that is on screen. The
renderer parked its window at (-20000, -20000), so `fidelity.settle()` awaited a
frame that never came (the 30 s per-call timeout then fired for every board; a
piped run printed nothing because stdout was block-buffered). Fixes: the window
sits at (0, 0) ordered to the back; `settle()` falls back to a real timer
instead of trusting rAF (also needed when the display sleeps); progress lines
(`[n/N] name`) are printed unbuffered; every JavaScript call reports which step
failed. Scroll-driven animations (`pscr`, `animation-timeline: scroll()`) are
skipped when freezing, since their time cannot be set (this broke MenuPanel7).
Crops are whole CSS pixels. Use `--scale 2` (default); `--scale 1` can fail the
snapshot-size check on odd-height crops.

## Source timing inventory (not live extraction)

These values come directly from the final rules in `app.css` and timer calls
in the prototype. They are useful implementation inputs, but they do **not**
replace a successful WebKit `timing.json` capture. In the table, E is
`cubic-bezier(.2,.8,.2,1)`, I is `cubic-bezier(.4,0,1,1)`, S is
`cubic-bezier(.34,1.56,.64,1)`, and SS is `cubic-bezier(.3,1.3,.5,1)`.

| Motion | Duration / delay | Easing |
| --- | --- | --- |
| Organize, add, shortcuts entry | 340 ms | E |
| Sheet exit | 220 ms; JS removes at 180 ms | I |
| Alert drop | 340 ms | E |
| Toast entry / exit | 380 / 200 ms | S / I |
| Context menu / dropdown entry | 180 ms | E |
| Button press / release | 80 / 300 ms | SS |
| Segmented indicator fallback | 340 ms | SS |
| Sidebar / anchored selection slide | 350 ms | cubic-bezier(.3,1.25,.5,1) |
| Row action hover | opacity 120 ms; translate 220 ms | ease / E |
| Page entrance, panel rows, onboarding content | 340 ms; block steps 70 ms, row steps 35 ms | E |
| Page row baseline delay / panel row baseline delay | 110 / 50 ms | — |
| Done check pop / fill / stroke | 420 / 300 / 240 ms; stroke delay 110 ms | E / S / E |
| Watchlist row collapse | 320 ms after 650 ms + row index × 70 ms; JS removes at 1000 ms + cascade | E |
| In aula toast / rolling count feedback | 380 / 300 ms | S / E |
| Menu panel entry / exit | 280 / 140 ms | E / ease-in |
| Menu icon fill / done pop | 320 / 500 ms | E / S |
| Skeleton pulse | 1400 ms, infinite; stagger −450 / −900 ms | ease-in-out |
| Rolling digits | 300 ms | E |

The sheet exit discrepancy is preserved: its declared CSS animation is longer
than the prototype's removal timer. Deterministic capture executes that timer
and shows the actual visible lifetime rather than extending it artificially.


## App capture and compare

The app side of the fidelity harness: it drives the isolated preview harness (`BeepbarGlass`, never the installed app), captures each board's window, and compares it with the reference (rendered prototype, or the static `docs/new-ui/design/boards/*.webp` when no render exists). Everything lives in `scripts/fidelity/`; output goes to `FidelityReports/<run>/` (git-ignored).

### One command

```
scripts/fidelity/run.sh [--run <name>] [--boards AppHome,MenuPanel] [--motions sheet-add-open] [--no-build] [--skip-reference]
```

It calls `render-reference.sh` when present, then `capture-app.sh`, optionally `capture-app-motion.sh`, then `compare`, and prints the path of `report.html`. The terminal needs the Screen Recording permission (window capture with `screencapture -l`, motion with ScreenCaptureKit).

Layout produced by this side: `app/<Board>.png`, `app-motion/<Motion>/<ms>.png` (ms relative to the trigger), `compare/<Board>.{side,overlay,diff}.png`, `compare/motion-<Motion>.png` (filmstrip, reference above app), `compare/results.json`, `report.html` (worst first), `gaps.md` (score and differing regions per board, a mechanical backlog).

### Boards map: `boards-app.json`

One entry per board of `canvas.json`: `flags` (the exact harness arguments, always with `--language=it`), `kind` (window, settings, onboarding, player, panel), `refCrop` (the part of the reference board the captured window covers, in board points: app windows sit at 80,50 and are 1280×820 on the 1440×900 desktop; a panel's height 0 means "to the board's bottom margin"), `appInset` (points trimmed from the capture; the panel harness pads the panel by 24). Boards the harness cannot reach have `"missing": "<what is needed>"`; Windows and design-sheet boards have `"skip"`.

Reproduce one board by hand, for example:

```
.build/debug/BeepbarGlass --ui-preview --shell-preview --sample-now=2026-12-02T10:43:00+01:00 --page=course --course=101 --organize=1 --appearance=dark --language=it
```

(`BeepbarGlass` is built as in the common brief; `capture-app.sh` builds it unless `--no-build`.)

### Harness flags added for fidelity (DEBUG only)

- `--appearance=dark`: alias of `--gallery-scheme=dark`, for shell, panel, onboarding and lecture harnesses.
- `--sample-now=<ISO8601>`: fixes all preview sample dates and relative labels. It is accepted only by DEBUG `--ui-preview` runs; fidelity boards use `2026-12-02T10:43:00+01:00` (Europe/Rome).
- `--window-origin=x,y`: fixed screen position of the shell window.
- `--trigger=<action>@<seconds>[,…]`: runs a UI action after a delay, prints `shell-preview-trigger <action> <epoch>`. Actions: `organize-open`, `organize-step-1..4`, `shortcuts-open|close`, `unsync-open`, `add-sheet-open|close`, `go-home|watchlist|news|course-<id>`, `sync-state-<state>`.
- `shell-preview-ready` on stderr: window up and run loop idle for about 1.2 s; the scripts take their still after it. Every harness (shell, settings, onboarding, lecture, panel) also prints `shell-preview-window <number>`.

The code is `PreviewFlags` in `Sources/BeepbarApp/Debug/ShellPreview.swift`.

### Motion

`motions-app.json` maps the motion names of `motions.json` to harness flags plus a `--trigger`. `capture-app-motion.sh <Motion> [--out dir]` records the window at up to 60 fps (ScreenCaptureKit delivers a frame only when the window changes) from before the trigger to the motion's duration, and renames the frames to milliseconds since the trigger. Motions with `"missing"` need a trigger the harness does not have yet.

### Known limits

- Native menus (context menus, menu-bar menus) cannot be captured per window.
- A SwiftUI sheet is a separate child window: the window capture shows it, but its slide-in may be cut in motion capture.
- Panel and settings `refCrop` values were measured on the static webp boards; check them against the prototype render and adjust in `boards-app.json`.
- The `compare` score is a plain per-pixel threshold diff; use `report.html` side-by-side and overlay to judge, then write the semantic gap list.
