#ifndef BEEPBAR_HEADLESS_H
#define BEEPBAR_HEADLESS_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
/* Windows preview ABI: validates the account and discovers the selected course. A discovered
   course reaches BEEPBAR_UNSUPPORTED_FILESYSTEM pending Windows file support (#255).
   The preview never opens the root or database on any platform.
   Opaque handle. Strings are UTF-8, copied at creation. Calls on a handle must
   be serialized by the caller; destroy invalidates it and requests cancellation.
   State may be polled from any thread while no other call is using the handle.
   No callbacks are made. An active operation retains its own resources until it
   has stopped; destruction does not wait for that work. Keep the DLL loaded for
   the life of the process. */
typedef void *beepbar_sync_t;
enum { BEEPBAR_IDLE = 0, BEEPBAR_RUNNING = 1, BEEPBAR_COMPLETED = 2,
       BEEPBAR_FAILED = 3, BEEPBAR_CANCELLED = 4,
       BEEPBAR_UNSUPPORTED_FILESYSTEM = 5 };
beepbar_sync_t beepbar_sync_create(const char *root, const char *database,
                                   const char *token, int64_t course_id,
                                   const char *course_folder);
/* Returns 1 only when a new run was started. Only one headless run may be active per process. */
int32_t beepbar_sync_start(beepbar_sync_t handle);
int32_t beepbar_sync_state(beepbar_sync_t handle);
void beepbar_sync_cancel(beepbar_sync_t handle);
void beepbar_sync_destroy(beepbar_sync_t handle);
#ifdef __cplusplus
}
#endif
#endif
