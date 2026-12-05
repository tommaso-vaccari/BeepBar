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
