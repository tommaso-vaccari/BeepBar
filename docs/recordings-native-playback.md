# Native recordings playback

`WebexStreamResolver` follows a Recman loader link to identify the recording and requests a stream from Webex. The loader GET uses `Accept: */*` and reads the redirect location without following it. The stream response supplies an HLS URL for AVPlayer. `WebexStreamAPI` treats `duration` as milliseconds and `gmtCreateTime` as UTC.

A signed-out response can trigger sign-in in the Recman session and a bounded retry. Keep host and cookie scope checks, the browser fallback when native playback is unavailable, and cancellation tied to the current playback operation. The listing refresh after sync requests lists only. It never opens a sign-in window or fetches a playback stream.

Use synthetic fixtures by default. For authorized live diagnostics, the `playback` and `player` categories log statuses and masked path shapes. Keep titles, addresses, identifiers and cookies out of shared logs. Webex's internal endpoints can change.


## Play to first frame

A Play passes through these steps, each with its own wait: the Lecture page opens and `playFromLecture` queues the job; the worker opens the Recman browser if it is closed (saved session read, web view, cookies); `RecmanWebSession.playbackURL` checks the archive page (`isOnArchive`, a script call), enters Recman again when needed and loads the preview page to read the player link; `WebexStreamResolver` asks the loader (`ldr.php`, no cookies) for the playback page and then the stream API with the Webex ticket (a Webex sign-in in the web view when signed out); `startPlayer` builds the item; AVPlayer loads the playlist, becomes ready, applies the resume seek and starts. The log line `play: timing browserOpen=… streamLookup=… playerReady=… firstFrame=… total=…` (category `playback`, durations only) and the `playback.*` signpost events (`PlaybackTimeline`) mark the phase boundaries.

What keeps a Play short, and must stay:

- **Remembered player links.** After a Play, the lecture's player link is kept in memory (`PlayerLinkMemory`, scoped to the WeBeep account and the recording identity with year and course, expiring after two hours, cleared with the other per-account memories, never persisted). The next Play of that lecture calls `recoverStream(for:player:)`: straight to the loader and the stream API, with no archive page check, no Recman entry and no preview page. A link Webex no longer honours falls back to the full lookup inside `recoverStream`, and any failure forgets the link. The stream address itself is never kept: it is short-lived and tied to a sign-in, so every Play asks for a fresh one.
- **Resume seek before readiness.** `RecordingPlayerController.play` asks AVPlayer for the resume position with the item, so the stream loads where playback will start instead of at 0 and again after a seek. Playback still starts only after both the item is ready and the seek has landed (`earlySeek`); a position inside the last five seconds, known only once the duration is, is undone with a seek to 0.
- No background work opens a window or fetches a stream: nothing prefetches a lecture's stream or link. A prefetch would need the Recman browser (an archive entry) from a page that did not ask for a Play, and the stream address expires, so it was left out.

Measuring: `scripts/playback-synthetic.sh` times the Webex lookup and AVPlayer against a loopback stand-in. The Recman archive phase needs the real Polimi site and is only visible in the `play: timing` line of a Play made with an authorized account.

[Original investigation and diagnostic commands](https://github.com/tommaso-vaccari/BeepBar/blob/b032996ef9d64093920b4a70de995f27f8cbbd4c/docs/recordings-native-playback.md)
