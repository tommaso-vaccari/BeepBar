# Windows UI: harness, hooks and test policy (proposal)

Status: proposal for `lorenzovitale1`, to be confirmed on #441. Scope: phase #445/#446 screens (#476–#491) and the
open Core follow-ups (#506, #509–#512). Decisions in #440 are not reopened here (a WebView/Tauri UI was
suggested in an outside discussion to reuse the HTML mockup; ADR-8 already chose WinUI 3).

The day-to-day how-to (setup, the per-screen loop, commands) is [ui-workflow.md](ui-workflow.md).

## 1. What worked on macOS, and what carries over

The Mac redesign reached mockup fidelity with one loop, run by agents without the owner in the middle:

1. **Reference renderer** (`scripts/fidelity/render-reference.sh`): renders each board of the design export
   (`docs/new-ui/design/*.dc.html` + `canvas.json` + `boards.json`) to PNG, offline, deterministic, virtual clock.
2. **App capture** (`scripts/fidelity/capture-app.sh`): launches the app with preview flags that load a fixture
   state per board (`scripts/fidelity/boards-app.json`: board → flags, crop), captures the window.
3. **Compare** (`scripts/fidelity/compare`): side-by-side + diff score + `report.html`.
4. **Agent loop**: an implementing agent builds a board, runs the harness for *its boards only*, reads the
   side-by-side PNGs itself (Claude reads images), fixes, repeats. The owner reviews the report, not every build.
5. **Generated tokens** (`scripts/fidelity/gen-palettes.py`): palettes generated from `app.css`, never hand-copied.

Docs: `docs/new-ui/fidelity.md` (output contract), `docs/new-ui/parity.md` (feature placement decisions).

For Windows, steps 2–5 carry over as designed in #477 and #476. Step 1 does **not** need porting: the
reference renderer runs on a Mac and its output is just PNGs (see §2).

## 2. Reference set (done on branch `win/477-design-export`)

- `docs/new-ui/design/` now holds the complete 18 Dec design export ("BeepBar — Mac-native redesign" in Claude):
  every board as a standalone `.dc.html` (95 `Win*`, the per-state `App*`/`MenuPanel*`; since 19 Dec the boards added by that export, `_runtime/` and its `assets/` live on the `design` branch, checked out at `.design`), `win.css`, the editor
  runtime under `_runtime/` and the course artwork under `assets/`. To refresh it, unzip a new project export over
  the folder (keep `boards.json`, `boards/` and `assets/menubar-icon/`, which are ours).
- The Mac reference renderer reads both `canvas.json` formats, inlines `win.css`, and takes each standalone
  board's state from its own `data-props` defaults. All 94 `Win*` boards render without failures.
- `docs/windows/parity/reference/<Board>.webp` on the `design` branch (WebP q92, 2× scale, 16 MB) + `manifest.json` (board, title,
  CSS size, dark): **the Windows reference set**. Windows never needs a WebView-based renderer. Regenerate on a
  Mac after a design change:

```sh
scripts/fidelity/render-reference.sh --boards <Win…> --scale 2 --out FidelityReports/win-ref
```

- Board sizes: 69 window boards are 1440×900 (the app window drawn on a Windows 11 desktop, as the Mac boards);
  tray boards are 440 wide; `WinTrayIcons` and `WinNotifica*` are sheets. The board map (§3) records the crop of
  the window inside each board, as `boards-app.json` does for the Mac.

## 3. Windows harness (#477), shaped for speed

