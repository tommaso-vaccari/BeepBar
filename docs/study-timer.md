# Study timer

Unreleased (#951). One engine (`Sources/BeepbarEngine/StudyTimer`) for macOS and Windows; the Windows boundary is in the [C API](windows-c-api.md#study-timer-07). A change to a rule below changes this document.

## Sessions

One session at most. Starting while one is running, paused or waiting asks first; a finished countdown is replaced without asking. No account is needed.

| Mode | What it does |
|---|---|
| Countdown | 1 to 600 minutes; presets 25, 50, 90; the last length is remembered. One alert at the end. |
| Stopwatch | Start, pause, resume, reset. No end, no alert. |
| Pomodoro | Study 25, short break 5, long break 15 minutes, a long break every 4 study phases; all configurable. |

## Pomodoro transitions

- **End of study:** one alert, and the break **starts by itself**.
- **End of a break:** one alert, and the next study phase **waits for the student**, so that nobody away from the computer collects study time.
- The break after the 4th study phase (the configured number) is the long one; then the count starts again.
- **Skip** ends the phase at once, with no alert, by the same rules: a skipped study phase counts, and its break starts. A skip that arrives after the phase has ended by itself does nothing more.
- Changed lengths apply from the next phase. A phase that waits shows the new length.

## Time, sleep and restarts

- A running phase has an end date, so time passes during sleep and while BeepBar is closed. A paused session stays paused.
- A break starts when its study phase ended, noticed or not. If both passed, the Pomodoro waits for the next study phase, with one alert for the break.
- **An end found more than 10 minutes late changes the state silently:** a sound long after the fact only interrupts.
- A system clock set back never gives more time than the phase length, or a negative count.
- The state is saved when it changes, never while time passes, before the alert is raised: each end alerts at most once, and a crash in between loses the sound rather than repeating it. A damaged or unknown file reads as no session.

## Alerts and the screen

- An end sounds once, with a notification when the system allows it, else with the system sound. The sync notification switch does not apply.
- On the Mac the menu bar time counts until the display sleeps or the user switches away, also behind a lock screen: the system has no dependable notification for the lock. Windows stops counting on screen when locked or disconnected.

## Cost

Nothing at rest. On the Mac a running session redraws the menu bar time every second while the display is on: about 0.4% of one core and 3 wakeups per second on a CI runner, no disk (#951, measured in PR #997).
