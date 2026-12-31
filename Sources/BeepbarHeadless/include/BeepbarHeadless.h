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
   from any thread while no other call is using the handle. The only callbacks are the
   observers below (0.1 per sync handle, 0.2 per engine). An active operation retains its own resources until it has stopped;
   destruction does not wait for that work. Keep the DLL loaded for the life of the
   process. */

/* major << 16 | minor. Minor adds functions or states; major breaks existing ones.
   Major 0 is the preview and promises no stability between minors.
   0.2 since #463 slice 1: this value and @_cdecl("beepbar_abi_version") in Headless.swift
   change together, in the same PR as the first 0.2 export. 0.3 adds the agent CLI (#595),
   0.4 the cookies of the sign-in (#849).
   0.5 the undo of a done lesson and the file news looked at (#933).
   0.7 the study timer (#951); 0.6 was never released.
   0.8 the updates of excluded files and the check of the sign-in (#978).
   0.9 the outcome of each tick of a lesson (#918). */
#define BEEPBAR_ABI_VERSION ((0u << 16) | 9u)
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

/* ===== 0.2 engine contract (#462), exported since #463 slice 1 =========================
   Every symbol below is exported by the 0.2 DLL and reaches the engine. Rules:
   docs/windows-c-api.md, "0.2 engine contract". Names approved by the owner on PR #521. */

/* Status codes (ARCHITECTURE §5.3, EngineStatus). Append-only; an unknown negative code is
   treated as BEEPBAR_E_INTERNAL. */
#define BEEPBAR_OK                   0
#define BEEPBAR_E_INVALID_ARGUMENT (-1)
#define BEEPBAR_E_BUSY             (-2)
#define BEEPBAR_E_NOT_SIGNED_IN    (-3)
#define BEEPBAR_E_NOT_FOUND        (-4)
#define BEEPBAR_E_STATE            (-5)
#define BEEPBAR_E_IO               (-6)
#define BEEPBAR_E_UNSUPPORTED      (-7)
#define BEEPBAR_E_INTERNAL         (-99)

/* Read model ids for beepbar_engine_read. Append-only; unknown ids return E_NOT_FOUND. */
#define BEEPBAR_MODEL_HOME             1
#define BEEPBAR_MODEL_COURSES          2
#define BEEPBAR_MODEL_COURSE           3  /* arg = course id */
#define BEEPBAR_MODEL_NEWS             4
#define BEEPBAR_MODEL_SETTINGS         5
#define BEEPBAR_MODEL_TRAY             6
#define BEEPBAR_MODEL_SYNC_STATUS      7
#define BEEPBAR_MODEL_ACCOUNT          8
#define BEEPBAR_MODEL_PENDING_CHOICES  9
#define BEEPBAR_MODEL_TOUR            10
#define BEEPBAR_MODEL_NOTIFICATIONS   11  /* pending items, ascending id */
#define BEEPBAR_MODEL_ORGANIZE        12  /* the open organize sheet, or null */
#define BEEPBAR_MODEL_MODULE_FOLDERS  13  /* the open module folders sheet, or null */
#define BEEPBAR_MODEL_ROOT            14  /* what the sync folder needs from the user */
#define BEEPBAR_MODEL_WATCHLIST       15
#define BEEPBAR_MODEL_PLAYBACK        16  /* holds a signed address: never log or save it */
#define BEEPBAR_MODEL_SITES           17  /* the universities and their Moodle sites: never changes */

/* Event ids passed to the observer. Append-only; a host ignores ids it does not know.
   Coalesced per kind, except RUN_ENDED (one per run) and PLAYER_ASKED (one per command). */
#define BEEPBAR_EVENT_SYNC_STATUS      1
#define BEEPBAR_EVENT_COURSES          2
#define BEEPBAR_EVENT_NEWS             3
#define BEEPBAR_EVENT_ACCOUNT          4
#define BEEPBAR_EVENT_SETTINGS         5
#define BEEPBAR_EVENT_NOTIFICATION     6
#define BEEPBAR_EVENT_PENDING_CHOICES  7
#define BEEPBAR_EVENT_RUN_ENDED        8
#define BEEPBAR_EVENT_SHUTDOWN_READY   9
#define BEEPBAR_EVENT_RECORDINGS      10  /* COURSE, HOME, TRAY, WATCHLIST, PLAYBACK and SETTINGS may have changed */
#define BEEPBAR_EVENT_PLAYER_ASKED    11  /* an agent started the lecture in PLAYBACK: show it, in front, playing */
#define BEEPBAR_EVENT_COURSE_IMAGES   12  /* beepbar_course_take_image has one */

