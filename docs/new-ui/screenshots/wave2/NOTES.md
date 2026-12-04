# Wave 2 screenshots: the shell (issue #337)

These screenshots come from the isolated debug harness only, with synthetic data. No real account was used and no Release app was launched.

```sh
swift build --product Beepbar
# The SwiftPM debug binary records SDK 14.0, so macOS draws it in compatibility mode, without
# Liquid Glass. A copy that records the current SDK draws what the Release app draws:
xcrun vtool -set-build-version macos 14.0 27.2 -replace -output .build/debug/BeepbarGlass .build/debug/Beepbar
codesign --force -s - .build/debug/BeepbarGlass
.build/debug/BeepbarGlass --ui-preview --shell-preview [--page=home|watchlist|news|course|unsynced] \
    [--sync-state=<one of the 11>] [--gallery-scheme=dark] [--min | --width=W --height=H | --fullscreen] \
    [--shortcuts] | [--menus] -AppleLanguages "(it)"
```

- Each window prints `shell-preview-window <n>` on stderr, and `shell-preview-minimum` with the window's real minimum and frame.
- The screenshots before the fidelity pass came from the plain debug binary. They showed a flat toolbar without glass, so they under-represented what the Release app draws. All the screenshots here are now taken with `BeepbarGlass`. Two exceptions: `home-fullscreen-light` and `home-fullscreen-dark` are still the earlier captures, because a full-screen window lives on its own Space and `screencapture -l` cannot take it from there. The harness windows are captured without keyboard focus, so their traffic lights and title look inactive.
- Captured with `screencapture -o -l<n>`, then `cwebp -q 92 -m 6`.
- The sample courses are NAML, AMSC, PC, NMPDE and QP, all synced, plus two courses that are not synced.
- The last sync is at 10:42.
- Without a size option the window has the mockup's size, 1280 × 820 pt.

## Window size

- **Default: 1280 × 820 pt**, the mockup's `.win`. It applies on a first open, and when the saved frame is on no connected screen (it is then centred on the main screen, reduced to fit a smaller screen).
- **Existing users keep their saved frame.** A saved frame smaller than the minimum grows to it, keeping its top-left corner and staying on its screen. This lives in the pure `ConfigurationWindowController.initialFrame`, tested for no saved frame, smaller, larger, off-screen and a small screen.
- **Minimum: 960 × 600 pt for the whole window**, title bar and toolbar included (`ConfigurationWindowController.contentMinSize`). With `.fullSizeContentView` the content view fills the frame, so content and frame are the same size. Before the fidelity pass, SwiftUI's own minimum was 600 pt *below* the 52 pt toolbar, so the real minimum came out at 960 × 652 (Codex round 2). The shell now gives SwiftUI 548 pt (`contentMinSize.height − toolbarHeight`). The harness reports `shell-preview-minimum 960x600 frame 960x600` with `--min`, the `*-min-*` screenshots are 1920 × 1200 px (960 × 600 pt at 2×), and `ShellGeometryTests.navigationKeepsContentBelowTitlebarAndSearchInsideWindow` checks that `window.contentMinSize` is 960 × 600 and the toolbar inset is 52 pt. It comes from the mockup's toolbar beside its 248 pt sidebar (232 pt plus 8 pt on each side): back button, title, sync control with its text (about 150 pt for the longest line, «Accesso a WeBeep scaduto»), keyboard button and a 200 pt search field, with 16 pt padding and 8 pt gaps. That is about 650 pt beside the sidebar. Measured in the harness: at 900 pt the search collapses to a magnifier, at 940 pt it fits; 960 pt leaves a margin for the Italian strings. `ShellGeometryTests.toolbarKeepsEveryControlAtTheMinimum` checks every control and a search field of at least 150 pt at this size, on Home, Novità and a course.
- At full screen the toolbar and the content follow the screen; nothing is capped.

## Where the page actions went

