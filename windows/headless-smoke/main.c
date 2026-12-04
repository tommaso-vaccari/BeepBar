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
#define CHECK(c) do { if (!(c)) { fprintf(stderr, "check failed at line %d: %s\n", __LINE__, #c); return 1; } } while (0)
int main(int argc, char **argv) {
    CHECK(argc == 5 || argc == 6);
    uint16_t port = (uint16_t)atoi(argv[1]);
    CHECK(beepbar_sync_create("relative", argv[3], "fixture", 1, "course") == NULL);
    CHECK(beepbar_sync_create(argv[2], argv[3], "", 1, "course") == NULL);
    CHECK(beepbar_sync_create(argv[2], argv[3], "fixture", 1, "../escape") == NULL);
    beepbar_sync_t first = beepbar_test_create(argv[2], argv[3], "fixture", 1, "course", port);
    beepbar_sync_t second = beepbar_test_create(argv[2], argv[3], "fixture", 1, "course", port);
    CHECK(first && second);
    CHECK(beepbar_sync_state(first) == BEEPBAR_IDLE);
    CHECK(beepbar_sync_start(first) == 1);
    if (argc == 6 && strcmp(argv[5], "cancel-read") != 0) {
        for (int i = 0; i < 500 && beepbar_sync_state(first) == BEEPBAR_RUNNING; ++i) pause_short();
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
    beepbar_sync_cancel(first);
    for (int i = 0; i < 1000 && beepbar_sync_state(first) == BEEPBAR_RUNNING; ++i) pause_short();
    CHECK(beepbar_sync_state(first) == BEEPBAR_CANCELLED);
    beepbar_sync_destroy(first);
    if (argc == 6) { beepbar_sync_destroy(second); return 0; }
    CHECK(beepbar_sync_start(second) == 1);
    for (int i = 0; i < 1000 && beepbar_sync_state(second) == BEEPBAR_RUNNING; ++i) pause_short();
    CHECK(beepbar_sync_state(second) == BEEPBAR_UNSUPPORTED_FILESYSTEM);
    beepbar_sync_destroy(second);
    return 0;
}
