/* fopen is only used to probe for a file; MSVC C4996 asks for fopen_s. Scoped to this file. */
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
/* This symbol exists only in debug builds and accepts loopback only. */
extern beepbar_sync_t beepbar_test_create(const char *, const char *, const char *, int64_t, const char *, uint16_t);
/* Observer record written on a Core thread; atomics give the main thread a consistent view. */
typedef struct { int calls; int state; } observed_t;
static void observe(void *context, int32_t state) {
    observed_t *seen = (observed_t *)context;
    __atomic_store_n(&seen->state, state, __ATOMIC_RELAXED);
    __atomic_add_fetch(&seen->calls, 1, __ATOMIC_RELEASE);
}
static int calls(observed_t *seen) { return __atomic_load_n(&seen->calls, __ATOMIC_ACQUIRE); }
/* Waits for `count` callbacks; a terminal state is published before its callback starts.
   `limit` keeps each wait inside run.py's subprocess timeout, so a failure names its line. */
static int wait_calls(observed_t *seen, int count, int limit) {
    for (int i = 0; i < limit; ++i) { if (calls(seen) >= count) return 1; pause_short(); }
    return 0;
}
#define CHECK(c) do { if (!(c)) { fprintf(stderr, "check failed at line %d: %s\n", __LINE__, #c); return 1; } } while (0)
int main(int argc, char **argv) {
    CHECK(argc == 5 || argc == 6);
    uint16_t port = (uint16_t)atoi(argv[1]);
    /* A shell built against this header must refuse a DLL with another version. */
    CHECK(beepbar_abi_version() == BEEPBAR_ABI_VERSION);
    observed_t first_seen = {0, -1}, replaced = {0, -1}, second_seen = {0, -1};
    CHECK(beepbar_sync_create("relative", argv[3], "fixture", 1, "course") == NULL);
    CHECK(beepbar_sync_create(argv[2], argv[3], "", 1, "course") == NULL);
    CHECK(beepbar_sync_create(argv[2], argv[3], "fixture", 1, "../escape") == NULL);
    beepbar_sync_t first = beepbar_test_create(argv[2], argv[3], "fixture", 1, "course", port);
    beepbar_sync_t second = beepbar_test_create(argv[2], argv[3], "fixture", 1, "course", port);
    CHECK(first && second);
    CHECK(beepbar_sync_state(first) == BEEPBAR_IDLE);
    /* Null handles and observers are ignored rather than crashing the shell. */
    beepbar_sync_set_observer(NULL, observe, &first_seen);
    beepbar_sync_set_observer(first, observe, &first_seen);
    CHECK(beepbar_sync_start(first) == 1);
    int destroy_mode = argc == 6 && strcmp(argv[5], "destroy") == 0;
    if (argc == 6 && strcmp(argv[5], "cancel-read") != 0 && !destroy_mode) {
        /* Network refusals notify the observer with FAILED, the state already visible. */
        CHECK(wait_calls(&first_seen, 1, 500));
        CHECK(__atomic_load_n(&first_seen.state, __ATOMIC_RELAXED) == BEEPBAR_FAILED);
        CHECK(beepbar_sync_state(first) == BEEPBAR_FAILED);
        beepbar_sync_destroy(first);
        beepbar_sync_destroy(second);
        return 0;
    }
    CHECK(beepbar_sync_start(second) == 0);
    int seen = 0;
    for (int i = 0; i < 1000; ++i) {
        FILE *file = fopen(argv[4], "rb");
        if (file) { fclose(file); seen = 1; break; }
        if (beepbar_sync_state(first) != BEEPBAR_RUNNING) break;
        pause_short();
    }
    CHECK(seen);
    CHECK(beepbar_sync_state(first) == BEEPBAR_RUNNING);
    CHECK(calls(&first_seen) == 0);
    if (destroy_mode) {
        /* Destroying a running handle cancels the run but must not notify: the shell may
           free the observer context as soon as destroy returns. */
        beepbar_sync_destroy(first);
        for (int i = 0; i < 30; ++i) pause_short();
        CHECK(calls(&first_seen) == 0);
        beepbar_sync_destroy(second);
        return 0;
    }
    beepbar_sync_cancel(first);
    /* Wait on the observer, not on polling: the shell learns the end without a timer. */
    CHECK(wait_calls(&first_seen, 1, 1000));
    CHECK(__atomic_load_n(&first_seen.state, __ATOMIC_RELAXED) == BEEPBAR_CANCELLED);
    CHECK(beepbar_sync_state(first) == BEEPBAR_CANCELLED);
    beepbar_sync_destroy(first);
    CHECK(calls(&first_seen) == 1);
    if (argc == 6) { beepbar_sync_destroy(second); return 0; }
    /* Replacing an observer retires the old one; clearing it stops notifications. */
    beepbar_sync_set_observer(second, observe, &replaced);
    beepbar_sync_set_observer(second, observe, &second_seen);
    CHECK(beepbar_sync_start(second) == 1);
    CHECK(wait_calls(&second_seen, 1, 1000));
    CHECK(__atomic_load_n(&second_seen.state, __ATOMIC_RELAXED) == BEEPBAR_UNSUPPORTED_FILESYSTEM);
    CHECK(beepbar_sync_state(second) == BEEPBAR_UNSUPPORTED_FILESYSTEM);
    CHECK(calls(&replaced) == 0);
    beepbar_sync_set_observer(second, NULL, NULL);
    CHECK(beepbar_sync_start(second) == 1);
    for (int i = 0; i < 1000 && beepbar_sync_state(second) == BEEPBAR_RUNNING; ++i) pause_short();
    CHECK(beepbar_sync_state(second) == BEEPBAR_UNSUPPORTED_FILESYSTEM);
    /* set_observer returned before the run ended, so no callback may follow; allow time for one. */
    for (int i = 0; i < 20; ++i) pause_short();
    CHECK(calls(&second_seen) == 1);
    beepbar_sync_destroy(second);
    return 0;
}
