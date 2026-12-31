/* 0.2 engine lifecycle smoke (#463 slice 1). Usage: engine-smoke <appDataDir> <logDir>.
   The table below takes the address of every 0.2 export, so a missing export fails at link time.
   On Windows the engine is created and driven. Elsewhere create must return E_UNSUPPORTED, never a
   silent NULL. The engine's observer is the only callback path, so waits are on that observer. */
#ifdef _WIN32
#define _CRT_SECURE_NO_WARNINGS
#endif
#include "BeepbarHeadless.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#include <windows.h>
static void pause_short(void) { Sleep(10); }
#else
#include <time.h>
static void pause_short(void) { struct timespec delay = {0, 10000000}; nanosleep(&delay, NULL); }
#endif

#define CHECK(c) do { if (!(c)) { fprintf(stderr, "check failed at line %d: %s\n", __LINE__, #c); return 1; } } while (0)

/* Written on the engine's delivery context; atomics give this thread a consistent view. */
typedef struct {
    beepbar_engine_t engine;
    int calls;
    int32_t last_event;
    /* What the calls made from inside the callback returned. */
    int32_t read_status, set_status;
    int read_left_null;
} seen_t;
static void on_event(void *context, int32_t event, uint64_t generation) {
    seen_t *seen = (seen_t *)context;
    (void)generation;
    seen->calls += 1;
    /* Reentrant calls: refused, and destroy is ignored. main() checks that the engine survived. */
    char unset = 0;
    char *json = &unset;
    seen->read_status = beepbar_engine_read(seen->engine, BEEPBAR_MODEL_SETTINGS, 0, &json);
    seen->read_left_null = json == NULL;
    seen->set_status = beepbar_engine_set_observer(seen->engine, NULL, NULL);
    beepbar_engine_destroy(seen->engine);
    /* Published last: the release pairs with the acquire in wait_for_event. */
    __atomic_store_n(&seen->last_event, event, __ATOMIC_RELEASE);
}

/* Bounded wait on the observer for one event id; a failure names its line in CHECK. */
static int wait_for_event(seen_t *seen, int32_t event) {
    for (int i = 0; i < 1000; ++i) {
        if (__atomic_load_n(&seen->last_event, __ATOMIC_ACQUIRE) == event) return 1;
        pause_short();
    }
    return 0;
}

/* One agent CLI command: what its callback received. */
typedef struct {
    int calls;
    int32_t exit_code;
    char json[512];
} reply_t;
static void on_reply(void *context, int32_t exit_code, const char *json) {
    reply_t *reply = (reply_t *)context;
    reply->exit_code = exit_code;
    strncpy(reply->json, json, sizeof(reply->json) - 1);
    __atomic_add_fetch(&reply->calls, 1, __ATOMIC_RELEASE);
}
static int wait_for_reply(reply_t *reply) {
    for (int i = 0; i < 1000; ++i) {
        if (__atomic_load_n(&reply->calls, __ATOMIC_ACQUIRE) == 1) return 1;
        pause_short();
    }
    return 0;
}

static void on_page(void *context, int32_t command, uint64_t number, const char *text) {
    (void)command; (void)number; (void)text;
    __atomic_add_fetch((int *)context, 1, __ATOMIC_RELEASE);
}

static void on_enrolment(void *context, const char *json) {
    (void)json;
    __atomic_add_fetch((int *)context, 1, __ATOMIC_RELEASE);
}
static int32_t on_open_page(void *context, const char *url) {
    (void)url;
    __atomic_add_fetch((int *)context, 1, __ATOMIC_RELEASE);
    return 0;
}