/* beepbar_engine_sync_start scope values. */
#define BEEPBAR_SCOPE_ALL     0
#define BEEPBAR_SCOPE_COURSE  1

/* beepbar_organize_preview layout values. */
#define BEEPBAR_LAYOUT_WEBEEP  0
#define BEEPBAR_LAYOUT_MODULE  1
#define BEEPBAR_LAYOUT_WEEK    2

typedef void *beepbar_engine_t;

/* config_json (UTF-8, borrowed), schemaVersion 1:
   {"schemaVersion":1,"appDataDir":"C:\\...","logDir":"C:\\...",
    "language":"it|en","channel":"stable|beta"}
   Directories absolute; unknown keys ignored. Returns NULL on error and sets *status
   (if status is not NULL): malformed JSON, missing key or bad value E_INVALID_ARGUMENT;
   schemaVersion other than 1 E_UNSUPPORTED; a directory that cannot be created E_IO.
   *status = OK on success. Opens nothing on the network; loads the settings file.
   One live engine per process: E_BUSY while one exists, and for a moment after destroy
   until the old engine is released; retry. */
beepbar_engine_t beepbar_engine_create(const char *config_json, int32_t *status);

/* cb(context, event, generation). No payload: read the model again. Serial Core context,
   generation order, never inside a beepbar_* call; must not call beepbar_* or block.
   NULL clears. NULL engine: E_INVALID_ARGUMENT. Called from outside the observer: when this
   returns, the previous observer is not running and will not start (its context may be freed); it may wait for an in-flight callback to return (bounded,
   because the observer must not block). The shim gives this guarantee, not the engine. */
typedef void (*beepbar_engine_observer_t)(void *context, int32_t event, uint64_t generation);
int32_t beepbar_engine_set_observer(beepbar_engine_t engine, beepbar_engine_observer_t cb,
                                    void *context);

/* Never blocks. On OK, *out_json is a new Core-allocated NUL-terminated UTF-8 document (a new
   buffer on every call); release it only with beepbar_string_free. On any error, if out_json
   is not NULL, *out_json is set to NULL. */
int32_t beepbar_engine_read(beepbar_engine_t engine, int32_t model, int64_t arg, char **out_json);
/* The only way to release a buffer the engine returns. NULL is a no-op. Callable from any
   thread, at any time, concurrently, from inside the observer and after destroy: a buffer does
   not depend on the engine. */
void beepbar_string_free(void *buffer);

/* Async: OK = accepted; BEEPBAR_EVENT_SHUTDOWN_READY is the last event. Afterwards commands
   and a second request_shutdown return E_STATE; read and set_observer keep working; destroy
   is still required. It waits for a page or enrolment callback (`changed`, `open_page`) that is
   running, so that callback must not wait for the calling thread. */
int32_t beepbar_engine_request_shutdown(beepbar_engine_t engine);
/* Clears the observer first (may wait for an in-flight callback to return, never for engine
   work), cancels work and does not wait for it. NULL, or a call from inside the observer, is
   a no-op. The handle must not be used again. */
void beepbar_engine_destroy(beepbar_engine_t engine);

/* Commands. Each returns a status code; asynchronous ones return OK meaning "accepted" and
   report the outcome through read models. Any int32_t function called from inside the
   observer returns E_STATE and changes nothing. */
/* callback_url: the URL the sign-in page redirected to (moodlemobile://token=...). Not a URL:
   E_INVALID_ARGUMENT. A URL without a usable token is accepted and reported in ACCOUNT.feedback. */
int32_t beepbar_account_complete_login(beepbar_engine_t engine, const char *callback_url);
/* 0.4. As above, with the cookies the sign-in window holds, so that the recordings need no second sign-in: a JSON
   array of cookies as for beepbar_host_page_answer. NULL: none. Anything else is E_INVALID_ARGUMENT and signs nobody
   in. The engine keeps them in memory, only for Polimi and only once the sign-in succeeded. */
int32_t beepbar_account_complete_login_with_cookies(beepbar_engine_t engine, const char *callback_url,
                                                    const char *cookies_json);
/* E_BUSY while a sync runs. With no account: OK, and nothing changes. */
int32_t beepbar_account_sign_out(beepbar_engine_t engine);
/* 0.8. Asks Moodle about the stored sign-in, without a new one; ACCOUNT.credentialCheck has the outcome. Also reads
   again a credential that this launch could not read. E_NOT_SIGNED_IN with none, E_BUSY during a sign-in, another
   check or a move of folders. */
