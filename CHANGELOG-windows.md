# BeepBar for Windows changelog

Kept apart from CHANGELOG.md, which the macOS release reads and which starts a macOS release when it changes on `main`.

## Unreleased

- The window looks like the design: soft lights of the palette behind the pages, the same icons, sizes and spacing in the sidebar, and the open page marked in the palette's colour. Settings, menus, dialogs, lists, the player and the tray panel follow the same measures and colours.
- The end of the first tour has “Keep BeepBar in sight”: a button opens Windows' taskbar settings, where the icon can be kept next to the clock.
- “Not synced” in the sidebar can be closed and opened with a click on its title.
- Search opens inside the title bar. The help button and the back arrow are no longer there: the tour is in Settings › General and Alt+Left goes back.
- Courses have short names (“NAML”) in lists and badges and titles without code and year, as on the Mac.
- Home has “From Webex link” next to the lectures to watch, and Settings no longer shows the page commands.
- The app and notification area icons now show the same solid graduation cap as the Mac app, much easier to read at small sizes.
- Courses show their Moodle picture, in the lists, in the tray panel and at the top of the course page. A course without one keeps its colour and its cover.
- With a university other than Politecnico, every screen says “Moodle” instead of “WeBeep”.
- Courses now appear as soon as you open BeepBar or its tray panel, also right after the first sign-in: before, the list stayed empty until a sync or “Refresh courses”.
- On a new installation, the courses of the current academic year are selected for sync from the start. You can change them at any time; existing installations keep their selection.
- On a new installation, automatic sync is now on (every 8 hours) once the first-run setup is completed.
- Enhanced audio for recorded lectures: “Levelled voice”, in the player and in Settings, evens out the teacher's voice. The lecture starts at once and the better audio takes over by itself.
- BeepBar updates itself: it checks for a new version every 8 hours, installs it when you say so and starts again. A sync that is running is stopped first.
- News, a course and Home open faster the first time.
- When the file of the saved sign-in cannot be read, Settings says so and offers “Sign out”.
- Quitting from the tray panel no longer ends in an error that Windows records as a crash.
- The sidebar takes the colours of a palette as soon as you choose it. In a narrow window the sidebar that opens over the page has its own background, its titles are not cut with a larger Windows text size, and the tabs of Settings stay readable after a change of theme.
- A PC clock that was wrong and is then corrected no longer stops automatic sync or BeepBar, and BeepBar no longer starts again while Windows signs out or an installer replaces it.
- A double click on “In class” or on the box of a lecture marks one lecture, not the next one too. “Copy link” and “Open in browser” answer again after a lecture was started while the link was being looked for.
- On Windows N without the Media Feature Pack, opening a lecture offers the browser instead of closing BeepBar.
- A click on the path over a course's files no longer closes BeepBar when a sync empties that folder at the same moment.
- When an agent opens another lecture while the Playback menu is open, the menu closes instead of acting on the new lecture.
