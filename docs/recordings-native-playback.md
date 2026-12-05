# Native recordings playback

`WebexStreamResolver` follows a Recman loader link to identify the recording and requests a stream from Webex. The loader GET uses `Accept: */*` and reads the redirect location without following it. The stream response supplies an HLS URL for AVPlayer. `WebexStreamAPI` treats `duration` as milliseconds and `gmtCreateTime` as UTC.

A signed-out response can trigger sign-in in the Recman session and a bounded retry. Keep host and cookie scope checks, the browser fallback when native playback is unavailable, and cancellation tied to the current playback operation. The listing refresh after sync requests lists only. It never opens a sign-in window or fetches a playback stream.

Use synthetic fixtures by default. For authorized live diagnostics, the `playback` and `player` categories log statuses and masked path shapes. Keep titles, addresses, identifiers and cookies out of shared logs. Webex's internal endpoints can change.

[Original investigation and diagnostic commands](https://github.com/tommaso-vaccari/BeepBar/blob/b032996ef9d64093920b4a70de995f27f8cbbd4c/docs/recordings-native-playback.md)