The shell toolbar is now the window's only toolbar. No control was dropped: each page's own actions moved into the content, in a slim bar at the top of the page (`PageActionBar`, 40 pt):

- **Home:** the automatic cadence menu (or «Accedi a …» when signed out) and Refresh. Sync now and Stop are the toolbar's sync control.
- **Novità:** the filter (All, New, Updated, Problems) and Refresh.
- **Recordings course page:** Add lesson, Refresh and the bulk menu.
- **Watchlist:** Add and Refresh.

## The screenshots

| File | Shows |
|---|---|
| `home-light`, `home-dark` | Home at 1280 × 820 in the `ok` state; compare with `design/boards/AppHome.webp` and `AppHomeDark.webp` |
| `course-light`, `course-dark` | A course at 1280 × 820 while `syncing`; compare with `design/boards/AppCourse.webp` |
| `home-min-light`, `home-min-dark` | Home at the 960 × 600 minimum: every toolbar control and the search field fit |
| `course-min-light`, `course-min-dark` | A course at the minimum |
| `news-pending-min-light`, `news-pending-min-dark` | Novità at the minimum, files waiting for a choice (`pending`) |
| `webeep-min-light` | The longest sync line («Accesso a WeBeep scaduto») at the minimum |
| `home-1440-light`, `home-1440-dark` | Home at 1440 × 900 |
| `home-fullscreen-light`, `home-fullscreen-dark` | Home in full screen |
| `news-pending-light` | Novità with files waiting for a choice |
| `watchlist-polimi-dark` | The Watchlist with the Polimi sign-in expired |
| `unsynced-offline-light` | «Non sincronizzati» while `offline` |
| `home-webeep-light`, `home-nofolder-dark`, `home-incomplete-light` | Three more sync states |
| `shortcuts-light`, `shortcuts-dark` | The ⌘/ sheet |
| `menus-light`, `menus-dark` | Every app menu from `ShellMenuCatalog`, on a course page with the player open |

The captures are in Italian: `-AppleLanguages "(it)"` is passed to the harness process. The tests never switch `AppLanguage.current`.

## Deviations from the mockup

- **Course title.** The mockup titles a course with its abbreviation and puts the full name in the subtitle; today's course page keeps the full name as the title until slice 3b.
- **Course page divider.** On a course with the Polimi sign-in, today's course screen draws its split divider up through the toolbar area. That screen is the wave 3 skeleton and is replaced by slice 3b.
- **System menus.** The titles of the menus macOS owns (File, Edit, View, Window, Help) follow the system language. «Lezione» is BeepBar's own menu.
- **Disabled menu items.** Items owned by later slices are listed in the menus but disabled. They are named as in the mockup, and `ShellCommand.owner` says which slice wires each one:
  - Quick Look, rename, Trash and the file filters;
  - the lesson filters and selection (⌘A included);
  - audio, mark as done and Watchlist from the menu;
  - appearance;
  - undo;
  - the menu bar panel.
  «Apri» (⌘↓) and «Mostra nel Finder» (⌥⌘R) already work on the file selected in Novità.
- **Player commands.** The Lezione menu's playback items are enabled only while the player window is key, so ⌘−, Space and F in the main window or Settings never act on a lecture playing behind them.
- **Dock and menu bar.** While the main window or Settings is open BeepBar is a regular app (Dock icon, ⌘-Tab, its own menus); it returns to the menu bar when none of its windows is open. A lecture closed in front of the main window keeps the Dock icon until the main window closes too.
- **Sidebar.**
  - The blue course badges count new files from the last sync, not lessons left to watch (that number is not known yet, so «caughtup» never shows live).
  - The ⌘-digit beside each course follows the full course list, also while the search filters it.
  - In a course's context menu, rename, colour and «Non sincronizzare più» are disabled until slice 3g; Home's table still offers them.
- **Settings.** Settings is a separate window (⌘,) that hosts today's Settings page unchanged.

## Wave 1 fix: abbreviations never truncated