- **Fixture launch**: `BeepBar.exe --parity <Board>` loads a fake engine with the board's golden contract fixture
  (`docs/windows/contract/<model>/<state>.json`, #461/#462) plus a fixed clock and language. Unknown board → exit
  code ≠ 0. Zero cost when the flag is absent (check once in `Main`, no harness types loaded otherwise).
- **Board map**: `scripts/windows/parity-boards.json`, generated (`python3 scripts/windows/gen-parity-boards.py`,
  `--check` for CI) from `canvas.json`, each board's `data-props` defaults and the boxes files. Per board: `kind`
  (`window`, `tray`, `sheet`), `page`, `dark`, `props` (the state a fixture must reproduce), `board` size and
  `window` = the rect of the captured surface inside the board (window frame, flyout panel, or the whole sheet,
  with optional `flyout` and sheet `regions`). Fields are documented in the file's `_doc`. The 94 boards are all
  reachable by construction; the app-side reason for an unreachable one goes in the harness, not here.
- **Capture inside the app, not by screen grab**: with `--parity <Board> --snapshot <out.png>` the app renders
  the root element with `RenderTargetBitmap` after first layout + image decode, writes the PNG and exits. No
  screen-capture permission, no window focus, works on a locked CI session, ~1 s per board. Limitation:
  Mica and the system title bar are not in a `RenderTargetBitmap`; for those boards add `--snapshot-window`
  (Windows.Graphics.Capture of the HWND), used only for the shell/title-bar boards.
- **Compare + report**: `scripts/windows/parity.py` (Python 3.12+, Pillow + numpy, Windows and macOS). The score
  is a signal, the gate is human review (#477).

```sh
python -m venv .venv-parity && .venv-parity/bin/pip install -r scripts/windows/requirements-parity.txt  # Scripts\ on Windows
python scripts/windows/parity.py --run <dir> [--boards WinHome,WinCourse] [--ref docs/windows/parity/reference] [--map scripts/windows/parity-boards.json]
python -m unittest scripts/windows/test_parity.py
```

  `<dir>/app/<Board>.png` (window only, any DPI) and optional `<Board>.boxes.json` (DIP, window-relative, with
  `"scale"`) go in; `<dir>/report/` comes out: `<Board>.png` (reference | app | diff heatmap), `<Board>.metrics.json`,
  `metrics.json`, `report.html` (sortable by score, dark/light noted). The reference is cropped to the map's
  `window` and the app capture is resampled to the reference scale. Metrics: % of pixels whose max channel
  difference is > 24/255, SSIM (grayscale, 7×7 uniform window, K1 0.01, K2 0.03), and with both boxes files the
  per-element offset (dx, dy, dw, dh in DIP, flagged above 2), elements missing in the app and extra ones. A board
  without a capture is listed as "not captured". Exit 0 when the comparison ran, 1 for harness errors, 2 for
  unknown boards. Output is deterministic.
- **Where it is authoritative**: Lorenzo's real Windows 11 PC. CI (`windows-2022`, a Server 2022 / Windows 10
  base) has no Mica and probably no Segoe UI Variable, so CI parity is a smoke run that the harness works, not a
  visual reference. Check whether `windows-2025` ships Segoe UI Variable before relying on it.
- **Geometry check, not only pixels**: an HTML mockup and native XAML never match pixel for pixel (font
  hinting, antialiasing, compositing), so the pixel score alone is noisy. Add a structural signal. The reference
  renderer measures named elements (`render-reference.sh --boxes`, selectors in `scripts/windows/parity-elements.json`)
  and writes `docs/windows/parity/reference/<Board>.boxes.json` (CSS pixels in board space, 0.5 rounding). The
  app reads the same elements' bounds through UI Automation and reports the offset per element (target ≤ 2 DIP)
  and any element missing. **Naming contract**: an element's `name` (dotted, e.g. `nav.item[2]`, `home.toWatch.row[0]`,
  `tray.panel`) is the `AutomationProperties.AutomationId` the WinUI element must expose; a list uses `name[i]` in
  document order. Boxes are clipped to scroll panes, and elements that are hidden, or under a modal scrim for page
  elements, are omitted. This tells an agent *what* to move.
- **Agent eyes and hands on the running app**: for interaction checks (click, invoke, read the UIA tree, the
  Narrator names required by every screen issue) use UI Automation from the harness, or Microsoft's `winapp`
  CLI (`winapp ui inspect | screenshot | click | invoke`) if it fits; check it is available and maintained first.
- **Deterministic state**: fixed date/time (the boards show 2 Dec 2026 10:43), fixture data, language, theme,
  window size and DPI, animations settled, no network. Anything not fixed makes the report noisy.
- **Motion**: no pixel motion harness on Windows. ADR-8 says native Fluent controls and motion, not copies;
  timings are checked by reading the mockup's `timing.json` (the Mac motion renderer already extracts it).

## 4. Hooks

### Claude Code hooks (personal: copy into the Windows checkout's `.claude/settings.local.json`)

The template is `scripts/windows/claude-settings.example.json`; it wires two scripts:

| Hook | Script | Runs | Why |
|---|---|---|---|
| `PostToolUse` on `Edit\|Write\|MultiEdit` | `scripts/windows/hooks/post_edit.py` | `windows/app/**/*.cs\|*.xaml`: incremental `dotnet build` of `BeepBar.sln`, then `lint-visual-values.py`. `Sources/<Target>/**.swift`, `Tests/<Target>/**.swift`: `swift build --target <Target>`. Anything else: nothing. | A compile error surfaces on the edit that caused it (exit 2 feeds the output tail back to the agent), in seconds, without running tests. Generated `Theme/`/`Strings/` and missing tools are skipped. |
| `Stop` | `scripts/windows/hooks/stop.py` | `affected.py` on the working tree | When the diff needs commit-level checks, it blocks the stop **once per diff** with the list, so the agent runs exactly those (or says why not) before saying "done". It never runs a check itself. |

