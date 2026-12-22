# Working on a Windows screen: the practical loop

This is the how-to for the Windows UI work items (#468, #476–#491). The reasons behind it are in
[ui-harness-plan.md](ui-harness-plan.md); the decisions are in #440 (ADR-8). Read this page once, then follow it
for every screen.

## What you already have

| Need | Where | Who keeps it current |
|---|---|---|
| What the screen must look like | `docs/windows/parity/reference/<Board>.webp` (94 boards, 2×) | Mac side, after each design export |
| Where every named element sits | `docs/windows/parity/reference/<Board>.boxes.json` | Mac side (`render-reference.sh --boxes`) |
| Which board is which page and state | `scripts/windows/parity-boards.json` (`kind`, `page`, `dark`, `props`, `window`) | Mac side (`gen-parity-boards.py`) |
| The clickable prototype | `docs/new-ui/design/WinPrototipo.dc.html` (run `python -m http.server` in that folder) | design export |
| Colours, type ramp, radii, spacing, motion | `windows/app/BeepBar.App/Theme/*.xaml` (keys `Bb…`) | generated, `gen-tokens.py` |
| Colours and type at a glance, light and dark | Debug build: `BeepBar.exe --preview-tokens [palette] --snapshot <file.png>` | `Pages/TokenGallery.cs` |
| Every user-facing string, it + en | `windows/app/BeepBar.App/Strings/*/Resources.resw` | generated, `string-parity.py` |
| Tray and app icons | `windows/app/BeepBar.App/Assets/` (`README.md` maps icon → engine status) | generated, `render-icons.sh` (macOS) |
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
```

Claude Code hooks: copy `scripts/windows/claude-settings.example.json` into `.claude/settings.local.json` (merge
it if you already have one). From then on:

- **every edit** of a `.cs`/`.xaml` under `windows/app/` runs an incremental `dotnet build` and the visual-values
  lint; an edit of a Swift file builds only its target. A failure is fed straight back to the agent. No tests run.
- **when the agent is about to stop**, it is shown, once per diff, the checks this diff needs (from
  `affected.py`), so it runs exactly those and nothing else.

`.venv-parity/` and `.claude/settings.local.json` stay local (do not commit them).

## The app side you build once (#477)

`parity.py` needs two files per board from the app. Implement this once in the harness, then every screen gets
it for free:

1. `BeepBar.exe --parity <Board> --snapshot <run>\app\<Board>.png` starts with the fixture state of that board
   (`props` in `parity-boards.json`; fixed clock 2 Dec 2026 10:43, language, theme, window size and DPI), waits
   for first layout and image decode, renders the window with `RenderTargetBitmap`, writes the PNG and exits.
   Unknown board → non-zero exit. Without `--parity` no harness code is loaded.
2. Next to it, `<Board>.boxes.json`: the UI Automation bounds of every element whose `AutomationId` is a name in
   the reference boxes file, in DIP, relative to the window's top-left:

   ```json
   {"scale": 1.5, "elements": [{"name": "nav.item[0]", "x": 12, "y": 48, "w": 288, "h": 36}]}
   ```

   The names come from `scripts/windows/parity-elements.json` (e.g. `titlebar`, `nav.item[2]`, `home.course[0]`,
   `tray.panel`). Give the matching XAML element `AutomationProperties.AutomationId="nav.item[0]"` (set it from the list index for repeated items); list items use
   `name[i]` in on-screen order. This is the same id Narrator and UI Automation tests use, so it is not extra work.

Elements of the board that are outside the captured window (the drawn desktop taskbar, for example) are ignored.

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
   $run = "$env:TEMP\parity\home"; foreach ($b in 'WinHome','WinHomeDark') { .\BeepBar.exe --parity $b --snapshot "$run\app\$b.png" }
   .venv-parity\Scripts\python scripts/windows/parity.py --run $run --boards WinHome,WinHomeDark
   start "$run\report\report.html"
   ```

   Read the report: side-by-side (reference | app | diff heatmap), score (SSIM %), and the element list. Fix the
   elements flagged above 2 DIP and the ones listed as missing, then capture again. The score is a signal: text
   antialiasing and Mica never match an HTML mockup exactly, so judge the side-by-side, not a number.
4. **Repeat 2–3** until the side-by-side looks the same. Do not write view-state unit tests on every iteration;
   write them when the screen is accepted (ui-harness-plan.md §5).

## Before committing and before the PR

```powershell
python scripts/windows/affected.py            # what this diff needs: before commit / before PR / CI
```

Run what it lists under "Before commit", nothing more. Before the PR, run its "Before the PR" list once and attach
the parity report (light and dark side-by-side PNGs) to the PR, next to the boards it implements. A screen PR is
done when that report is attached and the owner has tried a build.

## Things not to do

- No full Core suite for a UI-only change (CI skips it too). No arm64 locally.
- No hand edits of `Theme/`, `Strings/`, `Assets/` or the references: change the source, regenerate.
- No visual value "by eye": if a token is missing, ask for it on #476.
- Shared code (`Sources/`, `Package.swift`, `Tests/`) goes to `dev` first, never straight to `windows` (ADR-5).
- Core data-safety paths (sync, file store, recovery, persistence) never take the UI shortcuts: targeted tests,
  a fault-injection test when needed, the full suite and an independent review.

## When the design changes

The Mac side imports the new export, re-renders the references and boxes (`render-reference.sh --boxes`),
regenerates `parity-boards.json`, tokens, strings and icons, and opens one PR into `windows`. Your next parity run
shows what moved.
