# 04 · Motion

Motion is part of the design: it confirms an action, shows where something went, and makes the app feel warm. Every animation is short, interruptible, and disabled or reduced with **Reduce Motion** (`@Environment(\.accessibilityReduceMotion)`). Source: the motion blocks at the end of `design/source/app.css`; play them in the prototype.

## Curves

| Name | CSS | SwiftUI |
|---|---|---|
| `ease` (default for enter/move) | cubic-bezier(.2,.8,.2,1) | `.timingCurve(0.2, 0.8, 0.2, 1, duration: d)` |
| `ease-in` (exits) | cubic-bezier(.4,0,1,1) | `.timingCurve(0.4, 0, 1, 1, duration: d)` / `.easeIn(duration:)` |
| `spring` (confirmations, pops; ~10% overshoot) | cubic-bezier(.34,1.56,.64,1) | `.spring(response: 0.35, dampingFraction: 0.68)` (or `.snappy(extraBounce: 0.15)`) |
| `spring-soft` (segmented thumb, gentle) | cubic-bezier(.3,1.3,.5,1) | `.spring(response: 0.34, dampingFraction: 0.8)` |

Rules: enter 0.2–0.35 s with `ease`; exit 0.14–0.2 s with `ease-in` (exits are faster than entrances); confirmations use `spring`; staggers 35–70 ms per item, capped at 5 items. Animate opacity, position and scale only (no layout thrash), except row height collapse.

## Signature moments

### Mark a lesson done (checkbox) — 0–450 ms

Reminders-style circle (spec 01). Timeline from the click (multi-select adds 45 ms per row):

| ms | What |
|---|---|
| 0–60 | press-in: circle scales to 0.88 |
| 0–300 | green fill blooms from the center (scale 0→1, `spring`) |
| 60–460 | faint ring ripple expands to 1.75× and fades |
| 110–350 | check mark draws on (stroke end 0→1, `ease`) |
| ~230 | circle overshoots to 1.1 |
| 420 | settles at 1.0 |

Unchecking: fill scales/fades back and the check retracts in ~160 ms (`ease-in`). SwiftUI: a `Circle` fill with `.scaleEffect` + `.opacity`, the check as a `Path` with `.trim(from: 0, to: progress)`, ripple as a stroked circle with scale/opacity; `phaseAnimator` or `keyframeAnimator` for the pop.

### Lesson leaves Home / Watchlist (strike and close) — 150–1000 ms

Runs together with the checkbox above:

| ms | What |
|---|---|
| 150–450 | a 1.5 pt rounded line (`sec`) draws left→right across the **title text only** (to its visible end when ellipsized), slightly below the text's center (x-height); title dims to 62%, subtitle to 55% |
| 450–650 | hold (the user sees what happened) |
| 650–970 | row closes: height 40→0, opacity 1→0, scale 0.96 (`ease`); rows below glide up — no jump |
| 1000 | lesson removed from the list (Home pulls the next one in at the bottom) |

Multi-select: +70 ms per row (max 5 steps). Undo during the animation cancels it; after removal the row re-enters (height 0→40 with a brief selection wash, 0.45 s). In the Course screen rows don't leave (only the checkbox animates). Reduce Motion: no strike sweep, no collapse — the row fades out.
SwiftUI: `List`/`LazyVStack` row with `.transition(.asymmetric(insertion: …, removal: .opacity.combined(with: .scale(0.96))))` and a delayed removal from the model (~650 ms) inside `withAnimation(.timingCurve(0.2,0.8,0.2,1, duration: 0.32))`; the strike is an overlay `Rectangle` with `.scaleEffect(x: progress, anchor: .leading)` sized to the text.

### Menu bar icon while syncing — fill 0→100% (full spec: 08)

The graduation-cap glyph sits at 30% opacity; a full-opacity copy is clipped from the bottom and rises with progress (each step 0.32 s `ease`). At 100%: brief spring pop (scale 1.18 at 40% of 0.5 s), then idle. No spinner. Progress = synced items / total (or time estimate). Drawn into the `NSStatusItem` button image (template), so redraw per step; keep it cheap (≤ 10 fps).