int32_t beepbar_account_verify(beepbar_engine_t engine);
/* Async: SETTINGS.rootPath shows the adopted folder, COURSES.rootError why one was refused.
   A folder whose ownership the user must confirm (such as a non-empty one with no recorded owner) is not
   adopted: rootPath does not change, rootError stays empty and ROOT has the question.
   Until the change shows in SETTINGS, COURSES or ROOT, sync_start, choice_resolve and the recovery commands
   return E_BUSY. */
int32_t beepbar_root_set(beepbar_engine_t engine, const char *absolute_path);
/* The user says that the folder of the question in ROOT is theirs. confirmation_id is ROOT.prompt.confirmationId:
   E_STATE when it is no longer the current one, so an answer to an older question does nothing;
   E_INVALID_ARGUMENT below 1. Async, like root_set. */
int32_t beepbar_root_confirm(beepbar_engine_t engine, int64_t confirmation_id);
/* Asks the platform for the enrolled courses; COURSES shows the progress and the outcome. */
int32_t beepbar_course_refresh(beepbar_engine_t engine);
/* enabled: 0 or 1. Takes effect only on a list confirmed in this session (COURSES.freshness "current"). */
int32_t beepbar_course_set_enabled(beepbar_engine_t engine, int64_t course_id, int32_t enabled);
/* name: one relative component; no separators, not "." or "..", not a reserved Windows name. */
int32_t beepbar_course_rename_folder(beepbar_engine_t engine, int64_t course_id, const char *name);
/* visible: 0 or 1. While the list is on screen the engine refreshes an old or failed one by itself. */
int32_t beepbar_course_set_list_visible(beepbar_engine_t engine, int32_t visible);
/* Both colour commands are allowed during a sync. They change nothing, and send no event, while Moodle has not
   said whose account it is (at launch, offline) or if the saved colours cannot be read: show the hueIndex of
   COURSES, not the one asked for. */
/* hue_index: 0 to 9, the hueIndex of the read models. */
int32_t beepbar_course_set_color(beepbar_engine_t engine, int64_t course_id, int32_t hue_index);
/* The courses that are synced go back to their automatic colour; the others keep theirs. */
int32_t beepbar_course_reset_colors(beepbar_engine_t engine);

/* 0.3. The picture a course has on Moodle (COURSES.imageUrl), which only the engine can load: it takes the
   token of the account. Async, three at a time: event COURSE_IMAGES when one can be taken. Nothing is sent
   for one that cannot be loaded. E_NOT_FOUND for a course without a picture. */
int32_t beepbar_course_load_image(beepbar_engine_t engine, int64_t course_id);
/* Never blocks. On OK, *out_bytes is a new buffer of *out_count bytes (at most 2 MiB): the file as Moodle sent
   it, of any image type and never checked. Release it with beepbar_string_free. The engine keeps no copy, so
   a second call gives E_NOT_FOUND, as before the event and after a sign-out or a change of account or site.
   On any error *out_bytes is NULL and *out_count 0. */
int32_t beepbar_course_take_image(beepbar_engine_t engine, int64_t course_id, void **out_bytes, int64_t *out_count);

/* The files of a course. All async: COURSE(id) has the files, and in "materials" the running action, why the
   last one failed and what can be undone. E_NOT_SIGNED_IN, or E_STATE without a usable sync folder. */
/* The page of this course is on screen: its files are read now and after every sync. 0: no page is. Changing
   page drops an action that is still waiting for a sync to end: nothing is changed and nothing is reported. */
int32_t beepbar_course_show_files(beepbar_engine_t engine, int64_t course_id);
/* 0.3. visible: 0 or 1, sent when Home appears and when it leaves. While it is on screen the engine reads the
   files of the synced courses in the background, so the files of HOME have their full path; again after a sync.
   COURSES is sent once they are read. */
int32_t beepbar_home_show(beepbar_engine_t engine, int32_t visible);
/* file_id: an id of COURSE.files. An action waits for a sync to end; E_BUSY while another one runs. */
/* A name that changes the extension gives materials.problem.kind "confirmExtension": ask, then send it again
   with extension_confirmed 1. A name that cannot be used is reported there too. */