The lint (#476) fails when XAML or C# under `windows/app/` contains a colour literal, font size, radius or weight
that is not a theme resource from the generated token file. The agent then cannot "eyeball" a value; it must
come from `win.css`.

The hooks build and lint; they never run test suites. That is the main time saving: a test run is a deliberate step.

### Git hooks

- Keep the repository hooks (`git config --local core.hooksPath .githooks`). `pre-push` on a development branch
  is only a diff check: cheap.
- The `reference-transaction` hook runs `scripts/verify.sh` (macOS) when `dev` moves. Merges into `dev` are done
  by a macOS maintainer (ADR-5), so on Windows it never needs to run; do not merge into `dev` from Windows.
- Optional Windows `pre-push` add-on: when pushing to `windows`, run `./scripts/ci-local.ps1 -Fast` only if
  `affected.py` reports Core paths. UI-only pushes skip it (CI runs it anyway, and it is required there).

## 5. Test policy: test what the change can break, once

`python scripts/windows/affected.py` maps `git diff origin/windows...HEAD` plus uncommitted changes to checks
(`--summary`, `--json`, `--files …`, `--base origin/dev`), reusing the path lists of the `changes` filter in
`windows-core.yml`. It only reads git; tests: `python -m unittest scripts/windows/test_affected.py`.

| Changed paths | Before commit (agent) | Before PR | CI |
|---|---|---|---|
| `windows/app/**` view/XAML only | build (hook) + `parity.py --boards <issue's boards>` | `dotnet test --filter <Area>` + parity report attached | `windows-app.yml` |
| `windows/app/**` interop / view state | build + `dotnet test --filter <Area>` | full `dotnet test` (fast) | `windows-app.yml` |
| `Sources/BeepbarEngine/**`, contract fixtures | `swift test --filter <touched suite>` | `ci-local.ps1 -Fast` + macOS `Test (dev)` on the PR | both |
| Core data-safety paths (sync, FileStore, recovery, trash, journal) | targeted suite + new fault-injection test | `ci-local.ps1` full + independent review (AGENTS.md) | both, arm64 dispatched |
| docs, scripts only | nothing | nothing | filtered out |

Rules:

- Implementing agents run **targeted** tests only; the lead runs the wider set **once** before push (as #468 says).
- No full Core suite locally for a UI-only change: no Core path changed, the `changes` filter skips it in CI too.
- Screens (#478–#491): follow the Mac lesson ("finish the app first"): build + parity + owner tries a build;
  view-state unit tests are written when the screen is accepted, not on every iteration. Data-safety code never
  takes this shortcut.
- A failing test is investigated, never skipped; `withKnownIssue` only with an issue number (as #511/#512 do).
- arm64: CI only (`workflow_dispatch` on the branch before merging Core changes), never locally.

## 6. Orchestration (what we used on the Mac)

- One lead agent per area decides and splits; at most 4 implementing agents at once, each in its own worktree
  and `win/<issue>-<topic>` branch. Larger slices to a strong model, test fixes and precisely scoped slices to a
  cheaper one.
- Each brief names: the issue, the boards, the fixture states, the files it may touch, the exact checks from §5.
- Screens that share no files run in parallel once #468 (scaffold), #476 (tokens) and #477 (harness) exist; the
  shell (#478) goes first because every page lives inside it.

- Definition of done for a screen agent: the parity report for its boards is attached and every remaining
  difference is listed and justified (native control vs mockup). "It compiles" is not done.

## 7. Suggested order

1. Land §2 (`win/477-design-export`) so the reference set is on `dev`, then merge `dev` into `windows`.
2. #468 scaffold → #476 tokens (generated from `win.css`, reuse the `gen-palettes.py` approach) → #477 harness.
3. **Vertical slice first**: #478 shell + #481 `WinHome` to full parity, end to end (fixture, capture, geometry,
   report, owner review). Only then fan out: #479 tray panel, #480 onboarding, the rest. The first slice is where
   the harness gets fixed; four agents hitting an unfinished harness at once waste the most time.
4. Core follow-ups in parallel (PRs into `dev`): #506 and #512 first (data safety: fault injection + review),
   then #509 (may reveal more bugs: file each separately), #510, and #511 (small, P3).

## 8. Materials for the Windows team

- `AGENTS.md`, #440 (ADR, budgets), #441 (coordination), #443 ordering comment.
- `docs/new-ui/fidelity.md`, `docs/new-ui/parity.md`, `scripts/fidelity/` (the Mac harness to mirror).
- `docs/new-ui/design/win.css`, `canvas.json`; `Win*.dc.html` are on the `design` branch (open one through a local web server to click
  through the prototype: `python3 -m http.server` in that folder, then `WinPrototipo.dc.html`).
- `docs/windows/parity/reference/` on the `design` branch (the rendered boards to compare against).
- `docs/ci.md`, `scripts/ci-local.ps1`, `docs/windows-c-api.md`.
- Mac app as ground truth for behaviour and texts: `Sources/BeepbarApp/` (strings via `tr`, see #476 parity script).
