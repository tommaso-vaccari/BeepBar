# BeepBar for Windows changelog

Kept apart from CHANGELOG.md, which the macOS release reads and which starts a macOS release when it changes on `main`.

## Unreleased

- The app and notification area icons now show the same solid graduation cap as the Mac app, much easier to read at small sizes.
- Courses show their Moodle picture, in the lists, in the tray panel and at the top of the course page. A course without one keeps its colour and its cover.
- With a university other than Politecnico, every screen says “Moodle” instead of “WeBeep”.
- Courses now appear as soon as you open BeepBar or its tray panel, also right after the first sign-in: before, the list stayed empty until a sync or “Refresh courses”.
- On a new installation, the courses of the current academic year are selected for sync from the start. You can change them at any time; existing installations keep their selection.
- On a new installation, automatic sync is now on (every 8 hours) once the first-run setup is completed.
- Enhanced audio for recorded lectures: “Levelled voice”, in the player and in Settings, evens out the teacher's voice. The lecture starts at once and the better audio takes over by itself.
- BeepBar updates itself: it checks for a new version every 8 hours, installs it when you say so and starts again. A sync that is running is stopped first.
- News, a course and Home open faster the first time.
- Quitting from the tray panel no longer ends in an error that Windows records as a crash.
