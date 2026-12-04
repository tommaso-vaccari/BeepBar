# Lecture and player — slice 3d (#341, epic #335)

Level 2. Working branch `feature/new-ui-lecture`. Starting checkout `2f192be` (brief commit after wave-3 base `d54b7b4`). Dependencies #336 and #337 are present. All implementation and tests remain uncommitted. No GitHub status/ownership changes, commit, push, app launch, build, test, harness run or screenshot capture performed by this session.

## Integration still required

This handoff is **not a completed/routed player replacement**. The allowed file list excludes `RecordingsController`, `ShellNavigation`, `BeepbarShellView`, `ShellCommands`, `ShellPreview`, and course-list entry points. The existing player is private in `RecordingsController`; there is no Lecture route in the shell. Authorization for those hooks was requested, with no answer received during implementation. Existing production playback remains untouched and available in its native window.

The orchestrator must complete these hooks before accepting #341:

1. Expose a narrow presentation reference to the existing `RecordingPlayerController`; never create a second player, replace its callbacks, or start a second stream. Route the selected recording plus its Moodle course to `LectureScreen(recordings:model:player:open:video:materials:)`. `LectureScreen` keys its observation owner by full recording identity and player instance.
2. Build `LectureModel.make` from the already-loaded **single Moodle course**, including its linked Webex lessons, in any input order. For an unassigned Webex lesson, supply only that lesson. Do not pass global Watchlist/search results as a course scope. No listing/network/disk work belongs in the view.
3. Supply the actual video surface as the `video` slot. Decide how the existing native player view/window is hosted without losing `RecordingPlayerWindow`'s key interception, pinch/pan, zoom viewport, full screen and AVKit Picture in Picture. **These input/hosting hooks are not implemented here.** Fullscreen/zoom currently dispatch to the existing controller window, not a new shell video host.
4. Supply known lesson materials via the `materials` slot. There is no real lecture-to-file association in the provided controller contract; the page does not guess one. Keep file preview/open/context actions from the materials slice.
5. Host `LectureFullscreen` on the existing fullscreen presentation path, passing current committed progress and Watchlist membership; own `LecturePlayerPresentation.start()/stop()` alongside its visible lifetime. The native keyboard event path remains necessary. The fullscreen view adds Shift-F and Command-D bindings for its Done/Watchlist actions.
6. Invoke `if LectureSample.startPreviewIfRequested() { return true }` at the beginning of `ShellPreview.start` (after the `--shell-preview` guard). This enables isolated `--ui-preview --shell-preview --page=lecture|player [--gallery-scheme=dark]` windows. The helper is implemented but **not called yet**. It renders page-only fixtures; wrap `LectureSample.board()` in the shell for full-board comparison. Xcode previews are independently available now.
7. Complete the integration review and runtime validation below. A source-only action-dispatch test is not evidence that an unconnected route receives keyboard events.

## Side-by-side screenshot checklist

Add captures and compare each element against `AppLecture.webp`, `AppLectureDark.webp`, and `AppPlayer.webp`; all board images are 2880×1800. Values below are CSS points, not image pixels. No fidelity claim is made before captures.

