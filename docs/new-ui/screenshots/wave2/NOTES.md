# Wave 2 screenshots: the shell (issue #337)

These screenshots come from the isolated debug harness only, with synthetic data. No real account was used and no Release app was launched.

```sh
swift build
.build/debug/Beepbar --ui-preview --shell-preview [--page=home|watchlist|news|course|unsynced] \
    [--sync-state=<one of the 11>] [--gallery-scheme=dark] [--min | --width=W --height=H | --fullscreen] \
    [--shortcuts] | [--menus]
```

- Each window prints `shell-preview-window <n>` on stderr.
- Captured with `screencapture -o -l<n>`, then `cwebp -q 92 -m 6`.
- The sample courses are NAML, AMSC, PC, NMPDE and QP, all synced, plus two courses that are not synced.
- The last sync is at 10:42.
- Without a size option the window has the mockup's size, 1280 × 820 pt.

## Window size

- **Default: 1280 × 820 pt**, the mockup's `.win`. It applies on a first open, and when the saved frame is on no connected screen (it is then centred on the main screen, reduced to fit a smaller screen).
- **Existing users keep their saved frame.** A saved frame smaller than the minimum grows to it, keeping its top-left corner and staying on its screen. This lives in the pure `ConfigurationWindowController.initialFrame`, tested for no saved frame, smaller, larger, off-screen and a small screen.
- **Minimum: 960 × 600 pt** (`ConfigurationWindowController.contentMinSize`). It comes from the mockup's toolbar beside its 248 pt sidebar (232 pt plus 8 pt on each side): back button, title, sync control with its text (about 150 pt for the longest line, «Accesso a WeBeep scaduto»), keyboard button and a 200 pt search field, with 16 pt padding and 8 pt gaps. That is about 650 pt beside the sidebar. Measured in the harness: at 900 pt the search collapses to a magnifier, at 940 pt it fits; 960 pt leaves a margin for the Italian strings. `ShellGeometryTests.toolbarKeepsEveryControlAtTheMinimum` checks every control and a search field of at least 150 pt at this size, on Home, Novità and a course.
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

The harness system language was English, so the captures show the English glossary. The Italian strings come verbatim from the prototype.

## Deviations from the mockup

- **Toolbar order.** The search field is the last item, after the keyboard button: SwiftUI always places the `.searchable` toolbar item at the trailing end, and the mockup has the keyboard button after the search. The search field also grows past 200 pt in wide windows, as macOS's own toolbar search does.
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
  - The badges count new files from the last sync, not lessons left to watch (that number is not known yet, so «caughtup» never shows live).
  - The ⌘-digit beside each course follows the full course list, also while the search filters it.
  - In a course's context menu, rename, colour and «Non sincronizzare più» are disabled until slice 3g; Home's table still offers them.
- **Settings.** Settings is a separate window (⌘,) that hosts today's Settings page unchanged.

## Wave 1 fix: abbreviations never truncated

Wave 1's `CourseTileIcon` shrank its abbreviation with a scale factor and SwiftUI still cut it, so NAML showed as «N…» in the sidebar. The tile now draws the abbreviation whole, at the `.cab` type (10.5 pt bold) or smaller down to 7.5 pt, or not at all when it cannot fit. The 20 pt sidebar tile is colour only, as the mockup's `.th`, since the abbreviation is the row's text beside it. The `.cab` chip on lesson rows never truncates either. `NewUIStyleTests.tileAbbreviationsAreNeverTruncated` covers NAML, AMSC, PC, NMPDE and QP.