int32_t beepbar_file_rename(beepbar_engine_t engine, int64_t course_id, const char *file_id, const char *name, int32_t extension_confirmed);
/* folder: relative to the course, "/" separated; "" is the course folder itself. */
int32_t beepbar_file_move(beepbar_engine_t engine, int64_t course_id, const char *file_id, const char *folder);
/* To the Recycle Bin. A synced file is then left out of the next syncs. Windows cannot take it out
   of the bin: its undo ends the exclusion of a synced file that was not edited, and fails for any other. */
int32_t beepbar_file_trash(beepbar_engine_t engine, int64_t course_id, const char *file_id);
/* A file left out ("excluded") comes back with the next sync; E_STATE for any other. */
int32_t beepbar_file_download_again(beepbar_engine_t engine, int64_t course_id, const char *file_id);
/* Takes back the last action of this session; E_STATE when there is none. */
int32_t beepbar_file_undo(beepbar_engine_t engine);
/* 0.8. This entry of materials.excludedUpdates was on screen: later syncs do not report that revision again. The
   entry stays in COURSE, no longer isPending, until the next sync of its course ends. OK without effect for one
   that is not pending; E_BUSY while a sync runs: send it again when it ends. */
int32_t beepbar_file_excluded_update_shown(beepbar_engine_t engine, const char *file_id, const char *revision);

/* Organize the folders of a course. All async: ORGANIZE has the sheet, one at a time. Nothing moves before
   beepbar_organize_apply. While its step is "moving" every call here is E_BUSY: hide the sheet, do not
   close it. */
/* restore 1: straight to the plan back to Moodle's layout, if the course has another one. Opening a course
   replaces the sheet of another. */
int32_t beepbar_organize_open(beepbar_engine_t engine, int64_t course_id, int32_t restore);
/* Plans a layout other than the current one (E_STATE for that one, and while no choice is enabled: the
   course is still being read, or could not be); a newer request replaces the older. After a move, preview the
   sheet's "previous" layout to undo it. */
int32_t beepbar_organize_preview(beepbar_engine_t engine, int32_t layout, int32_t move_edited_files);
/* From the plan back to the choice; E_STATE from any other step. */
int32_t beepbar_organize_back(beepbar_engine_t engine);
/* plan_id: plan.id of the plan the student confirmed; E_STATE if it is no longer the one in the sheet. */
int32_t beepbar_organize_apply(beepbar_engine_t engine, int64_t plan_id);
int32_t beepbar_organize_close(beepbar_engine_t engine);

/* The folder of each module of a course. All async: MODULE_FOLDERS has the sheet, one at a time. Nothing
   moves before beepbar_module_folders_apply. _preview, _apply and _delete_rule are E_BUSY while the sheet
   is loading or working, and E_NOT_FOUND once the course is gone from the list. */
int32_t beepbar_module_folders_open(beepbar_engine_t engine, int64_t course_id);
/* Plans a folder, relative to the course's; NULL goes back to Moodle's layout. */
int32_t beepbar_module_folders_preview(beepbar_engine_t engine, int64_t module_id, const char *folder);
/* plan_id: plan.id of the plan the student confirmed; E_STATE if it is no longer the one in the sheet. */
int32_t beepbar_module_folders_apply(beepbar_engine_t engine, const char *plan_id);
/* Only for a module with isAvailable false (E_NOT_FOUND otherwise). Files stay where they are. */
int32_t beepbar_module_folders_delete_rule(beepbar_engine_t engine, int64_t module_id);
/* A change that has begun goes on after this. */
int32_t beepbar_module_folders_close(beepbar_engine_t engine);
/* Spec name beepbar_sync_start/cancel collides with 0.1 beepbar_sync_start/cancel(beepbar_sync_t):
   C has no overloading. Decided names (owner, PR #521); the 0.1 sync exports retire after
   the remaining 0.1 consumers migrate. */
/* Async: SYNC_STATUS shows the run; a run that records an end also sends BEEPBAR_EVENT_RUN_ENDED.
   ALL takes course_id 0, COURSE a course_id > 0. E_STATE without a sync folder. */
int32_t beepbar_engine_sync_start(beepbar_engine_t engine, int32_t scope, int64_t course_id);
/* With no run: OK, and nothing changes. */
int32_t beepbar_engine_sync_cancel(beepbar_engine_t engine);
/* option: index into that choice's options array in PENDING_CHOICES. Async: PENDING_CHOICES.resolvingId
   while it runs, then feedback when there is something to say. E_STATE while recovery is blocked. */