- [ ] Lecture grid: flexible left column, 336-point upcoming pane, 12-point gap and page padding (`.lect`, `.lcol`). Check at the shell's standard and minimum window sizes. Left column scrolls vertically so the navigation/footer remain reachable in a small window.
- [ ] Video: 16:9, 14-point corner radius, background `#0b0b10`, hairline rim (`.video`). The real video is an injected slot. Preview slide uses the prototype's purple NAML hue, matching Home's board hue index 1.
- [ ] Sample slide: NAML · Lezione 15; “Gradient descent and momentum”; gradient `#fbfbfd`→`#eef0f6`, ink `#1d1d24`, caption `#4a4a55`; schematic descent/contours and momentum equation. **The Canvas figure and scaling are approximations**, not pixel-identical SVG reproduction. It is DEBUG-only and never masquerades as live video.
- [ ] Inline chrome: 44-point height, 22-point radius, 12-point inset, 8-point horizontal padding, 4-point spacing (`.vctl`). White icons and 12-point tabular timestamps. Compare light slide contrast, dark appearance and the platform glass fallback.
- [ ] Timeline fixture: 59:31 / 1:36:00, 62% watch progress, 1.5×, levelled voice. Timeline follows playhead; watch status follows furthest progress. Scrubber dispatches a fractional jump through today's controller, not an AVPlayer seek bypass.
- [ ] Audio menu: dark Lecture preview opens its audio menu on appearance. Compare `.vpop` placement, 248-point width and options. Labels/tooltips are today's policy, including missing-ffmpeg and failure/retry messages. **Descriptions use existing policy tooltips rather than the prototype's marketing subtitles.**
- [ ] Header below video: 17-point bold title, 12-point date/duration/status; NAML badge; Done and Watchlist buttons. Fixture: Thu 29 Oct, 1 h 36, 36 min left. Production uses the recording's actual title/kind and course abbreviation; no invented numbering or missing dates.
- [ ] Done: only committed state appears; unknown progress disables editing; individual and course-wide pending writes disable Done and Watchlist. Study-save errors appear as the existing bilingual warning. Check failed saves, unknown state and account reset.
- [ ] Upcoming pane: “Prossime lezioni”; constant-time cached course summary note; lessons 16–24, dates and durations; committed checkbox per lesson. The last lesson is bold in the board because it is new; **fresh/new row emphasis is not yet supplied by this slice's value contract**. Preview rows retain their full stored lesson title, including “Lezione”.
- [ ] Materials: sample PDF/NB/MD rows from the board. Production slot must come from the materials owner; no synthetic files or association heuristic in production.
- [ ] Previous/next: chronological neighbours from the complete scoped course, including linked Webex lessons; disabled at either end or when the selected lesson is missing. **Explicit footer buttons are additional to the board**, preserving discoverable navigation.
- [ ] Fullscreen: `#06060a`; 56-point top row with 20-point side padding; slide inset 64/240/112; control bar up to 860×52, radius 26, bottom 24. Horizontal slide inset shrinks in narrow windows. Next suggestion uses the existing 220-point `.nxt` component, whose generic play icon differs from the board's course-art thumbnail and duration.
- [ ] Fullscreen Done/Watchlist: committed values and editability supplied by the owner; Shift-F / Command-D. Speed, audio, zoom menu and shortcut help use the same chrome/action dispatcher as the page.
- [ ] Native parity: retain native window access for mute, all 0.5–4× supported speeds, short/long skips, digit jumps, pause, zoom/reset/pinch/pan, full screen, PiP where AVKit exposes it, media/headphone keys, recovery, resume/progress saving and audio/ffmpeg. None of their existing implementation was removed. Inline input parity remains an integration acceptance item.

## Proving tests and verification

Run once after integration/compile fixes:

```sh
swift test --filter 'LectureModelTests|LecturePlayerDispatchTests|LecturePlayerLifetimeTests|LecturePlayerRenderedTests|ComponentCSSParityTests|RecordingPlayerPolicyTests|PlayerZoomModelTests'
```

- `headerUsesSelectedFixture`: cached header fields/course hue.
- `neighboursUseChronologyAndStopAtEnds`, `linkedWebexNeighboursStayInCourseSequence`: ordering, missing/current endpoints, mixed archive/manual navigation.
- `pageIdentityIncludesRecordingScopeAndPlayer`: observation owner changes for another year or player instance.
- `manualWatchlistMembershipAndUnassignedEditability`: separate manual membership store and the unassigned lesson rule.
- `durationAndClockHandleUnknownAndBoundaries`, `progressUsesCommittedDoneAndLiveFraction`: malformed/unknown time, hour boundaries and committed Done/live progress formatting.
- `controlsRespectEveryPlayerState`: signed-out/loading/playing/paused/failed enablement.
- `readerValuesKeepProgressAndEditabilityLive`: the exact `WatchValues` reader snapshots track live fractions, individual/bulk pending writes and account reset. It does not claim to be a rendered-reader test.
- `everyActionReachesTodaysControllerSurface`, `legacyKeyMapReachesSameControllerActions`, `renderedTransportCatalogIsFullyWired`: dispatcher coverage, legacy parser mapping and the catalog consumed by rendered transport. These do not prove route/event interception.
- `renderedTransportButtonsDispatchActions`: hosts the actual chrome and presses all three transport buttons through accessibility; catches missing/decorative transport controls.
- `releasingObservationRemovesPeriodicToken`: a released RAII observation removes its token even without `onDisappear`.
- `lectureFramesMatchCSS`: new component metrics/paint against the real stylesheet.

Performed static checks: `git diff --check`; `plutil -lint Beepbar.xcodeproj/project.pbxproj` (passed). Every new app file has PBXBuildFile, PBXFileReference, app-group child and Sources-phase entries. Swift tests/builds/screenshots have **not** run, per the sandbox brief. The ordinary full gate is left to the orchestrator at its authorized delivery stage.

Independent read-only review found no P0. Compile label, stale owner, manual membership/navigation, observer lifetime, broad timestamp observation and paused-readiness findings were corrected and checked in the fix-only review. The identity-equality test does not prove hosted owner replacement; that remains a runtime validation limit. The hosted transport test adds rendered button/dispatch coverage and was source-reviewed; it still needs execution by the orchestrator. Follow-up review also caught a paused-rate observation race; the snapshot now reads AVPlayer.defaultRate directly, alongside direct item capability reads, so it cannot depend on the ordering of two KVO main-actor tasks. The route/video/input/harness integration finding remains P1 and open. No mutation checks: this is Level 2.