Wave 1's `CourseTileIcon` shrank its abbreviation with a scale factor and SwiftUI still cut it, so NAML showed as «N…» in the sidebar. The tile now draws the abbreviation whole, at the `.cab` type (10.5 pt bold) or smaller down to 7.5 pt, or not at all when it cannot fit. The 20 pt sidebar tile shows the course colour and the abbreviation's initial (the fidelity pass replaced the plain colour square), since the whole abbreviation is the row's text beside it. The `.cab` chip on lesson rows never truncates either. `NewUIStyleTests.tileAbbreviationsAreNeverTruncated` covers NAML, AMSC, PC, NMPDE and QP.

## Fidelity pass: the shell against the boards

These side-by-side images show the board on the left and the app on the right, at 1280 × 820 in Italian. The app side comes from `BeepbarGlass` on macOS 27, so it shows Liquid Glass.

| File | Board |
|---|---|
| `fidelity/home-light.webp` | `design/boards/AppHome.webp` |
| `fidelity/home-dark.webp` | `design/boards/AppHomeDark.webp` |
| `fidelity/course-dark.webp` | `design/boards/AppCourseDark.webp` |

Only the shell is in scope: the window, the sidebar and the toolbar. Page content stays as it is today until wave 3, so the page area differs by design.

The harness's sample data differs from the boards':
- QP is a fifth synced course.
- Recordings are off, so there is no Watchlist count and no lessons in the subtitle.
- The account is «WeBeep», since there is no full name offline.
- Three files wait for a choice, as on the board, so Novità shows the amber «3». With choices waiting the sync state is «pending» (amber dot in the toolbar and the footer, the «3 file … aspettano una tua scelta» banner on Home); the board draws them with the «ok» green dot.

### Checklist

Each line below names a shell element. ✓ means it matches the board; Δ is a remaining difference, with its reason.

**Window**
- ✓ **Default size:** 1280 × 820 pt, the `.win` size.
- ✓ **Background:** `--win` (rgba 246,246,250,.72 light; 22,22,30,.74 dark) over `--wall`, the mockup's four radial gradients on a two-stop base (`ShellWall`, drawn by `ShellWindowBackground`; `DesignCSSParityTests.windowWallIsTheMacWall` compares every stop). The behind-window blur was dropped: it showed the real desktop, which made the panel read as grey. The same picture on macOS 14–15 and 26–27.
- ✓ **Corner radius:** 18 pt. macOS draws it and AppKit has no public API to set it, so it is measured instead: the first opaque pixel on the top row of `home-light` is 35 px from the corner at 2×, about 17.5 pt, the mockup's `.win` radius of 18 pt.
- ✓ **Aura** (`.aura`): four blurred blobs (`.b1`–`.b4`, blur 70, opacity .78 light and .55 dark: app.css overrides its first .6 with .78) inside the window, above `--win` and below the sidebar panel and the page. They drift with `@keyframes drift` (42/51/47/58 s, delays 0/−14/−7/−21 s, alternate). On a course page `--a1` and `--a2` take the course colour, as the prototype's `aura` binding does, with a 0.6 s transition. `ShellAura` holds the values and `DesignCSSParityTests.auraMatchesTheDesign` compares them.
  - Quiet at rest: the drift runs only while macOS reports the window visible (not occluded, miniaturised, ordered out or closed), BeepBar is the active app (owner decision: when another app is in front the aura freezes, and resumes on activation) and Reduce Motion is off; otherwise no timeline exists, so nothing ticks. The panel's blurred backdrop copy follows the same rule and has no timeline when frozen. `ShellAuraTests` counts the timeline's renders in each case. The harness window is reported occluded, so the captures show the still pose.
  - Settings and onboarding have their own smaller aura on the boards (`.setw`, `.obw`); they are not part of this shell slice.
- Δ **Page area.** It is still today's pages, opaque (wave 3). The boards' translucent cards arrive with slices 3a–3c.

