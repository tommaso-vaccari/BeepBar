# Lecture and player — slice 3d (#341, epic #335)

Level 2. Authorized integration on `feature/new-ui-lecture`, base HEAD `37613af` (review-fix commit follows it). Dependencies #336/#337 are recorded as present in this slice. Remote-tracking `origin/dev` is locally `2f56c86`; GitHub API access failed, so live issue discussion, ownership and current remote status could not be verified. No GitHub writes, commits, pushes, app launches, builds, tests, harness runs or screenshot captures were performed. All changes remain uncommitted. No CHANGELOG entry.

## Required integration 1–7 — implemented with native-window fallback

1. Course and Watchlist row primary actions now enter `.lecture(LectureRoute)` through the shell environment, including double-click/Return actions. The route retains recording identity, Moodle ID and account owner; Back/Forward works and old-account routes fall back to Home. Hidden-course Watchlist lessons remain reachable. `RecordingsController.lecturePlayer` exposes only the existing native controller; reading it never creates a player. Existing callbacks remain owned by Recordings. Native fullscreen Next publishes presentation selection so the shell follows the new lesson too.
2. `lectureModel(for:)` reads only already-loaded courses, archive cache and saved in-memory manual lessons. `LectureRoute.make` uses the selected Moodle ID to disambiguate archive twins and the saved Moodle association for Webex lessons. Scope includes that course's loaded archive and linked Webex rows, deduplicated by full identity. Unassigned lessons receive only themselves. No view listing, stream lookup, network or filesystem work was added.
3. **Deliberate fallback allowed by the integration request:** the shell video slot offers “Open full player”; video remains in `RecordingPlayerWindow`. Moving it into the shell would lose native window interception. Its original AVPlayerView stays in place, retaining speeds, short/long skips, digit jumps, pause/mute, zoom/reset/pinch/pan, native fullscreen and AVKit PiP. Media/headphone keys, audio/ffmpeg, progress/resume saving, recovery and original callbacks are unchanged. Inline native video is therefore still a visual difference from the board.
4. No known lesson-to-material association exists in the current controller contract. The production materials slot is `EmptyView`; no files or associations are invented. The surrounding materials pane remains visible.
5. The existing native fullscreen delegate path now adds `LectureFullscreen` as transparent chrome over the same AVPlayerView, without reparenting it or starting another stream. AppKit callbacks are nonisolated and hop using `Task { @MainActor in … }`. Page/fullscreen owners start observation on appearance and stop on disappearance; leases also remove tokens on release. Done and Watchlist use current committed progress and write enablement. Only Command-D is intercepted while the board overlay exists; the overlay installs only for plays routed from the shell Lecture page and hides AVKit's own bar while shown (PiP and mute chips stay reachable); all other keys use the original parser. Open menus receive pointer input above the bar. “Native controls” removes board chrome to expose the unmodified AVKit system panel/PiP; leaving/reentering fullscreen restores the board. Both behavior specs describe this additive presentation.
6. `ShellPreview.start` now calls `LectureSample.startPreviewIfRequested()` immediately after its `--shell-preview` guard. Existing isolated lecture/player sample arguments are reachable.
7. Static checks and proving tests are described below. Runtime integration, screenshot fidelity, actual AVKit fullscreen/PiP coexistence and visible-lifetime transitions still require the orchestrator's build/test/manual validation; none is claimed from source checks alone.

## Integration regression tests (added, not run)

- `lectureRouteKeepsSelectionAndBackHistory`: selected recording, Back, hidden-course access, Recordings off and account mismatch.
- `routeUsesMoodleSelectionAndSavedWebexAssignment`: selected course disambiguation, no guessed course for ambiguous archive rows, saved Webex assignment and unassigned fallback.
- `scopeIncludesLinkedRowsAndDeduplicatesSelection`: loaded course scope, identity deduplication and singleton unassigned scope.
- `fullscreenStudyChordsDoNotConsumeNativeShortcuts`: additive study command mapping leaves native fullscreen/zoom chords alone.
- `fullscreenMenuReceivesInputAboveTheBar`: open menus receive clicks above transport while the closed overlay passes the video center through to AVKit.
- `presentationsReuseNativePlayerAndStopIndependently`: page/fullscreen observations attach to one native player, repeated start/stop is idempotent, each stop releases only its token, and the original progress callback remains installed.

No new app source file was added, so no additional PBX entries are needed; existing Lecture files remain registered. `git diff --check` and `plutil -lint Beepbar.xcodeproj/project.pbxproj` pass. Tests and compilation are deliberately unrun under the user instruction. Independent source review and fix-only follow-up closed all reported P1s, with no P0 found. The review checked declarations, ownership, routing, fullscreen input and tests. Runtime validation remains open.

## Side-by-side screenshot checklist

Add captures and compare each element against `AppLecture.webp`, `AppLectureDark.webp`, and `AppPlayer.webp`; all board images are 2880×1800. Values below are CSS points, not image pixels. No fidelity claim is made before captures.

