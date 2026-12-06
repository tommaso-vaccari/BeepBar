# New UI — material for agents

Work coordinated by the [plan](../new-ui-plan.md). Integration branch: `feature/new-ui` (from `dev`); each slice opens its PR into `feature/new-ui`. Everything agent-facing (briefs, docs, issues, PRs, comments) is in English.

| File | Contents | Who reads it |
|---|---|---|
| [`spec.md`](spec.md) | tokens, palette, typography, motion, states per slice, menus, shortcuts, IT→EN glossary, constraints | every agent, always |
| [`sync-rules.en.md`](sync-rules.en.md) · [`it`](sync-rules.it.md) | wave 5 sync rules (tracked rename/move, Trash = excluded, organize by week), decisions approved 4 Dec 2026 | wave 5, slices 3c and 3g |
| [`parity.md`](parity.md) | today's features → place in the mockup, and owner decisions | whoever touches a screen that replaces a page of today |
| [`design/`](design/) | mockup source (single prototype + standalone boards + `boards.json`) | every agent, **only its slice's boards** |
| `design/boards/*.webp` | reference images of the boards (2880×1800, WebP q92) | fidelity review |
| [`orchestrator.md`](orchestrator.md) | loop protocol of the orchestrator session: state, pacing, authorizations | the orchestrator |
| `briefs/<slice>.md` | each slice's brief, written by the main session | the slice's agent |

## Rules

1. **Fidelity:** implement exactly the mockup. An intentional difference (SwiftUI limit, accessibility, data that does not exist) is written in the PR with the board and the reason.
2. **Only the new design.** The archived boards (Main, Courses, Activity, Settings, MenuBar, Account) and the AI board are not in the repo and are not used.
3. **No feature of today is removed** because the mockup lacks it: see [`parity.md`](parity.md); it stays and is decided in wave 6.
4. **Token savings:** read `spec.md`, your brief and, from the prototype, only the markup and methods of your screen (search by name: `renderCourse`, `menuDefs`, `keyGroups`, the CSS class…), not the whole file.
5. **Fidelity proof:** the harness shows the slice's states with the `boards.json` values and the prototype's sample data; the PR compares screenshot and board, light and dark.

## Board images

`design/boards/` holds the 63 boards exported from the canvas (3 Dec 2026), converted to WebP q92 at the same resolution to keep the repo light (12 MB instead of 74). For a new export: same names as `boards.json`, then `cwebp -q 92 -m 6`. The AI board is not exported.

Menu bar icon handoff: [spec 08](spec/08-menu-bar-icon.md), [reference implementation (not compiled)](spec/MenuBarIcon.swift.txt), and [state sheet](design/assets/menubar-icon/menubar-icon-states.png). Updated companion specifications live in `spec/01-visual-system.md`, `spec/02-screens.md`, `spec/04-motion.md`, and `spec/06-implementation-notes.md`. The owner size exception is documented in spec 08 (#335).