int32_t beepbar_choice_resolve(beepbar_engine_t engine, const char *choice_id, int32_t option);
/* The ways out of SYNC_STATUS.phase "recoveryBlocked" and of a folder that could not be opened (ROOT.state
   "unavailable", retry only); E_STATE when there is nothing to recover, E_BUSY while other work holds the
   folder. abandon_moves also needs PENDING_CHOICES.hasPendingModuleMoves. Async: PENDING_CHOICES.isRecovering. */
int32_t beepbar_recovery_retry(beepbar_engine_t engine);
int32_t beepbar_recovery_abandon_moves(beepbar_engine_t engine);
/* Async: OK = accepted. Acknowledges every pending notification with id <= up_to_id; idempotent.
   Notification ids are stable and strictly increasing per engine data directory, starting at 1;
   0 is a no-op, a negative id or one above the highest id ever published in NOTIFICATIONS gives
   E_INVALID_ARGUMENT; E_STATE from inside the observer and after shutdown, like the
   other commands. Reading NOTIFICATIONS never consumes; only this does. */
int32_t beepbar_engine_notifications_ack(beepbar_engine_t engine, int64_t up_to_id);

/* Engine settings (#454). Per-UI visual settings are not in the ABI. Booleans are int32_t 0/1;
   other values return E_INVALID_ARGUMENT. Root path: beepbar_root_set.
   Async: SETTINGS shows the new value, and BEEPBAR_EVENT_SETTINGS is sent only if it changed.
   The two auto sync setters are E_BUSY while a sync runs. */
int32_t beepbar_settings_set_language(beepbar_engine_t engine, const char *language); /* "it" | "en" */
int32_t beepbar_settings_set_auto_sync_enabled(beepbar_engine_t engine, int32_t enabled);
/* 30, 60, 120, 240 or 480 (stored as seconds, as 4.0.x). */
int32_t beepbar_settings_set_auto_sync_interval(beepbar_engine_t engine, int32_t minutes);
int32_t beepbar_settings_set_data_saver(beepbar_engine_t engine, int32_t enabled);
int32_t beepbar_settings_set_notifications_enabled(beepbar_engine_t engine, int32_t enabled);
/* MoodleSite.id ("polimi", "unipd-stem", ...). E_STATE while an account is stored; E_BUSY while a sync
   runs or a root change is pending. */
int32_t beepbar_settings_set_moodle_site(beepbar_engine_t engine, const char *site);
int32_t beepbar_settings_set_onboarding_completed(beepbar_engine_t engine, int32_t completed);
/* 0.3. "Allow agents", off by default. Only this changes it; no agent CLI command does. */
int32_t beepbar_settings_set_agent_access(beepbar_engine_t engine, int32_t enabled);
/* 0.3. Where agent downloads go: an absolute path, or NULL for the default. Only this changes it; no agent CLI command does. */
int32_t beepbar_settings_set_agent_downloads(beepbar_engine_t engine, const char *path);

/* 0.3. Agent CLI (#595): runs one command. argv_json is a JSON array of strings, the arguments after
   the program name. OK means accepted: callback is then called exactly once, on a Core thread, with
   the process exit code and the JSON document to print. The string is valid only during the callback.
   At most 16 commands are in flight; the ones above answer "busy". A command still in flight at
   request_shutdown or destroy answers "cancelled", and destroy returns only after every callback has.
   The callback must not call any beepbar_* function and must not wait for the shell's thread.
   E_INVALID_ARGUMENT (NULL or malformed UTF-8) and E_STATE (after shutdown, inside a callback) call
   nothing. Confirming an operation is not possible through this function. */
typedef void (*beepbar_cli_callback_t)(void *context, int32_t exit_code, const char *json);
int32_t beepbar_cli_execute(beepbar_engine_t engine, const char *argv_json, beepbar_cli_callback_t callback,
                            void *context);

/* 0.3. The enrolment an agent asked for (#602): the shell asks the user and brings the answer. Without a
   shell that can (both callbacks), `courses enrol` and `courses leave` answer enrolment_unavailable.
   Both callbacks run one at a time on a Core thread and call no beepbar_* function. */
/* The confirmation to show now, or NULL when there is none (answered, expired, account/site/switch changed). */
typedef void (*beepbar_enrolment_callback_t)(void *context, const char *json);
/* Opens a page of the site in the user's browser; nonzero when it was opened. */
typedef int32_t (*beepbar_open_page_callback_t)(void *context, const char *url);
/* Either callback NULL: the shell cannot ask any more. Returns once no callback is running or still to come. */
int32_t beepbar_host_set_enrolment(beepbar_engine_t engine, beepbar_enrolment_callback_t changed,
                                   beepbar_open_page_callback_t open_page, void *context);