- [ ] Lecture grid: flexible left column, 336-point upcoming pane, 12-point gap and page padding (`.lect`, `.lcol`). Check at the shell's standard and minimum window sizes. Left column scrolls vertically so the navigation/footer remain reachable in a small window.
- [ ] Video: 16:9, 14-point corner radius, background `#0b0b10`, hairline rim (`.video`). Production offers the native-window fallback in the injected video slot. Preview slide uses the prototype's purple NAML hue, matching Home's board hue index 1.
- [ ] Sample slide: NAML · Lezione 15; “Gradient descent and momentum”; gradient `#fbfbfd`→`#eef0f6`, ink `#1d1d24`, caption `#4a4a55`; schematic descent/contours and momentum equation. **The Canvas figure and scaling are approximations**, not pixel-identical SVG reproduction. It is DEBUG-only and never masquerades as live video.
- [ ] Inline chrome: 44-point height, 22-point radius, 12-point inset, 8-point horizontal padding, 4-point spacing (`.vctl`). White icons and 12-point tabular timestamps. Compare light slide contrast, dark appearance and the platform glass fallback.
- [ ] Timeline fixture: 59:31 / 1:36:00, 62% watch progress, 1.5×, levelled voice. Timeline follows playhead; watch status follows furthest progress. Scrubber dispatches a fractional jump through today's controller, not an AVPlayer seek bypass.
- [ ] Audio menu: dark Lecture preview opens its audio menu on appearance. Compare `.vpop` placement, 248-point width and options. Labels/tooltips are today's policy, including missing-ffmpeg and failure/retry messages. **Descriptions use existing policy tooltips rather than the prototype's marketing subtitles.**
- [ ] Header below video: 17-point bold title, 12-point date/duration/status; NAML badge; Done and Watchlist buttons. Fixture: Thu 29 Oct, 1 h 36, 36 min left. Production uses the recording's actual title/kind and course abbreviation; no invented numbering or missing dates.
- [ ] Done: only committed state appears; unknown progress disables editing; individual and course-wide pending writes disable Done and Watchlist. Study-save errors appear as the existing bilingual warning. Check failed saves, unknown state and account reset.
- [ ] Upcoming pane: “Prossime lezioni”; constant-time cached course summary note; lessons 16–24, dates and durations; committed checkbox per lesson. The last lesson is bold in the board because it is new; **fresh/new row emphasis is not yet supplied by this slice's value contract**. Preview rows retain their full stored lesson title, including “Lezione”.
- [ ] Materials: sample PDF/NB/MD rows from the board. Production slot is empty until a materials association is supplied; no synthetic files or association heuristic in production.
- [ ] Previous/next: chronological neighbours from the complete scoped course, including linked Webex lessons; disabled at either end or when the selected lesson is missing. **Explicit footer buttons are additional to the board**, preserving discoverable navigation.
- [ ] Fullscreen: `#06060a`; 56-point top row with 20-point side padding; slide inset 64/240/112; control bar up to 860×52, radius 26, bottom 24. Horizontal slide inset shrinks in narrow windows. Next suggestion uses the existing 220-point `.nxt` component, whose generic play icon differs from the board's course-art thumbnail and duration.
- [ ] Fullscreen Done/Watchlist: committed values and editability supplied by the owner; Command-D (Done has no key in the native window: F and Shift-F stay full screen; Done and Watchlist are also in the Lezione menu as ⇧⌘D and ⌘D, enabled only on a shown Lecture page). Speed, audio, zoom menu and shortcut help use the same chrome/action dispatcher as the page.
- [ ] Native parity: retain native window access for mute, all 0.5–4× supported speeds, short/long skips, digit jumps, pause, zoom/reset/pinch/pan, full screen, PiP where AVKit exposes it, media/headphone keys, recovery, resume/progress saving and audio/ffmpeg. None of their existing implementation was removed. Shell playback deliberately retains the native-window fallback; runtime native/fullscreen validation remains open.

## Earlier page/chrome tests and verification

Run once after integration/compile fixes:

```sh
swift test --filter 'LectureRoutingTests|ShellNavigationTests|LectureModelTests|LecturePlayerDispatchTests|LecturePlayerLifetimeTests|LecturePlayerRenderedTests|ComponentCSSParityTests|RecordingPlayerPolicyTests|PlayerZoomModelTests'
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

Independent read-only review found no P0. Compile label, stale owner, manual membership/navigation, observer lifetime, broad timestamp observation and paused-readiness findings were corrected and checked in the fix-only review. The identity-equality test does not prove hosted owner replacement; that remains a runtime validation limit. The hosted transport test adds rendered button/dispatch coverage and was source-reviewed; it still needs execution by the orchestrator. Follow-up review also caught a paused-rate observation race; the snapshot now reads AVPlayer.defaultRate directly, alongside direct item capability reads, so it cannot depend on the ordering of two KVO main-actor tasks. The earlier route/video/input/harness finding is superseded by the authorized integration above; native video stays in its original window under the expressly allowed fallback. Runtime validation is still open. No mutation checks: this is Level 2.


## Next step / open validation

The orchestrator should build the final uncommitted diff, run the focused filter above, then validate course/Watchlist entry, Back/Forward, assigned/unassigned Webex, fullscreen menu clicks and Shift-F/Command-D, Native controls, PiP, all legacy keys, pinch/pan, recovery and observation teardown with synthetic fixtures. Compare the three boards and retain screenshots here. Full gate stays at the authorized push stage; no commit/push is authorized in this session. HEAD remains `2f1e04d`; none of the new tests has an executed verification SHA. Inline native video and associated materials remain the deliberate limitations above, not claimed implementations. GitHub context is unavailable and needs rechecking before shared delivery.

## Review-fix status

Focused filter `Lecture|ShellCommands|RecordingPlayerPolicyTests|PlayerZoomModelTests`: 108 tests passed. Release build checked before the commit. New proving tests: `fullscreenOverlayRequiresTheMatchingShellRoute`, `fullscreenStudyChordsDoNotConsumeNativeShortcuts`, `studyMenuCommandsFollowTheLecturePage`.
