# BeepBar Core C API (Windows preview)

The Windows shell cannot call Swift. The Core is therefore exported as a DLL with a small C API, declared in [`Sources/BeepbarHeadless/include/BeepbarHeadless.h`](../Sources/BeepbarHeadless/include/BeepbarHeadless.h) and implemented in [`Sources/BeepbarHeadlessSwift/Headless.swift`](../Sources/BeepbarHeadlessSwift/Headless.swift). This document is the contract between the two sides. The header is the reference for signatures, and this file for the rules. A change to one updates the other in the same PR.

Scope: issue [#257](https://github.com/tommaso-vaccari/BeepBar/issues/257), within the architecture of [#260](https://github.com/tommaso-vaccari/BeepBar/issues/260). The shell language (C++ or C# with NativeAOT) is still open, so nothing here assumes either.

## Design rules

- **Coarse-grained.** The shell asks for whole operations (start, cancel, read state). Nothing crosses the boundary per file.
- **Plain C types only.** Opaque pointers, `int32_t`, `int64_t`, `uint32_t` and NUL-terminated UTF-8 strings. No structs passed by value, no `bool`, no C enums in signatures (the state values are `int32_t` constants), and no memory that one side allocates and the other frees.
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

`windows/headless-smoke` is a C consumer that runs on the Windows Core CI job against a loopback fixture. It checks the ABI version, invalid arguments, the one-run-per-process rule, cancellation, the observer (it notifies the terminal state once, a replaced observer is no longer called, a removed one is never called, destroying a running handle produces no callback), network refusals and the absence of files on disk. `windows/tray-spike` shows the lifecycle from a Win32 message loop.

## Not yet covered

The calls planned in #260 arrive as minor bumps: richer progress events, conflict resolution, token and cookie handover, and account disconnection. Real sync arrives once #255 is done. The shell language decision and the idle-resource measurement in #257 remain open.

---

# 0.2 engine contract (#462, not yet exported)

Status: **contract only.** The 0.2 declarations are in the header, but the DLL does not export them yet. `beepbar_abi_version()` and `BEEPBAR_ABI_VERSION` stay `0.1` until the first 0.2 symbol is exported. Both change together, in that PR. Names are proposals until the owner approves the PR. Rules follow ARCHITECTURE §5 (#440). Every 0.1 rule above still holds unless this part replaces it.

## Lifecycle

1. `beepbar_engine_create(config_json, &status)` returns a handle, or `NULL` with `status` set. Allow one engine per process. It makes no network call.
2. `beepbar_engine_set_observer(e, cb, context)` registers the observer. `NULL` clears it. When the call returns, the previous observer is not running and will not start again (0.1 rule).
3. Commands and reads follow.
4. `beepbar_engine_request_shutdown(e)` stops new work and cancels runs safely. It returns `OK` (accepted). `SHUTDOWN_READY` follows.
5. `beepbar_engine_destroy(e)` clears the observer first, cancels any remaining work and does **not** wait for it. No callback follows its return. Without a prior shutdown handshake, pending commands are dropped. Passing `NULL` does nothing. The DLL is never unloaded.

`config_json`, schemaVersion 1:

```json
{"schemaVersion":1,"appDataDir":"C:\\Users\\x\\AppData\\Local\\BeepBar","logDir":"C:\\...\\Logs","language":"it","channel":"stable"}
```

`appDataDir` and `logDir` must be absolute. `language` is `it` or `en`. `channel` is `stable` or `beta`. Any other value gives `E_INVALID_ARGUMENT`.

## Status codes

Fixed values (§5.3, `EngineStatus` in `Sources/BeepbarEngine/Engine.swift`). Append-only.

| Code | Name | Meaning |
|---|---|---|
| 0 | `BEEPBAR_OK` | Done, or accepted for asynchronous commands. |
| -1 | `BEEPBAR_E_INVALID_ARGUMENT` | NULL, not absolute, out of range, malformed UTF-8. Every invalid input returns this code. |
| -2 | `BEEPBAR_E_BUSY` | A conflicting operation is running (one sync per process, root locked). |
| -3 | `BEEPBAR_E_NOT_SIGNED_IN` | The operation needs an account. |
| -4 | `BEEPBAR_E_NOT_FOUND` | Unknown course, choice or model id. |
| -5 | `BEEPBAR_E_STATE` | Not valid in the current state. This includes a command called from inside the observer. |
| -6 | `BEEPBAR_E_IO` | Disk or database failure. Details are in the status model and the log. |
| -7 | `BEEPBAR_E_UNSUPPORTED` | Not available in this build or ABI. |
| -99 | `BEEPBAR_E_INTERNAL` | Bug, logged with context. Treat any unknown negative code the same way. |

Domain failures of a run (network, expired account, conflict) are states in a read model, not return codes.

## Commands

Every command returns `int32_t`. An **async** command returns `OK` meaning "accepted": the outcome arrives as state, announced by an event. Synchronous validation checks the arguments and the **last published snapshot**, so it can be stale. The engine re-checks and records a refusal in the state. Every command can also return `E_INVALID_ARGUMENT` (including for a `NULL` handle), `E_STATE` (from inside the observer, or after shutdown) and `E_INTERNAL`.

| Function | Async | Additional codes | Event |
|---|---|---|---|
| `beepbar_engine_request_shutdown(e)` | yes | — | `SHUTDOWN_READY` |
| `beepbar_account_complete_login(e, callback_url)` | yes | — | `ACCOUNT` |
| `beepbar_account_sign_out(e)` | yes | `NOT_SIGNED_IN` | `ACCOUNT` |
| `beepbar_root_set(e, absolute_path)` | yes | `BUSY` | `SETTINGS` |
| `beepbar_course_set_enabled(e, course_id, enabled)` | yes | `NOT_SIGNED_IN`, `NOT_FOUND` | `COURSES` |
| `beepbar_course_rename_folder(e, course_id, name)` | yes | `NOT_SIGNED_IN`, `NOT_FOUND`, `BUSY` | `COURSES` |
| `beepbar_engine_sync_start(e, scope, course_id)` | yes | `NOT_SIGNED_IN`, `NOT_FOUND`, `BUSY`, `STATE` (no root) | `SYNC_STATUS`, then `RUN_ENDED` |
| `beepbar_engine_sync_cancel(e)` | yes | `STATE` (nothing running) | `SYNC_STATUS`, `RUN_ENDED` |
| `beepbar_choice_resolve(e, choice_id, option)` | yes | `NOT_FOUND` | `PENDING_CHOICES` |
| `beepbar_settings_set_*` (below) | yes | — | `SETTINGS` (only if the value changed) |
| `beepbar_host_tick(e)` | yes | — | as the run it may start |
| `beepbar_host_set_network(e, reachable, metered)` | yes | — | `SYNC_STATUS` if it changes |
| `beepbar_host_set_power(e, low_power)` | yes | — | `SYNC_STATUS` if it changes |

Boolean parameters are `int32_t` with values 0 or 1. Any other value is `E_INVALID_ARGUMENT`. `scope` is `BEEPBAR_SCOPE_ALL` (0; `course_id` must be 0) or `BEEPBAR_SCOPE_COURSE` (1; `course_id > 0`). The spec names these two functions `beepbar_sync_start` and `beepbar_sync_cancel`, but the 0.1 functions already use those names. The `beepbar_engine_` prefix is a placeholder until the PR decides.

### Settings setters (proposal)

These cover engine settings only (#454). Per-UI visual settings (palette, appearance, home layout, tour seen, window frame, player progress) are not in the ABI.

| Function | Values |
|---|---|
| `beepbar_settings_set_language(e, const char *language)` | `"it"`, `"en"` |
| `beepbar_settings_set_auto_sync_enabled(e, int32_t enabled)` | 0, 1 |
| `beepbar_settings_set_auto_sync_interval(e, int32_t minutes)` | 30, 60, 120, 240, 480 (stored as seconds, as in 4.0.x) |
| `beepbar_settings_set_data_saver(e, int32_t enabled)` | 0, 1 |
| `beepbar_settings_set_notifications_enabled(e, int32_t enabled)` | 0, 1 |
| `beepbar_settings_set_moodle_site(e, const char *site)` | `"polimi"`, `"unipd"` (`MoodleUniversity`) |
| root path | `beepbar_root_set` |

## Read models

`beepbar_engine_read(e, model, arg, &out_json)` never blocks and never waits for the engine's work. It encodes the last published snapshot, cached per generation. `arg` must be 0 unless the table says otherwise. Any other value is `E_INVALID_ARGUMENT`.

| Id | Model | `arg` |
|---|---|---|
| 1 | `HOME` | 0 |
| 2 | `COURSES` | 0 |
| 3 | `COURSE` | course id (> 0); unknown → `NOT_FOUND` |
| 4 | `NEWS` | 0 |
| 5 | `SETTINGS` | 0 |
| 6 | `TRAY` | 0 |
| 7 | `SYNC_STATUS` | 0 |
| 8 | `ACCOUNT` | 0 |
| 9 | `PENDING_CHOICES` | 0 |
| 10 | `TOUR` | 0 |

The ids are fixed and append-only. An unknown model id returns `E_NOT_FOUND`, with `*out_json = NULL`.

### Encoding convention

- Keys are camelCase.
- `schemaVersion` comes first and `generation` second.
- Dates are ISO-8601 UTC strings.
- Enums are strings.
- Absent values are written as `null`. No key is omitted.

### Semantic ids only

Read models contain no platform values. That excludes colours, SF Symbol or Fluent glyph names, fonts, points, `CGRect`, and OS paths with a scheme. They carry semantic ids instead: an `iconKey` such as `"folder"`, a `hueIndex`, enum strings, counts, ISO-8601 dates and localized text. Each UI maps the ids to its own resources. A fixture that contains a platform value fails review.

### Schemas (minimal shapes; final fields come with the #461 golden fixtures)

```jsonc
// SETTINGS  schemaVersion 1 (engine settings only)
{"schemaVersion":1,"generation":12,"language":"it","autoSync":{"enabled":true,"intervalMinutes":60},
 "dataSaver":false,"notificationsEnabled":true,"moodleSite":"polimi","rootPath":"C:\\Users\\x\\BeepBar","onboardingCompleted":true}
// ACCOUNT   schemaVersion 1
{"schemaVersion":1,"generation":3,"state":"connected|notConnected|expired","displayName":null}
// SYNC_STATUS schemaVersion 1  (coalesced, <= 10 events/s)
{"schemaVersion":1,"generation":40,"phase":"idle|running|cancelling|failed|completed|paused",
 "progress":{"done":120,"total":480,"currentCourseId":123},"summary":null,"failure":null,"nextAutomaticRun":"2026-12-18T14:00:00Z"}
```

## Events

The observer is `void cb(void *context, int32_t event, uint64_t generation)`. An event carries no payload: the UI reads the model again. `generation` is monotonic. The UI ignores a read older than the generation it has already rendered. The snapshot is published before the event, so a read after an event sees at least that generation.

| Id | Event | Read |
|---|---|---|
| 1 | `SYNC_STATUS` | `SYNC_STATUS` (also `TRAY`, `HOME`) |
| 2 | `COURSES` | `COURSES`, `COURSE` |
| 3 | `NEWS` | `NEWS` |
| 4 | `ACCOUNT` | `ACCOUNT` |
| 5 | `SETTINGS` | `SETTINGS` |
| 6 | `NOTIFICATION` | the notification model (#461) |
| 7 | `PENDING_CHOICES` | `PENDING_CHOICES` |
| 8 | `RUN_ENDED` | `SYNC_STATUS` |
| 9 | `SHUTDOWN_READY` | — |

- Events are **coalesced per kind**: at most one pending event per kind. `SYNC_STATUS` is limited to 10 per second or fewer.
- **`RUN_ENDED` is not coalesced.** The engine sends exactly one per run, with that run's generation. Its payload is read through `SYNC_STATUS`. Recordings (app-side) hook on `ACCOUNT` and `RUN_ENDED`.
- An unknown event id is never delivered. A host built against an older table ignores any id it does not know.

## Memory

- **Strings in** are borrowed NUL-terminated UTF-8, valid only for the call. Malformed UTF-8 → `E_INVALID_ARGUMENT`.
- **Buffers out** are allocated by the Core. The caller owns them and releases them **only** with `beepbar_string_free(void *)`. Never use `free`, `LocalFree`, `CoTaskMemFree` or a .NET allocator. In C#, wrap the buffer in a `SafeHandle`.
- The DLL allocates and frees with **one allocator**: `malloc`/`free` of the DLL's C runtime, inside the shim. No Swift or .NET allocator crosses the boundary.
- `*out_json` is set to `NULL` on **every** error. `beepbar_string_free(NULL)` is a no-op. Freeing twice is undefined.
- **Size cap:** a document is under 1 MiB. A larger one returns `E_INTERNAL` and is logged.
- The shim validates every input and uses no force unwrap. A Swift trap terminates the process.

## Threading and reentrancy

- The caller serializes calls on the engine, typically from the UI thread (0.1 rule). No call blocks on network or disk.
- The observer runs on **one serial Core delivery context**, in generation order, one call at a time. It never runs inside a `beepbar_*` call and never holds a lock the caller can take.
- The observer must not call `beepbar_*` or block. Hand the event off asynchronously (`PostMessageW`, `DispatcherQueue.TryEnqueue`) and read from the UI thread. C#: `[UnmanagedCallersOnly]` static function, `context` through `GCHandle`.
- A command called from inside the observer is a contract violation. It returns `E_STATE` and must not deadlock. The C smoke test checks this (#463).
- `set_observer` and `destroy` guarantee that no callback is running or will start once they return. `destroy` clears the observer first, cancels work and does not wait for it.

## Scheduler split

The engine owns scheduling **policy**: interval, eligibility, backoff and what to run. The host owns the **timer**: `NSBackgroundActivityScheduler` on macOS, a native timer on Windows. When the timer fires, the host calls `beepbar_host_tick`. It reports OS state through `beepbar_host_set_network` and `beepbar_host_set_power`. `nextAutomaticRun` in `SYNC_STATUS` is an estimate and may be `null`. There is no timer inside the Core.

## Versioning (0.2)

- `beepbar_abi_version()` and `BEEPBAR_ABI_VERSION` become `0.2` in the same PR as the first 0.2 export, never before.
- 0.x requires an **exact** app/DLL match: both ship in the same MSI. 1.0 is cut at the first public Windows release.
- JSON `schemaVersion` (§5.6): adding a field is a minor change. Renaming or removing a field, or changing its type or meaning, is a major change and bumps `schemaVersion`. Readers ignore unknown fields.
- An ABI symbol-list snapshot test (#463) fails on any change to the exports that comes without a version decision.

| Version | Change |
|---|---|
| 0.2 (planned) | engine handle, typed commands, JSON read models, events, `beepbar_string_free`; the 0.1 `beepbar_sync_*` functions are kept |

## Call budgets (indicative until the #467 harness exists)

| Path | Budget |
|---|---|
| `beepbar_engine_read`, generation unchanged (cached JSON) | ≤ 20 µs overhead |
| Command call until `submit` returns | ≤ 10 µs |
| Encode of the largest model (course with 500 files, B4) | ≤ 2 ms |

PRs report measured values labelled "indicative".
