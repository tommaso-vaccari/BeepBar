/* Loads the packaged BeepbarCore.dll from its own bin folder with no toolchain on PATH, so a
   missing runtime DLL fails here instead of on a user's machine (windows-release.yml). */
#include <stdio.h>
#include "BeepbarHeadless.h"

int main(void) {
    uint32_t version = beepbar_abi_version();
    if (version != BEEPBAR_ABI_VERSION) {
        fprintf(stderr, "ABI %u.%u, header %u.%u\n", version >> 16, version & 0xFFFF,
                BEEPBAR_ABI_VERSION >> 16, BEEPBAR_ABI_VERSION & 0xFFFF);
        return 1;
    }
    /* A relative root is invalid: create must refuse it without opening anything. */
    if (beepbar_sync_create("relative", "relative.sqlite", "token", 1, "Course") != NULL) {
        fprintf(stderr, "create accepted a relative root\n");
        return 1;
    }
    printf("BeepbarCore ABI %u.%u loaded\n", version >> 16, version & 0xFFFF);
    return 0;
}
