# Working on a Windows screen: the practical loop

This is the how-to for the Windows UI work items (#468, #476–#491). The decisions are in #440 (ADR-8). Read this page once, then follow it
for every screen.

## What you already have

| Need | Where | Who keeps it current |
|---|---|---|
| What the screen must look like | `docs/windows/parity/reference/<Board>.webp` on the `design` branch (94 boards, 2×) | Mac side, after each design export |
| Where every named element sits | `docs/windows/parity/reference/<Board>.boxes.json` | Mac side (`render-reference.sh --boxes`) |
| Which board is which page and state | `scripts/windows/parity-boards.json` (`kind`, `page`, `dark`, `props`, `window`) | Mac side (`gen-parity-boards.py`) |
| The clickable prototype | `docs/new-ui/design/WinPrototipo.dc.html` (run `python -m http.server` in that folder) | design export |
| Colours, type ramp, radii, spacing, motion | `windows/app/BeepBar.App/Theme/*.xaml` (keys `Bb…`) | generated, `gen-tokens.py` |
| Colours and type at a glance, light and dark | Debug build: `BeepBar.exe --preview-tokens [palette] --snapshot <file.png>` | `Pages/TokenGallery.cs` |
| Every user-facing string, it + en | `windows/app/BeepBar.App/Strings/*/Resources.resw` | generated, `string-parity.py` |
| App icon (the tray icon is drawn by `Tray/TrayIconDrawing.cs`) | `windows/app/BeepBar.App/Assets/` (`README.md` maps tray icon → engine status) | generated, `render-icons.sh` (macOS) |
| Compare app vs reference | `scripts/windows/parity.py` | shared |
| Which checks a change needs | `scripts/windows/affected.py` | shared |

Generated files are never edited by hand. If a value or a text is wrong, it is wrong in the source (`win.css`,
the Mac strings, the design): say so on the work item and the Mac side regenerates.

## One-time setup on the Windows PC

```powershell
./scripts/windows/env.ps1                      # every new shell (VS dev shell, Swift, SQLite)
git config --local core.hooksPath .githooks    # repository git hooks (pre-push = diff check)
py -3.12 -m venv .venv-parity
.venv-parity\Scripts\pip install -r scripts/windows/requirements-parity.txt
git fetch origin design
git worktree add --detach .design origin/design   # the mockup images; .design/ is ignored
```

Claude Code hooks: copy `scripts/windows/claude-settings.example.json` into `.claude/settings.local.json` (merge
it if you already have one). From then on:

- **every edit** of a `.cs`/`.xaml` under `windows/app/` runs an incremental `dotnet build` and the visual-values
  lint; an edit of a Swift file builds only its target. A failure is fed straight back to the agent. No tests run.
- **when the agent is about to stop**, it is shown, once per diff, the checks this diff needs (from
  `affected.py`), so it runs exactly those and nothing else.

`.venv-parity/` and `.claude/settings.local.json` stay local (do not commit them).

## The app side (#477)

`BeepBar.exe --parity <Board> --snapshot <run>\app\<Board>.png` (Debug builds) shows one board, writes what
`parity.py` needs and exits. An unknown board exits with 2. Release builds contain none of this code.

- `<Board>.png` is the page drawn with `RenderTargetBitmap`: the window need not be in front, any DPI. Mica and the
  system title bar are not in it.
- `<Board>.boxes.json` holds the bounds of every element whose `AutomationId` is a name in
  `scripts/windows/parity-elements.json` (e.g. `titlebar`, `nav.item[2]`, `home.course[0]`, `tray.panel`), in DIP,
  relative to the page:

  ```json
  {"scale": 1.5, "elements": [{"name": "nav.item[0]", "x": 12, "y": 48, "w": 288, "h": 36}]}
  ```

  Give the matching XAML element `AutomationProperties.AutomationId="nav.item[0]"` (set it from the list index for
  repeated items); list items use `name[i]` in on-screen order. Narrator and UI Automation tests use the same id. Boxes are
  clipped to scroll panes; elements that are hidden, or under a modal scrim, are left out. The target is an offset of at most
  2 DIP.

**A page of the real app joins the harness in three steps** (`windows/app/BeepBar.App/Harness/`):

1. `Fixtures.json`: under `boards`, the members of the read models that differ from `base` for this board (take them
   from `props` in `parity-boards.json`). A read model that `base` lacks goes there first, and in `ParityFixtureTests`,
   which checks that every result follows the contract.
2. `ParityHarness.Pages`: the board, the function that builds the page from a `ParityContext` (an `Engine` on those
   documents, a clock stopped at 2 Dec 2026 10:43, Italian texts) and its size.
3. `scripts/windows/parity-app-boards.txt`: the board's name, if it is new. CI and the capture script read this list.

Boards that are not in `ParityHarness.Pages` are drawn by the design previews (`HomePreview`), with sample data of
their own. Remove a board there when the real page takes it over.

Elements of the board that are outside the captured window (the drawn desktop taskbar, for example) are ignored.

`-SelfTest` captures a page of known colours and positions and fails on any difference: run it when a report looks wrong
everywhere, to tell a broken capture from a broken page.

## The loop for one screen

1. **Pick the boards.** The work item names them; otherwise list the boards of a page:

   ```powershell
   python -c "import json;b=json.load(open('scripts/windows/parity-boards.json'))['boards'];print([k for k,v in b.items() if v['page']=='home'])"
   ```

   Open the `.webp` and the prototype, and compare with the Mac app (the ground truth for texts and behaviour).
2. **Build the screen** with native WinUI 3 controls, theme keys from `Theme/` (`{ThemeResource BbLabelBrush}`,
   `{StaticResource BbTypeBodySize}`…) and strings from the `.resw`. The keys are plain names (`1_conflict_to_resolve_1aaeda`), not `x:Uid`
   property keys: read them with `ResourceLoader` (a small `{local:Str Key=…}` markup extension keeps XAML short;
   decide it in #468). The `<comment>` of each entry names the Mac file it comes from. The lint refuses a literal colour,
   font size, weight or corner radius; if you really need one, add it to `scripts/windows/lint-visual-values-allow.txt`
   with a reason.
3. **Capture and compare**, light and dark:

   ```powershell
   $run = "$env:TEMP\parity\home"
   ./scripts/windows/capture-home-parity.ps1 -Executable <app>\BeepBar.exe -RunDirectory $run -Boards WinHome,WinHomeDark `
     -ReferenceDirectory .design\docs\windows\parity\reference -Python .venv-parity\Scripts\python.exe
   start "$run\report\report.html"
   ```

   Read the report: side-by-side (reference | app | diff heatmap), score (SSIM %), and the element list. Fix the
   elements flagged above 2 DIP and the ones listed as missing, then capture again. The score is a signal: text
   antialiasing and Mica never match an HTML mockup exactly, so judge the side-by-side, not a number.
4. **Repeat 2–3** until the side-by-side looks the same. Do not write view-state unit tests on every iteration;
   write them when the screen is accepted (see the test policy below).

## Before committing and before the PR

```powershell
python scripts/windows/affected.py            # what this diff needs: before commit / before PR / CI
```

Run what it lists under "Before commit", nothing more. Before the PR, run its "Before the PR" list once and attach
the parity report (light and dark side-by-side PNGs) to the PR, next to the boards it implements. A screen PR is
done when that report is attached and the owner has tried a build.

## Test policy: test what the change can break, once

`python scripts/windows/affected.py` maps the diff to these checks. It only reads git.

| Changed paths | Before commit (agent) | Before PR | CI |
|---|---|---|---|
| `windows/app/**` view/XAML only | build (hook) + `parity.py --boards <issue's boards>` | `dotnet test --filter <Area>` + parity report attached | full gate on `dev` |
| `windows/app/**` interop / view state | build + `dotnet test --filter <Area>` | full `dotnet test` (fast) | full gate on `dev` |
| `Sources/BeepbarEngine/**`, contract fixtures | `swift test --filter <touched suite>` | `ci-local.ps1 -Fast` + macOS `ci-local.sh full` | full gate on `dev` |
| Core data-safety paths (sync, FileStore, recovery, trash, journal) | targeted suite + new fault-injection test | `ci-local.ps1` full + independent review (AGENTS.md) | full gate on `dev`, `Windows Core` by hand for arm64 |
| docs, scripts only | nothing | nothing | filtered out |

- Implementing agents run **targeted** tests only; the lead runs the wider set **once** before the push.
- View-state tests are written when the screen is accepted, not on every iteration. Data-safety code never takes this shortcut.
- A failing test is investigated, never skipped; `withKnownIssue` only with an issue number.
- arm64 runs in CI only.

## Things not to do

- No full Core suite for a UI-only change. No arm64 locally.
- No hand edits of `Theme/`, `Strings/`, `Assets/` or the references: change the source, regenerate.
- No visual value "by eye": if a token is missing, ask for it on #476.
- Shared code (`Sources/`, `Package.swift`, `Tests/`) goes through a PR into `dev`, like all work (ADR-5).
- Core data-safety paths (sync, file store, recovery, persistence) never take the UI shortcuts: targeted tests,
  a fault-injection test when needed, the full suite and an independent review.

## When the design changes

The Mac side imports the new export, re-renders the references and boxes (`render-reference.sh --boxes`),
regenerates `parity-boards.json`, tokens, strings and icons, and opens one PR into `dev`. Your next parity run
shows what moved.
