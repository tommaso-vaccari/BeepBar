#ifndef BEEPBAR_WIN_FILESYSTEM_H
#define BEEPBAR_WIN_FILESYSTEM_H

#include <stdint.h>

typedef struct {
    uint32_t volume;
    uint64_t index;
    int32_t directory;
    int32_t created;
    int32_t exact_spelling;
} beepbar_ntfs_identity;

enum {
    BEEPBAR_NTFS_OK,
    BEEPBAR_NTFS_MISSING,
    BEEPBAR_NTFS_REPARSE,
    BEEPBAR_NTFS_NOT_DIRECTORY,
    BEEPBAR_NTFS_OCCUPIED,
    BEEPBAR_NTFS_ALIAS,
    BEEPBAR_NTFS_IO
};

enum {
    BEEPBAR_NTFS_METADATA,
    BEEPBAR_NTFS_DIRECTORY,
    BEEPBAR_NTFS_READ_CONTENTS,
    BEEPBAR_NTFS_ENSURE_DIRECTORY,
    BEEPBAR_NTFS_CREATE_STAGE,
    BEEPBAR_NTFS_UPDATE_STAGE,
    BEEPBAR_NTFS_DELETE_STAGE,
    BEEPBAR_NTFS_MOVE_FILE,
    BEEPBAR_NTFS_MOVE_DIRECTORY,
    BEEPBAR_NTFS_LIST_DIRECTORY
};

/* The root and each opened ancestor deny delete sharing while borrowed. */
void *beepbar_ntfs_open_root(const uint16_t *path);
void beepbar_ntfs_close(void *handle);
int32_t beepbar_ntfs_open_child(void *parent, const uint16_t *name, uint16_t length,
                               int32_t mode,
                               void **child, beepbar_ntfs_identity *identity);

int32_t beepbar_ntfs_read(void *handle, void *buffer, uint32_t capacity);

int32_t beepbar_ntfs_append(void *handle, const void *buffer, uint32_t capacity);
int32_t beepbar_ntfs_flush(void *handle);
int32_t beepbar_ntfs_delete(void *handle);
int32_t beepbar_ntfs_download_descriptor(void *handle);
int64_t beepbar_ntfs_size(void *handle);

int32_t beepbar_ntfs_rename_new(void *source, void *parent, const uint16_t *name, uint16_t length);

typedef struct beepbar_ntfs_cursor beepbar_ntfs_cursor;
beepbar_ntfs_cursor *beepbar_ntfs_cursor_create(void);
void beepbar_ntfs_cursor_destroy(beepbar_ntfs_cursor *cursor);
void *beepbar_ntfs_reopen_for_listing(void *directory);
int32_t beepbar_ntfs_next_entry(beepbar_ntfs_cursor *cursor, void *directory, int32_t files_only,
                               const uint16_t **name, uint16_t *length, uint64_t *id);

#endif
