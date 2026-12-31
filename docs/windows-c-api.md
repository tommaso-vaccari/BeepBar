# BeepBar Core C API (Windows preview)

The Windows shell cannot call Swift. The Core is therefore exported as a DLL with a small C API, declared in [`Sources/BeepbarHeadless/include/BeepbarHeadless.h`](../Sources/BeepbarHeadless/include/BeepbarHeadless.h) and implemented in [`Sources/BeepbarHeadlessSwift/Headless.swift`](../Sources/BeepbarHeadlessSwift/Headless.swift). This document is the contract between the two sides. The header is the reference for signatures, and this file for the rules. A change to one updates the other in the same PR.

Scope: issue [#257](https://github.com/tommaso-vaccari/BeepBar/issues/257), within the architecture of [#260](https://github.com/tommaso-vaccari/BeepBar/issues/260). The shell language (C++ or C# with NativeAOT) is still open, so nothing here assumes either.

## Design rules

- **Coarse-grained.** The shell asks for whole operations (start, cancel, read state). Nothing crosses the boundary per file.
- **Plain C types only.** Opaque pointers, `int32_t`, `int64_t`, `uint32_t` and NUL-terminated UTF-8 strings. No structs passed by value, no `bool`, no C enums in signatures (the state values are `int32_t` constants), and no memory that one side allocates and the other frees. 0.2 replaces this last rule: memory still returns to the allocator that produced it (`beepbar_string_free`), and 0.2 signatures add `uint64_t`, `int32_t *` and `char **` out-parameters.
- **Calling convention.** Windows x64 has a single calling convention, so no annotation is needed. An ARM64 or x86 build must recheck this rule before shipping.
- **Swift stays inside.** No Swift error, object or exception crosses the boundary. Every failure becomes a return value or a state.

## Versioning

`beepbar_abi_version()` returns `major << 16 | minor`. The header defines the same value as `BEEPBAR_ABI_VERSION`.

- A **minor** bump adds functions or state values. Existing calls keep their meaning.
- A **major** bump changes or removes something existing.
- At startup the shell compares the DLL's value with the one it was built for. It refuses to run if the major differs or the DLL's minor is lower.
- Major `0` is the preview. It promises no stability between minors, so a shell built on 0.x requires the exact same value.

| Version | Change |
|---|---|
| 0.0 | `create`, `start`, `state`, `cancel`, `destroy` (PR #317), no version function |
| 0.1 | `beepbar_abi_version`, `beepbar_sync_set_observer` |
| 0.2 | The engine (#463) |
| 0.3 | The agent CLI: `beepbar_cli_execute`, `beepbar_settings_set_agent_access`, `SETTINGS.agentAccess`, `beepbar_settings_set_agent_downloads`, `SETTINGS.agentDownloadsDir`, `config_json.downloadsDir` (#595). Confirming an enrolment: `beepbar_host_set_enrolment`, `beepbar_enrolment_answer` (#602). The recordings page: `beepbar_host_set_page`, `beepbar_host_page_event`, `beepbar_host_page_answer`, `beepbar_host_page_decide` (#489). The recordings: `beepbar_recordings_*`, `beepbar_playback_*`, `WATCHLIST`, `PLAYBACK`, `BEEPBAR_EVENT_RECORDINGS`, `BEEPBAR_EVENT_PLAYER_ASKED` (#595), `SETTINGS.recordings.studyDeletionFailed` and `sessionDeletionFailed` (#488). The pictures of the courses: `beepbar_course_load_image`, `beepbar_course_take_image`, `BEEPBAR_EVENT_COURSE_IMAGES` (#810). The universities: `SITES` (#825) |
| 0.4 | The cookies of the sign-in, for the recordings: `beepbar_account_complete_login_with_cookies` (#849) |
| 0.5 | The undo of a done lesson, `beepbar_recordings_undo_done`; the file news looked at, `beepbar_news_mark_seen` and `TRAY.fileNewsSeen` (#933) |
| 0.7 | The [study timer](#study-timer-07): `beepbar_timer_*`, `STUDY_TIMER`, `BEEPBAR_EVENT_TIMER`, `BEEPBAR_EVENT_TIMER_ALERT` (#951). 0.6 was never released |
| 0.8 | The updates of excluded files: `COURSE.materials.excludedUpdates`, `beepbar_file_excluded_update_shown`. The check of the sign-in: `beepbar_account_verify`, `ACCOUNT.credentialCheck` (#978) |
| 0.9 | The outcome of each tick of a lesson: model [`TICKS`](#ticks-model-19) (#918) |

## Ownership

- `beepbar_sync_create` returns a handle the caller owns. Exactly one `beepbar_sync_destroy` releases it. After destroy, the handle value must not be used again, and that includes `state`.
- Every string argument is borrowed only for the duration of the call. The Core copies what it needs, so the caller may free its buffers as soon as the call returns.
- An observer `context` is borrowed until `beepbar_sync_set_observer` replaces it or `beepbar_sync_destroy` returns. After that the caller may free it.
- An active run keeps its own resources alive until it stops. `destroy` requests cancellation and returns without waiting. The work finishes in the background, and its result is discarded.
- The DLL must stay loaded until the process exits. Unloading it while a run winds down would remove code that is still running. Load it at startup and never call `FreeLibrary`.

## Arguments and errors

- `create` returns `NULL` for any invalid argument: `root` or `database` not absolute, empty `token`, `course_id <= 0`, or a `course_folder` that contains separators or is not a valid relative name. It opens no file and makes no network request.
- `start` returns `1` only when it started a new run. It returns `0` if this handle is already running or if another run is active in the process (one run per process).
- `state` returns `-1` for a `NULL` handle. Otherwise it returns one of the states below. `start(NULL)` returns `0`.
- On macOS and Linux, `beepbar_sync_create` always returns `NULL`: Windows is the product. Those builds exist for the debug-only loopback fixture `beepbar_test_create` used by the C consumer.
- A `NULL` handle passed to `cancel`, `set_observer` or `destroy` does nothing.

## States

```
IDLE ──start──▶ RUNNING ──▶ COMPLETED | FAILED | CANCELLED | UNSUPPORTED_FILESYSTEM
                   ▲                         │
                   └─────────start───────────┘
```

| Value | Name | Meaning |
|---|---|---|
| 0 | `BEEPBAR_IDLE` | Never started. |
| 1 | `BEEPBAR_RUNNING` | A run is in progress. |
| 2 | `BEEPBAR_COMPLETED` | The run finished. The preview never reaches this state yet. |
| 3 | `BEEPBAR_FAILED` | Network, account or course error. The preview does not distinguish between causes yet. |
| 4 | `BEEPBAR_CANCELLED` | Stopped by `cancel` or `destroy`. |
| 5 | `BEEPBAR_UNSUPPORTED_FILESYSTEM` | The course was found, and the preview stops before touching files (pending #255). |

A terminal state remains until the next `start`. New values arrive only with a minor bump, so a shell treats any value it does not recognise as a failure.

## Threading

- **Calls on one handle are serialized by the caller.** Two threads must not call into the same handle at the same time. The simplest way is to make every call from the shell's UI thread, as the tray proof does.
- `state` is cheap. It does not wait for the observer, except for the instant in which a run ends while the previous run's callback on the same handle is still running: callbacks are delivered in run order.
- `start`, `cancel` and `destroy` do not block on network or disk.
- `set_observer` and `destroy` can wait for a callback that is already running. That is how they guarantee that no callback follows once they return. This is why callbacks must be short (see below).
- Work runs on Core threads, never on the caller's thread.

## Callbacks

There is a single kind of callback, the observer:

```c
typedef void (*beepbar_observer_t)(void *context, int32_t state);
void beepbar_sync_set_observer(beepbar_sync_t, beepbar_observer_t, void *context);
```

- It is called at most once per run, when the run reaches a terminal state, with that state. The state was published before the callback starts. Callbacks of one handle arrive in run order.
- It runs on a Core thread, never inside a `beepbar_*` call made by the shell.
- **It must not call any `beepbar_*` function.** `set_observer` or `destroy` from inside the callback would deadlock. It must also return promptly. The right pattern is to hand the event over to the shell's thread asynchronously (`PostMessageW` to the tray window, or `DispatcherQueue.TryEnqueue` in C#) and read the state from there.
- **It must never wait for the shell's thread.** `SendMessageW`, `Dispatcher.Invoke` or any blocking hand-off deadlocks when that thread is inside `set_observer` or `destroy`, which wait for the callback.
- `set_observer` replaces the previous observer, and `NULL` removes it. Once it returns, the previous observer is not running and will not be called again. `destroy` removes the observer before anything else, so no callback follows it.
- Without an observer, the shell has no way to learn about the end of a run except by reading the state. The observer exists so that a shell at rest never needs a polling timer (principle 3 in `AGENTS.md`).
- If the shell starts a new run before handling the notification of the previous one, the value received belongs to the run that ended. The current state is always the one returned by `state`.

## Bindings

C++ uses the header directly. In C#, with NativeAOT or P/Invoke:

```csharp
static partial class Native {
    [LibraryImport("BeepbarCore")] internal static partial uint beepbar_abi_version();
    [LibraryImport("BeepbarCore", StringMarshalling = StringMarshalling.Utf8)]
    internal static partial nint beepbar_sync_create(string root, string database, string token, long courseId, string courseFolder);
    [LibraryImport("BeepbarCore")] internal static partial int beepbar_sync_start(nint handle);
    [LibraryImport("BeepbarCore")] internal static partial int beepbar_sync_state(nint handle);
    [LibraryImport("BeepbarCore")] internal static partial void beepbar_sync_cancel(nint handle);
    [LibraryImport("BeepbarCore")] internal static unsafe partial void beepbar_sync_set_observer(nint handle, delegate* unmanaged<nint, int, void> callback, nint context);
    [LibraryImport("BeepbarCore")] internal static partial void beepbar_sync_destroy(nint handle);
}
// [UnmanagedCallersOnly] static void OnFinished(nint context, int state) => post to the UI thread;
// context: GCHandle.ToIntPtr(...) of an object that lives until set_observer(NULL) or destroy.
```

The project needs `<AllowUnsafeBlocks>true</AllowUnsafeBlocks>` for `LibraryImport` and function pointers. The callback must be a static function with `[UnmanagedCallersOnly]`, not a delegate the garbage collector can move or collect. The `context` object stays alive through a `GCHandle`, which is freed only after `set_observer(NULL)` or `destroy` has returned.

## Verification

`windows/headless-smoke` is a C consumer that runs on the Windows Core CI job against a loopback fixture. It checks the ABI version, invalid arguments, the one-run-per-process rule, cancellation, the observer (it notifies the terminal state once, a replaced observer is no longer called, a removed one is never called, destroying a running handle produces no callback), network refusals and the absence of files on disk.

## Not yet covered

The calls planned in #260 arrive as minor bumps: richer progress events, conflict resolution, token and cookie handover, and account disconnection. Real sync arrives once #255 is done. The shell language decision and the idle-resource measurement in #257 remain open. The [0.2 engine contract](#02-engine-contract-462-exported-since-463-slice-1) below specifies these calls.

---

# 0.2 engine contract (#462, exported since #463 slice 1)

Status: **0.2 is exported.** `beepbar_abi_version()` and `BEEPBAR_ABI_VERSION` are `0.9` (0.2 plus the [agent CLI](#agent-cli-03), the cookies of the sign-in, the undo of a done lesson, the file news looked at, the study timer, the updates of excluded files, the check of the sign-in and `TICKS`), and every symbol of this part is exported. Implemented so far (#463 slice 1): `beepbar_engine_create`, `beepbar_engine_destroy`, `beepbar_engine_set_observer`, `beepbar_engine_request_shutdown`, `beepbar_engine_read` for model `SETTINGS` (5), and `beepbar_string_free`. Slice 2 adds the account, course, root and sync run commands and models `ACCOUNT` (8), `COURSES` (2) and `SYNC_STATUS` (7). Slice 3 adds the `settings_set_*` and `host_*` commands. The notifications slice adds `beepbar_engine_notifications_ack` and model `NOTIFICATIONS` (11). The presentation slice adds models `HOME` (1), `COURSE` (3), `NEWS` (4), `TRAY` (6) and `TOUR` (10); news and the new files come from the result of the last sync. The recordings slice (#488) adds the `beepbar_recordings_*` and `beepbar_playback_*` commands, models `WATCHLIST` (15) and `PLAYBACK` (16), and the lessons of the models above. The files slice (#658) adds `beepbar_course_show_files`, `beepbar_course_set_list_visible`, `beepbar_course_set_color`, `beepbar_course_reset_colors`, the `beepbar_file_*`, `beepbar_organize_*` and `beepbar_module_folders_*` commands and models `ORGANIZE` (12) and `MODULE_FOLDERS` (13); `COURSE.files` is empty until `show_files` names that course. The choices slice (#582, #670) adds `beepbar_choice_resolve`, `beepbar_recovery_retry`, `beepbar_recovery_abandon_moves`, `beepbar_root_confirm` and models `PENDING_CHOICES` (9) and `ROOT` (14). Every command and read now reaches the engine; one whose platform part a host does not have returns `E_UNSUPPORTED`. Known gaps in slice 1 are listed in the PR, not here. The owner approved the names and decisions on PR #521. Rules follow ARCHITECTURE §5 (#440). Every 0.1 rule above still holds unless this part replaces it.

Items marked *Decided (owner, 2026-12-18):* record the owner's decisions on PR #521.

*Decided (owner, 2026-12-18):* #462 stays at 0.1. The first #463 export PR bumps the header and the DLL to 0.2 together and exports every declared function. An operation whose slice has not landed returns `E_UNSUPPORTED`. A read then sets `*out_json` to `NULL`. That PR verifies the exported symbols on x64 and arm64. Real feature tests are required before release.

## Lifecycle

1. `beepbar_engine_create(config_json, &status)` returns a handle, or `NULL` with `status` set. It makes no network call.
2. `beepbar_engine_set_observer(e, cb, context)` registers the observer. `NULL` clears it.
3. Commands and reads follow.
4. `beepbar_engine_request_shutdown(e)` stops new work and cancels runs safely. It returns `OK` (accepted). `SHUTDOWN_READY` follows.
5. `beepbar_engine_destroy(e)` releases the handle. Without a prior shutdown handshake, pending commands are dropped. The DLL is never unloaded.

*Decided (owner, 2026-12-18):* one live engine per process. A second `create` returns `NULL` with `E_BUSY`. #469 separately enforces a single app instance.

`destroy` does not wait for engine work, so the old engine, or work it started, can outlive it for a moment. Until nothing of it can write the data directory any more (settings, course scopes, saved course list, a running sync, a file action, a move of folders), `create` returns `NULL` with `E_BUSY`; the host retries.

### `config_json`, schemaVersion 1

```json
{"schemaVersion":1,"appDataDir":"C:\\Users\\x\\AppData\\Local\\BeepBar","logDir":"C:\\...\\Logs","language":"it","channel":"stable"}
```

`appDataDir` and `logDir` are absolute. `downloadsDir` is optional and absolute: where the agent CLI downloads, by default `BeepBar` in the user's Downloads folder. `language` is `it` or `en`. `channel` is `stable` or `beta`. Unknown keys are ignored.

| Outcome | `*status` |
|---|---|
| Success | `OK` |
| Malformed JSON, a missing key, a bad value | `E_INVALID_ARGUMENT` |
| `schemaVersion` other than 1 | `E_UNSUPPORTED` |
| A directory that cannot be created | `E_IO` |

*Decided (owner, 2026-12-18):* a saved language takes precedence over the create-time default. `config_json.language` is used only when no language is stored.

### After `request_shutdown`

Once `request_shutdown` has returned `OK`:

- Every command returns `E_STATE`, and so does a second `request_shutdown`.
- `read` keeps returning the last snapshot.
- `set_observer` keeps working, so `NULL` still releases `context`.
- `SHUTDOWN_READY` is the last event.
- The handle stays valid, and `destroy` is still required.

After `destroy`, the handle must never be used again.

## Agent CLI (0.3)

*Decided (tommasoz24, 2026-12-22):* the agent CLI (#594) crosses the boundary as the arguments it was given, so its grammar, JSON and exit codes live in the engine and are the same on both systems. This is the one exception to typed commands (#440 D2); the shell's own UI keeps using the typed functions.

```c
typedef void (*beepbar_cli_callback_t)(void *context, int32_t exit_code, const char *json);
int32_t beepbar_cli_execute(beepbar_engine_t engine, const char *argv_json,
                            beepbar_cli_callback_t callback, void *context);
```

- `argv_json` is a JSON array of strings, the arguments after the program name: at most 256 arguments and 64 KiB of text.
- `OK` means accepted: `callback` is then called exactly once with the process exit code and the JSON document to print. `context` must stay valid until then. `json` is valid only during the callback and is not freed by the caller.
- The call returns at once. A command that waits (`--wait`) holds no thread.
- At most 16 commands are in flight; the ones above answer `busy`.
- The callback runs on a Core thread, never inside a `beepbar_*` call, with no engine lock held. Callbacks of different commands can run at the same time. The observer's rules apply: it must not call `beepbar_*` (such a call returns `E_STATE`, and `destroy` does nothing) and must not wait for the shell's thread.
- `request_shutdown` and `destroy` answer `cancelled` to the commands still in flight and stop their downloads. These callbacks can arrive after `SHUTDOWN_READY`. `destroy` returns only when no callback is running or still to come.
- `E_INVALID_ARGUMENT` (NULL engine, arguments or callback, malformed UTF-8) and `E_STATE` (after shutdown, inside a callback) call nothing.
- `recordings play` starts the lecture in the engine and then sends `PLAYER_ASKED`, once per command. Without an observer it answers `player_unavailable`.
- With "Allow agents" off, every command answers `agent_access_disabled`.
- Confirming or denying an operation is not reachable through this function. `courses enrol` and `courses leave` answer `enrolment_unavailable` while no shell is registered to ask the user (next section).
- Commands are recorded in `agent.log` in `logDir`, without tokens, keys or names from the site.

### Confirming an enrolment

`courses enrol` only asks. The shell shows the user a dialog, and nothing is sent to the site unless the user confirms there (#602).

```c
typedef void (*beepbar_enrolment_callback_t)(void *context, const char *json);
typedef int32_t (*beepbar_open_page_callback_t)(void *context, const char *url);
int32_t beepbar_host_set_enrolment(beepbar_engine_t engine, beepbar_enrolment_callback_t changed,
                                   beepbar_open_page_callback_t open_page, void *context);
int32_t beepbar_enrolment_answer(beepbar_engine_t engine, const char *id, int32_t confirmed, const char *key);
```

- `changed` gets the request to show now, or `NULL` when there is none: the user has answered (at once, before the site has), it expired after ten minutes, or the account, the site or "Allow agents" changed. The dialog then closes. It is called for each change, and once after registration if a request is pending. If several changes happen while it runs, only the newest state follows; an older one never comes after a newer one.
- `json` (valid only during the callback): `{"id": UUID, "siteName": string, "siteArea": string, "courseId": string, "courseName": string, "teachers": [string], "keyRequired": bool, "onSite": bool}`. `siteArea` is the university or the area of the site, for the user to read; it is not an address. `courseName` and `teachers` are written by others on the site: the engine makes each one line of plain text, without control or invisible characters, but does not bound it. The shell shows them as plain text and cuts them. With `onSite`, confirming only opens the site's enrolment page.
- `open_page` opens an `https` page of the site in the user's default browser and returns nonzero when it did. It is called after an `onSite` confirmation and by `courses leave`. The engine waits for its answer without holding a thread of its own pool.
- Both callbacks run on a Core thread, one at a time, never inside a `beepbar_*` call and with no engine lock held. The observer's rules apply: no `beepbar_*` call (`E_STATE`), and no waiting for the shell's thread.
- With either callback `NULL` the shell is unregistered. A request already pending stays until it expires, and the next registration gets it. `set_enrolment`, `request_shutdown` and `destroy` return only when no callback is running; after them the callbacks and `context` before are not used again, and no final `NULL` is sent.
- `answer` returns at once. Nonzero `confirmed` confirms, 0 refuses. Only the request last given to `changed` can be answered, and the first answer counts: for any other id it returns `OK` and does nothing. The outcome is in the agent's `operations`.
- `key` is the enrolment key the user typed, or `NULL`: at most 1024 bytes, used for this one request, never stored, logged or part of an error.
- `E_INVALID_ARGUMENT`: NULL engine, an `id` that is not a UUID, malformed UTF-8, a longer key. `E_STATE`: after shutdown, inside a callback.
- The shell calls `answer` only for a press of the user on its own dialog. Enrolling is visible to others and BeepBar cannot undo it.

## Recordings page (0.3)

The Polimi archive and Webex are used through a real browser. The engine decides every step; the host owns the browser (WebView2 on Windows), carries out commands and reports what happens (#489).

```c
typedef void (*beepbar_page_callback_t)(void *context, int32_t command, uint64_t number, const char *text);
int32_t beepbar_host_set_page(beepbar_engine_t engine, beepbar_page_callback_t callback, void *context);
int32_t beepbar_host_page_event(beepbar_engine_t engine, int32_t event, uint64_t command, uint64_t navigation,
                                const char *url, int32_t is_loading);
int32_t beepbar_host_page_answer(beepbar_engine_t engine, uint64_t request, const char *text, const char *url,
                                 int32_t is_loading);
int32_t beepbar_host_page_decide(beepbar_engine_t engine, int32_t question, uint64_t command, const char *url,
                                 int32_t value);
```

- **Commands** arrive one at a time, numbered in ascending order, on a Core thread or on the host's own thread while it is inside `decide`. The callback always queues them for the browser's thread, never carries one out in place, and returns; it calls no `beepbar_*` function (`E_STATE`). `text` is valid only during the callback. The host carries out what it can and never reports a failure of a command: a script that gives no string is answered with `NULL`, cookies that cannot be read with `NULL`.
- **`OPEN`** makes a new, empty browser: no data of an earlier page or of the user's own browser. **`CLOSE`** discards it with its data. One page exists at a time. `LOAD`, `STOP`, `RUN`, `COOKIES`, `SET_COOKIES` and `DELETE_COOKIE` come only between the two. The engine keeps the session itself; the host saves nothing.
- **`command`** is the number of the last command the browser had carried out. For what belongs to a load (`LOAD_*`, its redirects and its server error) it is the command that load started under, so that the end of a replaced load is not taken for the end of the new one. The engine drops what belongs to a load that has since been replaced, stopped or closed, and refuses its navigations.
- **Answers:** `RUN`, `COOKIES`, `SET_COOKIES` and `DELETE_COOKIE` are answered once each, with the command's number. A script that hangs needs nothing from the host: the engine has a time limit for it. After `PROCESS_ENDED` the engine takes every request up to that report's `command` as answered with nothing.
- **Cookies** are JSON objects: `name`, `value`, `domain` (with its leading dot, if any), `path`, `secure`, `httpOnly` and, unless they are session cookies, `expires` in seconds since 1970.
- **`LOAD_FAILED`** is for a network failure only. A load that was stopped, replaced or refused by `decide` is not reported.
- **`decide`** answers 1 (go on), 0 (do not) or a negative status, which also means no. It waits for the engine, which never waits for the host: calling it on the browser's thread is safe. The questions are a navigation in any frame, a main-frame response with status 500 or above, and a new window; "yes" to the last loads the address in the same page.
- `set_page(NULL)`, `request_shutdown` and `destroy` end the page: nothing more is sent, and `destroy` and `set_page` return only when no callback is running.
- Addresses, cookies and script results are personal data: neither side logs them.

## Study timer (0.7)

*Decided (coordinator, 2026-12-30, #951).* A countdown, a stopwatch or a Pomodoro, one session at most. It is local to the installation: it needs no account and a sign-out leaves it. The rules of the phases are in [the study timer](study-timer.md); this part is the boundary.

| Function | Additional codes |
|---|---|
| `beepbar_timer_start(e, mode, minutes)` | `BUSY`: a session is running, paused or waiting. Ask the student, then `replace` |
| `beepbar_timer_replace(e, mode, minutes)` | — |
| `beepbar_timer_pause(e)` | `STATE` (not running) |
| `beepbar_timer_resume(e)` | `STATE` (neither paused nor `awaitingStart`) |
| `beepbar_timer_skip(e)` | `STATE` (not a Pomodoro, or it is waiting) |
| `beepbar_timer_stop(e)` | — |
| `beepbar_timer_refresh(e)` | — |
| `beepbar_timer_set_pomodoro(e, study, short_break, long_break, every)` | — |

All are async and raise `BEEPBAR_EVENT_TIMER` (13) when `STUDY_TIMER` changes. `mode` is `BEEPBAR_TIMER_COUNTDOWN` (0, `minutes` 1 to 600), `STOPWATCH` (1) or `POMODORO` (2), the last two with `minutes` 0. A value out of range is `E_INVALID_ARGUMENT`.

- **STUDY_TIMER:** `state` (`idle|running|paused|finished|awaitingStart`), `mode`, `phase` (`study|shortBreak|longBreak`, Pomodoro only; when `awaitingStart`, the phase that waits), `durationSeconds` of the phase, `endsAt`, `remainingSeconds`, `countsFrom`, `elapsedSeconds`, `completedStudies` since the last long break, `alert`, `countdownMinutes` (the last used), `presetMinutes`, `pomodoro` and `limits`. All instants are whole seconds.
- **What to show.** A running countdown or phase: `endsAt - now`, rounded up and kept within 0 and `durationSeconds`. A running stopwatch: `now - countsFrom`, never below 0. Paused, finished or waiting: `remainingSeconds` or `elapsedSeconds`. The document does not change while time passes, so the host redraws with its own timer, at most once a second and only while what it draws is visible.
- **Alert.** `BEEPBAR_EVENT_TIMER_ALERT` (14): a deadline passed. Read `alert {id, kind (countdownFinished|studyFinished|breakFinished), nextPhase, title, body, at}` and play one sound and one notification for each `id`. The host's notification switch for syncs does not apply: the student started this timer. `alert` lasts as long as the process, and is `null` after a relaunch. Read `STUDY_TIMER` once after `set_observer`: an alert of the launch can precede it.
- **Why not `NOTIFICATIONS`:** its items belong to the account (dropped signed out, at sign-out, on a site or folder change, with the notification switch off), and the timer does not.
- **Sleep and clock.** Call `beepbar_timer_refresh` when the system wakes and when its clock changes: the engine's sleeping timer may not count the time slept.

## Status codes

Fixed values (§5.3, `EngineStatus` in `Sources/BeepbarEngine/Engine.swift`). Append-only.

| Code | Name | Meaning |
|---|---|---|
| 0 | `BEEPBAR_OK` | Done, or accepted for asynchronous commands. |
| -1 | `BEEPBAR_E_INVALID_ARGUMENT` | NULL, not absolute, out of range, malformed UTF-8. Every invalid input gives this code. |
| -2 | `BEEPBAR_E_BUSY` | A conflicting operation is running (one sync per process, root locked). |
| -3 | `BEEPBAR_E_NOT_SIGNED_IN` | The command needs an account. |
| -4 | `BEEPBAR_E_NOT_FOUND` | Unknown course, choice or model id. |
| -5 | `BEEPBAR_E_STATE` | Not valid in the current state. Also returned for a call from inside the observer, and after shutdown. |
| -6 | `BEEPBAR_E_IO` | Disk or database failure. Details are in the status model and the log. |
| -7 | `BEEPBAR_E_UNSUPPORTED` | Not available in this build or ABI. |
| -99 | `BEEPBAR_E_INTERNAL` | Bug, logged with context. Treat any unknown negative code the same way. |

Domain failures of a run (network, expired account, conflict) are states in a read model, not return codes.

## Commands

Every command returns `int32_t`. An **async** command returns `OK` meaning "accepted": the outcome arrives as state, announced by an event. Synchronous validation checks the arguments and the **last published snapshot**, so it can be stale. The engine re-checks and records any refusal in the state.

Any command can also return:

- `E_INVALID_ARGUMENT`, including for a `NULL` handle;
- `E_STATE`, from inside the observer or after shutdown;
- `E_UNSUPPORTED`;
- `E_INTERNAL`.

| Function | Async | Additional codes | Event |
|---|---|---|---|
| `beepbar_engine_request_shutdown(e)` | yes | — | `SHUTDOWN_READY` |
| `beepbar_account_complete_login(e, callback_url)` | yes | `BUSY` (a move of folders has begun) | `ACCOUNT` |
| `beepbar_account_complete_login_with_cookies(e, callback_url, cookies_json)` | yes | as `complete_login` | `ACCOUNT` |
| `beepbar_account_sign_out(e)` | yes | `BUSY` (a sync is running, or a move of folders has begun) | `ACCOUNT` |
| `beepbar_account_verify(e)` | yes | `NOT_SIGNED_IN` (no stored sign-in), `BUSY` (a sign-in, another check or a move of folders) | `ACCOUNT` |
| `beepbar_root_set(e, absolute_path)` | yes | `BUSY` | `SETTINGS`, `COURSES` |
| `beepbar_root_confirm(e, confirmation_id)` | yes | `STATE` (not the question in `ROOT`), `BUSY` | `SETTINGS`, `COURSES` |
| `beepbar_course_refresh(e)` | yes | `NOT_SIGNED_IN` | `COURSES` |
| `beepbar_course_set_enabled(e, course_id, enabled)` | yes | `NOT_SIGNED_IN`, `NOT_FOUND` | `COURSES` |
| `beepbar_course_rename_folder(e, course_id, name)` | yes | `NOT_SIGNED_IN`, `NOT_FOUND`, `BUSY` | `COURSES` |
| `beepbar_course_set_list_visible(e, visible)` | yes | — | `COURSES`, if the saved list is shown or a refresh starts |
| `beepbar_course_set_color(e, course_id, hue_index)` | yes | `NOT_SIGNED_IN`, `NOT_FOUND`; `INVALID_ARGUMENT` outside 0 to 9 | `COURSES`, only if a colour changed |
| `beepbar_course_reset_colors(e)` | yes | `NOT_SIGNED_IN` | `COURSES`, only if a colour changed |
| `beepbar_course_load_image(e, course_id)` | yes | `NOT_SIGNED_IN`, `NOT_FOUND` (also a course without a picture) | `COURSE_IMAGES`, if it could be loaded |
| `beepbar_course_take_image(e, course_id, out_bytes, out_count)` | no | `NOT_FOUND` (nothing to take) | — |
| `beepbar_course_show_files(e, course_id)` | yes | `NOT_SIGNED_IN`, `NOT_FOUND`, `STATE` (no usable folder) | `COURSES` |
| `beepbar_home_show(e, visible)` | yes | — | `COURSES`, once the files are read |
| `beepbar_file_rename(e, course_id, file_id, name, extension_confirmed)` | yes | as `show_files`, `BUSY` (another file action) | `COURSES` |
| `beepbar_file_move(e, course_id, file_id, folder)` | yes | as `file_rename` | `COURSES` |
| `beepbar_file_trash(e, course_id, file_id)` | yes | as `file_rename` | `COURSES` |
| `beepbar_file_download_again(e, course_id, file_id)` | yes | as `file_rename`; `STATE` also for a file that is not excluded | `COURSES` |
| `beepbar_file_undo(e)` | yes | `NOT_SIGNED_IN`, `STATE` (no usable folder, nothing to undo), `BUSY` | `COURSES` |
| `beepbar_file_excluded_update_shown(e, file_id, revision)` | yes | `BUSY` (a sync runs) | `SYNC_STATUS` |
| `beepbar_organize_open(e, course_id, restore)` | yes | `NOT_SIGNED_IN`, `STATE` (no usable folder), `NOT_FOUND`, `BUSY` (files are moving) | `COURSES` |
| `beepbar_organize_preview(e, layout, move_edited_files)` | yes | `STATE` (no sheet, the current layout, or a course still being read or that could not be), `BUSY` (files are moving) | `COURSES` |
| `beepbar_organize_back(e)`, `beepbar_organize_close(e)` | yes | `STATE` (no sheet; `back` also from any step but `preview`), `BUSY` | `COURSES` |
| `beepbar_organize_apply(e, plan_id)` | yes | `STATE` (no sheet, or any plan but the one in it), `BUSY` | `COURSES`, at most once per percent |
| `beepbar_module_folders_open(e, course_id)` | yes | `NOT_SIGNED_IN`, `STATE` (no usable folder), `NOT_FOUND` | `COURSES` |
| `beepbar_module_folders_preview(e, module_id, folder)` | yes | `STATE` (no sheet or no usable folder), `BUSY` (the sheet is loading or working), `NOT_FOUND` (not an available module, or the course is gone from the list) | `COURSES` |
| `beepbar_module_folders_apply(e, plan_id)` | yes | as `module_folders_preview`; `STATE` also for any plan but the one in the sheet, so while it is loading too | `COURSES` |
| `beepbar_module_folders_delete_rule(e, module_id)` | yes | as `module_folders_preview`; `NOT_FOUND` also while the module is still on Moodle | `COURSES` |
| `beepbar_module_folders_close(e)` | yes | `STATE` (no sheet) | `COURSES` |
| `beepbar_engine_sync_start(e, scope, course_id)` | yes | `NOT_SIGNED_IN`, `NOT_FOUND`, `BUSY` (also while a root change is pending), `STATE` (no folder chosen, or one that was refused; a folder chosen before Moodle confirmed the account is checked by the run) | `SYNC_STATUS`, then `RUN_ENDED` |
| `beepbar_engine_sync_cancel(e)` | yes | — | `SYNC_STATUS`, `RUN_ENDED` |
| `beepbar_engine_notifications_ack(e, up_to_id)` | yes | `INVALID_ARGUMENT` | none (publishes a new snapshot without an event) |
| `beepbar_news_mark_seen(e, course_id)` | yes | `INVALID_ARGUMENT` (negative) | `SYNC_STATUS`, only if something was new (`TRAY` changed) |
| `beepbar_choice_resolve(e, choice_id, option)` | yes | `NOT_SIGNED_IN`, `NOT_FOUND`, `STATE` (recovery is blocked, or the folder is not authorized), `BUSY` (a sync, another choice or a recovery runs, a course is renamed, or a root change is pending; a loading course list refuses nothing) | `PENDING_CHOICES` |
| `beepbar_recovery_retry(e)` | yes | `STATE` (nothing to recover, or blocked while signed out or with the folder of another account: sign in, or follow `ROOT.prompt`), `BUSY` (as `choice_resolve`, and while the course list loads) | `PENDING_CHOICES`, `SYNC_STATUS`, `COURSES` |
| `beepbar_recovery_abandon_moves(e)` | yes | as `recovery_retry`; `STATE` also without `PENDING_CHOICES.hasPendingModuleMoves` | as `recovery_retry` |
| `beepbar_settings_set_*` (below) | yes | `STATE` (moodle site only), `BUSY` (the two auto sync setters while a sync runs; the moodle site also while a root change is pending) | `SETTINGS`, only if the value changed |
| `beepbar_host_tick(e)` | yes | `STATE` (no schedule wanted); a tick during an automatic run, or while the engine leaves a server that refused the last runs alone (`nextAutomaticRun` then says until when, #866), returns OK and is dropped | the events of any run it starts |
| `beepbar_host_set_network(e, reachable, metered)` | yes | — | `SYNC_STATUS`, if it changes |
| `beepbar_host_set_power(e, low_power)` | yes | — | none |
| `beepbar_host_set_page(e, callback, context)` | yes | — | none |
| `beepbar_host_set_enrolment(e, changed, open_page, context)` | yes | — | none |
| `beepbar_enrolment_answer(e, id, confirmed, key)` | yes | — | none |
| `beepbar_recordings_set_enabled(e, enabled)` | yes | `NOT_SIGNED_IN`, `STATE` (another university, or Moodle has not said whose account it is) | `RECORDINGS` |
| `beepbar_recordings_sign_in(e)` | yes | `NOT_SIGNED_IN`, `STATE` (off, or the account is not known yet), `BUSY` (a sign-in is running) | `RECORDINGS` |
| `beepbar_recordings_refresh(e, course_id, force)` | yes | as `sign_in`; nothing happens while a sign-in is needed | `RECORDINGS` |
| `beepbar_recordings_mark_seen(e, course_id)` | yes | as `sign_in`; `NOT_FOUND` (no archive) | `RECORDINGS` |
| `beepbar_recordings_set_done(e, lesson_id, done, leaves_watchlist)` | yes | as `mark_seen` | `RECORDINGS` |
| `beepbar_recordings_undo_done(e, lesson_id)` | yes | as `sign_in`; `NOT_FOUND` (no tick of this launch to take back) | `RECORDINGS` |
| `beepbar_recordings_set_all_done(e, course_id, done)` | yes | as `mark_seen`; `STATE` also without a list of this launch | `RECORDINGS` |
| `beepbar_recordings_set_watchlisted(e, lesson_id, course_id, on)` | yes | as `mark_seen`; `STATE` also when the saved Watchlist cannot be read | `RECORDINGS` |
| `beepbar_recordings_add_lesson(e, link, title, course_id)` | yes | `INVALID_ARGUMENT` (not a Webex recording link), `BUSY` (already there), `NOT_FOUND` (course), `STATE` | `RECORDINGS` |
| `beepbar_recordings_delete_lesson(e, lesson_id)` | yes | `NOT_FOUND` (not an added lesson), `STATE` | `RECORDINGS` |
| `beepbar_recordings_find_link(e, lesson_id)` | yes | `NOT_FOUND`, `STATE` (a sign-in is needed), `BUSY` (a sign-in); while a lesson is being opened the answer comes after it | `RECORDINGS` |
| `beepbar_recordings_show_account(e)` | yes | as `sign_in`, never `BUSY` | `RECORDINGS`, again when something is found |
| `beepbar_recordings_set_email(e, email)` | yes | `INVALID_ARGUMENT` (not a Polimi address); as `show_account` | `RECORDINGS` |
| `beepbar_recordings_forget_study_data(e)` | yes | `NOT_SIGNED_IN`, `STATE` (`SETTINGS.recordings.canForgetStudyData` is false); works with the recordings off | `RECORDINGS` |
| `beepbar_recordings_retry_study_deletion(e)` | yes | none of its own; works with nobody signed in | `RECORDINGS`, again when the flag changes |
| `beepbar_recordings_retry_session_deletion(e)` | yes | `STATE` (the recordings are on); works with nobody signed in | `RECORDINGS`, again when the flag changes |
| `beepbar_playback_open(e, lesson_id, course_id)` | yes | `NOT_FOUND`, `STATE` (a sign-in is needed), `BUSY` (one is running) | `RECORDINGS` |
| `beepbar_playback_report(e, stream_id, kind, position, duration)` | yes | an earlier `stream_id` is ignored | `RECORDINGS`; none for `PLAYING` |
| `beepbar_playback_failed(e, stream_id, cause, position)` | yes | an earlier `stream_id` is ignored | `RECORDINGS` |
| `beepbar_playback_set_audio(e, kind)` | yes | `UNSUPPORTED` (no ffmpeg, or not one of SETTINGS' `enhancedAudio.kinds`) | `RECORDINGS` |
| `beepbar_host_page_event(e, event, command, navigation, url, is_loading)` | no | — | none |
| `beepbar_host_page_answer(e, request, text, url, is_loading)` | no | — | none |
| `beepbar_host_page_decide(e, question, command, url, value)` | yes, 1 or 0 | — | none |

Argument rules:

- `complete_login` `callback_url` is the URL the sign-in page redirected to. A string that is not a URL is `E_INVALID_ARGUMENT`; a URL without a usable token is accepted and reported in `ACCOUNT.feedback`.
- `complete_login_with_cookies` `cookies_json` is an array of [cookies](#recordings-page-03), or `NULL` for none; any other text is `E_INVALID_ARGUMENT` and signs nobody in. The host reads them from the sign-in window before it closes, only for Polimi and only those of `polimi.it`, and signs in without them when it cannot. The engine decides which ones count, keeps them in memory, and uses them once the sign-in has succeeded: an entry into the recordings then needs no second sign-in ([sync contract](sync-behavior.en.md)). Neither side logs them.
- Boolean parameters are `int32_t`, 0 or 1. Any other value is `E_INVALID_ARGUMENT`.
- `scope` is `BEEPBAR_SCOPE_ALL` (0, with `course_id` 0) or `BEEPBAR_SCOPE_COURSE` (1, with `course_id > 0`).
- `set_enabled` and `rename_folder` need a list confirmed in this session (`COURSES.freshness` is `current`); otherwise the engine ignores them after accepting them.
- `rename_folder` `name` is one relative component. No separators, not `.` or `..`, not a reserved Windows name. Otherwise `E_INVALID_ARGUMENT`.
- `course_show_files` names the course page on screen, so its files are read now and again after every sync. 0 means that no page is. Changing or leaving the page drops an action that was accepted but still waits for a sync to end, as does shutdown: the file is not touched and nothing is reported.
- `course_load_image` loads the picture at `COURSES.imageUrl`. The address needs the token of the account, so a host never opens it itself. Three are loaded at a time; one takes at most 2 MiB and 10 seconds, and a second request for the same course while it is on its way does nothing. A failure is not announced: the host shows the colour of the course and may ask again.
- `course_take_image` hands over the bytes once, as Moodle sent them: any `image/*` type, not decoded or checked, so the host limits the size of the picture before it decodes it. The buffer goes back with `beepbar_string_free`. What is not taken is forgotten at a sign-out and at a change of account or site.
- `home_show` says whether Home is on screen: call it when Home appears (1) and leaves (0). While it is, the engine reads in the background the files of the synced courses that have not been read yet, one course after the other, and announces them once. They give the files of `HOME` their full `path` and leave out the excluded ones. The files are read again after a sync, and those of one course after a choice is resolved or its files are moved; a course that is added is read too. Leaving cancels the read. A read that fails is not announced; it is tried again when Home appears again or after a sync. A sync, a course page and a file action come first: they cancel the read, which starts again after them.
- The `file_*` commands take an id of `COURSE.files`, looked up in the engine's current listing. If another file has taken its place on disk since that listing, the action fails and says so in `COURSE.materials.problem`; an edit of the same file does not stop it.
- `file_rename` `name` is one file name. A name that cannot be used is accepted and reported in `materials.problem`. One that changes the extension gives `materials.problem.kind` `confirmExtension`: ask the student, then send the same name with `extension_confirmed` 1.
- `file_move` `folder` is relative to the course, `/` separated; `""` is the course folder itself. A path that leaves the course is `E_INVALID_ARGUMENT`.
- `file_undo` takes back the last file action of the session, of any course. `COURSE.materials.undo` has its text and how many are left. **Windows:** a file cannot be taken out of the Recycle Bin. Undoing `file_trash` of a synced file that was not edited ends its exclusion, so the next sync downloads it again (#920). For an edited or untracked file `file_undo` returns `OK`, `materials.problem` explains it and the entry is dropped: offer the Recycle Bin.
- `file_excluded_update_shown`: Moodle updated a file that the student excluded, and the line that says so was on screen. The entries are in `COURSE.materials.excludedUpdates` until the next sync of the course ends; send only those with `isPending`, once each. A refusal is `BUSY` during a sync: send it again when it ends. One that is not pending (acknowledged already, also through its notification, or an older revision) is `OK` without effect. What is never acknowledged is reported again by the next sync.
- `organize_*`: one sheet at a time, in model `ORGANIZE`. "Continue" works for a choice with `isEnabled` and without `isCurrent`; when none is enabled and `isLoading` is false, the sheet can only be closed or opened again. A `close` sent right after `apply`, before `step` is `moving`, can return `OK` and change nothing. Nothing moves before `organize_apply`, which takes the `plan.id` that the student confirmed. If the course changed in the meantime nothing moves: `problem` says so and a new plan, with a new id, waits for its own confirmation. While files move (`step` `moving`) the host hides the sheet instead of closing it; signing in or out and changing the folder are `BUSY` while `isCommitted`. Quitting waits for a move that has begun.
- `playback_*`: one lesson at a time. The host reports `PLAYING` every few seconds, `PAUSED` at a pause and `CLOSED` when the student closes the player (not when the app quits: the engine saves the place itself); until the player has reached `startAt` the position is negative, not 0. The place, the progress and the Watchlist follow from that. After a failure the engine asks for a fresh stream (at once, then after 1, 3 and 8 s, within 90 s) and gives it a new `streamId`, or offers `browserUrl`.
- `recordings_*`: the lists are read one at a time, in the host's hidden browser, which is closed after the last one. Before the sign-in window is needed the browser is not shown.
- `recordings_show_account`: call it whenever the page with the address and the end of the session appears. Both are `null` until then, or until a sign-in or a lesson needed them. An address the student has neither given nor removed is asked of the WeBeep profile, at most once per launch and account.
- `recordings_set_email`: `NULL` or a blank string removes the address, and the one of the profile does not come back until the student signs out or switches the recordings off. It is personal data: neither side logs it. It is kept in the file of the Polimi session only and goes with it; without a session it waits in memory for the next sign-in.
- `recordings_forget_study_data`: erases for this account what was seen, the progress, the places in the lessons, the Watchlist, the added lessons and the saved lists. A lesson in the player closes, a sign-in under way ends. The Polimi session, the address, the switch and the course files stay. It cannot be undone: the host asks first. The lists are then as after a launch, so the host calls `recordings_refresh` for a page that shows them. Lessons linked on the course pages come back with the next sync.
- `recordings_retry_*_deletion`: offer them only while `studyDeletionFailed` or `sessionDeletionFailed` is true; the flag goes when the files are gone. The engine also tries again at every launch. The first `RECORDINGS` comes before the deletion has ended. `retry_session_deletion` is refused while the recordings are on, because the session may be the one in use: disable the button then.
- `module_folders_*`: one sheet at a time, in model `MODULE_FOLDERS`; opening one replaces the last. A blank `folder` is `INVALID_ARGUMENT`, and one the engine cannot use comes back in `problem`. There is no command to discard a plan: the host stops showing that `plan.id`, and nothing moves. A preview or an apply that fails clears `plan` and sets `problem`. After a change the rules are read again: `problem` can then be about that reading, while `modules` shows the rules of before. If the course's folder was renamed under the sheet, the next command only reads the sheet again (`problem` says so when a plan was lost). A change that has begun goes on after `close`, but its error is then not shown; quitting waits for it.
- `root_set` is asynchronous: `SETTINGS.rootPath` shows an adopted folder and `COURSES.rootError` says why one was refused. A folder on a volume that is not NTFS, or inside OneDrive or another cloud files provider, is refused with its own reason. A folder whose ownership the user must confirm (such as a non-empty one with no recorded owner) is the exception: `root_set` returns `OK`, `rootPath` does not change, `rootError` stays empty and `ROOT.prompt` has the question.
- While a root change is pending (`root_set` or `root_confirm` accepted and not yet shown in `SETTINGS`, `COURSES` or `ROOT`), `sync_start`, `choice_resolve` and the recovery commands return `E_BUSY`, and no automatic run starts. A folder that never answers, such as a hung network drive, keeps it pending until the engine is restarted.
- `root_confirm` `confirmation_id` is `ROOT.prompt.confirmationId`. The engine keeps the question: an id that is no longer the current one is `E_STATE`, and the host shows the prompt of the new `ROOT`. Cancelling sends nothing. A confirmation that fails says why in `COURSES.rootError` and the question stays, or in `ROOT` when it was about the folder in use.
- `recovery_abandon_moves` gives up every module folder move that is pending, then runs the recovery again. Abandoning moves and deletes nothing: the engine records where each file is and the module keeps its previous folder. A file it finds in neither place is new for the next sync. Ask first.
- `choice_resolve` `option` is the index into that choice's `options` array in `PENDING_CHOICES` (#461).
  - Out of range: `E_INVALID_ARGUMENT`.
  - Unknown or already resolved `choice_id`: `E_NOT_FOUND`.

*Decided (owner, 2026-12-18):* signing out with no account, or cancelling an idle sync, returns `OK` and emits no event.

*Decided (owner, 2026-12-18):* the sync commands are `beepbar_engine_sync_start` and `beepbar_engine_sync_cancel`. The 0.1 `beepbar_sync_*` names stay taken, and C has no overloading. The remaining 0.1 consumers migrate to the engine, and the old sync exports are retired after that transition.

### Settings setters

These signatures were decided by the owner (2026-12-18). They cover engine settings only (#454). Per-UI visual settings (palette, appearance, home layout, tour seen, window frame, player progress) are not in the ABI.

| Function | Values |
|---|---|
| `beepbar_settings_set_language(e, const char *language)` | `"it"`, `"en"` |
| `beepbar_settings_set_auto_sync_enabled(e, int32_t enabled)` | 0, 1 |
| `beepbar_settings_set_auto_sync_interval(e, int32_t minutes)` | 30, 60, 120, 240, 480. Stored as seconds, as in 4.0.x. |
| `beepbar_settings_set_data_saver(e, int32_t enabled)` | 0, 1 |
| `beepbar_settings_set_notifications_enabled(e, int32_t enabled)` | 0, 1 |
| `beepbar_settings_set_agent_access(e, int32_t enabled)` | 0, 1. "Allow agents", off by default. No CLI command changes it. |
| `beepbar_settings_set_agent_downloads(e, const char *path)` | Where agent downloads go: an absolute path, as in `config_json`; `NULL` or empty is the default, `downloadsDir`. No CLI command changes it. A folder inside the materials folder, or on the network, is refused by the download, not here. |
| `beepbar_settings_set_moodle_site(e, const char *site)` | `MoodleSite.id`. See below. |
| `beepbar_settings_set_onboarding_completed(e, int32_t completed)` | 0, 1 |
| root path | `beepbar_root_set` |

- **Moodle site values:** the site ids in `SITES`. The setter returns `E_STATE` while an account is stored or signing in; setting the current site again is `OK`.
- **Stored interval:** a stored value outside the set loads as 480 (`validatedAutomaticInterval`).
- **Language change:** after a `SETTINGS` event that changes the language, the UI re-reads every model it shows.

## Read models

`beepbar_engine_read(e, model, arg, &out_json)` never blocks and never waits for engine work. It encodes the last published snapshot. The JSON is cached per generation inside the engine, but every successful read returns a **new buffer**, which the caller must free.

The checks run in this order:

1. A `NULL` engine or a `NULL` `out_json`: `E_INVALID_ARGUMENT`.
2. An unknown model: `E_NOT_FOUND`.
3. A bad `arg`: `E_INVALID_ARGUMENT`.
4. An unknown course: `E_NOT_FOUND`.

| Id | Model | `arg` |
|---|---|---|
| 1 | `HOME` | 0 |
| 2 | `COURSES` | 0 |
| 3 | `COURSE` | course id (> 0) |
| 4 | `NEWS` | 0 |
| 5 | `SETTINGS` | 0 |
| 6 | `TRAY` | 0 |
| 7 | `SYNC_STATUS` | 0 |
| 8 | `ACCOUNT` | 0 |
| 9 | `PENDING_CHOICES` | 0 |
| 10 | `TOUR` | 0 |
| 11 | `NOTIFICATIONS` | 0 |
| 12 | `ORGANIZE` | 0 |
| 13 | `MODULE_FOLDERS` | 0 |
| 14 | `ROOT` | 0 |
| 15 | `WATCHLIST` | 0 |
| 16 | `PLAYBACK` | 0 |
| 17 | `SITES` | 0 |
| 18 | `STUDY_TIMER` | 0 |
| 19 | `TICKS` | 0 |

The ids are fixed and append-only.

### Ticks (model 19)

How each `recordings_set_done` and `recordings_undo_done` ended (#918): `OK` from the call means accepted, not saved. `recordings_set_all_done` has no entry: a failure is `COURSE.recordings.problem`.

```jsonc
{"schemaVersion":1,"generation":7,"since":2,"last":4,"lessons":[
  {"lessonId":"2026:058167:a","serial":3,"saved":true,"canUndo":true}]}
```

- `lessons` has the last outcome of each lesson, by `serial`. Numbers only grow while the engine lives.
- `since`: the history before it is gone ("Forget study data", sign-out, Recordings off, another account). A command sent before gets no outcome, and its `Annulla` is gone. An expired Polimi sign-in does not raise it.
- `canUndo`: `recordings_undo_done` has something to take back. With `saved:false` it can be pressed again.
- Every accepted command ends with an outcome or a higher `since`, and `BEEPBAR_EVENT_RECORDINGS`. A host reads the `last` of `TICKS` before it sends: an outcome above it is news for that click.
- Lesson ids only. Never log the document.

### Notifications (model 11)

*Decided (owner, 2026-12-18):* model 11 is appended, and event 6 `NOTIFICATION` is kept. Deduplication stays in the engine.

```jsonc
{"schemaVersion":1,"generation":7,"lastId":41,"items":[
  {"id":41,"kind":"newMaterials","title":"...","body":"...","actionIds":["open"],"destination":"activity","createdAt":"2026-12-18T10:00:00Z"}]}
```

The document holds the pending (unacknowledged) items in ascending `id` order and follows the encoding convention below. The fields are in `docs/windows/contract/notifications.schema.json`.

- **Ids.** Ids are stable and strictly increasing per engine data directory. They are never reused and they persist across launches.
- **Read.** A read has no side effects and never consumes a notification. An item stays in the model until it is acknowledged or the engine removes it (see **Removal without an ack**).
- **Event.** Event 6 `NOTIFICATION` announces added items; a removal raises no event 6. It is coalesced like the other events, so one wake-up may cover several new items. The host reads the model and processes the pending items in ascending `id` order, starting after the last id it acknowledged.
- **Ack.** The host stops at the first item it fails to accept (show it, or queue it to the OS toast API). It then calls `beepbar_engine_notifications_ack(e, up_to_id)` with the id of the last item it accepted before that failure. Every pending item with `id <= up_to_id` is acknowledged. The ack removes nothing above `up_to_id`, so the items after the failed one stay pending.
  - An item that reports excluded files Moodle updated is recorded as notified by its ack. That record can be refused (while a run is active, or when it cannot be written): that item and the later ones then stay pending, and the earlier ones are acknowledged.
  - The ack is idempotent. `OK` means accepted. A read made just after the ack may still list the acknowledged items, so the host filters them by id.
  - Ids start at 1. `up_to_id` 0 is a no-op that returns `OK`. A negative value returns `E_INVALID_ARGUMENT`.
  - `up_to_id` need not be a pending id. An id that was already acknowledged, dropped by the cap, or never assigned (ids may have gaps) acknowledges only the pending items at or below it, and returns `OK`.
  - `up_to_id` above the highest id ever published in a `NOTIFICATIONS` snapshot returns `E_INVALID_ARGUMENT`. This check uses the last published snapshot, the same as other synchronous validation.
  - Inside the observer and after shutdown, it returns `E_STATE`, like the other commands.
- **Retry.** A failed item stays pending, and so does every item after it, unless the engine removes them. The host retries from that item on the next `NOTIFICATION` event, or from its own retry timer, reading the model again right before showing it. The engine does not announce an unchanged pending list again.
- **Kinds.** `agentKeptBoth` (added for #603, additive) tells the user that an agent kept both versions of one or more conflicting files; its destination is `activity`. It is queued 30 s after the first such resolution, with every one made meanwhile counted in it. A host shows it like any other item: `title` and `body` are ready to display.
- **Removal without an ack.** A pending item also leaves the model when:
  - a sync run starts (manual or automatic, all courses or one): every item that describes a sync result. Excluded updates, `agentKeptBoth`, `newRecordings` and `recordingsSignInExpired` stay;
  - the sync folder or the Moodle site setting changes: every item except `newRecordings` and `recordingsSignInExpired`, which belong to the account;
  - the account is retired (sign-out, a new account, no usable stored credential, also at launch): every item;
  - the notifications setting is turned off: every item;
  - the cap is exceeded: the oldest item.

  The engine then forgets the removed item's deduplication record, so the same conflicts, failure or excluded revision can be queued again under a new id (`newMaterials` has no record). An excluded revision dropped by the cap is not queued again until the next launch.
- **An item that disappeared while being shown.** A host that is showing, or has just shown, an item that is no longer in the model calls `beepbar_engine_notifications_ack` with exactly that item's id. After a removal by a sync run, or by a folder or site change, this records a conflicts or failure item as notified, so it is not announced again. A higher `up_to_id` does not do this for it. The engine remembers these removals in memory only, until the process ends. In the other cases the ack is accepted and records nothing: excluded updates, account retirement, switch off, the cap.
- **Discard.** The engine's Swift interface has a command that removes an item the host could not show (`EngineCommand.discardNotification`), with the same forgetting of its record; an excluded revision discarded this way is not queued again until the next launch. It has no C symbol.
- **Lifetime.** Pending items persist across launches until they are acknowledged or removed. While an item's record is kept, the engine deduplicates the same remote event. After `create` and `set_observer`, the host reads `NOTIFICATIONS` once to pick up the items left from the last launch. Delivery is at least once. An item that was accepted but not acknowledged before a crash, or before `request_shutdown`, is still pending at the next launch and is shown again unless it is removed first. After `request_shutdown` the ack returns `E_STATE`, so the host acknowledges before it requests shutdown.
- **Cap.** At most 100 items stay pending. Beyond that, the oldest item is dropped and the drop is logged. The number is indicative, like the budgets. A dropped item is never delivered, and acknowledging up to or past its id is accepted and records nothing. The "no loss" test applies to items that neither the cap nor a removal above takes.
- **Testing.** Tests belong to #463 and #472. They cover:
  - two items before one coalesced wake-up;
  - repeat reads;
  - a failed delivery followed by a retry;
  - an ack that neither delivers a duplicate nor loses the other item.

### Encoding convention

- Keys are camelCase.
- `schemaVersion` comes first and `generation` second.
- Dates are ISO-8601 UTC strings.
- Enums are strings.
- Absent values are written as `null`. No key is omitted.

### Semantic ids only

Read models contain no platform values: no colours, no SF Symbol or Fluent glyph names, no fonts, points or `CGRect`, and no OS paths with a scheme. They carry semantic ids instead: an `iconKey` such as `"folder"`, a `hueIndex`, enum strings, counts, ISO-8601 dates and localized text. Each UI maps the ids to its own resources. A fixture that contains a platform value fails review.

### Schemas

**Authoritative field lists:** `docs/windows/contract/<model>.schema.json` (JSON Schema, one per model, `additionalProperties: false`) and the golden fixtures `docs/windows/contract/<model>/<state>.json`. The fixtures are written by an engine test (`BEEPBAR_CONTRACT_RECORD=1`) and the test fails on any unrecorded change, so a field change is a reviewed diff of those files. The field lists in this document are a summary only; the schemas win.

Summary of the final shapes (all follow the encoding convention above):

- **SETTINGS:** `language` (`it|en`), `autoSync {enabled, intervalMinutes}`, `dataSaver`, `notificationsEnabled`, `agentAccess`, `agentDownloadsDir` (the folder in effect, default included), `moodleSite` (nullable), `rootPath` (nullable), `onboardingCompleted`, `credentialExpired`, `enabledCourseIds`, `recordings {isEnabled, access, signInProblem, email, sessionExpiresAt, canForgetStudyData, studyDeletionFailed, sessionDeletionFailed}` (`email`, personal, and `sessionExpiresAt`, only while `access` is `ready`, are nullable; `canForgetStudyData` does not depend on the switch; `studyDeletionFailed` and `sessionDeletionFailed`: files of a history no longer used, or the Polimi session with its address, could not be deleted and are still on disk, also after a sign-out; `access`: `off|ready|signingIn|needsSignIn`; `off` with `isEnabled` true means that Moodle has not said yet whose account it is).
- **WATCHLIST:** `isEnabled`, `access` and `signInProblem` as in `SETTINGS`, `problem` (saved data that cannot be read or written, nullable localized text), `canEdit`, `canAddLessons`, `remainingText` (what is left to watch, nullable) and `lessons[] {lesson, courseId, courseName, group, addedAt, isUnavailable, canLeave}`, course by course as in the sidebar and the newest first in each. `lesson` is the lesson of `COURSE` (its `courseId` is 0 when the course is not known), `group` is `continuing|queued|added`, and a lesson with `canLeave` false can only be deleted.
- **`shortName`** in `COURSES`, `HOME` and `TRAY` is the course's abbreviation, by the rule both apps share (`CourseAbbreviation`: «NAML» for «055697 - NUMERICAL ANALYSIS FOR MACHINE LEARNING (…) [2025-26]»), ready to be shown. It is not Moodle's short name, which it falls back to only when the name has no word.
- **`title`** in the course cards of `COURSES` and `COURSE` is `displayName` without the archive code in front and the academic year at the end, for headings and lists. Two editions of a course can have the same `title`: use `displayName` where they must be told apart, such as a tooltip or an accessible name.
- **`sidebarName`** in the same cards is the name of the course's row in a sidebar: `title` by default; once the student renames the course's folder, that name with the teacher of `title` in parentheses, as `RecmanCourseSidebar.sidebarName` does. `shortName` stays the abbreviation, for a badge or a tile with no room.
- **PLAYBACK:** `playback`, `null` when no lesson is in the player: `streamId`, `lessonId`, `courseId`, `title`, `phase` (`opening|ready|recovering|stopped|browser`), `streamUrl`, `startAt` and `duration` (seconds), `browserUrl`, `problem` (localized), `keepsPlace` (the stream replaces another of the same lesson: the host goes on where its player is, paused if it was, and uses `startAt` only without one), `audio` (`original|preparing|enhanced|failed`: with enhanced audio on, Webex's stream plays until the pieces around the lesson's place are ready, then `streamUrl` is an address of this computer), `fileIds` (the course's files that belong to the lesson, as in `COURSE.files`; they come from the course's listing, and the end of a sync drops those of courses that are not open, so the host keeps the course shown with `beepbar_course_show_files` while it lists the files of a lesson), nullable but for the first, `lessonId`, `title`, `phase` and `fileIds`. `link {lessonId, url, problem}` is the answer to `beepbar_recordings_find_link`: with neither `url` nor `problem` it is still being found, `null` when nothing was asked or the search was cut short. `streamUrl` is signed and short-lived: never log or save it.
- **ACCOUNT:** `state` (`connected|notConnected|expired`), `displayName` (nullable), `isAuthenticating`, `feedback` (nullable localized text), `userId` (nullable). `displayName` is the name Moodle gave when it validated the token, so it is `null` after a relaunch until Moodle answers. `userId` is the account the stored token was last validated for, also after a relaunch and once the session has expired; it is `null` when signed out, or when no validation of that token was recorded, until a sign-in. `credentialCheck` is the last `account_verify`: `running`, then `verified`, `rejected` (Moodle refused the sign-in: `state` is `expired`) or `failed` (no answer, or the credential cannot be read); `null` before the first one, after a sign-in or a sign-out, and when the answer was dropped because the sign-in changed meanwhile.
- **SYNC_STATUS** (coalesced, <= 10 events/s): `phase` is one of `starting`, `loginRequired`, `needsFolder`, `ready`, `checking`, `syncing`, `cancelling`, `synced`, `conflicts`, `partial`, `failed`, `recoveryBlocked` (*resolved: owner decision on #441, 2026-12-19: the 12 engine phases are exported; the earlier six-value list `idle|running|cancelling|failed|completed|paused` is replaced*), `progress {done, total, currentCourseId}` (nullable; `currentCourseId` is null until the engine has a source), `summary` (nullable: `completedAt`, counts, per-course counts), `failure {kind, message}` (nullable; `message` only for `local`), `conflictCount`, `excludedUpdateCount`, `nextAutomaticRun` (nullable, an estimate) and `schedule {isWanted, intervalSeconds, retryPending, pause}` (`pause` is null or `{kind: hotspot|lowDataMode|metered, title, compactDetail, detail}` with the localized words of the Data Saver pause). `recentRuns` lists the last 8 ended runs, newest last, as `{operationId, trigger: manual|automatic, outcome}`; `outcome` is `completed`, `pendingChoicesUnreadable`, `cancelled`, `serviceFailure`, `localFailure`, `unconfigured`, `credentialUnavailable`, `pausedMidRun` or `deferredWhileBusy`. A host that receives several `RUN_ENDED` before it reads finds each run by `operationId`. Older entries are dropped, and the list is in memory only.
- **TRAY:** `icon` (`idle|syncing|cancelling|needsYou|retrying|dimmed`), `progress` (nullable), `shellState` (the eleven states `ok|syncing|pending|polimi|webeep|offline|saver|incomplete|nofolder|norec|caughtup`), `canStop`, counts, `lastSyncAt` (the last complete sync; with none, the sync shown, #896), `nextAutomaticRun`, `pause` (as in `SYNC_STATUS.schedule.pause`), `nextLesson`, `courses[]`, `fileNewsSeen`. Once `beepbar_news_mark_seen` names a course, its `courses[].newCount` counts only the new lessons; `fileNewsSeen` is true after `course_id` 0: the What's New badge then counts only `NEWS.counts.lessons`, the file rows being the rest of `counts.all`. Both until another sync result, and `newFilesTotal` never changes with them (the Mac's rule, #384).
- **NOTIFICATIONS:** `lastId` (the highest id ever assigned; an ack above it is invalid) and `items[] {id, kind, title, body, actionIds, destination, createdAt}` (pending items only, ascending `id`; `title` and `body` in the engine language; `destination` is `conflicts|activity|home|recordings`). `kind` `newRecordings` reports, once per sync, the lectures its recordings refresh found for the first time; `recordingsSignInExpired` reports once that the Polimi session is over, and only for an account that had one. Both have the destination `recordings`. The engine keeps no last-acknowledged watermark, and its internal acknowledgement bookkeeping (excluded updates, site and folder ids) is not exported.
- **ORGANIZE:** `sheet`, `null` when none is open: `courseId`, `step` (`choose|preview|moving|done`), the layouts `current`, `target` and `previous` (nullable, set after a move) as `webeep|module|week`, `choices[] {layout, isCurrent, isRecommended, isEnabled}` in display order, `moduleNames`, `moveEditedFiles`, `isLoading`, `problem` (nullable localized text), `canApply`, `movedFiles`, `isCommitted`, and `plan` (nullable) with its `id`, the localized `summary` and `notes`, and the trees `before[] {name, count}` and `after[] {name, count, files[], more}` (at most three files per folder, moved ones first). Files directly in the course folder are under its own name.
- **PENDING_CHOICES**, beside the items: `resolvingId` (nullable), `isRecovering`, `hasPendingModuleMoves` (offer `recovery_abandon_moves` while recovery is blocked) and `feedback` (nullable localized text: what the last resolution left to say, cleared by the next one, by a recovery and by a change of account or folder).
- **ROOT:** `state` (of the configured folder: `noRoot|unverified|authorized|needsConfirmation|differentOwner|conflictingEvidence|unusable|unavailable`) and `prompt`, `null` when there is nothing to answer: `title`, `message`, `menuLine` (nullable; `null` while the folder in use works), `actions[] {kind, title}` in the order to show them (`confirm` sends `root_confirm`, `chooseAnotherFolder` and `chooseFolder` open the folder picker, `signInWithOriginalAccount`, `retry` sends `recovery_retry`), `confirmationId` and `question` (both `null` for a notice). The host adds its own Cancel. `question` is the same when the same thing is asked again under a new id: a question the student cancelled does not open by itself again until the student picks a folder. Never log this model: it has the names of the account and the folder. `unverified` has no prompt: the folder is checked by itself once Moodle has said whose account this is. A folder just picked that cannot be used is in `COURSES.rootError`, not here.
- **MODULE_FOLDERS:** `sheet`, `null` when none is open: `courseId`, `isLoading`, `isWorking` (a plan is being made or carried out, or a rule removed), `canChange`, `problem` (nullable localized text), `modules[] {moduleId, name, type, detail, folder, isAvailable}` (`type` is Moodle's module type, `detail` a localized count line, `folder` null without a rule; with `isAvailable` false the module is gone from Moodle and only its rule is left), and `plan` (nullable) `{id, moduleId, name, folder, movingFiles, summary, notes[]}`, where `folder` null is Moodle's layout.
- **SITES** (#825): every Moodle the app can connect to; it never changes while the process runs, so one read is enough and no event announces it. `universities[] {id, name, sites[]}` in the order to show them, each with at least one site: `id` (the value of `settings_set_moodle_site`), `area` (nullable), `platform`, `baseUrl` (never with a final slash), `loginUrl`, `landingPaths[]` and `needsNewSessionToStartAgain`. The name of a site is its `area`, or the name of the university when that is `null`; a university can have a single site with an area. Ask for the area only where there is more than one site. A sign-in starts at `loginUrl` in an empty session that is never written to disk. It has succeeded when the window is about to go, over https, to the host of `baseUrl` (any case) and to a path of `landingPaths` (exact case, without one final slash, so `""` is the root of the host; port, query and fragment do not count). Then cancel that navigation before its page loads, because some sites give the token only until then, and open `<baseUrl>/admin/tool/mobile/launch.php?service=moodle_mobile_app&passport=<a new UUID>` instead. Do this once: after it the landing pages load as any other, until the student starts again. The `moodlemobile://` address that follows goes to `login_complete`; one that comes without that request is ignored. With `needsNewSessionToStartAgain`, clear the web session before `loginUrl` is loaded again, by the student or after a network failure.
- **HOME, COURSES, COURSE(id), NEWS, PENDING_CHOICES:** see the schemas. Course colours are `hueIndex` (0-9, chosen by the student or automatic, from the engine since #460), file icons are `iconKey`. Lessons come from the engine (#488); `COURSE(id).recordings` says what the page can say and do about their archive (`hasArchive`, `isListed`, `isLoading`, `problem`, `updatedAt`, `canAddLessons`, `canMarkAll`, `allDone`). `NEWS` lists the result of the last sync and the lessons not seen yet, newest first; `id` is `<courseId>/<file|moved|failed|failure|lesson>/<file or lesson id>` (a repeated file gets a `#2` suffix), stable between builds. A host may rely on this format: split at the first two slashes, the rest is the id of the file (as in `COURSE.files`) or of the lesson (as in `COURSE.lessons`), and it may hold slashes; `failure` has an empty one. While a run is on, or after a failed one, there is no result: no file news and no new files, as on the Mac. A new file of `HOME` whose course listing has not been read has its name as `path` and 0 `bytes`; `beepbar_home_show` has the listings read, and the end of a sync drops those of the courses that are not open. Pending choices come from the engine (#459), and so do the files of a course (#460): `COURSE(id).files` is empty until its listing has been read (`materials.isLoaded`). `materials` also carries the last file action: `isBusy` while it runs or waits for a sync, `problem` (`confirmExtension`: ask, then send the same name confirmed; `failed`: show `text`) and `undo` (the sentence to announce and how many actions can be taken back). `materials.excludedUpdates` lists the excluded files that Moodle updated, as the last sync of the course reported them. A change of files, action or Undo raises the courses event.
- **HOME.cards[].lessons** (#810): every lesson of the course, done ones included and with no time cut, oldest first, one for each `histogram` bar in the same order, with the fields and flags of a `lessonRows` entry. While the course's archive has not loaded it holds only the lessons the user added, so it is usually empty while the card's counts come from the saved summary.
- **TOUR:** steps with id, localized title and body, scene, labels, `anchor` (`leading|center|trailing`), `dim`, `phases[{target, hasCutOut}]`, `tags[{target, title, side, order}]` and a `script` of events (`at`, `phase` index, `tag` index, `ripple`, `notification`, `action`, and `target`, the element a click or action points at), with no geometry or cursor positions. *Resolved: owner decision on #441, 2026-12-19: semantic target ids.* The Windows UI maps each id to its own element. The ids are stable and append-only: `window`, `tray.icon`, `tray.panel`, `tray.syncButton`, `tray.nextLesson`, `tray.markDone`, `tray.courses`, `sidebar`, `sidebar.home`, `sidebar.watchlist`, `sidebar.news`, `sidebar.courses`, `sidebar.unsynced`, `course.lessons`, `course.progressBar`, `course.filters`, `course.doneCircle`, `course.materials`, `materials.preview`, `materials.contextMenu`, `materials.dragTarget`, `lecture.player`, `lecture.speed`, `lecture.markDone`, `lecture.watchlist`, `news.toolbar`, `news.syncButton`, `settings.appearance`, `settings.themeAuto`, `settings.palettes`, `settings.courseColors`, `help.menu`, `help.tour`. The step texts are still the Mac's wording; Windows copy needs owner approval (`TODO(#480)` in the engine's `TourSteps`).

**Generation.** The `generation` of a read-model document is always the engine snapshot's generation. Models given their own inputs are cached on (snapshot generation, inputs revision): the host's input source bumps the revision on any change, and the document keeps the snapshot's generation.

Versioning is unchanged: adding a field is a minor change, renaming, removing or retyping one bumps `schemaVersion`, and readers ignore unknown fields. The ABI symbol and the model ids stay append-only.

## Events

The observer is `void cb(void *context, int32_t event, uint64_t generation)`, of type `beepbar_engine_observer_t`. An event carries no payload: the UI reads the model again.

| Id | Event | Read |
|---|---|---|
| 1 | `SYNC_STATUS` | `SYNC_STATUS` (also `TRAY`, `HOME`, `NEWS`; `COURSE` only for `materials.excludedUpdates[].isPending`) |
| 2 | `COURSES` | `COURSES`, `COURSE`, `ROOT` (also `HOME`, `TRAY`, `NEWS`: courses, files read, exclusions) |
| 3 | `NEWS` | Reserved, not sent: `NEWS` changes with events 1, 2, 7 and 10 |
| 4 | `ACCOUNT` | `ACCOUNT`, `ROOT` (its question names the account) |
| 5 | `SETTINGS` | `SETTINGS`; on a language change, every shown model |
| 6 | `NOTIFICATION` | `NOTIFICATIONS` (model 11) |
| 7 | `PENDING_CHOICES` | `PENDING_CHOICES` (also `HOME`, `TRAY`, `NEWS`: how many are left to resolve) |
| 8 | `RUN_ENDED` | `SYNC_STATUS`, `COURSE` (`materials.excludedUpdates`) |
| 9 | `SHUTDOWN_READY` | — |
| 10 | `RECORDINGS` | `COURSE`, `HOME`, `TRAY`, `NEWS`, `WATCHLIST`, `PLAYBACK`, `SETTINGS` |
| 11 | `PLAYER_ASKED` | `PLAYBACK`: an agent's `recordings play` started this lecture. The host shows its page, in front and playing, without calling `beepbar_playback_open` again |
| 12 | `COURSE_IMAGES` | No model: call `beepbar_course_take_image` for every picture asked for and not yet received |

### Generation

- There is one engine-wide counter for every kind. It starts at 0 at `create` and increments for each published snapshot, so an observer sees gaps.
- A document's `generation` is that of the snapshot it was encoded from. It is at least the generation of any event already delivered. Compare generations per model, and ignore a read older than the one already rendered.
- Delivered generations never decrease. One command may emit several kinds with the same generation.

### Coalescing

- Events are coalesced per kind. A new event replaces the pending one of its kind, carries the newer generation and moves to the back of the queue, so delivered generations never decrease.
- `SYNC_STATUS` events are limited to 10 per second or fewer.
- `PLAYER_ASKED` is not coalesced either. It changes no model, so it carries the generation of the event delivered before it.
- **`RUN_ENDED` is not coalesced.** Exactly one `RUN_ENDED` is sent per run that records an end, carrying that run's generation; a superseded run (new sign-in, site change, reported credential failure) records none. Its payload is read through `SYNC_STATUS`. Recordings (app-side) hook on `ACCOUNT` and `RUN_ENDED`.
- An unknown event id is never delivered. A host ignores any id it does not know.

## Memory

- **Strings in** are borrowed, NUL-terminated UTF-8, valid only for the call. Malformed UTF-8 gives `E_INVALID_ARGUMENT`.
- **Buffers out** (the JSON documents and the bytes of `beepbar_course_take_image`) are allocated by the Core. The caller owns them and releases them **only** with `beepbar_string_free(void *)`. Never use `free`, `LocalFree`, `CoTaskMemFree` or a .NET allocator.
- **One allocator.** The DLL allocates and frees with `malloc` and `free` of the DLL's C runtime, inside the shim. No Swift or .NET allocator crosses the boundary.
- **Errors.** On every error, if `out_json` is not `NULL`, `*out_json` is set to `NULL`.
- **Freeing.** `beepbar_string_free(NULL)` is a no-op. Freeing twice is undefined.
- **Free from anywhere.** `beepbar_string_free` may be called from any thread, at any time, concurrently with other calls, from inside the observer and after `destroy`. A buffer does not depend on the engine.
- **Size cap.** A document is smaller than 8 MiB (about 30,000 files in one `COURSE`; 1 MiB until #658). A larger one gives `E_INTERNAL` and is logged.
- **Input validation.** The shim validates every input and uses no force unwrap. A Swift trap terminates the process.

## Threading and reentrancy

- **Serialized calls.** The caller serializes calls on the engine, typically from the UI thread, as in 0.1. `beepbar_string_free` is exempt (see Memory).
- **No blocking.** No call blocks on network or disk, except `create`, which loads the settings file.
- **Delivery context.** The observer runs on **one serial Core delivery context**, in generation order, one call at a time. It never runs inside a `beepbar_*` call. The shim never calls it while holding a lock that a `beepbar_*` call takes.
- **Observer rules.** The observer must not call `beepbar_*` and must not block. Hand the event off asynchronously (`PostMessageW`, `DispatcherQueue.TryEnqueue`) and read from the UI thread.
- **Reentrancy.** Calling `beepbar_*` from inside the observer is a contract violation, and it never deadlocks. The shim detects it per thread:
  - every `int32_t` function returns `E_STATE` and changes nothing, including `read` (which also sets `*out_json = NULL`) and `set_observer`;
  - `destroy` is a no-op;
  - `beepbar_string_free` works normally.

  The C smoke and `EngineShimTests` check this.
- **No callback after return.** `set_observer` and `destroy`, called from outside the observer, guarantee that, once they return, no callback is running or will start, and the previous `context` may then be freed. To do so they **may wait for an in-flight callback to return**.
  - The wait is bounded, because the observer must not block or call `beepbar_*`.
  - A blocking hand-off from the observer (`SendMessageW`, `Dispatcher.Invoke`) deadlocks against these calls.
  - `destroy` waits only for an in-flight callback, never for engine work. It clears the observer first, then cancels the work and does not wait for it.
  - The #453 engine does not give this guarantee itself (`setObserver`: "a call already in flight may still finish"). The shim implements it.

## Scheduler split

- The engine owns the scheduling **policy**: interval, eligibility, backoff and what to run.
- The host owns the **timer**: `NSBackgroundActivityScheduler` on macOS, a native timer on Windows. It calls `beepbar_host_tick` when the timer fires.
- The host reports OS state through `beepbar_host_set_network` and `beepbar_host_set_power`. A report is in place when the call returns, so the first network report goes before the first tick. Before any report the network is reachable and unmetered and low-power mode is off. With Data Saver on, a metered network pauses automatic runs, and the report that ends the pause starts one.
- `nextAutomaticRun` in `SYNC_STATUS` is an estimate and may be `null`.
- The Core has no timer of its own.

## Versioning (0.2)

- `beepbar_abi_version()` and `BEEPBAR_ABI_VERSION` become `0.2` in the same PR as the first 0.2 export, never before.
- 0.x requires an **exact** app/DLL match: both ship in the same MSI. 1.0 is cut at the first public Windows release.
- JSON `schemaVersion` (§5.6): adding a field is a minor change. Renaming or removing a field, or changing its type or meaning, is a major change and bumps `schemaVersion`. Readers ignore unknown fields.
- An ABI symbol-list snapshot test (#463) fails on any change to the exports that comes without a version decision.

| Version | Change |
|---|---|
| 0.2 | engine handle, typed commands, JSON read models, events, `beepbar_string_free`; the 0.1 `beepbar_sync_*` functions are kept. Slice 1 (#463) implements the lifecycle, observer, `SETTINGS` read and `string_free`; the rest is `E_UNSUPPORTED` |

## Bindings (0.2)

```csharp
static unsafe partial class Native {
    [LibraryImport("BeepbarCore", StringMarshalling = StringMarshalling.Utf8)]
    internal static partial nint beepbar_engine_create(string configJson, out int status);
    [LibraryImport("BeepbarCore")]
    internal static partial int beepbar_engine_set_observer(nint engine, delegate* unmanaged<nint, int, ulong, void> cb, nint context);
    [LibraryImport("BeepbarCore")]
    internal static partial int beepbar_engine_read(nint engine, int model, long arg, out nint json);
    [LibraryImport("BeepbarCore")] internal static partial void beepbar_string_free(nint buffer);
}
// [UnmanagedCallersOnly] static void OnEvent(nint context, int ev, ulong generation) => post to the UI thread;
```

Wrap the `json` pointer in a `SafeHandle` whose `ReleaseHandle` calls `beepbar_string_free`. Decode it with `Marshal.PtrToStringUTF8`, or as a span straight into `System.Text.Json`. The other 0.1 binding rules still apply: `AllowUnsafeBlocks`, a static `[UnmanagedCallersOnly]` callback, and `context` through a `GCHandle`.

## Call budgets (indicative until the #467 harness exists)

| Path | Budget |
|---|---|
| `beepbar_engine_read`, generation unchanged (cached JSON) | ≤ 20 µs overhead |
| Command call until `submit` returns | ≤ 10 µs |
| Encode of the largest model (course with 500 files, B4) | ≤ 2 ms |

PRs report measured values labelled "indicative".
