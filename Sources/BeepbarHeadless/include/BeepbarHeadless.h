#ifndef BEEPBAR_HEADLESS_H
#define BEEPBAR_HEADLESS_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
/* BeepBar Core C API, preview. The full contract (ownership, threading, callbacks,
   versioning, bindings from C++ and C#) is docs/windows-c-api.md; keep both in step.

   The preview validates the account and discovers the selected course. A discovered
   course reaches BEEPBAR_UNSUPPORTED_FILESYSTEM pending Windows file support (#255).
   The preview never opens the root or database on any platform.

   In short: opaque handle owned by the caller until destroy. Strings are UTF-8, copied
   at creation. Calls on a handle must be serialized by the caller; state may be polled
   from any thread while no other call is using the handle. The only callback is the
   observer below. An active operation retains its own resources until it has stopped;
   destruction does not wait for that work. Keep the DLL loaded for the life of the
   process. */

/* major << 16 | minor. Minor adds functions or states; major breaks existing ones.
   Major 0 is the preview and promises no stability between minors. */
#define BEEPBAR_ABI_VERSION ((0u << 16) | 1u)
uint32_t beepbar_abi_version(void);

typedef void *beepbar_sync_t;
enum { BEEPBAR_IDLE = 0, BEEPBAR_RUNNING = 1, BEEPBAR_COMPLETED = 2,
       BEEPBAR_FAILED = 3, BEEPBAR_CANCELLED = 4,
       BEEPBAR_UNSUPPORTED_FILESYSTEM = 5 };
/* Returns NULL for any invalid argument; nothing is opened or contacted here. */
beepbar_sync_t beepbar_sync_create(const char *root, const char *database,
                                   const char *token, int64_t course_id,
                                   const char *course_folder);
/* Returns 1 only when a new run was started. Only one headless run may be active per process. */
int32_t beepbar_sync_start(beepbar_sync_t handle);
int32_t beepbar_sync_state(beepbar_sync_t handle);
void beepbar_sync_cancel(beepbar_sync_t handle);

/* Called at most once per run, on a Core thread, after the run has reached a terminal
   state (`state` is that state; read beepbar_sync_state again for the current one).
   Callbacks of one handle arrive in run order. Never called from inside a beepbar_*
   call. The callback must return promptly and must not call any beepbar_* function or
   wait for the shell's thread: hand the event over asynchronously (PostMessageW, never
   SendMessageW). Setting replaces the previous observer; NULL clears it. When
   set_observer returns, the previous observer is not running and will not start again;
   after destroy, none will. Its `context` may then be freed. */
typedef void (*beepbar_observer_t)(void *context, int32_t state);
void beepbar_sync_set_observer(beepbar_sync_t handle, beepbar_observer_t callback,
                               void *context);

/* Clears the observer, requests cancellation and invalidates the handle. */
void beepbar_sync_destroy(beepbar_sync_t handle);
#ifdef __cplusplus
}
#endif
#endif
