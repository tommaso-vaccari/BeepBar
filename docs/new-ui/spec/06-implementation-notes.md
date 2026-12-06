# 06 · Implementation notes and open decisions

Written against `dev` as of December 2026 (`Sources/BeepbarApp`, deployment target macOS 14). Follow `AGENTS.md`: bilingual strings via `tr`, menu text in `MenuBarSnapshot`, AppKit menu callbacks `nonisolated` + `Task { @MainActor in … }`, sync-contract changes documented in `docs/sync-behavior.en.md`.

## Information architecture: today → new

| Today (`ShellNavigation.swift`) | New design |
|---|---|
| `ShellPage.home` «Corsi» (course list) | **Home** (⌘1): courses 40% + «Da guardare» and «Nuovi materiali» 60% |
| Watchlist (⌘3) inside Recordings | **Watchlist** as a top-level sidebar item (⌘2) |
| `ShellPage.activity` «Attività» + `resolveActivity` | **Novità** (⌘3) with tabs Tutte / Lezioni / File / **Da risolvere** |
| `ShellPage.recordings` «Registrazioni» (table) | Lessons live **inside each course** (sidebar «Corsi» section, ⌘4…) and in the **Lesson** page (player + materials of the lesson + next lessons). The flat recordings table goes away. |
| Settings inside the main window (`ShellPage.settings`, sidebar of `SettingsSection`) | **Separate Settings window** (`Settings` scene, ⌘,) with 5 toolbar tabs |
| — | Course page = cover + lessons + integrated Finder (files) |

Settings sections today → tabs:

| `SettingsSection` today | New tab |
|---|---|
| `general` | Generali (+ menu bar panel layout, appearance, language, folder) |
| `sync`, `notifications` | Sincronizzazione (+ course list, excluded files, folder organization) |
| `recordings` | Lezioni (recordings on/off, done threshold, player) |
| `account` | Account (WeBeep, Polimi, study data) |
| `privacy`, `terminal` | Avanzate (updates, terminal command, privacy) |

## Building blocks

| Design element | Suggested implementation |
|---|---|
| Glass on navigation/floating elements | existing `GlassChrome` modifier (`.glassEffect` on macOS 26, quiet fill on 14–15) |
| Sidebar | `NavigationSplitView` sidebar, `List(selection:)` with sections; course rows with artwork, badge via `.badge()` |
| Toolbar capsules, search | `.toolbar` items + `.searchable` (system draws the glass capsules on 26) |
| Lesson/file rows | `List` rows or `Table` for the Finder pane (columns Nome/Modificato/Dimensione, sortable), hover actions via `.onHover` |
| Checkbox | custom `Toggle` style (spec 01/04), 24 pt hit target, accessibility trait «toggle», label «Segna come fatta» |
| Segmented filters | `Picker(.segmented)` |
| Menu bar | `NSStatusItem` with a custom template image for the fill animation; panel as `NSPanel`/`MenuBarExtra(.window)` |
| Quick Look | `QLPreviewPanel` (custom header is the target look; acceptable to use the system panel) |
| Sheets/alerts/toasts | `.sheet`, `.alert` / `.confirmationDialog`; toast = overlay at the bottom with Undo |
| Undo | `UndoManager` (gives «Annulla «…»» in Modifica for free) |
| Player | existing `RecordingPlayerController`/`RecordingPlayerControls`, restyled as the floating glass bar |

## Decisions still open (sync engine / product)

The UI assumes the proposed answer; each needs a yes before implementation, and the sync ones need a regression check and an update to `docs/sync-behavior.en.md`.

1. **Rename and Move done inside BeepBar stay tracked.** Today a rename in Finder makes the original download again. Proposed: renames/moves made from BeepBar update the mapping, so the file stays synced under its new name/folder.
2. **Trash = exclude.** Moving a file to Trash from BeepBar marks it excluded: it isn't downloaded again until «Scarica di nuovo» from the excluded list. Undo restores it.
3. **Organize folders** (by module / by week / as on WeBeep) needs a per-course layout mode in the sync engine: remote section → local folder, new files land in the right folder, revert to the WeBeep layout. Nothing is re-downloaded. «I tuoi file» (user files) are never moved unless the user opts in.
4. **Watched lessons leave the Watchlist** (with Undo). Today the copy says a lesson «resta nella watchlist finché non la rimuovi».
5. **«In aula»** marks the most recent not-done lesson of that course as done (the one just held). Lessons marked this way always count as done regardless of the watch threshold.
6. **Done threshold** («Segna come fatta oltre il 90%») becomes a setting.
7. **Materials of a lesson**: matching files to a lesson needs a rule (lecture number in the file name, publication date close to the lesson date, same WeBeep section). The design shows slides + lab + the user's own notes.
8. **Course color** is user-chosen per course (10-color palette) and persisted per account.
9. **Menu bar icon**: replaces the SF Symbols with the cap + three problem levels (dimmed / ring / dot); the fill uses `SyncProgressStore.progress` (`completed / total`), already available. See spec 08.
10. **Settings as a separate window** instead of inside the main window (macOS convention). If you keep the in-window settings, keep the 5-tab grouping.
11. **Shortcut changes**: Watchlist ⌘3 → ⌘2; News ⌘3; courses ⌘4…; ⇧F mark done, ⌘D watchlist, ⌥⌘→ next lesson.

## AI (later)

See spec 07. Nothing in this phase depends on it; leave room in Settings for an «Intelligenza» tab and in the Lesson page for transcript/chapters.
