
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

The code is `PreviewFlags` in `Sources/BeepbarApp/ShellPreview.swift`.

### Motion

`motions-app.json` maps the motion names of `motions.json` to harness flags plus a `--trigger`. `capture-app-motion.sh <Motion> [--out dir]` records the window at up to 60 fps (ScreenCaptureKit delivers a frame only when the window changes) from before the trigger to the motion's duration, and renames the frames to milliseconds since the trigger. Motions with `"missing"` need a trigger the harness does not have yet.

### Known limits

- Native menus (context menus, menu-bar menus) cannot be captured per window.
- A SwiftUI sheet is a separate child window: the window capture shows it, but its slide-in may be cut in motion capture.
- Panel and settings `refCrop` values were measured on the static webp boards; check them against the prototype render and adjust in `boards-app.json`.
- The `compare` score is a plain per-pixel threshold diff; use `report.html` side-by-side and overlay to judge, then write the semantic gap list.
