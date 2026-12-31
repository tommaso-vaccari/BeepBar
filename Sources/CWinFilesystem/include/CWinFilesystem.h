#ifndef BEEPBAR_WIN_FILESYSTEM_H
#define BEEPBAR_WIN_FILESYSTEM_H

#include <stdint.h>

typedef struct {
    uint32_t volume;
    uint64_t index;
    int32_t directory;
    int32_t created;
    int32_t exact_spelling;
    int32_t hidden;
} beepbar_ntfs_identity;

enum {
    BEEPBAR_NTFS_OK,
    BEEPBAR_NTFS_MISSING,
    BEEPBAR_NTFS_REPARSE,
    BEEPBAR_NTFS_NOT_DIRECTORY,
    BEEPBAR_NTFS_OCCUPIED,
    BEEPBAR_NTFS_ALIAS,
    BEEPBAR_NTFS_IO,
    /* Another handle's sharing mode refused the open (STATUS_SHARING_VIOLATION). */
    BEEPBAR_NTFS_BUSY,
    /* A non-directory open found a directory (STATUS_FILE_IS_A_DIRECTORY). */
    BEEPBAR_NTFS_IS_DIRECTORY,
    /* The DACL refuses the requested access (STATUS_ACCESS_DENIED). */
    BEEPBAR_NTFS_DENIED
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
    BEEPBAR_NTFS_LIST_DIRECTORY,
    /* Read and send to the Recycle Bin: other writers are excluded, renames allowed. */
    BEEPBAR_NTFS_TRASH_SOURCE,
    /* Remove an empty directory through its own handle. */
    BEEPBAR_NTFS_DELETE_DIRECTORY,
    /* Permission probe that never recalls a cloud placeholder's contents. */
    BEEPBAR_NTFS_PROBE_READ
};

enum {
    BEEPBAR_RECYCLE_OK,
    /* The shell would have deleted the item permanently; it was left in place. */
    BEEPBAR_RECYCLE_REFUSED,
    BEEPBAR_RECYCLE_FAILED
};

/* The root and each opened ancestor deny delete sharing while borrowed. */
void *beepbar_ntfs_open_root(const uint16_t *path);
void beepbar_ntfs_close(void *handle);

/* Whether the materials can live in the folder at `path`, links followed. */
enum { BEEPBAR_ROOT_SUPPORTED = 0, BEEPBAR_ROOT_NOT_NTFS = 1, BEEPBAR_ROOT_CLOUD = 2, BEEPBAR_ROOT_UNKNOWN = 3 };
int32_t beepbar_root_support(const uint16_t *path);
int32_t beepbar_ntfs_handle_identity(void *handle, beepbar_ntfs_identity *identity);
int32_t beepbar_ntfs_open_child(void *parent, const uint16_t *name, uint16_t length,
                               int32_t mode,
                               void **child, beepbar_ntfs_identity *identity);

int32_t beepbar_ntfs_read(void *handle, void *buffer, uint32_t capacity);

int32_t beepbar_ntfs_append(void *handle, const void *buffer, uint32_t capacity);
int32_t beepbar_ntfs_flush(void *handle);
int32_t beepbar_ntfs_delete(void *handle);
/* Flushes a pinned folder through a reopened handle; 0 on success. */
int32_t beepbar_ntfs_flush_directory(void *directory);
/* Removes the name at once (POSIX semantics); an open directory with entries is refused. */
int32_t beepbar_ntfs_delete_now(void *handle);
/* 1 when the file still has a name and no deletion is pending, 0 when it is going away. */
int32_t beepbar_ntfs_is_linked(void *handle);
/* Writes the handle's current Win32 path (without the \\?\ prefix when it fits MAX_PATH).
   Returns its length, 0 on failure, or the capacity needed when the buffer is too small. */
uint32_t beepbar_ntfs_final_path(void *handle, uint16_t *buffer, uint32_t capacity);
/* Sends one item to the Recycle Bin through the shell, never deleting it permanently. */
int32_t beepbar_recycle(const uint16_t *path);
int32_t beepbar_ntfs_download_descriptor(void *handle);

/* Private files (credentials, session cookies, cached course names). Created with a protected
   DACL that grants only the current user, before any byte is written; never through a reparse
   point. A private folder's entry is inherited by what is created in it. Return BEEPBAR_NTFS_OK, BEEPBAR_NTFS_OCCUPIED (the name exists) or BEEPBAR_NTFS_IO. */
int32_t beepbar_private_create_file(const uint16_t *path, void **handle);
int32_t beepbar_private_create_directory(const uint16_t *path);
/* Replaces `destination` with `source` in one rename, writing it through to disk. */
int32_t beepbar_private_replace(const uint16_t *source, const uint16_t *destination);
/* 1 when the object's DACL grants access to the current user only: set at creation, or
   inherited from a private folder. */
int32_t beepbar_private_is_user_only(const uint16_t *path);
int64_t beepbar_ntfs_size(void *handle);
/* When the contents and the metadata last changed, in nanoseconds since 1970.
   Returns 0, or BEEPBAR_NTFS_IO when the volume does not keep them or they are out of range. */
int32_t beepbar_ntfs_times(void *handle, int64_t *modified, int64_t *changed);
/* Writes the mark of the web (Zone.Identifier, internet zone, no URL) on the file at `path`.
   BEEPBAR_NTFS_IO where the volume has no alternate data streams. */
int32_t beepbar_mark_downloaded(const uint16_t *path);

int32_t beepbar_ntfs_rename_new(void *source, void *parent, const uint16_t *name, uint16_t length);

typedef struct beepbar_ntfs_cursor beepbar_ntfs_cursor;
beepbar_ntfs_cursor *beepbar_ntfs_cursor_create(void);
void beepbar_ntfs_cursor_destroy(beepbar_ntfs_cursor *cursor);
int32_t beepbar_ntfs_next_entry(beepbar_ntfs_cursor *cursor, void *directory, int32_t files_only,
                               const uint16_t **name, uint16_t *length, uint64_t *id);

#endif
