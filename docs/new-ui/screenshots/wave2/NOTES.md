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

- **Toolbar order.** The search field is the last item, after the keyboard button. SwiftUI always places the `.searchable` toolbar item at the trailing end; the mockup has the keyboard button after the search. Placing it explicitly with `DefaultToolbarItem(kind: .search)` was tried and did not move it. The search field also grows past 200 pt in wide windows, as macOS's own toolbar search does.
- **Search prompt.** It depends on the page («Cerca corsi», «Cerca lezioni», «Cerca lezioni o corsi») instead of the mockup's single «Cerca». Today the shared query filters the sidebar's courses, the Home table and the Recordings lists. One search across courses, lessons and files arrives with slices 3b and 3c.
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
- Nothing is waiting for a choice, so Novità has no amber badge.

### Checklist

Each line below names a shell element. ✓ means it matches the board; Δ is a remaining difference, with its reason.

**Window**
- ✓ **Default size:** 1280 × 820 pt, the `.win` size.
- ✓ **Background:** translucent `--win` (rgba 246,246,250,.72 light; 22,22,30,.74 dark) over the behind-window blur. This is `ShellWindowBackground`, an `NSVisualEffectView` blending behind the window, tinted with `BeepbarStyle.Tokens.window`. macOS 14–15 draw the same recipe: the material is a system one there too, so no separate fallback is needed.
- Δ **Corner radius.** macOS draws it, and AppKit has no public API to set a window's corner radius. On macOS 26–27 the system radius of a window with a toolbar is close to the mockup's 18 pt.
- Δ **Coloured aura.** The board's coloured blobs behind the window (`.aura`) belong to the board's desktop backdrop, not to the app. The app shows the user's real desktop through the blur.
- Δ **Page area.** It is still today's pages, opaque (wave 3). The boards' translucent cards arrive with slices 3a–3c.

**Sidebar**
- ✓ **Floating panel:** 248 pt column (232 pt panel plus 8 pt of window on each side), inset 8 pt left, top and bottom, radius 16. It is drawn by `ShellSidebarPanel` because the system sidebar on macOS 26–27 is flush with the window edge.
  - macOS 26 and later: Liquid Glass tinted with the `.lg` fill (`Tokens.panel`).
  - macOS 14–15: the same fill over the thin material, with the hairline rim and the drop shadow (`GlassChrome` `.panel`).
- ✓ **Traffic lights** inside the panel, top left.
- ✓ **Rows:** 32 pt, 8 pt gap between icon and text, monochrome symbols. Sections are Home, Watchlist and Novità; Novità carries the amber `.bdg.w` badge for choices to resolve plus the plain count of changes (the board's «3 9»), and the Watchlist shows its count.
- ✓ **Section headers** «Corsi» and «Non sincronizzati» (`.sh`): 11 pt semibold, secondary.
- ✓ **Course rows:** a 20 pt tile with radius 6, the abbreviation, and a blue `.bdg.n` badge with the count of new files.
- ✓ **«Non sincronizzati» listed open,** with the crossed-cloud `.th.off` tile and the full course name. It used to be a folded «Non sincronizzati 2» line; `ShellGeometryTests.unsyncedCoursesAreListedOpen` guards the change.
- ✓ **Account footer** (`.acct`):
  - a hairline on top;
  - a 30 pt avatar with initials on the #5b6372 → #2a2f3a gradient;
  - the name in 12 pt semibold;
  - a 6 pt status dot and «Aggiornato alle 10:42» in 11 pt;
  - a plain gear at the trailing edge.
  - A click on the account still opens the account menu, because sign-out, the folder and Quit live there.
- Δ **Course tiles.** The boards' tiles are course pictures. Without one, the tile shows the course colour and the initial of its abbreviation.
- Δ **Selection colour.** The selected row uses the system sidebar selection: graphite when the list is not focused, the accent colour while it has keyboard focus (visible in `course-dark`). The system draws it, together with the list's keyboard and VoiceOver behaviour; replacing it would mean re-implementing the list.
- Δ **Sidebar toggle.** The system toggle sits at the top of the panel. It is the NavigationSplitView's own control, and ⌃⌘S and the geometry tests rely on it; the board has none.

**Toolbar**
- ✓ **Back** in a glass circle.
- ✓ **Title and subtitle:** the title is the page name. The Home subtitle is «giovedì 3 dicembre · 6 file nuovi» (`ShellSubtitle.home`: the date, the lessons to watch when Recordings knows them, the new files of the last sync). It replaces today's «5 su 7 corsi sincronizzati in …», which named a long folder path.
- ✓ **Sync state:** a glass capsule with the dot, «Aggiornato alle 10:42» in 12 pt and the refresh button.
- ✓ **Keyboard button:** its own glass circle. `ToolbarSpacer` (macOS 26) keeps it out of the sync capsule.
- ✓ **Search** as a glass capsule.
- Δ **Back and forward.** The board shows ‹ › together in one capsule. BeepBar has no forward history yet, so only «Indietro» is shown; a forward arrow that never works would be a dead control.
- Δ **Order and width.** The search comes last and is wider than 200 pt (see «Toolbar order» above).
- Δ **Search prompt.** It depends on the page («Cerca corsi», «Cerca lezioni») instead of «Cerca», because the search does not yet look in lessons and files on every page (see «Search prompt» above).
- Δ **Title font and toolbar height.** The title and subtitle are the system's (13 pt bold and 11 pt), and the unified toolbar is 52 pt tall instead of 60. Both are drawn by `NSToolbar`.
- Δ **Course title.** It is the full course name, not «NAML» with the name in the subtitle: today's Recordings page sets its own subtitle (see «Course title» above).
- Δ **«Organizza» capsule.** The board's course page has an «Organizza» capsule in the toolbar. That is a page action of slice 3b; today it is «Organizza le cartelle…» in the page.

### Values from the design source

- `DesignCSSParityTests` parses `docs/new-ui/design/app.css` and the `PAL` palette in `Prototipo.dc.html`. It fails `swift test` when any of these drifts from the design:
  - every `.mac` / `.mac.dark` colour token (31 pairs);
  - the panel tint (the `--glass` midpoint) and the `--drop` shadow colour;
  - the ten course hues;
  - the shell sizes in `ShellMetrics`, from `.win`, `.side`, `.main`, `.it`, `.sh`, `.bdg`, `.th`, `.acct`, `.av`, `.who`, `.dot`, `.tbb`, `.stt` and `.cab`;
  - the badge inks and the avatar gradient.
- The shell views read `ShellMetrics` instead of literals. On its first run the test found no drift.
- `.cap`, `.srch` and `.ttl` are not compared, because NSToolbar draws the capsules, the search field and the title (see the Δ lines above).

### Xcode previews

`ShellPreview.swift` (DEBUG only) has one `#Preview` per board of this slice, using the prototype's sample: NAML, AMSC, PC, NMPDE and QP synced, two courses not synced, last sync at 10:42.

| Preview | Board |
|---|---|
| AppHome, AppHomeDark | Home |
| AppCourse, AppCourseDark | Course |
| AppMenuLesson, AppMenuView and AppMenuFile, each also in dark | Lesson, View and File menus |
| AppShortcuts, AppShortcutsDark | Shortcuts |

The previews use an isolated controller: a throwaway root and defaults, and a credential vault that reads and writes nothing. The screenshots above still come from the harness.