/* Only for a press of the user on the confirmation of `id`. The first answer counts; one for a request that
   is not the one shown does nothing. key (or NULL, at most 1024 bytes) is used for this request and kept nowhere. */
int32_t beepbar_enrolment_answer(beepbar_engine_t engine, const char *id, int32_t confirmed, const char *key);

/* Host: the engine owns scheduling policy; the host owns the timer and the OS signals. */
/* The host's timer fired. E_STATE when no automatic schedule is wanted. A tick that finds an automatic
 * run going returns OK and does nothing. */
int32_t beepbar_host_tick(beepbar_engine_t engine);
/* What the host sees, in place when the call returns: send the first network report before the first
 * tick. Each argument is 0 or 1. Before a report the network is reachable and unmetered and low-power
 * mode is off. A network report can start a run that was waiting for it. */
int32_t beepbar_host_set_network(beepbar_engine_t engine, int32_t reachable, int32_t metered);
int32_t beepbar_host_set_power(beepbar_engine_t engine, int32_t low_power);

/* 0.3. The lecture recordings (#488), only for Polimi. They need the host's browser (below). `lesson_id` is the
   `id` of a lesson in COURSE, HOME or WATCHLIST; `course_id` 0 means no course. Results are in those models
   and in SETTINGS, with BEEPBAR_EVENT_RECORDINGS. */
/* On also starts the sign-in. Off forgets the Polimi session, the lists and the progress, never the Watchlist. */
int32_t beepbar_recordings_set_enabled(beepbar_engine_t engine, int32_t enabled);
int32_t beepbar_recordings_sign_in(beepbar_engine_t engine);
/* Reads lists that are old again, with `force` also the fresh ones. course_id 0: of every selected course. */
int32_t beepbar_recordings_refresh(beepbar_engine_t engine, int64_t course_id, int32_t force);
/* The course's lessons have been on screen: none of them is new any more. */
int32_t beepbar_recordings_mark_seen(beepbar_engine_t engine, int64_t course_id);
/* 0.5. A course, or with course_id 0 What's New, was opened: the file news of the last sync shown there are read.
 * TRAY.courses[].newCount stops counting that course's new files and with course_id 0 TRAY.fileNewsSeen is true,
 * until another sync result. In memory only. Without a result it does nothing. */
int32_t beepbar_news_mark_seen(beepbar_engine_t engine, int64_t course_id);
/* leaves_watchlist = 1 for the tick of the Watchlist page: done also takes the lesson off it. */
int32_t beepbar_recordings_set_done(beepbar_engine_t engine, const char *lesson_id, int32_t done, int32_t leaves_watchlist);
/* 0.5. Takes back the last tick of the lesson made with set_done(1) since the launch, and what it did to the
 * Watchlist: the progress is as before, so playback can still complete the lesson (set_done(0) is the student's
 * untick, and blocks that). Without a tick to take back it is refused as lastRejection E_NOT_FOUND. */
int32_t beepbar_recordings_undo_done(beepbar_engine_t engine, const char *lesson_id);
int32_t beepbar_recordings_set_all_done(beepbar_engine_t engine, int64_t course_id, int32_t done);
int32_t beepbar_recordings_set_watchlisted(beepbar_engine_t engine, const char *lesson_id, int64_t course_id, int32_t on);
/* `title` may be NULL. BUSY: the link is already there. */
int32_t beepbar_recordings_add_lesson(beepbar_engine_t engine, const char *link, const char *title, int64_t course_id);
/* Only a lesson that was added, with its progress. Not undoable: the host asks first. */
int32_t beepbar_recordings_delete_lesson(beepbar_engine_t engine, const char *lesson_id);
/* The lesson's page on Webex, to open it in the browser or to copy it: PLAYBACK's `link`, once it is found. */
int32_t beepbar_recordings_find_link(beepbar_engine_t engine, const char *lesson_id);
/* The page with SETTINGS' `recordings.email` and `recordings.sessionExpiresAt` has appeared: they are read, and an
   address nobody has given is asked of WeBeep, once. */
int32_t beepbar_recordings_show_account(beepbar_engine_t engine);
/* The Polimi address for the Webex sign-in. NULL or blank removes it, until the user signs out or
   switches the recordings off. INVALID_ARGUMENT: not name@mail.polimi.it or name@polimi.it. Personal data: never log it. */