/* Link-time table: every 0.2 export is referenced, so a missing one fails the build. */
static void *const exported[] = {
    (void *)beepbar_cli_execute, (void *)beepbar_settings_set_agent_access,
    (void *)beepbar_settings_set_agent_downloads,
    (void *)beepbar_engine_create, (void *)beepbar_engine_destroy, (void *)beepbar_engine_set_observer,
    (void *)beepbar_engine_request_shutdown, (void *)beepbar_engine_read, (void *)beepbar_string_free,
    (void *)beepbar_account_complete_login, (void *)beepbar_account_complete_login_with_cookies, (void *)beepbar_account_sign_out, (void *)beepbar_account_verify, (void *)beepbar_root_set,
    (void *)beepbar_course_refresh, (void *)beepbar_course_set_enabled, (void *)beepbar_course_rename_folder,
    (void *)beepbar_course_set_color, (void *)beepbar_course_reset_colors, (void *)beepbar_course_set_list_visible,
    (void *)beepbar_course_load_image, (void *)beepbar_course_take_image,
    (void *)beepbar_course_show_files, (void *)beepbar_home_show, (void *)beepbar_file_rename,
    (void *)beepbar_file_move, (void *)beepbar_file_trash, (void *)beepbar_file_download_again, (void *)beepbar_file_undo,
    (void *)beepbar_file_excluded_update_shown,
    (void *)beepbar_organize_open, (void *)beepbar_organize_preview, (void *)beepbar_organize_back,
    (void *)beepbar_organize_apply, (void *)beepbar_organize_close,
    (void *)beepbar_module_folders_open, (void *)beepbar_module_folders_preview, (void *)beepbar_module_folders_apply,
    (void *)beepbar_module_folders_delete_rule, (void *)beepbar_module_folders_close,
    (void *)beepbar_recordings_set_enabled, (void *)beepbar_recordings_sign_in, (void *)beepbar_recordings_refresh,
    (void *)beepbar_recordings_mark_seen, (void *)beepbar_recordings_set_done, (void *)beepbar_recordings_set_all_done,
    (void *)beepbar_recordings_undo_done, (void *)beepbar_news_mark_seen,
    (void *)beepbar_timer_start, (void *)beepbar_timer_replace, (void *)beepbar_timer_pause,
    (void *)beepbar_timer_resume, (void *)beepbar_timer_skip, (void *)beepbar_timer_stop,
    (void *)beepbar_timer_refresh, (void *)beepbar_timer_set_pomodoro,
    (void *)beepbar_recordings_set_watchlisted, (void *)beepbar_recordings_add_lesson, (void *)beepbar_recordings_delete_lesson, (void *)beepbar_recordings_find_link,
    (void *)beepbar_recordings_show_account, (void *)beepbar_recordings_set_email, (void *)beepbar_recordings_forget_study_data,
    (void *)beepbar_recordings_retry_study_deletion, (void *)beepbar_recordings_retry_session_deletion,
    (void *)beepbar_playback_open, (void *)beepbar_playback_report, (void *)beepbar_playback_failed, (void *)beepbar_playback_set_audio,
    (void *)beepbar_engine_sync_start, (void *)beepbar_engine_sync_cancel,
    (void *)beepbar_engine_notifications_ack, (void *)beepbar_choice_resolve,
    (void *)beepbar_recovery_retry, (void *)beepbar_recovery_abandon_moves, (void *)beepbar_root_confirm,
    (void *)beepbar_settings_set_language, (void *)beepbar_settings_set_auto_sync_enabled,
    (void *)beepbar_settings_set_auto_sync_interval, (void *)beepbar_settings_set_data_saver,
    (void *)beepbar_settings_set_notifications_enabled, (void *)beepbar_settings_set_moodle_site,
    (void *)beepbar_settings_set_onboarding_completed,
    (void *)beepbar_host_tick, (void *)beepbar_host_set_network, (void *)beepbar_host_set_power,
    (void *)beepbar_host_set_page, (void *)beepbar_host_page_event, (void *)beepbar_host_page_answer,
    (void *)beepbar_host_page_decide,
    (void *)beepbar_host_set_enrolment, (void *)beepbar_enrolment_answer,
};

/* Copies a path into a JSON string literal: backslash and quote are escaped. Returns 0 on overflow. */
static int escape_path(char *out, size_t cap, const char *in) {
    size_t n = 0;
    for (; *in; ++in) {
        size_t need = (*in == '\\' || *in == '"') ? 2 : 1;
        if (n + need + 1 > cap) return 0;
        if (need == 2) out[n++] = '\\';
        out[n++] = *in;
    }
    out[n] = '\0';
    return 1;
}

