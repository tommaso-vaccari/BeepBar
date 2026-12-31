# BeepBar for Windows changelog

Kept apart from CHANGELOG.md: the release notes of `v<version>` have a part from each. A release without a new dated section here says it has no Windows changes. A dated section starts with `### In short` and one sentence of at most 200 characters.

## Unreleased

- Uninstalling: a saved sign-in that another program holds open is deleted the next time you sign in to Windows, instead of staying on the PC (#918).
- A course picture that did not arrive is asked for again when the course list is next refreshed (#918).
- Home left open past midnight moves to the new day, also after the computer slept (#918).
- “Undo” after marking a lesson as done stays available when it, or the next change of that lesson, could not be saved, and no longer disappears after many lessons (#918).
- “Forget study data” and turning Recordings off now also delete the copies BeepBar keeps of a damaged settings file, which can hold study data (#918).
- Lecture recordings: a Polimi sign-in that has passed its ten days is no longer given ten more when BeepBar renews it on its own (#918).
- Adding, removing or ticking a lesson and changing the Watchlist now say when they could not be saved, and leave things as they were (#918).
- Turning Recordings off now writes the change immediately and offers a retry if it cannot be saved or if a list of added lessons cannot be read (#918).
- The keyboard shortcuts list no longer shows Ctrl + click and Shift + click to select several files: they did nothing (#918).
- Files refused with HTTP 403 no longer block other courses or retries with a valid account. A first sync where every file returns 403 remains incomplete (#983).
- Turning off automatic update checks also stops an update still downloading from installing without asking (#918).
- A recording that does not show a picture within 30 seconds no longer loads for ever: BeepBar asks for a new address, or opens it in the browser (#918).
- During a sync, Home shows the new files as on the Mac: none when it starts, the ones it brought when it ends (#918).
- With recordings on, the list of lessons stays in Home during a sync, also before the first lesson (#918).
- If the study history file cannot be checked, erasure stays pending for a retry (#918).
- Home no longer shows hidden personal files such as desktop.ini among recent files. Synced materials are unchanged (#918).
- Study timer: a countdown (25, 50, 90 minutes or your own length), a stopwatch and a configurable Pomodoro, from the panel of the notification area icon and from Home. The time is in the icon's tooltip, and each end of a phase rings once (#951).
- Forgetting study data now writes the change immediately and offers a retry if Windows cannot save it.
- Home, as on the Mac: the menu of a file has preview, rename, move and Recycle Bin too, with the keys of the course page (Space, F2, Del), and what was done can be undone from the message or with Ctrl+Z.
- The page of a course says when a file you excluded was updated on the site, as on the Mac.
- Settings > Account has a “Verify” button: it asks the site if your sign-in still works, and tries again to read a saved sign-in that could not be read.

## 2026-12-29 (4.1.1)

### In short

BeepBar can now install updates by itself, you can widen the sidebar to read long course names, and undo works in more places.

- If you close the first launch after choosing the folder, automatic sync stays off, as on the Mac: courses are not downloaded on their own.
- On the first launch, the choice for universities other than Politecnico di Milano has the same description for Padua as for the others.
- Signing out no longer deletes what you watched: when you sign in again with the same account, watched marks, progress, resume points, Watchlist and added lessons are back. Another account never sees them. “Forget study data” still erases them.
- Ctrl+Z after moving a file to the Recycle Bin also works from another course and after the window was closed and opened again: the next sync downloads the file again. If you had edited it, or it was your own file, BeepBar says to restore it from the Recycle Bin.
- The Watchlist, the tray panel and the page of a course ask for the lists of the lessons they show, as on the Mac: opened before Home, they have the lesson numbers, the next lesson to play and the lessons of courses that are not synced.
- In News, a click on a new lesson plays it and a click on a file opens it, also for a course that is not synced. Before, it only opened the page of the course.
- Home, as on the Mac: a course list that could not be read has “Retry”, a saved list says from when it is and has “Refresh”, and what the sign-in answered is shown with a way to the account.
- The menu of a lesson in Home adds it to the Watchlist or removes it, and the menu of a file copies its path.
- “Undo” after marking a lesson as done puts it back exactly as it was, so watching it to the end can still mark it. Before, it counted as unticked by you.
- The new-file counts in the sidebar, on a course and on What's New, clear once you open them, as on the Mac.
- Rows no longer flash light grey when the pointer enters or leaves them.
- The search fits the title bar of a narrow window: it gets shorter, and the commands of the page make room for it while it is open.
- The tiles of the courses that are not synced are sharp also when BeepBar starts in the background or its window goes to another screen.
- With a contrast theme of Windows on, a new palette reaches the pictures of the courses at once.
- “From Webex link” is in Home exactly while a lesson can be added.
- The sign-in goes on after five seconds when its browser does not answer.
- A file that the university lists but no longer serves does not make a sync incomplete any more.
- With a recording paused, a click on the timeline shows the picture of the new place. Before, the old one could stay until you pressed play.
- Signing in again with the same account after a restart no longer removes BeepBar's notifications from the notification centre. Those of another account still go.
- BeepBar can install updates by itself, as on the Mac: turn on “Install updates automatically” in Settings, Advanced. It does so only while you are not using it: no window open, no lecture, no sync. If an update does not install, BeepBar asks you as before, and after three days it asks in any case.
- If BeepBar cannot open its data and closes, it first looks for an update that may fix it, or offers to when the automatic check is off.
- The large cover of a course has the same drawing as its tile.
- Folders in the materials list have the folder symbol of Windows.
- While Windows hides the BeepBar icon behind the arrow, its right-click menu has “Keep BeepBar in sight”, which opens the taskbar settings.
- A click on the account at the bottom of the sidebar opens Settings › Account.
- You can drag the edge of the sidebar to make it wider and read long course names. BeepBar remembers the width; a double click on the edge gives the usual one back.

## 2026-12-29

- Ticking two different lessons in quick succession marks both, with the mouse, Space or the menu. Only the second click of a double click, on the lesson that slid under the pointer, is ignored.
- The commands of a course and of a lecture are in the title bar, and the pages have no title over them: every page starts higher and has more room. In a narrow window the commands keep only their icons.
- The sidebar shows the whole name of a course, also once it is synced. It changes only when you rename the course's folder.
- “View” is gone: the filters are over the lists of a course, the course layout is in Home, theme and palettes are in Settings.
- The account at the bottom of the sidebar is on the same ground as the rows, without a box.
- The time of the last sync, “Sync” and the keyboard shortcuts are there too, beside the search, on every page.
- A button at the top left makes the sidebar small and opens it again, whatever the width of the window. The small sidebar has icons only, without cut titles; when it opens it moves the page, and in a very narrow window it covers it with a solid ground instead of mixing with it.
- The notification area icon is the one of the Mac's menu bar: the outlined graduation cap, without a background, as wide as the icons next to it, dark on a light taskbar and white on a dark one. It moves as on the Mac: it fills with the progress of a sync, empties when you stop it and springs when it succeeds. A dot means that BeepBar needs you, a ring that it tries again on its own, a faint cap that it is paused or offline.
- The corner of the window has the menu button, the cap and «BeepBar», in line with the icons and the words of the sidebar.
- In Home, the lessons to watch and the new files end after a whole row at every window height.
- Every page has the same space on its four sides, between its panes and inside them; checkboxes, icons, titles, times and buttons start and end on the same lines.
- BeepBar no longer closes by itself when you change the palette, the theme or the courses to sync and then make the window or the sidebar narrower.
- After a restart, Home loads the lessons by itself instead of staying on “Loading lessons…” until the next sync.
- One arrow instead of two beside the order of the materials.
- The window looks like the design: soft lights of the palette behind the pages, the same icons, sizes and spacing in the sidebar, and the open page marked in the palette's colour. Settings, menus, dialogs, lists, the player and the tray panel follow the same measures and colours.
- The end of the first tour has “Keep BeepBar in sight”: a button opens Windows' taskbar settings, where the icon can be kept next to the clock.
- “Not synced” in the sidebar can be closed and opened with a click on its title.
- Search opens inside the title bar. The help button and the back arrow are no longer there: the tour is in Settings › General and Alt+Left goes back.
- Courses have short names (“NAML”) in badges and tiles, and names without code and year elsewhere, as on the Mac.
- Home has “From Webex link” next to the lectures to watch, and Settings no longer shows the page commands.
- The app icon now shows the same solid graduation cap as the Mac app, much easier to read at small sizes.
- Courses show their Moodle picture, in the lists, in the tray panel and at the top of the course page. A course without one keeps its colour and its cover.
- With a university other than Politecnico, every screen says “Moodle” instead of “WeBeep”.
- Courses now appear as soon as you open BeepBar or its tray panel, also right after the first sign-in: before, the list stayed empty until a sync or “Refresh courses”.
- On a new installation, the courses of the current academic year are selected for sync from the start. You can change them at any time; existing installations keep their selection.
- On a new installation, automatic sync is now on (every 8 hours) once the first-run setup is completed.
- Enhanced audio for recorded lectures: “Levelled voice”, in the player and in Settings, evens out the teacher's voice. The lecture starts at once and the better audio takes over by itself.
- BeepBar updates itself: it checks for a new version every 8 hours, installs it when you say so and starts again. A sync that is running is stopped first.
- With Politecnico, signing in to WeBeep now signs you in for the recordings too: before, BeepBar asked for a second Polimi sign-in.
- News, a course and Home open faster the first time.
- Signing out also takes BeepBar’s notifications away from the Windows notification centre.
- With a Windows contrast theme on, all of BeepBar uses its colours: texts, cards, course covers, the player and the tray panel stay readable.
- When the university's server asks BeepBar to slow down, the sync stops at once, keeps what it has downloaded and waits as long as the server asked before trying again by itself.
- When the file of the saved sign-in cannot be read, Settings says so and offers “Sign out”.
- A file that was open in another program during a sync is updated by the next sync after you close it, without starting BeepBar again. A file open in Word that is no longer on Moodle does not stop the sync of the other files, and neither does a course organized while one of its files is open.
- Quitting from the tray panel no longer ends in an error that Windows records as a crash.
- Minimising the window no longer closes BeepBar.
- “Sign in” and “Choose…” in the notices at the top of Home start the sign-in or the choice of the folder at once, as in the tray panel. Before, they only opened Settings.
- With the icon behind the arrow next to the clock, the tray panel opens on the taskbar, unless the taskbar hides itself. Before, it stayed in mid-air when the icons closed.
- The sidebar takes the colours of a palette as soon as you choose it. The titles of the sidebar are not cut with a larger Windows text size, and the tabs of Settings stay readable after a change of theme.
- A PC clock that was wrong and is then corrected no longer stops automatic sync or BeepBar, and BeepBar no longer starts again while Windows signs out or an installer replaces it.
- A double click on “In class” or on the box of a lecture marks one lecture, not the next one too. “Copy link” and “Open in browser” answer again after a lecture was started while the link was being looked for.
- On Windows N without the Media Feature Pack, opening a lecture offers the browser instead of closing BeepBar.
- A click on the path over a course's files no longer closes BeepBar when a sync empties that folder at the same moment.
- When an agent opens another lecture while the Playback menu is open, the menu closes instead of acting on the new lecture.
- In the first-run setup, the row of the recorded lectures follows the Polimi sign-in: before, it did not change when you signed in or when the sign-in failed.