### «In aula»

Panel/Home card button: icon ticks (scale 1.35 at 45%, 0.42 s `spring`), then «Annulla» grows in beside it (width 0→auto + fade, 0.34 s). Course cover button: green flash + check draws (0.45 s). Lesson page «Segna come fatta»: pulse (1.06 at 40%, `spring` 0.42 s) + a green halo ring expanding 0→10 pt and fading (0.6 s), check pops, label crossfades.

## Navigation and surfaces

| Element | In | Out |
|---|---|---|
| Page change (sidebar/back) | panes fade + rise 6 pt, 0.34 s `ease`; course cover artwork settles from 1.06× (0.45 s) | instant (new page replaces) |
| Menu bar panel | from under the icon: opacity 0, scale 0.96, −6 pt → 1, 0.28 s `ease`; then header/rows fade-rise 0.32 s; course cards stagger 35 ms each (0.34 s); histograms wipe left→right 0.6 s; pies sweep 0.7 s | 0.14 s ease-in, scale 0.98, −4 pt |
| Menus / context menus | scale 0.96 → 1, −3 pt, 0.18 s; the chosen item blinks once (0.14 s) before closing | system |
| Sheets | from the top: −14 pt, scale 0.98, 0.34 s `ease`, scrim fades 0.22 s | 0.18 s ease-in |
| Alerts | scale 0.92 → 1, 0.32 s `spring` | 0.16 s ease-in |
| Shortcuts sheet | −6 pt, scale 0.97, 0.3 s; columns fade-rise staggered | 0.16 s |
| Quick Look | **zooms from the clicked row** (scale 0.3 → 1, origin = row), 0.32 s `ease`; ← → slides pages ±dx, 0.26 s | back toward the row, 0.16 s ease-in, scale 0.4 |
| Toast | rise 12 pt + scale 0.94 → 1, 0.38 s `spring` | 0.2 s ease-in, down 8 pt |
| Selection bar | rise 14 pt + scale 0.94, 0.4 s `spring` | fade |
| Segmented controls | thumb slides between segments, 0.34 s `spring-soft` | — |
| Theme change (Settings › Aspetto) | crossfade of the whole window, 0.4 s `ease` | — |

## Lists and files

| Event | Motion |
|---|---|
| Folder expands | children fade-rise from −6 pt, 0.3 s, staggered |
| File renamed / moved / restored | row gets a selection-color wash fading over 0.45 s; name settles from +3 pt |
| File to Trash / excluded / restored from excluded | row fades (0.24 s) then height collapses; Undo re-enters (0.45 s) |
| New badge / count change | badge pops from scale 0.4, 0.36–0.4 s `spring` |
| Sync status dot while syncing | breathes (opacity 1 ↔ 0.35, 1.4 s loop) |
| Sync button after a sync | icon settles (0.45 s); stop button pops in when syncing starts |

## Organize folders (sheet)

Steps slide horizontally (±dx, 0.3 s `ease`, direction follows Next/Back); a completed step's number turns into a check with a `spring` pop (0.36 s). Preview: files that change folder fly in from the left (−56 pt, 0.42 s). Step 3: ring and bar fill over 1.6 s (cubic-bezier(.45,0,.2,1)). Step 4: success check pops (0.45 s `spring`) and draws (0.3 s).

## Player

Play/pause icon swaps with a pop (from scale 0.5 + 2 px blur, 0.26 s `spring`); time/speed labels tick vertically (0.26 s); audio menu pops from its button (0.2 s); bookmark drops in when added (0.42 s `spring`).

## Ambient

Background aura blobs drift very slowly (42 s alternate loop, blur 70). Disable with Reduce Motion or Reduce Transparency, on battery saver, and on macOS 14–15 if it costs GPU.

## Reduce Motion

All of the above collapse to short crossfades (≤ 0.15 s) or nothing: no scaling, no sliding, no strike sweep, no ripple, no menu bar fill animation (jump to the current %), no aura. State changes must still be visible (checked state, toast).
