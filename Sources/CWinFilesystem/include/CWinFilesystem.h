#ifndef BEEPBAR_WIN_FILESYSTEM_H
#define BEEPBAR_WIN_FILESYSTEM_H

#include <stdint.h>

typedef struct {
    uint32_t volume;
    uint64_t index;
    int32_t directory;
} beepbar_ntfs_identity;

enum {
    BEEPBAR_NTFS_OK,
    BEEPBAR_NTFS_MISSING,
    BEEPBAR_NTFS_REPARSE,
    BEEPBAR_NTFS_IO
};

enum {
    BEEPBAR_NTFS_METADATA,
    BEEPBAR_NTFS_DIRECTORY,
    BEEPBAR_NTFS_READ_CONTENTS
};

/* The root and each opened ancestor deny delete sharing while borrowed. */
void *beepbar_ntfs_open_root(const uint16_t *path);
void beepbar_ntfs_close(void *handle);
int32_t beepbar_ntfs_open_child(void *parent, const uint16_t *name, uint16_t length,
                               int32_t mode,
                               void **child, beepbar_ntfs_identity *identity);

int32_t beepbar_ntfs_read(void *handle, void *buffer, uint32_t capacity);

#endif
