# Slice 3e: Watchlist and «Aggiungi» sheet (issue #342)

Each image is the board (left, `docs/new-ui/design/boards/`) next to the app (right), captured from the isolated debug
harness in a real window, Italian:

```
swift build && cp .build/debug/Beepbar .build/debug/BeepbarGlass
xcrun vtool -set-build-version macos 14.0 27.2 -replace -output .build/debug/BeepbarGlass .build/debug/BeepbarGlass && codesign -fs - .build/debug/BeepbarGlass
.build/debug/BeepbarGlass --ui-preview --shell-preview --page=watchlist [--gallery-scheme=dark] [--add-sheet] -AppleLanguages "(it)"
screencapture -o -l<windowid> out.png     # window id from CGWindowList (the one printed is wrong while a sheet is up)
```

## Checklist (AppWatchlist, AppWatchlistDark)

| Element | Result |
|---|---|
| Page header: title, «Le lezioni che vuoi vedere…», «Da link Webex» button | matches |
| Group headers «Da continuare», «In coda», «Aggiunte da link» with count | matches |
| Row: checkbox, course chip, title, date, progress bar, «36 min rimasti» / duration | matches |
| Linked lesson subtitle «Aggiunta da link Webex · sab 28 nov» | matches |
| Window subtitle «5 lezioni», sidebar selection, toolbar | matches (shell, not this slice) |
| Dark scheme tokens | matches |

Remaining differences:
- Window corner shape and shadow: the harness binary is a plain debug build, the board is drawn by the prototype.
- Window size differs (the harness window is 1280x820 pt, the board 1440x900); content is anchored top-left so nothing reflows.
- Sample dates and durations come from the DEBUG fixture, not the board's text, where they differ by locale-formatted weekday.

## Checklist (AppSheetAdd)

| Element | Result |
|---|---|
| Title, explanation, 120 pt right-aligned labels, field and popup | matches |
| «Annulla» and primary «Aggiungi alla watchlist» | matches |
| Sheet width 520 pt | matches |

Differences: the board shows the sheet over a dimmed page; the system sheet scrim and shadow are AppKit's. The board's
text field placeholder is longer; the app's is the same string but truncated by the field width.

## Where today's features live

Bookmarked archive lessons and linked lessons: the three groups. Play: row play button / double click. Done tick:
checkbox. Remove from Watchlist and delete a linked lesson (with its confirmation): row context menu. Add by Webex
link: «Da link Webex» button, ⌘N, Home «Da link Webex». Sign-in and refresh banners, lifecycle (`pageAppeared`,
`pageDisappeared`): unchanged, in `WatchlistLiveScreen`. Shell search filters the list.