**Sidebar**
- ✓ **Floating panel:** 248 pt column (232 pt panel plus 8 pt of window on each side), inset 8 pt left, top and bottom, radius 16. It is drawn by `ShellSidebarPanel` because the system sidebar on macOS 26–27 is flush with the window edge.
  - The glass is the `.lg` recipe drawn as the CSS gives it, on every macOS (`MockupPanelSurface`): `--glass` (white .66 to .44 light, (86,86,104,.5) to (44,44,56,.44) dark) over the window, the `--spec` top highlight, the `--spec-2` edge lines and the `--rim` hairline. System Liquid Glass drew an opaque grey and hid the aura (owner, #337).
  - `backdrop-filter: blur(22px) saturate(1.9)` is drawn: under the gradient, the panel shows a copy of the window's wall, tint and aura (`ShellBackdrop`, in window coordinates, so each point matches what lies behind the panel), blurred 22, saturated 1.9 and clipped to the panel shape. The copy's edge is padded with the wall's base so the blur finds colour, not transparency. `--drop` (light `0 10px 28px -14px`, dark `0 12px 30px -12px`) is drawn outside the edge only. `DesignCSSParityTests.sidebarPanelGlassIsTheLgRecipe` compares the filter, the shadow lengths and its colour. The column's own wall is now drawn at the window's size and offset, so it lines up with the page's.
  - Sampled against the boards at 2× (the panel interior at nine points per image, away from rows): light differs by at most 12/255 per channel (mean 5), dark by at most 6.
- ✓ **Traffic lights** inside the panel, top left.
- ✓ **Rows** (`.it`): BeepBar's own rows, not a system list (Codex round 3 P2: the list's insets put Home 8 pt and «Corsi» 12 pt low and the headers 4 pt left, with oversized symbols). The first row starts 44 pt from the window's top (`.side` 8 + padding 10 + `.lights` 26) and 16 pt from its left; rows are 32 pt with 8 pt padding and radius 8, 16 pt monochrome symbols, 8 pt gap. `ShellGeometryTests.sidebarRowsAndHeadersSitWhereTheBoardHasThem` measures them in the window. Sections are Home, Watchlist and Novità; Novità carries the amber `.bdg.w` badge for choices to resolve plus the plain count of changes (the board's «3 9»), and the Watchlist shows its count.
- ✓ **Section headers** «Corsi» and «Non sincronizzati» (`.sh`): 28 pt tall, text 8 pt from the top and sides, 11 pt semibold, secondary.
- ✓ **Selection** (`.it.on`): `--sel-strong` fill, semibold text and the label colour on the symbol; `--fill` under the pointer. Rows are reached by click and ⌘1–⌘n.
- ✓ **No sidebar button,** as on the board. The Vista menu's «Mostra/Nascondi barra laterale» (⌃⌘S) collapses and reopens it.
- ✓ **Course rows:** a 20 pt tile with radius 6 and its `.th` ring (inset .5 pt black .16), the abbreviation, and a blue `.bdg.n` badge with the count of new files.
- ✓ **Colours** (`DesignCSSParityTests.sidebarColoursAreTheSidebarRules`, `sidebarPanelGlassIsTheLgRecipe`): row text `--label`; symbols, section headers, plain counts and unsynced names `--sec`; selected row `--sel-strong`; blue badge `--new` with white (dark: #06162b) text; amber badge `--warn` with #2a1a00; unsynced tile `--fill-2` with a `--sec` crossed cloud; account name `--label`, its sync line `--sec`, separator `--hair`. Light and dark compared side by side in `fidelity/`.
- Δ **Course tiles** show the course colour and the initial, not the boards' artwork: the pictures are not available offline.
- ✓ **«Non sincronizzati» listed open,** with the crossed-cloud `.th.off` tile and the full course name. It used to be a folded «Non sincronizzati 2» line; `ShellGeometryTests.unsyncedCoursesAreListedOpen` guards the change.
- ✓ **Account footer** (`.acct`):
  - a hairline on top;
  - a 30 pt avatar with initials on the #5b6372 → #2a2f3a gradient;
  - the name in 12 pt semibold;
  - a 6 pt status dot and «Aggiornato alle 10:42» in 11 pt;
  - a plain gear at the trailing edge.
  - A click on the account still opens the account menu, because sign-out, the folder and Quit live there.
- Δ **Course tiles.** The boards' tiles are course pictures. Without one, the tile shows the course colour and the initial of its abbreviation.

**Toolbar**
- ✓ **Back and forward** ‹ › in one glass capsule. Forward follows a forward history (cleared by a new navigation) and has no shortcut, as in the prototype, whose menus and shortcut list name only «Indietro ⌘[».
- ✓ **Title and subtitle:** the title is the page name. The Home subtitle is «giovedì 3 dicembre · 6 file nuovi» (`ShellSubtitle.home`: the date, the lessons to watch when Recordings knows them, the new files of the last sync). It replaces today's «5 su 7 corsi sincronizzati in …», which named a long folder path.
- ✓ **Sync state:** a glass capsule with the dot, «Aggiornato alle 10:42» in 12 pt and the refresh button.
- ✓ **Keyboard button:** its own glass circle, last. `ToolbarSpacer` (macOS 26) keeps it apart from the search.
- ✓ **Search:** a 200 pt glass capsule with the magnifier and «Cerca» on every page, before the keyboard button. It is BeepBar's own field (not `.searchable`, which SwiftUI always puts last); ⌘F focuses it, Esc clears it and lets go, and the query is still `ShellRouter.searchQuery`.
- Δ **Title font and toolbar height.** The title and subtitle are the system's (13 pt bold and 11 pt), and the unified toolbar is 52 pt tall instead of 60. Both are drawn by `NSToolbar`.
- Δ **Course title.** It is the full course name, not «NAML» with the name in the subtitle: today's Recordings page sets its own subtitle (see «Course title» above).
- Δ **«Organizza» capsule.** The board's course page has an «Organizza» capsule in the toolbar. That is a page action of slice 3b; today it is «Organizza le cartelle…» in the page.

### Values from the design source

- `DesignCSSParityTests` parses `docs/new-ui/design/app.css` and the `PAL` palette in `Prototipo.dc.html`. It fails `swift test` when any of these drifts from the design:
  - every `.mac` / `.mac.dark` colour token (31 pairs);
  - the panel tint (the `--glass` midpoint) and the `--drop` shadow colour;
  - the ten course hues;
  - the shell sizes in `ShellMetrics`, from `.win`, `.side`, `.lights`, `.tl`, `.main`, `.it`, `.ic`, `.sh`, `.bdg`, `.th`, `.th.off .ic`, `.acct`, `.av`, `.who`, `.dot`, `.tbb`, `.stt`, `.srch` and `.cab`, including the sidebar paddings (`.side`, `.lights`, `.it`, `.sh`) that place the rows;
  - the sidebar selection: `.it.on` uses `--sel-strong` and weight 600, `.it:hover` `--fill`, `.it .ic` `--sec`, `.it.on .ic` `--label`;
  - the badge inks and the avatar gradient.
- The shell views read `ShellMetrics` instead of literals. On its first run the test found no drift.
- `.cap` and `.ttl` are not compared, because NSToolbar draws the capsules and the title (see the Δ lines above).

### Xcode previews

`ShellPreview.swift` (DEBUG only) has one `#Preview` per board of this slice, using the prototype's sample: NAML, AMSC, PC, NMPDE and QP synced, two courses not synced, last sync at 10:42.

| Preview | Board |
|---|---|
| AppHome, AppHomeDark | Home |
| AppCourse, AppCourseDark | Course |
| AppMenuLesson, AppMenuView and AppMenuFile, each also in dark | Lesson, View and File menus |
| AppShortcuts, AppShortcutsDark | Shortcuts |

The previews use an isolated controller: a throwaway root and defaults, and a credential vault that reads and writes nothing. The screenshots above still come from the harness.