int32_t beepbar_recordings_set_email(beepbar_engine_t engine, const char *email);
/* What this account has seen, its progress and places, the Watchlist and the added lessons. The files, the Polimi
   session and the address stay. Also with the recordings off. Not undoable: the host asks first. */
int32_t beepbar_recordings_forget_study_data(beepbar_engine_t engine);
/* What SETTINGS' `recordings.studyDeletionFailed` or `recordings.sessionDeletionFailed` says is still on disk is
   deleted again. Also with nobody signed in. The second is STATE while the recordings are on. */
int32_t beepbar_recordings_retry_study_deletion(beepbar_engine_t engine);
int32_t beepbar_recordings_retry_session_deletion(beepbar_engine_t engine);

/* 0.3. Playing a lesson (#488). The engine finds the stream (PLAYBACK) and keeps the place; the host plays it.
   While `phase` is `opening` or `recovering` the player waits; `browser` means that only `browserUrl`, in the
   default browser, can play it. `playback` null: the player closes. */
#define BEEPBAR_PLAYBACK_PLAYING 0  /* every few seconds: in memory only, no event */
#define BEEPBAR_PLAYBACK_PAUSED  1
#define BEEPBAR_PLAYBACK_CLOSED  2  /* the student is done with it. Not when the app quits: the engine saves the place itself */
#define BEEPBAR_PLAYBACK_CAUSE_UNKNOWN     0
#define BEEPBAR_PLAYBACK_CAUSE_RECOVERABLE 1  /* the network, HTTP 401, 403, 404, 410, 5xx */
#define BEEPBAR_PLAYBACK_CAUSE_PERMANENT   2  /* the address cannot be played at all */
#define BEEPBAR_PLAYBACK_CAUSE_STALE       3  /* Play after 10 minutes of pause or a sleep */
int32_t beepbar_playback_open(beepbar_engine_t engine, const char *lesson_id, int64_t course_id);
/* `stream_id` is the one in PLAYBACK; what is said of an earlier one is ignored, but CLOSED counts for every stream of
   the lesson. Seconds. position < 0: not known, as until the player has reached `startAt`; duration <= 0: not known. */
int32_t beepbar_playback_report(beepbar_engine_t engine, int64_t stream_id, int32_t kind, double position, double duration);
/* The player gave up. position < 0: it never started. */
int32_t beepbar_playback_failed(beepbar_engine_t engine, int64_t stream_id, int32_t cause, double position);
/* Enhanced audio, for the lesson in the player and the next ones. UNSUPPORTED: not one of SETTINGS' `enhancedAudio.kinds`. */
#define BEEPBAR_AUDIO_OFF      0
#define BEEPBAR_AUDIO_LEVELLED 1
#define BEEPBAR_AUDIO_ISOLATED 2
int32_t beepbar_playback_set_audio(beepbar_engine_t engine, int32_t kind);

/* 0.3. The host's browser for the recordings (#489). The engine says what to do; the host owns the
   browser and its thread, and reports back. Every command has a number, ascending; `text` is what it
   needs (or NULL), valid only during the callback. The callback must return at once: it hands the
   command to the browser's thread, in order, and calls no beepbar_* function. */
#define BEEPBAR_PAGE_OPEN           1  /* a new, empty browser without saved data */
#define BEEPBAR_PAGE_LOAD           2  /* text = address */
#define BEEPBAR_PAGE_STOP           3
#define BEEPBAR_PAGE_RUN            4  /* text = a JavaScript expression; answer = the string it gives, or NULL */
#define BEEPBAR_PAGE_COOKIES        5  /* answer = JSON array of cookies */
#define BEEPBAR_PAGE_SET_COOKIES    6  /* text = JSON array of cookies; answer when done */
#define BEEPBAR_PAGE_DELETE_COOKIE  7  /* text = one cookie; answer when done */
#define BEEPBAR_PAGE_SHOW           8  /* to the user, in a window */
#define BEEPBAR_PAGE_HIDE           9
#define BEEPBAR_PAGE_CLOSE         10  /* discards the browser and its data */
typedef void (*beepbar_page_callback_t)(void *context, int32_t command, uint64_t number, const char *text);
/* NULL when the host has no browser any more. Returns once no callback is running or still to come. */
int32_t beepbar_host_set_page(beepbar_engine_t engine, beepbar_page_callback_t callback, void *context);
/* In the calls below `command` is the number of the last command the browser had carried out, and `url`
   (or NULL) and `is_loading` are the browser's at that moment. What belongs to a load that has been
   replaced is dropped: a load is reported under the command it started with. `navigation` numbers the browser's main-frame loads. */
