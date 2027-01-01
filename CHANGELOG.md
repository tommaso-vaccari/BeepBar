# Changelog

A dated section (`## YYYY-MM-DD (x.y.z)`) starts with `### In short` and one sentence of at most 200 characters.

## Unreleased

### Added

- **Study timer:** a countdown (25, 50, 90 or your own minutes), a stopwatch and a Pomodoro, from the menu bar panel and from Home. The time shows beside the menu bar icon, and each end makes one sound.

### Fixed

- “Undo” after “In class” in the menu bar panel puts the lesson back as it was, with its Watchlist place, instead of unticking it for good.
- “Undo” of a lesson marked as done stays available when it could not be saved, and no longer disappears after many lessons.
- “Copy link” and “Open in browser” on a lecture no longer spin for ever when the search for the link is dropped, for example by closing the window.
- Turning Recordings off says when the progress of your added lessons could not be erased because their list cannot be read, instead of saying nothing.
- **Mac menus and shortcuts:** ⌘⌫, ⌘↓, ⌥⌘R, ⌥⌘C and ⌘] now work, and Quick Look, Rename, Trash, the audio modes, Next lesson, Webex, Copy link, Show excluded and Show BeepBar panel in the menu bar are no longer always greyed out. The shortcuts list no longer shows the ⌘-click selection of several files, which did nothing.
- «Verifica» in Settings no longer hides the last sync's new files. A check that fails says so beside the button, without marking the last sync as failed. A sign-in that returns while folders are moving now ends and says why.
- Home says when renaming, moving, trashing or undoing a file fails, instead of saying nothing.
- If the study history file cannot be checked, erasure stays pending for a retry (#918).
- A lecture whose video cannot start opens in the browser again, instead of the player closing without a word.
- If macOS refuses to enter or leave full screen, the lecture page goes back to its normal layout and the full-screen button keeps working.
- On the lecture page, Space presses the player button that has keyboard focus instead of pausing.
- On the lecture page, the materials shown with a lesson follow how the course's folders are organized: by week, only the files of the lesson's week; otherwise, only the folder or files named after it. With no match, none are shown (#1052).
- A lecture that does not start within 30 seconds, or does not reach the point you skipped to, no longer loads for ever: it opens in the browser, or continues on a new address if it was already loading.
- After signing in with another account on the same folder, BeepBar no longer shows or lists the previous account's pending file choices. They are back when that account signs in again.
- Lecture recordings: signing in to Polimi again gives the new sign-in its full ten days, instead of ending when the previous one would have.
- Lecture recordings: a recording linked on two course pages now shows in both courses, and the terminal no longer lists linked lessons that the app hides.
- Lessons added from a link no longer take a lesson number in Home and News, so a lesson has the same number there as on the course page.
- A course keeps the same colour in the sidebar, the menu bar, News and the lecture page as in Settings.
- A course colour saved by a newer version of BeepBar is kept when an older version opens it, instead of being replaced (#1051).
- Playing a lesson from News with an expired Polimi session asks you to sign in instead of doing nothing.
- The lessons of Home's Semester chart can be reached with VoiceOver and the keyboard.

## 2026-12-29 (4.1.1)

### In short

Signing out no longer deletes what you watched, and a sync that missed some files says so even after a restart.

### Fixed

- Downloading files from the command line stops as soon as the site asks for fewer requests, instead of going on with the remaining files.
- When a site asks for fewer requests more than once during the same sync, BeepBar now waits for the longest time asked before the next automatic sync.
- A sync that could not complete is remembered: after a restart BeepBar shows it as incomplete instead of saying it never synced, and the time of the last complete sync stays visible.
- Lecture recordings: if Polimi refuses your only sign-in while a lesson is playing, the video goes on and the recordings pages now ask you to sign in again.
- A file that the university lists but no longer serves does not make a sync incomplete any more.
- A file with a very long name keeps its extension when BeepBar shortens the name, so it opens with a double click. This is for new downloads: files already in your folder keep the name they have.

### Improved

- The Mac download is now called `BeepBar.dmg`.
- On a new installation on Mac, the courses of the current academic year are already selected, as on Windows. You can change the selection; if you already use BeepBar, it stays as it is.
- On the first launch, the choice for universities other than Politecnico di Milano has the same description for Padua as for the others.
- Signing out no longer deletes what you watched: when you sign in again with the same account, watched marks, progress, resume points, Watchlist and added lessons are back. Another account never sees them. “Forget study data” still erases them.

## 2026-12-29

### Release highlights

- The materials folder belongs to the account that set it up, and interrupted operations wait for Moodle to confirm the account. After updating, a compatible folder is claimed automatically when your saved sign-in is confirmed; if you were signed out or sign in again after expiry, confirm it or choose another. If the previous account differs, sign in with that account or choose another folder.
- AI assistants can use the command line to work with courses and sync when you allow agents in Settings.
- BeepBar uses less processor, graphics and battery while its window is open.
- Lesson progress, time left and Watchlist completion follow where you stopped.
- BeepBar also lets you choose other Italian universities with Moodle, not only Politecnico di Milano and Padova. Sign-in on the new ones has not been tried yet, so some may not work.

### Improved

- BeepBar connects to the Moodle of more than 50 other Italian universities, besides Politecnico di Milano and Padova. Choose yours at first launch or, when signed out, in Settings › Account; where a university has several Moodles, also choose your area or year. Universities whose Moodle does not allow apps to connect are not listed.
- The privacy notice now covers BeepBar for Windows and the command line for scripts and agents, and states more precisely how sync and lecture recordings work.
- On a new installation, automatic sync is now on (every 8 hours) once the first-run setup is completed. If you already use BeepBar, your setting does not change.
- BeepBar uses far less processor, graphics and battery while its window is open and in front: the coloured background looks and moves the same, but no longer makes the app redraw the window.
- A lecture that was still loading when the Mac went to sleep is no longer reported as stopped as soon as the Mac wakes.
- An agent using the command line can ask to enrol you in a course: nothing happens until you confirm in BeepBar. To leave a course, BeepBar only opens the site's page and you click there.
- The Watchlist shows roughly how much time you still have to watch.
- With "Allow agents" turned on in Settings (off by default), an AI assistant can use the `beepbar` command to search courses, list and download their material, manage sync and open a lecture in the player.
- The materials folder now belongs to the account it was set up with. If another account, or a folder BeepBar cannot confirm, is in use, BeepBar says so in the menu bar panel and in Settings, asks what to do and changes nothing until you answer.
- Every sync checks your course list on Moodle before it starts.
- An operation interrupted by a quit or a crash is now completed only after Moodle has confirmed your account, also if BeepBar starts offline. Until then BeepBar writes nothing in the materials folder.
- Offline after a restart, your course files can still be listed, opened, previewed and shown in Finder; changing them waits for Moodle. Unlike 4.0.2, the files are not shown offline at the first launch after updating, before a sign-in has been confirmed, or while an interrupted operation waits to be completed.
- Lesson progress and time left now follow where you stopped, also after going back. Closing the player at 90% or later can mark a lesson as watched; closing it at 98% or later can remove its bookmark from the Watchlist. You can also mark a lesson as watched with its checkbox.
- Files you excluded stay excluded in that folder after you sign out, change account or change university.
- The notice that an excluded file changed on WeBeep is no longer marked as seen while BeepBar is hidden, covered or on another Space.
- The Mac command line lists its agent commands, shows whether agents are allowed and identifies the build. Its readiness check explains when a folder needs attention, and argument errors show what to correct.
- The menu bar panel has the same background as the other macOS menus, in light and dark, instead of a tint from the app theme.
- When every lesson is watched, the menu bar panel no longer shows the "All caught up" card and starts with your courses.

### Fixed

- While the saved sign-in cannot be read, the university cannot be changed, so it is never sent to another one. A materials folder set up before 4.1.0 is not offered to another university than its own.
- A recordings sign-in that expires with a lecture open keeps its position and no longer marks it as watched.
- On Mac, universities other than Politecnico di Milano see “Moodle” instead of “WeBeep”, and their sign-in pages with captcha or consent frames work better.
- The first-launch screen no longer mentions the Mac's Keychain: the sign-in token is kept in a file on your Mac only.
- Command line answers strip hidden characters from course and material names and lecture titles.
- On Mac, temporary files that enhanced audio left after a quit or a crash are removed when BeepBar opens.
- On Mac, the last step of Organize Folders names how to go back to the site's layout.
- On a Mac with Microsoft Office, `.ods` and `.odp` files open directly again instead of only being shown in Finder.
- When the university's server asks BeepBar to slow down, the sync stops at once, keeps what it has downloaded and waits as long as the server asked before trying again by itself.
- A download asked by an agent is no longer cancelled when BeepBar finishes checking the materials folder while files are arriving.
- On the command line, a misspelled agent subcommand such as `courses serch` is answered with the usage of the one you meant.
- `beepbar status` and `beepbar doctor` report the materials folder as configured also while it cannot be reached.
- `beepbar sync --wait` says that the materials folder was refused or could not be used during the run, instead of answering `superseded`.
- On Mac, you can sign out when the saved sign-in cannot be read, in Settings › Account and in the account menu; signing out also lets you change university. Trying again and signing in are still offered.

## 2026-12-20

### Release highlights

- Recordings start much sooner: BeepBar prepares a lecture when you point at it or open its page, keeps the Webex sign-in fresh in the background, and with enhanced audio on starts at once on the original audio.
- Course files can be shown as Icons, List, Columns or Gallery, like the Finder, with folders in the course's colour and smoother scrolling.
- The first-launch tour keeps its animated spotlight and guidance aligned with the real controls as the window changes size, and ends in the real Settings window.
- Untick a watched lesson right from the Home, and switch between the four Home layouts from the course pane.
- Courses without a picture get their own generated cover.
- Course lessons show their Watchlist bookmark, and completing a lesson removes the bookmark only once your progress is saved.
- Renaming, moving, trashing and restoring files and course folders keeps their week and Undo intact, and WeBeep files with an unusable publication date are no longer skipped.

### Improved

- Course files: choose between Icons, List, Columns and Gallery views, with Quick Look thumbnails and folders in the course's colour, and smoother scrolling in the list.
- Course files no longer show system clutter such as .DS_Store, ._ files or Thumbs.db.
- Recordings start sooner: the Webex sign-in is renewed in the background before you press Play, and with enhanced audio on a lecture starts on the original audio at once and switches to enhanced audio within a few seconds. Pointing at a lesson or opening its page now prepares it, so Play starts almost at once.
- Home: uncheck watched lessons directly in the weekly layout, with progress and manual completion rules kept in sync.
- Switch between the four Home course layouts directly from the course pane, with a smooth transition.
- Course lesson bookmarks are filled for lessons in the Watchlist, with a larger icon and an easier-to-click target.
- "Sync now" started while "Organize folders" is moving files now waits for it to finish instead of failing.
- Courses without a picture get a cover of soft shapes in their colour, different for every course.
- The Home layout switch shows only the current layout until you point at it.
- In the menu bar panel, a course with every lesson done opens its page instead of expanding.
- Lesson bars on Home cards stay slim for courses with few lessons instead of growing into squares.

### Fixed

- Watchlist: completing a lesson removes its bookmark only after the progress was saved successfully.
- First-launch Tour: the cutout, animated outline, labels and pointer follow the actual controls as the window is resized. Callouts and labels stay beside their targets, including in compact windows and the different course material views. The menu bar panel shows its labelled rows, the finale stays reachable, and the Appearance step opens the real Settings window.
- Undo restores an excluded file inside its renamed course folder.
- Undo of a renamed file now follows verified sync replacements without moving an unrelated file.
- Preserve a material’s assigned week when restoring it from Trash. (#409)
- WeBeep files no longer go missing when Moodle sends an unusable publication date for them: they are kept and placed in their week by their last-modified date.

## 2026-12-16

### Release highlights

- Lessons appear right away when you open Home or a course, and Play starts faster, especially for a lecture you have already played.
- Courses whose recordings are published as Webex links on WeBeep, and not in Recman, now show those lectures among their lessons.
- Changing colours, moving between pages and scrolling course files are smoother.

### Improved

- Recordings: when you bring BeepBar to the front, open its menu bar panel or open a Recordings page, BeepBar now prepares the Polimi archive in the background so the first Play starts sooner. It stays ready for about 12 minutes, never opens a window, and is skipped in Low Power Mode, on a hotspot or Low Data Mode network, and when Recordings is off or you are signed out of Polimi.
- Recordings: for courses whose lectures are not in Recman but are published as Webex links on the course's WeBeep page (for example in a "Recordings" section), those lectures now appear among the course's lessons after a sync, with number and date, and play like any lesson added by link. They are hidden as soon as Recman has recordings for the course.
- Recordings: pressing Play on a lecture you have already played starts faster, because BeepBar no longer walks Polimi's archive again for it, and a lecture you resume starts at your saved point without first loading from the beginning. The Webex connection and a lecture's Webex playback page are reused, and the hidden browser's cookies are set in parallel, which shortens a Play further.
- Recordings: lessons of your courses now appear right away when you open Home or a course, from the last time they were loaded, while BeepBar checks Polimi for updates in the background. Going to another page and back no longer restarts the Polimi browser.
- BeepBar is faster to use: changing palette or appearance cross-fades without freezing the window, Home, course pages and the sidebar reuse work they already did when you come back to them, and scrolling a course's files does less work per row.
- The menu bar panel no longer shows how many days are left before your Polimi sign-in expires. Settings still shows it.

## 2026-12-15

### Release highlights

- BeepBar 4.0 has a completely new design: a new Home, course pages with lessons and materials, a redesigned Watchlist, What’s New and menu bar panel, Settings in their own window, and a new app icon.
- A short tour shows you around the first time you open BeepBar 4.0. Reopen it any time from Help › BeepBar Tour.
- Choose the app's colours in Settings › Appearance from six palettes, or make your own.
- Lay out the Home from View › Course Layout: one card per course, by week, as a mosaic, or the whole semester.

**After updating:** the first time BeepBar 4.0 starts, it opens its main window and shows the tour once. Skip it with Esc. Your courses, files, lessons and progress are unchanged.

### New

- BeepBar 4.0 has a completely new design. There's a new Home, course pages with lessons and materials, and a redesigned Watchlist and What’s New. Use ⌘F to search courses, lessons and files. Settings opens in a separate window with General, Appearance, Sync, Lessons, Account and Advanced tabs. BeepBar also has a new app icon.

- A short tour shows the main features. It opens once, the first time you launch BeepBar 4.0, whether you are new or updating. Skip it at any time, and reopen it from Help › BeepBar Tour.

- Choose the app's colours in Settings › Appearance. There are six palettes, Politecnico (the default), Classic, Carta, Nebbia, Nitido and Aurora, or you can make your own. BeepBar warns you if your accent colour is hard to read or too close to the blue used for “New”, and suggests a fix.

- Lay out the Home your way from View › Course Layout. Choose One card per course (the default), Week, Mosaic or The semester.

- The menu bar panel is redesigned. Lessons left to watch show as a histogram or a pie for each course, and you can resume the last lesson from the top. Open a course for its next lesson and newest files. Switch between list and grid.

- Organize course materials by week, by module or as on WeBeep. Preview the changes before applying them. BeepBar keeps files in their assigned weeks when Moodle changes its course structure.

- Start a materials sync from Terminal and get its result as JSON. Scripts can also check sync history, courses, pending conflicts, and available recordings.

- When your Polimi sign-in expires, BeepBar now sends one notification, “Accesso al Politecnico scaduto” (“Polimi sign-in expired”), so you can sign in again in Recordings and keep getting new lectures. It arrives once per expiry, only if your Polimi sign-in had been working, and follows the Notifications switch; clicking it opens Recordings.
- Add a Webex lesson directly from a course using “+”; it appears in that course and the Watchlist.

- Add a lesson to the Watchlist by pasting its Webex link with the “+” button, for recordings the archive doesn't list. Choose a course to find the lesson in both that course and the Watchlist. The link copied from the Webex web app's address bar works too. Leave the title empty and the first Play fills in Webex's title and the length; the lesson then shows its progress bar and the “Fatta” (“Done”) checkbox like the others. In its course the lesson sits in the same list as the course's other recordings, in the week it was recorded: the date and length are taken from Webex when you add the link (if Webex isn't signed in, the first Play fills them in). The course's counts (recordings, lectures left, time left) and “Segna tutte come completate” (“Mark all as completed”) include it. When the course is visible in Recordings, use the bookmark to add or remove the lecture from the Watchlist while keeping it and its progress in the course. “Elimina lezione…” (“Delete lesson…”) in the lecture's right-click menu deletes it after asking.
- “Audio migliorato” (“Enhanced audio”) in the player's title bar makes the teacher's voice easier to follow while the lecture plays: quiet recordings and a teacher who moves away from the microphone are brought to the same volume. A selector offers three modes: “Spento” (“Off”), “Voce isolata” (“Isolated voice”, the default), which plays only the voice without the classroom noise, and “Voce livellata” (“Levelled voice”), which keeps the lecture's original sound at an even volume, for recordings where isolating the voice cuts words. BeepBar includes everything needed for enhanced audio. With it on, a lecture takes a little over a second to start and after each jump to a part not heard yet; if it stops working, the lecture carries on with its original audio.

### Improved

- The menu bar counts Webex lessons added by hand, including courses made up entirely of linked lessons.
- The menu bar icon now shows that you need to choose when files moved or removed on Moodle are waiting, not only for conflicts.
- Playback removes a bookmarked lesson from Watchlist at 98%. The course keeps the lesson and its progress. Unassigned Webex links stay in Watchlist.

- Collapse Not synced in the sidebar to hide courses you don’t use. Saved lessons keep their bookmark visible.
- Minimizing the main window releases its views and idle recordings browser and stops watching for network recovery. Reopening from the Dock restores your page.

- The actions of a synced course's right-click menu in the sidebar work, including Stop Syncing, which now asks for confirmation. The whole More Actions button of the course toolbar responds to clicks, and Stop Syncing is dropped if the account or materials folder changes meanwhile.

- Clicking the BeepBar icon in the Dock always brings the main window back, even if it was minimized or another window was in front. The close button and ⌘W now minimize the main window to the Dock; quit from the menu bar or the Dock's Quit.

- Home shows the lessons and time left for each synced course, progress by lesson and what to play next. Use In Class to mark a lesson you attended as done, then Undo or ⌘Z to take it back. The sidebar lists synced courses and lets you start syncing a course you haven’t added yet.

- What’s New shows recent materials and lessons. Open To Resolve to review conflicts and files moved or removed online. Use ⌘1 for Home, ⌘2 for Watchlist and ⌘3 for What’s New.

- Click the BeepBar icon for the sync status, files to resolve and the next lesson you can play. The icon shows when BeepBar is offline or needs your attention.
- BeepBar keeps tracking materials you rename or move inside the app. Moving a tracked file to the Trash from BeepBar excludes it from sync until you restore it or choose Download again.
- The Watchlist groups lessons by course, with unassigned linked lessons in their own section. Click a course's name in the Watchlist to hide or show its lessons; while you search, matching lessons always show.

- During synchronization, Courses shows how much of the current downloads has arrived. The menu shows the latest progress when you open it.
- Lessons open on their own page and play there with video controls. Course and Watchlist rows have a Play button. Right-click a lesson to play it in a separate window, open it on Webex, copy its link or change its Watchlist status. Course pages group lessons by week and let you switch between To Do and All.
- Signing in to WeBeep with Polimi now also opens the Recordings archive: there is no second Polimi sign-in, and the first sync after signing in already loads your recordings, even if you never open the Recordings page. Turn Recordings off in Settings if you don't want that.
- The blue dots stay on the new lectures while you are in the course, and once you leave it they count as read, so the “Segna novità come lette” (“Mark new recordings as read”) button is gone.
- The orange dot in the Recordings sidebar is gone. Each course has a badge with how many lectures are left to watch, and the number beside “Watchlist” now includes bookmarked lessons added by link.
- BeepBar no longer sends anonymous usage statistics, and the “Telemetria” (“Telemetry”) option in Settings is gone. There is nothing to do after updating.

- Keyboard and VoiceOver audit of the new window: every page, sheet and the menu-bar panel can be used from the keyboard, with labels for VoiceOver.
- English copy reviewed across the new screens: wrong or missing English text fixed.
- Performance budgets for launch, page changes and sync, measured on the new UI (figures to be filled in before release).

### Fixed

- Lecture controls stay within the window when the sidebar collapses. The inline bar keeps Expand and removes the duplicate player button.
- Home refreshes the affected course after file actions and Undo. Opening a course no longer replays old Trash notifications, and Recent materials no longer links to an empty updates list.
- Home reflects bookmarks for linked Webex lessons. The menu bar rounds sync percentages correctly.

- Lectures retry a temporary connection failure once and stay queued if a course refresh times out. Returning from expanded mode keeps the video attached.
- Expanded lectures show sign-in and Retry when playback fails. Back to lecture stays clear of the window controls, and copying a lecture link gives visible confirmation.

- Opening or copying a lecture link continues when entering its page.
- Expanding a lecture keeps it in the main window. Returning to the lesson preserves playback, and pausing no longer closes the player when its video view is temporarily unavailable.
- Lecture player: the audio menu opens in the right place, a loading indicator shows while a lecture starts, and the controls work in full screen.
- A file badge you have seen disappears when you open its course or What’s New, and comes back only after a new sync.

- Home automatically loads recordings for synced courses when you open it.
- Course pages remember the last selected lesson filter, “To do” or “All”, after navigation and restart.
- The standalone lecture player shows playback and enhanced audio controls, with a button to reveal the native AVKit controls.
- The course toolbar opens the displayed course's folder and lets you reopen Organize while its previous sheet closes. The course menu offers Stop Syncing, and unsynced courses show where to start syncing them.
- Clicking the BeepBar menu bar icon again closes its panel even if the click has already moved focus away from it.

- Activity and the menu show the latest completed sync after restarting with unresolved conflicts or after resolving the last file. Refreshing pending choices preserves the status of an incomplete or failed sync.

- Enhanced audio no longer raises the microphone's background hiss during a long pause in a lecture.

- After setup, Courses shows when the list is loading and tells you if you need to sign in or turn on a course before syncing. “Accedi” (“Sign in”) starts sign-in right away.
- The lecture player's speed menu hides speeds above 2× when the current stream cannot play them.
- Cancelling a sync or trying to sync with no courses selected keeps the previous result visible, including conflicts and incomplete syncs.

- When an automatic sync fails because of a connection problem, BeepBar asks macOS to retry; macOS decides when.
- Recordings keeps a valid Polimi sign-in across restarts when your Watchlist includes lessons added by Webex link.
- Paste, copy and select all (⌘V, ⌘C, ⌘A) now work in the WeBeep sign-in window, so a password can be pasted.
- BeepBar no longer quits unexpectedly when the Mac wakes from sleep with a lecture or the BeepBar window open.
- A lecture left paused for a long time, or across your Mac's sleep, now resumes where you stopped, even when the Polimi archive is temporarily unavailable. BeepBar retries a few times if it loses the connection or the Polimi archive returns a temporary server error, and a lecture left open while the Mac sleeps now picks up by itself on wake instead of stopping with “Polimi isn't responding”.
- A lecture you had un-ticked as done no longer completes itself again just because you resumed it past its last minutes and closed the player.
- In Recordings, a course BeepBar has not listed yet no longer shows an empty pane when you aren't signed in with Polimi: it asks you to sign in, with the button right there.

## 2026-10-19

### Release highlights

- Watch lecture recordings right inside BeepBar, with adjustable speed, skips, zoom and keyboard shortcuts; a lecture picks up where you stopped.
- Follow your progress in Recordings: every lecture shows how much you have watched, and you can tick lectures as done one by one or for a whole course.
- Save lessons from different courses in a single Watchlist.
- After every sync BeepBar checks your selected courses for new recordings and tells you once when there are some.
- Opening BeepBar shows your courses straight away while the current list loads in the background.

**After updating:** telemetry is on by default: before the first report a notice explains what is sent, with a single “Chiudi” (“Close”) button and instructions to turn it off any time in Settings → Telemetry. With Recordings on, every sync also checks your selected courses for new recordings; the first check of a course never sends a notification. The first time you press Play or open Settings › Recordings, BeepBar may read your email from WeBeep and sign in to Webex on its own; if no Polimi email is available, recordings that need that sign-in don't open until you enter one in Settings. While a lecture plays, BeepBar also shows in the Dock and in ⌘-Tab. Every lecture starts at 0% progress: tick “Fatta” (“Done”) for the ones you have already watched. Turning Recordings off removes the Webex sign-in, the email and your progress, but keeps where you stopped in each lecture; disconnecting also removes those positions.

### New

- Watch lecture recordings right inside BeepBar instead of in the browser, with the usual video controls in a slim bar along the bottom edge that covers little of the lecture, speeds from 0.5x to 2x (faster speeds are not available yet), 10 and 30 second skips and keyboard shortcuts. A lecture picks up where you stopped, and if the connection drops it resumes on its own. While a lecture plays, the display and your Mac stay awake, and BeepBar also shows in the Dock and in ⌘-Tab; both go away when you close the player. If a recording can't be played inside BeepBar, it still opens in your browser, and “Apri nel browser” (“Open in browser”) in a recording's menu always opens it there.
- Zoom into the lecture video in the player with a pinch or with ⌘+, ⌘− and ⌘0, and drag to move around while zoomed.
- To sign in to Webex for you, BeepBar uses the Polimi email from your WeBeep profile, with nothing to confirm. You can see, change or remove it in Settings › Recordings; it is stored only on your Mac and sent only to sign you in to Webex.
- Follow your progress in Recordings: every lecture shows how much you have watched, and a “Fatta” (“Done”) checkbox lets you mark lectures you watched elsewhere or attended in person. A lecture counts as done when you close it after watching at least 90%. Each course shows how many lectures are done and roughly how much time is left.
- Mark every lecture in a course as done with “Segna tutte come completate” (“Mark all as completed”), or as unseen again with “Segna tutte come non viste” (“Mark all as unseen”). Playback progress and resume positions are kept.
- Save lessons from different courses in a single Watchlist inside Recordings. Add or remove bookmarks and find your saved list again after restarting.
- BeepBar now keeps your recordings up to date: after every sync it checks your selected courses for new recordings (it never downloads video) and, if notifications are on, tells you once with “N nuove registrazioni” (“N new recordings”); a click opens Recordings. It never opens a window or asks you to sign in on its own: if your Polimi sign-in has expired, Recordings shows the prompt next time you open it.
- In the BeepBar menu, “Apri BeepBar” (“Open BeepBar”) now sits right under “Sincronizza ora”.
- Telemetry is enabled by default to count how many installations use BeepBar each day and each month, with at most one ping a day to TelemetryDeck: only the app version and the macOS version, under a value shared by every installation, so no one can be told apart. Before the first ping a notice explains it; reporting can start as soon as you press “Chiudi” (“Close”). You can turn it off any time in Settings → Telemetry without losing any feature. No account, course, file, language or settings information is included.
- Read the full privacy notice, in Italian or English and even offline, with “Informativa privacy” (“Privacy notice”) before signing in or from Settings › “Dati e privacy” (“Data and privacy”), which also has a privacy contact.
- “Dimentica i dati di studio di questo account…” (“Forget this account’s study data…”) in Settings › Recordings deletes the account’s Watchlist, progress and resume positions; downloaded materials stay on your Mac.

### Improved

- Opening BeepBar shows your courses straight away, as they were at the last successful refresh, while the current list loads in the background; offline, the saved list stays visible and says it is not yet confirmed. Every sync still asks your university for the current list first. The very first opening after updating still waits for the list once.
- In Recordings, a course whose folder you renamed shows the folder name followed by the teacher in parentheses (for example “GAL (Rossi)”), and an orange dot marks the courses that still have lectures to watch, even right after opening BeepBar.
- While a lecture plays in BeepBar, the Mac's Now Playing (in Control Center and the menu bar) shows the lecture's title, its course and the course's picture from WeBeep, instead of just “BeepBar”. The keyboard's media keys and Control Center's play, pause, skip and scrub controls drive BeepBar's player.
- The window and the menu bar stay responsive while BeepBar opens and during a large sync, and repeated syncs use less memory when many materials are already saved.
- Expanding a course in Activity with more than 200 new, moved or failed files now shows the first 200, with a link below them (“Mostra altri N” / “Show N more”) that reveals more, down to the last one, so opening a large course stays quick.
- Cancelling sync stops large local file checks promptly while file changes already underway still finish safely.
- Closing Settings no longer cancels a lecture you just started to play; if it needs a Webex sign-in or opens in your browser, that can happen a few seconds later.
- A saved Polimi sign-in for Recordings now lasts at most ten days from when it was first saved, and BeepBar's saved sign-ins are left out of future backups of your Mac.

### Fixed

- An interrupted course-folder rename can now be completed with “Riprova recupero” (“Retry recovery”) from the menu, without restarting BeepBar. Sync stays paused until folder names are refreshed safely.
- If BeepBar was interrupted while following files Moodle had moved, the next sync no longer stays stuck when you have since edited or deleted one of them. If an alias or a folder sits where one of those files should be, sync stops for all courses and the window names the path to fix.
- Moving a local file to Trash and recovering a course-folder rename now preserve your files when the materials folder changes or a filesystem operation fails.
- Renaming a course folder works after restoring or copying your files to another Mac, without extra prompts and while keeping your files tracked.
- Choosing another materials folder while a sync is starting or finishing no longer shows the previous folder's last sync for the new one; the current folder stays: choose the new one again once the sync has ended.
- After a period offline, the course list no longer stays on “Impossibile aggiornare i corsi” (“Couldn't refresh courses”) once you are back online: with the window open, BeepBar tries again by itself when the connection returns, and the message goes away as soon as the list is updated.
- Changing selected courses keeps the next automatic sync on schedule; automatic checks stop while local recovery needs attention and resume once it is resolved.
- With “Risparmio dati” on, cancelling while BeepBar checks which network you're on now stops right away, and no automatic sync starts afterwards.
- Unexpectedly large course responses stop downloading promptly, keeping memory use bounded while your saved materials remain protected.
- If your Polimi sign-in has expired, Recordings now starts a fresh sign-in instead of reusing the one that failed, and Polimi’s “Il servizio richiesto non è presente” page ends the attempt instead of leaving Recordings waiting.
- Turning Recordings off no longer lets your Polimi sign-in come back, even if its saved file could not be deleted; if deleting it or the old recordings history fails, Settings says so and offers to retry.
- Old lecture recordings stay marked as seen even after browsing more than 5,000 recordings across courses. Recordings that earlier versions forgot may show as new again after updating: open them, or use “Segna novità come lette” (“Mark new recordings as read”) in the course.
- In Recordings, a course with a single recording now reads “1 registrazione” instead of “1 registrazioni”, and VoiceOver announces one new lecture as “1 nuova”.
- In Recordings, VoiceOver no longer stops on an unnamed element at the start of lectures that aren't new.

## 2026-10-07

### Release highlights

- Browse lecture recordings for your synchronized Polimi courses and play them in your default browser.
- Use Data Saver to pause automatic downloads on a phone hotspot or a network with Low Data Mode; manual sync always remains available.
- Edited local files stay protected when synchronization is interrupted, and reopening BeepBar recovers more reliably.
- Large downloads use much less memory, and unchanged course lists avoid unnecessary redraws.
- Quitting from the menu bar works during synchronization, and course search is easier to deselect.

**After updating:** Recordings is enabled by default for Polimi accounts. Open Recordings and sign in with Polimi to get started, or turn it off in Settings. Automatic sync now also downloads on hotspots and networks with Low Data Mode; turn on Data Saver if you prefer to wait for another network.

### New

- Lecture recordings for synchronized Polimi courses, grouped by week, with search and playback in your default browser. Enabled by default for Polimi accounts; sign in with Polimi to get started, or turn it off in Settings. The session is saved locally between launches.

- "Risparmio dati" in Impostazioni: when it's on, automatic sync pauses while your Mac is using your phone's hotspot or a network with Low Data Mode, and picks up again by itself on another network. BeepBar shows that it's paused and why, in the window and in the menu bar. "Sincronizza ora" always downloads. It's off unless you turn it on.

- Every switch in Impostazioni, and the Frequenza menu, has an ⓘ button that explains in plain words what it does. Hover over it, or click it.

### Improved

- Recordings have clearer course names, more room for lesson titles, and a visible Play button on every row. Search stays available in its own toolbar, including courses with only a few recordings.

### Fixed

- Opening Recordings without a reusable saved session now immediately explains the feature, how to sign in with Polimi and how to turn it off in Settings.

- Quickly choosing another recording now opens or copies only your latest choice, even when the previous link is still loading.

- Refreshing courses or finishing a sync no longer redraws an unchanged course list unnecessarily.

- "Esci" in the menu bar no longer leaves BeepBar stuck when a sync is running: the sync stops and BeepBar closes within a few seconds.

- Automatic sync no longer fails with "Connessione assente" while your Mac is on a phone hotspot or a network with Low Data Mode. After updating, it downloads on these networks too, just like "Sincronizza ora"; turn on "Risparmio dati" if you'd rather it waited for another network.

- Downloading a large file (a lecture recording, an archive), or a new version of one, no longer makes BeepBar use far more memory than the file itself: a 256 MB file could take about 1 GB for a moment. Memory now stays low whatever the size of the file.

- The "Cerca corsi" field in Corsi no longer stays selected. Clicking anywhere else deselects it; Esc clears what you typed, and Esc again deselects it.

- If BeepBar was interrupted (a crash, a forced quit, a power cut) just as it found that you had edited a file Moodle had also updated, it could replace your edited copy with Moodle's at the next launch. Your copy is now always kept, and both versions appear in Conflicts.

- Sync no longer gets stuck on "Intervento richiesto" at the next launch when a downloaded file couldn't be put in its folder (for example a folder BeepBar wasn't allowed to write to), or when BeepBar was interrupted right after downloading a new file that you then edited or deleted. The next sync handles the file as usual.

- BeepBar now saves its sync progress to disk at every step. A power cut or a system crash in the middle of a sync is much less likely to make it lose track of files it had already downloaded or course folders it had already renamed.

## 2026-10-01

### Release highlights

- Open downloaded documents directly from Activity.
- Notifications take you to the relevant page and can be disabled in Settings.
- BeepBar starts at login so automatic synchronization resumes after restarting.
- Files moved or removed on WeBeep are handled more clearly, while protecting your edited copies.
- More reliable synchronization, cancellation, sign-in and course selection.

**After updating:** macOS may show a login-item notice. Your first sync may list previously removed materials in Conflicts; you decide what to keep or move to Trash.

### New

- Files a teacher removes from WeBeep are no longer left behind without a word. They appear in Conflicts, under "Spostati o rimossi su WeBeep", where you choose "Tieni" or "Sposta nel Cestino"; BeepBar never deletes anything by itself. On the first sync after updating, files removed from WeBeep in the past that are still on your Mac show up there too, all at once.

- BeepBar now opens by itself when you log in to your Mac, so automatic sync picks up again after a restart. It's on by default: on the first launch after updating, macOS shows a notice that BeepBar was added to your login items. Turn it off anytime with "Apri BeepBar al login" in Impostazioni, or in the login items list in System Settings; BeepBar won't turn it back on. If you had already added BeepBar to your login items yourself, remove that older entry so it doesn't open twice.

- Notifications can be switched off with "Notifiche" in Impostazioni; they stay on unless you turn them off. The menu bar icon and BeepBar's pages keep showing everything either way.

- Clicking a notification now opens BeepBar where it matters: Conflitti for conflicts, Attività for new materials, Corsi for sign-in and sync problems. Notifications also appear while BeepBar is in front, instead of being dropped.

- Files listed in Attività open with a click, or show in Finder from the right-click menu; hovering a file shows which of the two a click will do. A file a later sync moved still opens where it is now, and if you moved or deleted it, Attività says so. Only documents (PDF, Office, iWork, text, images, audio, video, zip) open directly; anything else, such as scripts, apps or disk images, is only shown in Finder, so these are not launched by a click in Attività.

### Improved

- The app now spells its name BeepBar in the window, the menu, onboarding, messages and notification text, and in update prompts after this update. Your sign-in, sync folder and settings carry over unchanged.

### Fixed

- Failed sign-ins now show the reason beside the sign-in button, in onboarding and Settings; an existing account is kept when a new attempt fails. University selection and account actions wait for pending checks, preventing a login from ending up on the wrong platform or an old check from undoing a disconnect.

- Conflitti now explains why a choice could not be completed, including when a file changed while the choice was open. If an error occurs after an action has partly completed, check the file and refresh before retrying.
- Clicking a file in Attività no longer follows a Finder alias substituted for the downloaded document. Files without read permission show a message on their row instead of attempting to open.
- A sync notification still waiting for a permission check is discarded if you disconnect, change the sync folder or start a newer sync; an obsolete failure no longer suppresses the next genuine failure notice.
- Choices about moved or reuploaded files now check for edits made while the choice was open. If your copy changes during replacement, it stays in its original folder and the next sync can restore the downloaded copy.
- New downloads get a numbered name when their destination is occupied. Files you previously kept can be tracked again when they return on WeBeep.
- If a reuploaded copy could not be downloaded, BeepBar keeps your old copy out of the Trash until you retry synchronization and the new copy is available.
- When WeBeep omits a module’s contents, BeepBar waits for a complete listing before treating its materials as removed.
- When a teacher moves or renames material on WeBeep, or reuploads it elsewhere, BeepBar moves your unchanged copy to the matching folder without downloading it again. Edited files wait for your choice in Conflicts, and occupied names get a numbered suffix; files already left in older folders stay where they are after updating.
- Cancelling during the final checks no longer shows a completed result afterward. Once a run completes or fails, notification delivery cannot leave “Annulla” active or let cancellation erase the result.
- Course switches stay disabled while the list refreshes, and refreshing no longer loses a selection that is still being saved. A delayed refresh also cannot replace the result of a newer sync, restore a disconnected account, or show choices from a previous sync folder.
- If saved choices or course selections cannot be read, BeepBar reports an error instead of hiding pending choices or reporting a successful sync. The last displayed choices remain visible.
- If an update was interrupted while preparing local sync information, reopening BeepBar completes that preparation so synchronization can start again.
- “Disconnetti…” also removes sign-in information left by an interrupted save. If removal fails, the account stays connected and BeepBar shows an error so you can retry.
- Courses with identical names can both be selected, each with its own folder; existing folders are not renamed.
- The preview in “Organizza cartelle” stays valid when another course synchronizes in the meantime, and its count of older files covers only the course being organized.
- Downloads that exceed the size announced by WeBeep stop as soon as they go over, instead of filling the disk before being refused.

## Earlier releases — through 2.1.38

### Fixed

- When a synchronization finishes, the window returns from “Annulla” to “Sincronizza ora” instead of leaving an inactive Cancel button on screen.
- Automatic update checks now start when Beepbar launches, even if Settings is never opened.
- A scheduled daily synchronization delayed by Low Power Mode or another active operation is now retried instead of skipped until the next day.
- UI preview runs no longer write notification deduplication state into the installed app's preferences.
- Signing in no longer has to be repeated because macOS keeps asking to authorize access to the Keychain. The WeBeep token is now kept in a file that only your own user account can read, inside Beepbar's Application Support folder, instead of in the Keychain. A token stored by an earlier version is moved over automatically the first time you open this one, and the old Keychain entry is removed.
- Synchronization no longer re-reads and re-hashes every file it has already downloaded. Each run used to read the full contents of every tracked file from disk just to check that it was still there, so a large library meant reading gigabytes on every manual and scheduled sync. Beepbar now only checks that the files exist, which makes a run over an unchanged folder far faster and much lighter on the disk.
- Files you have edited locally are no longer downloaded again on every synchronization. When the material on WeBeep changed only its revision and not its contents, Beepbar discarded the download but never recorded that it had caught up, so the same file was fetched again on every following run, forever.
- A tracked file that has been replaced by a folder no longer aborts the whole synchronization. Previously a single such entry made every run fail, with no way to recover other than choosing a different sync folder.
- Deleting a local file no longer lets an unrelated new material take over its name. The name stays reserved for the material it belongs to, and a genuinely new file is given a numbered suffix instead of making the run fail with a name collision.
- Database read errors are now reported instead of being mistaken for an empty result. A busy, locked or damaged database could return a partial view that Beepbar treated as complete: with no known baselines, every file you had annotated looked like a conflict and whole courses were downloaded again into " (1)" copies. Reads now fail loudly, and a database briefly locked by another operation is waited for rather than treated as broken.
- Choosing "Usa versione remota" for a file you had edited again in the meantime no longer leaves a stale second conflict behind. Exactly one conflict remains open for that file, reflecting the current contents on disk.
- Local recovery no longer stops at the first entry it cannot repair. A single damaged item used to abort recovery completely, and because recovery gates every other operation this blocked all synchronization, conflict resolution and folder renaming. The remaining items are now recovered normally and only the damaged one stays pending.
- Naming a course folder `.BEEPBAR`, or any other capitalisation of Beepbar's own hidden folder, is now refused instead of accepted. Because macOS folder names are not case-sensitive, such a folder was the same one Beepbar uses internally for downloads in progress and for conflict copies, so course materials were written into it and its contents could be overwritten or hidden from Finder.
- Renaming a course folder to a name already taken by another folder now says so, and leaves the course renameable. The rename failed with a generic message and, worse, left the course stuck: every later attempt to rename it failed too, and the next launch reported a local recovery it could never complete.
- When recovery does remain blocked, the menu bar now offers to retry it, and the message explains what to do. The only way out used to be choosing a different sync folder, which nothing on screen mentioned. Starting a synchronization while recovery is blocked is now refused explicitly instead of silently doing nothing.
- Synchronization no longer fills the disk with leftover downloads. Every downloaded file was copied into place but its temporary copy was never removed, so a large sync could quietly take up twice the space it reported, and refused or interrupted downloads left their own leftovers behind; nothing cleaned them up until the Mac was restarted.
- A course whose material carries an implausible modification date no longer makes Beepbar quit in the middle of a synchronization, on that run and on every retry. That single entry is now reported as unreadable and the rest of the course is synchronized normally.
- Duplicate entries coming from WeBeep or from the local database no longer make Beepbar quit while preparing a synchronization or while restoring your course selection; the first entry is kept and the run continues.
- A single course that WeBeep or Moodle refuses to open (a course you are no longer enrolled in, a hidden or restricted one) no longer stops every other course from synchronizing. The other courses are synchronized normally and the refused one is listed as "Corso non accessibile" in the sync details. Scheduled synchronizations also skip courses you are no longer enrolled in, which used to make every scheduled run fail at the end of a semester.
- "Sincronizza ora" from the menu bar now works right after Beepbar starts. Until the window had been opened once, it silently did nothing and just showed "Pronto".
- A module folder move that could not be completed no longer blocks synchronization with no way out: "Abbandona spostamento…" gives up on it without moving or deleting any file, and records where each file really is (#49). A successful move now also removes the old module folder when it is left empty.
- Starting a synchronization while a rename or a folder move is in progress now says so, instead of reporting an incomplete synchronization.
- Course folders that already existed before the first synchronization can now be renamed.
- Cancelling a sign-in no longer empties the course list.
- Errors in "Organizza cartelle" are now shown in Italian instead of as a generic English system message.
- Counts now use the correct singular form: "1 conflitto da risolvere" instead of "1 conflitti da risolvere", in the menu bar and in notifications (#46).
- A scheduled check with no selected courses no longer replaces the last synchronization result with "Pronto".
- Choosing the sync folder through a symbolic link now uses the real folder, so the same folder is never tracked twice.
- Typing the name of a new folder in the "Scegli cartella" panel works again. Beepbar lives in the menu bar, and the panel could appear without receiving the keyboard; while the panel is open Beepbar now briefly shows in the Dock so the panel gets focus.

### Performance

- The course list stays responsive with many courses. Showing a single row used to recompute the default folder name of every course, compiling regular expressions from scratch each time, which meant tens of thousands of recompilations per redraw with a large course list. Those names are now computed once and the regular expressions are compiled once for the lifetime of the app.
- Repeated synchronizations no longer make Beepbar heavier over time. Each run opened a new set of network connections and kept them alive for as long as the app was running, so memory and open connections grew with every manual and scheduled sync. All runs now share a single connection pool, and scheduled syncs keep staying off metered connections and honouring Low Data Mode exactly as before.

### Added and changed

- Release numbers now move to the next minor version every hundred builds instead of growing the last number indefinitely: after 2.0.99 comes 2.1.0. Existing installs still see every new release as an update.
- Add "Disconnetti…" in Settings to remove the stored token, so another account or another university can be connected. Switching university turns off the previous university's course selection, because course numbers are only meaningful within one site.
- Keep synchronization controls visible while scrolling long course lists.
- Show how many materials were added or updated after every completed synchronization.
- Add a per-course breakdown ("Dettaglio") of what changed in the last sync, with newly-selected courses grouped to the top after syncing.
- Put the DMG first in the GitHub release assets and release notes.
- Keep the Sparkle update window compact and link directly to the changelog instead of embedding the GitHub release page.
- Build CI releases with the same Xcode 27 toolchain used for local Release builds.
- Show the changes included in each GitHub release from Beepbar's update flow.

## 2.0 beta

- Native Apple Silicon menu bar app with manual and scheduled WeBeep sync.
- Three-way synchronization that preserves local edits and exposes conflicts explicitly.
- Course selection and folder renaming, cancellable downloads, progress, and SQLite recovery.
- Keychain-backed authentication and opt-in updates through Sparkle.