int main(int argc, char **argv) {
    CHECK(argc == 3);
    CHECK(exported[0] != NULL);
    /* 0.9 = (0 << 16) | 9, and the shell and DLL agree. */
    CHECK(beepbar_abi_version() == BEEPBAR_ABI_VERSION);
    CHECK(BEEPBAR_ABI_VERSION == ((0u << 16) | 9u));

    /* Config rejections are portable: they come before any platform work. */
    int32_t status = -999;
    CHECK(beepbar_engine_create(NULL, &status) == NULL && status == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_engine_create("{", &status) == NULL && status == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_engine_create("{\"appDataDir\":\"C:/a\"}", &status) == NULL && status == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_engine_create("{\"schemaVersion\":2,\"appDataDir\":\"C:/a\",\"logDir\":\"C:/b\","
                                "\"language\":\"it\",\"channel\":\"stable\"}", &status) == NULL
          && status == BEEPBAR_E_UNSUPPORTED);

    char app[1024], logs[1024], config[4200];
    CHECK(escape_path(app, sizeof app, argv[1]) && escape_path(logs, sizeof logs, argv[2]));
    CHECK(snprintf(config, sizeof config,
                   "{\"schemaVersion\":1,\"appDataDir\":\"%s\",\"logDir\":\"%s\",\"language\":\"it\",\"channel\":\"stable\"}",
                   app, logs) < (int)sizeof config);

    beepbar_engine_t engine = beepbar_engine_create(config, &status);
#ifndef _WIN32
    /* Not built outside Windows: explicit E_UNSUPPORTED, and NULL handles are still rejected. */
    CHECK(engine == NULL && status == BEEPBAR_E_UNSUPPORTED);
    CHECK(beepbar_engine_set_observer(NULL, NULL, NULL) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_engine_request_shutdown(NULL) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_account_sign_out(NULL) == BEEPBAR_E_INVALID_ARGUMENT);
    beepbar_engine_destroy(NULL);
    beepbar_string_free(NULL);
    return 0;
#else
    CHECK(engine != NULL && status == BEEPBAR_OK);
    /* One live engine per process. */
    CHECK(beepbar_engine_create(config, &status) == NULL && status == BEEPBAR_E_BUSY);

    seen_t replaced = {0};
    seen_t seen = {0};
    replaced.engine = seen.engine = engine;
    CHECK(beepbar_engine_set_observer(NULL, on_event, &seen) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_engine_set_observer(engine, on_event, &replaced) == BEEPBAR_OK);
    CHECK(beepbar_engine_set_observer(engine, on_event, &seen) == BEEPBAR_OK);

    /* Reads: the checks run in the contract's order. */
    char *json = NULL;
    CHECK(beepbar_engine_read(engine, BEEPBAR_MODEL_SETTINGS, 0, NULL) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_engine_read(engine, 99, 0, &json) == BEEPBAR_E_NOT_FOUND && json == NULL);
    CHECK(beepbar_engine_read(engine, BEEPBAR_MODEL_COURSE, 0, &json) == BEEPBAR_E_INVALID_ARGUMENT && json == NULL);
    CHECK(beepbar_engine_read(engine, BEEPBAR_MODEL_COURSE, 1, &json) == BEEPBAR_E_NOT_FOUND && json == NULL);
    const int32_t presentation[] = {BEEPBAR_MODEL_HOME, BEEPBAR_MODEL_NEWS, BEEPBAR_MODEL_TRAY, BEEPBAR_MODEL_TOUR, BEEPBAR_MODEL_SITES};
    for (size_t i = 0; i < sizeof presentation / sizeof presentation[0]; ++i) {
        CHECK(beepbar_engine_read(engine, presentation[i], 0, &json) == BEEPBAR_OK && json != NULL);
        CHECK(strstr(json, "\"schemaVersion\":1") != NULL);
        beepbar_string_free(json);
    }
    CHECK(beepbar_engine_read(engine, BEEPBAR_MODEL_SETTINGS, 0, &json) == BEEPBAR_OK && json != NULL);
    CHECK(strstr(json, "\"schemaVersion\":1") != NULL && strstr(json, "\"language\":\"it\"") != NULL);
    beepbar_string_free(json);
    beepbar_string_free(NULL);

    /* Account: nothing stored, so the model says so and signing out changes nothing. */
    CHECK(beepbar_engine_read(engine, BEEPBAR_MODEL_ACCOUNT, 0, &json) == BEEPBAR_OK && json != NULL);
    CHECK(strstr(json, "\"state\":\"notConnected\"") != NULL);
    beepbar_string_free(json);
    CHECK(beepbar_account_complete_login(engine, NULL) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_account_complete_login_with_cookies(engine, NULL, "[]") == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_account_complete_login_with_cookies(engine, "moodlemobile://token=", "{") == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_account_sign_out(engine) == BEEPBAR_OK);
    CHECK(beepbar_account_verify(NULL) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_account_verify(engine) == BEEPBAR_E_NOT_SIGNED_IN);

    /* Courses and root: argument and account checks come before any work. */
    CHECK(beepbar_engine_read(engine, BEEPBAR_MODEL_COURSES, 0, &json) == BEEPBAR_OK && json != NULL);
    CHECK(strstr(json, "\"courses\":[]") != NULL);
    beepbar_string_free(json);
    CHECK(beepbar_root_set(engine, "relative") == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_course_refresh(engine) == BEEPBAR_E_NOT_SIGNED_IN);
    CHECK(beepbar_course_set_enabled(engine, 1, 2) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_course_set_enabled(engine, 1, 1) == BEEPBAR_E_NOT_SIGNED_IN);
    CHECK(beepbar_course_rename_folder(engine, 1, "..") == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_course_set_list_visible(engine, 2) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_course_set_color(engine, 1, 10) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_course_set_color(engine, 1, 9) == BEEPBAR_E_NOT_SIGNED_IN);
    CHECK(beepbar_course_reset_colors(engine) == BEEPBAR_E_NOT_SIGNED_IN);
    CHECK(beepbar_course_load_image(engine, 0) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_course_load_image(engine, 1) == BEEPBAR_E_NOT_SIGNED_IN);
    {
        void *bytes = engine;
        int64_t count = 1;
        CHECK(beepbar_course_take_image(engine, 1, &bytes, &count) == BEEPBAR_E_NOT_FOUND && bytes == NULL && count == 0);
        CHECK(beepbar_course_take_image(engine, 1, NULL, &count) == BEEPBAR_E_INVALID_ARGUMENT);
    }

    /* Files: supported here (the store is wired), and refused without an account. No page to leave is OK. */
    CHECK(beepbar_course_show_files(engine, -1) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_course_show_files(engine, 1) == BEEPBAR_E_NOT_SIGNED_IN);
    CHECK(beepbar_course_show_files(engine, 0) == BEEPBAR_OK);
    CHECK(beepbar_home_show(engine, 2) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_home_show(engine, 1) == BEEPBAR_OK);
    CHECK(beepbar_home_show(engine, 0) == BEEPBAR_OK);
    CHECK(beepbar_file_rename(engine, 1, "id", "a.pdf", 2) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_file_rename(engine, 1, "id", "a.pdf", 0) == BEEPBAR_E_NOT_SIGNED_IN);
    CHECK(beepbar_file_move(engine, 1, "id", NULL) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_file_trash(engine, 1, NULL) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_file_download_again(engine, 1, "id") == BEEPBAR_E_NOT_SIGNED_IN);
    CHECK(beepbar_file_undo(engine) == BEEPBAR_E_NOT_SIGNED_IN);
    CHECK(beepbar_file_excluded_update_shown(engine, NULL, "v1") == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_file_excluded_update_shown(engine, "id", NULL) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_file_excluded_update_shown(engine, "id", "v1") == BEEPBAR_OK);

    /* Organize: supported here (the folders are wired), refused without an account, and no sheet is open. */
    CHECK(beepbar_organize_open(engine, 1, 2) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_organize_open(engine, 1, 0) == BEEPBAR_E_NOT_SIGNED_IN);
    CHECK(beepbar_organize_preview(engine, 3, 1) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_organize_preview(engine, BEEPBAR_LAYOUT_WEEK, 1) == BEEPBAR_E_STATE);
    CHECK(beepbar_organize_back(engine) == BEEPBAR_E_STATE);
    CHECK(beepbar_organize_apply(engine, 0) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_organize_apply(engine, 1) == BEEPBAR_E_STATE);
    CHECK(beepbar_organize_close(engine) == BEEPBAR_E_STATE);
    CHECK(beepbar_engine_read(engine, BEEPBAR_MODEL_ORGANIZE, 0, &json) == BEEPBAR_OK && json != NULL);
    CHECK(strstr(json, "\"sheet\":null") != NULL);
    beepbar_string_free(json);

    /* Module folders: the same. */
    /* The recordings (#488): argument, then account. */
    CHECK(beepbar_recordings_set_enabled(engine, 2) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_recordings_set_enabled(engine, 1) == BEEPBAR_E_NOT_SIGNED_IN);
    CHECK(beepbar_recordings_sign_in(engine) == BEEPBAR_E_NOT_SIGNED_IN);
    CHECK(beepbar_recordings_refresh(engine, -1, 0) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_recordings_refresh(engine, 0, 0) == BEEPBAR_E_NOT_SIGNED_IN);
    CHECK(beepbar_recordings_mark_seen(engine, 0) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_recordings_set_done(engine, NULL, 1, 0) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_recordings_set_done(engine, "x", 1, 0) == BEEPBAR_E_NOT_SIGNED_IN);
    CHECK(beepbar_recordings_set_all_done(engine, 1, 3) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_recordings_undo_done(engine, NULL) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_recordings_undo_done(engine, "x") == BEEPBAR_E_NOT_SIGNED_IN);
    CHECK(beepbar_news_mark_seen(engine, -1) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_news_mark_seen(engine, 0) == BEEPBAR_OK);
    /* The study timer works signed out. A stop when idle is OK. */
    CHECK(beepbar_timer_start(engine, 9, 0) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_timer_start(engine, BEEPBAR_TIMER_COUNTDOWN, 601) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_timer_pause(engine) == BEEPBAR_E_STATE);
    CHECK(beepbar_timer_set_pomodoro(engine, 25, 5, 15, 1) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_timer_stop(engine) == BEEPBAR_OK);
    CHECK(beepbar_recordings_set_watchlisted(engine, "x", -1, 1) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_recordings_add_lesson(engine, NULL, NULL, 0) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_recordings_delete_lesson(engine, "x") == BEEPBAR_E_NOT_SIGNED_IN);
    CHECK(beepbar_recordings_find_link(engine, "x") == BEEPBAR_E_NOT_SIGNED_IN);
    CHECK(beepbar_recordings_show_account(engine) == BEEPBAR_E_NOT_SIGNED_IN);
    CHECK(beepbar_recordings_set_email(engine, "name@example.com") == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_recordings_set_email(engine, NULL) == BEEPBAR_E_NOT_SIGNED_IN);
    CHECK(beepbar_recordings_forget_study_data(engine) == BEEPBAR_E_NOT_SIGNED_IN);
    CHECK(beepbar_recordings_retry_study_deletion(NULL) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_recordings_retry_session_deletion(NULL) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_playback_open(engine, NULL, 0) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_playback_open(engine, "x", 0) == BEEPBAR_E_NOT_SIGNED_IN);
    CHECK(beepbar_playback_report(engine, 1, 9, 0, 0) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_playback_set_audio(engine, 3) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_playback_failed(engine, 0, 0, -1) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_engine_read(engine, BEEPBAR_MODEL_PLAYBACK, 0, &json) == BEEPBAR_OK && json != NULL);
    CHECK(strstr(json, "\"playback\":null") != NULL);
    beepbar_string_free(json);
    json = NULL;
    CHECK(beepbar_engine_read(engine, BEEPBAR_MODEL_WATCHLIST, 0, &json) == BEEPBAR_OK && json != NULL);
    beepbar_string_free(json);
    json = NULL;
    CHECK(beepbar_module_folders_open(engine, 0) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_module_folders_open(engine, 1) == BEEPBAR_E_NOT_SIGNED_IN);
    CHECK(beepbar_module_folders_preview(engine, 1, " ") == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_module_folders_preview(engine, 1, NULL) == BEEPBAR_E_STATE);
    CHECK(beepbar_module_folders_apply(engine, "1") == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_module_folders_delete_rule(engine, 1) == BEEPBAR_E_STATE);
    CHECK(beepbar_module_folders_close(engine) == BEEPBAR_E_STATE);
    CHECK(beepbar_engine_read(engine, BEEPBAR_MODEL_MODULE_FOLDERS, 0, &json) == BEEPBAR_OK && json != NULL);
    CHECK(strstr(json, "\"sheet\":null") != NULL);
    beepbar_string_free(json);

    /* Sync runs: none can start without an account, and cancelling nothing is OK. */
    CHECK(beepbar_engine_read(engine, BEEPBAR_MODEL_SYNC_STATUS, 0, &json) == BEEPBAR_OK && json != NULL);
    CHECK(strstr(json, "\"phase\":\"loginRequired\"") != NULL);
    beepbar_string_free(json);
    CHECK(beepbar_engine_sync_start(engine, 2, 0) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_engine_sync_start(engine, BEEPBAR_SCOPE_ALL, 0) == BEEPBAR_E_NOT_SIGNED_IN);
    CHECK(beepbar_engine_sync_cancel(engine) == BEEPBAR_OK);

    /* Notifications: nothing is pending on a new data directory, so no id above 0 can be acknowledged. */
    CHECK(beepbar_engine_read(engine, BEEPBAR_MODEL_NOTIFICATIONS, 0, &json) == BEEPBAR_OK && json != NULL);
    CHECK(strstr(json, "\"lastId\":0") != NULL && strstr(json, "\"items\":[]") != NULL);
    beepbar_string_free(json);
    CHECK(beepbar_engine_notifications_ack(NULL, 0) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_engine_notifications_ack(engine, -1) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_engine_notifications_ack(engine, 1) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_engine_notifications_ack(engine, 0) == BEEPBAR_OK);

    /* Settings: arguments are checked before anything is queued. */
    CHECK(beepbar_settings_set_data_saver(engine, 2) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_settings_set_auto_sync_interval(engine, 45) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_settings_set_language(engine, "fr") == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_settings_set_moodle_site(engine, "nowhere") == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_settings_set_data_saver(engine, 0) == BEEPBAR_OK); /* already off: no SETTINGS event before SHUTDOWN_READY */

    /* Choices, recovery and the folder's question: nothing waits here. */
    CHECK(beepbar_choice_resolve(engine, NULL, 0) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_choice_resolve(engine, "none", 0) == BEEPBAR_E_NOT_SIGNED_IN);
    CHECK(beepbar_recovery_retry(engine) == BEEPBAR_E_STATE);
    CHECK(beepbar_recovery_abandon_moves(engine) == BEEPBAR_E_STATE);
    CHECK(beepbar_root_confirm(engine, 0) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_root_confirm(engine, 1) == BEEPBAR_E_STATE);
    CHECK(beepbar_engine_read(engine, BEEPBAR_MODEL_PENDING_CHOICES, 0, &json) == BEEPBAR_OK && json != NULL);
    beepbar_string_free(json);
    CHECK(beepbar_engine_read(engine, BEEPBAR_MODEL_ROOT, 0, &json) == BEEPBAR_OK && json != NULL);
    CHECK(strstr(json, "\"state\":\"noRoot\"") != NULL && strstr(json, "\"prompt\":null") != NULL);
    beepbar_string_free(json);

    /* Host reports. No account or folder here, so no schedule is wanted and a tick is refused. */
    CHECK(beepbar_host_tick(NULL) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_host_tick(engine) == BEEPBAR_E_STATE);
    CHECK(beepbar_host_set_network(engine, 2, 0) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_host_set_network(engine, 1, 1) == BEEPBAR_OK);
    CHECK(beepbar_host_set_power(engine, -1) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_host_set_power(engine, 1) == BEEPBAR_OK);

    /* Clean shutdown: accepted once, then E_STATE; SHUTDOWN_READY is the last event; reads keep working. */
    CHECK(beepbar_engine_request_shutdown(engine) == BEEPBAR_OK);
    CHECK(beepbar_engine_request_shutdown(engine) == BEEPBAR_E_STATE);
    CHECK(beepbar_account_sign_out(engine) == BEEPBAR_E_STATE);
    CHECK(beepbar_engine_notifications_ack(engine, 0) == BEEPBAR_E_STATE);
    int late = 0;
    CHECK(beepbar_host_set_enrolment(engine, on_enrolment, on_open_page, &late) == BEEPBAR_E_STATE);
    CHECK(beepbar_enrolment_answer(engine, "6F9619FF-8B86-D011-B42D-00C04FC964FF", 1, NULL) == BEEPBAR_E_STATE);
    CHECK(late == 0);
    CHECK(wait_for_event(&seen, BEEPBAR_EVENT_SHUTDOWN_READY));
    /* Returns only once the callback has returned, so its results are complete. */
    CHECK(beepbar_engine_set_observer(engine, NULL, NULL) == BEEPBAR_OK);
    CHECK(replaced.calls == 0 && seen.calls == 1);
    CHECK(seen.read_status == BEEPBAR_E_STATE && seen.read_left_null);
    CHECK(seen.set_status == BEEPBAR_E_STATE);
    /* The destroy made inside the callback did nothing: the engine still holds the slot and reads. */
    CHECK(beepbar_engine_create(config, &status) == NULL && status == BEEPBAR_E_BUSY);
    CHECK(beepbar_engine_read(engine, BEEPBAR_MODEL_SETTINGS, 0, &json) == BEEPBAR_OK);
    beepbar_string_free(json);
    beepbar_engine_destroy(engine);

    /* The slot frees once the destroyed engine is really gone; until then create says E_BUSY. */
    beepbar_engine_t again = NULL;
    for (int i = 0; i < 1000; ++i) {
        again = beepbar_engine_create(config, &status);
        if (again != NULL || status != BEEPBAR_E_BUSY) break;
        pause_short();
    }
    CHECK(again != NULL && status == BEEPBAR_OK);
    /* Agent CLI: off until the typed setter turns it on; arguments are checked before any callback. */
    reply_t off = {0}, unknown = {0}, signed_out = {0};
    CHECK(beepbar_cli_execute(again, NULL, on_reply, &off) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_cli_execute(again, "[]", NULL, NULL) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_cli_execute(again, "[\"courses\",\"search\",\"a\"]", on_reply, &off) == BEEPBAR_OK);
    CHECK(wait_for_reply(&off));
    CHECK(off.exit_code == 1 && strstr(off.json, "\"agent_access_disabled\"") != NULL);
    CHECK(beepbar_settings_set_agent_downloads(NULL, NULL) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_settings_set_agent_downloads(again, "relative") == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_settings_set_agent_downloads(again, "\xff") == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_settings_set_agent_downloads(again, "C:\\agent-smoke") == BEEPBAR_OK);
    int moved = 0;
    for (int i = 0; i < 1000 && !moved; ++i) {
        CHECK(beepbar_engine_read(again, BEEPBAR_MODEL_SETTINGS, 0, &json) == BEEPBAR_OK);
        moved = strstr(json, "\"agentDownloadsDir\":\"C:\\\\agent-smoke\"") != NULL;
        beepbar_string_free(json);
        if (!moved) pause_short();
    }
    CHECK(moved);
    CHECK(beepbar_settings_set_agent_downloads(again, NULL) == BEEPBAR_OK);
    CHECK(beepbar_settings_set_agent_access(again, 2) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_settings_set_agent_access(again, 1) == BEEPBAR_OK);
    int allowed = 0;
    for (int i = 0; i < 1000 && !allowed; ++i) {
        CHECK(beepbar_engine_read(again, BEEPBAR_MODEL_SETTINGS, 0, &json) == BEEPBAR_OK);
        allowed = strstr(json, "\"agentAccess\":true") != NULL;
        beepbar_string_free(json);
        if (!allowed) pause_short();
    }
    CHECK(allowed);
    CHECK(beepbar_cli_execute(again, "[\"settings\",\"set\",\"agent-access\",\"false\"]", on_reply, &unknown) == BEEPBAR_OK);
    CHECK(wait_for_reply(&unknown));
    CHECK(unknown.exit_code == 2 && strstr(unknown.json, "\"invalid_arguments\"") != NULL);
    CHECK(beepbar_cli_execute(again, "[\"courses\",\"search\",\"a\"]", on_reply, &signed_out) == BEEPBAR_OK);
    CHECK(wait_for_reply(&signed_out));
    CHECK(signed_out.exit_code == 1 && strstr(signed_out.json, "\"sign_in_expired\"") != NULL);

    /* Confirming an enrolment: only with a shell that can ask. Nobody is signed in, so nothing is pending. */
    const char *some_id = "6F9619FF-8B86-D011-B42D-00C04FC964FF";
    int asked = 0;
    reply_t no_shell = {0}, with_shell = {0}, half_shell = {0};
    CHECK(beepbar_cli_execute(again, "[\"courses\",\"enrol\",\"3\"]", on_reply, &no_shell) == BEEPBAR_OK);
    CHECK(wait_for_reply(&no_shell));
    CHECK(no_shell.exit_code == 1 && strstr(no_shell.json, "\"enrolment_unavailable\"") != NULL);
    CHECK(beepbar_host_set_enrolment(NULL, on_enrolment, on_open_page, &asked) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_host_set_enrolment(again, on_enrolment, on_open_page, &asked) == BEEPBAR_OK);
    CHECK(beepbar_cli_execute(again, "[\"courses\",\"enrol\",\"3\"]", on_reply, &with_shell) == BEEPBAR_OK);
    CHECK(wait_for_reply(&with_shell));
    CHECK(with_shell.exit_code == 1 && strstr(with_shell.json, "\"sign_in_expired\"") != NULL);
    CHECK(beepbar_enrolment_answer(NULL, some_id, 1, NULL) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_enrolment_answer(again, NULL, 1, NULL) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_enrolment_answer(again, "not-an-id", 1, NULL) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_enrolment_answer(again, some_id, 1, "\xff") == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_enrolment_answer(again, some_id, 1, "key") == BEEPBAR_OK);
    CHECK(beepbar_host_set_enrolment(again, on_enrolment, NULL, &asked) == BEEPBAR_OK);
    CHECK(beepbar_cli_execute(again, "[\"courses\",\"leave\",\"3\"]", on_reply, &half_shell) == BEEPBAR_OK);
    CHECK(wait_for_reply(&half_shell));
    CHECK(half_shell.exit_code == 1 && strstr(half_shell.json, "\"enrolment_unavailable\"") != NULL);
    CHECK(beepbar_host_set_enrolment(again, NULL, NULL, NULL) == BEEPBAR_OK);
    CHECK(asked == 0);
    CHECK(beepbar_settings_set_agent_access(again, 0) == BEEPBAR_OK);

    /* The host's browser: arguments are checked, and without a page the answer is no. */
    int commands = 0;
    CHECK(beepbar_host_set_page(NULL, on_page, &commands) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_host_set_page(again, on_page, &commands) == BEEPBAR_OK);
    CHECK(beepbar_host_page_decide(again, BEEPBAR_PAGE_ASK_NAVIGATION, 1, "https://example.com/", 1) == 0);
    CHECK(beepbar_host_page_decide(again, BEEPBAR_PAGE_ASK_NAVIGATION, 1, NULL, 1) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_host_page_decide(again, 4, 1, "https://example.com/", 1) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_host_page_event(again, BEEPBAR_PAGE_COOKIES_CHANGED, 1, 0, NULL, 0) == BEEPBAR_OK);
    CHECK(beepbar_host_page_event(again, 8, 1, 0, NULL, 0) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_host_page_answer(again, 1, NULL, NULL, 2) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_host_page_answer(again, 1, "\xff", NULL, 0) == BEEPBAR_E_INVALID_ARGUMENT);
    CHECK(beepbar_host_page_answer(again, 1, "[]", NULL, 0) == BEEPBAR_OK);
    CHECK(beepbar_host_set_page(again, NULL, NULL) == BEEPBAR_OK);
    CHECK(commands == 0);

    /* destroy returns only after the callback of a command in flight: answered or cancelled, once. */
    reply_t last = {0};
    CHECK(beepbar_cli_execute(again, "[\"operations\"]", on_reply, &last) == BEEPBAR_OK);
    beepbar_engine_destroy(again);
    CHECK(__atomic_load_n(&last.calls, __ATOMIC_ACQUIRE) == 1);
    return 0;
#endif
}