#define BEEPBAR_PAGE_LOAD_STARTED     1
#define BEEPBAR_PAGE_LOAD_REDIRECTED  2
#define BEEPBAR_PAGE_LOAD_FINISHED    3
#define BEEPBAR_PAGE_LOAD_FAILED      4  /* the network failed; not a load stopped or refused */
#define BEEPBAR_PAGE_PROCESS_ENDED    5
#define BEEPBAR_PAGE_COOKIES_CHANGED  6
#define BEEPBAR_PAGE_WINDOW_CLOSED    7  /* by the user */
int32_t beepbar_host_page_event(beepbar_engine_t engine, int32_t event, uint64_t command, uint64_t navigation,
                                const char *url, int32_t is_loading);
/* `request` is the number of the command answered. The first answer counts. */
int32_t beepbar_host_page_answer(beepbar_engine_t engine, uint64_t request, const char *text, const char *url,
                                 int32_t is_loading);
/* Whether the browser goes on: 1 yes, 0 no, negative status when it could not be asked (no). The only
   page call that waits for the engine, never for long; call it from the browser's thread. */
#define BEEPBAR_PAGE_ASK_NAVIGATION    1  /* value = 1 for the main frame */
#define BEEPBAR_PAGE_ASK_SERVER_ERROR  2  /* value = HTTP status of a main-frame response, 500 and above */
#define BEEPBAR_PAGE_ASK_NEW_WINDOW    3  /* value = 1 when the page named a frame; yes = load it here */
int32_t beepbar_host_page_decide(beepbar_engine_t engine, int32_t question, uint64_t command, const char *url,
                                 int32_t value);

/* 0.7. The study timer (#951): a countdown, a stopwatch or a Pomodoro, one session at most, with or without an
   account. All async; model STUDY_TIMER has the state. BEEPBAR_EVENT_TIMER: read it again. BEEPBAR_EVENT_TIMER_ALERT:
   a deadline passed, play `alert` once for each `alert.id`. */
#define BEEPBAR_MODEL_STUDY_TIMER     18
#define BEEPBAR_EVENT_TIMER           13
#define BEEPBAR_EVENT_TIMER_ALERT     14
#define BEEPBAR_TIMER_COUNTDOWN        0  /* minutes 1..600 */
#define BEEPBAR_TIMER_STOPWATCH        1  /* minutes 0 */
#define BEEPBAR_TIMER_POMODORO         2  /* minutes 0: the saved lengths */
/* E_BUSY while a session is running, paused or waiting: ask the user, then beepbar_timer_replace. */
int32_t beepbar_timer_start(beepbar_engine_t engine, int32_t mode, int32_t minutes);
int32_t beepbar_timer_replace(beepbar_engine_t engine, int32_t mode, int32_t minutes);
int32_t beepbar_timer_pause(beepbar_engine_t engine);
/* Also starts the study phase of a Pomodoro that waits (`awaitingStart`). */
int32_t beepbar_timer_resume(beepbar_engine_t engine);
/* Pomodoro: ends the phase now, without an alert. */
int32_t beepbar_timer_skip(beepbar_engine_t engine);
/* Cancel or reset. OK also when idle. */
int32_t beepbar_timer_stop(beepbar_engine_t engine);
/* Call after the system wakes and when its clock changes (WM_POWERBROADCAST resume, WM_TIMECHANGE). */
int32_t beepbar_timer_refresh(beepbar_engine_t engine);
/* Minutes: study 1..180, short break 1..60, long break 1..90; a long break every 2..12 study phases. */
int32_t beepbar_timer_set_pomodoro(beepbar_engine_t engine, int32_t study_minutes, int32_t short_break_minutes,
                                   int32_t long_break_minutes, int32_t long_break_every);
/* 0.9. How each recordings_set_done and recordings_undo_done ended (#918): an accepted command is not a saved one.
   {since, last, lessons:[{lessonId, serial, saved, canUndo}]}, the last outcome of each lesson. Read it again on
   BEEPBAR_EVENT_RECORDINGS. Nothing asked before `since` gets an outcome: its history is gone. */
#define BEEPBAR_MODEL_TICKS           19

#ifdef __cplusplus
}
#endif
#endif
