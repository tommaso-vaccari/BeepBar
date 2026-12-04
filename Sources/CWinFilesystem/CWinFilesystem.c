#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <fcntl.h>
#include <io.h>
#include <stddef.h>
#include <string.h>
#include <winternl.h>
#include <wchar.h>
#include "CWinFilesystem.h"

typedef NTSTATUS (NTAPI *create_file_fn)(PHANDLE, ACCESS_MASK, POBJECT_ATTRIBUTES,
                                        PIO_STATUS_BLOCK, PLARGE_INTEGER, ULONG, ULONG, ULONG,
                                        ULONG, PVOID, ULONG);

typedef NTSTATUS (NTAPI *set_information_fn)(HANDLE, PIO_STATUS_BLOCK, PVOID, ULONG, ULONG);

typedef union {
    ACL alignment;
    BYTE bytes[sizeof(ACL) + sizeof(ACCESS_ALLOWED_ACE) + SECURITY_MAX_SID_SIZE];
} user_acl;

typedef union {
    DWORD alignment;
    BYTE bytes[SECURITY_MAX_SID_SIZE];
} user_sid;


enum {
    nt_directory_file = 0x1,
    nt_open = 1,
    nt_create = 2,
    nt_result_created = 2,
    nt_open_if = 3,
    nt_rename_information = 10,
    nt_write_through = 0x2,
    nt_case_insensitive = 0x40,
    nt_dont_reparse = 0x1000,
    nt_synchronous_nonalert = 0x20,
    nt_non_directory_file = 0x40,
    nt_open_reparse_point = 0x00200000
};

static int32_t identity_of(HANDLE handle, beepbar_ntfs_identity *identity) {
    BY_HANDLE_FILE_INFORMATION info;
    if (GetFileType(handle) != FILE_TYPE_DISK || !GetFileInformationByHandle(handle, &info)) {
        return BEEPBAR_NTFS_IO;
    }
    if (info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) {
        return BEEPBAR_NTFS_REPARSE;
    }
    identity->volume = info.dwVolumeSerialNumber;
    identity->index = ((uint64_t)info.nFileIndexHigh << 32) | info.nFileIndexLow;
    identity->directory = (info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0;
    return BEEPBAR_NTFS_OK;
}

void *beepbar_ntfs_open_root(const uint16_t *path) {
    // FILE_LIST_DIRECTORY lets migration lookups list the root's real names through this
    // pinned handle. Reopening it for listing (ReOpenFile) is refused with ACCESS_DENIED.
    HANDLE root = CreateFileW((LPCWSTR)path, FILE_READ_ATTRIBUTES | FILE_TRAVERSE | FILE_LIST_DIRECTORY,
                              FILE_SHARE_READ | FILE_SHARE_WRITE, NULL, OPEN_EXISTING,
                              FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, NULL);
    if (root == INVALID_HANDLE_VALUE) {
        return NULL;
    }

    beepbar_ntfs_identity identity;
    WCHAR filesystem[16];
    if (identity_of(root, &identity) != BEEPBAR_NTFS_OK || !identity.directory ||
        !GetVolumeInformationByHandleW(root, NULL, 0, NULL, NULL, NULL, filesystem, 16) ||
        wcscmp(filesystem, L"NTFS") != 0) {
        CloseHandle(root);
        return NULL;
    }
    return root;
}

void beepbar_ntfs_close(void *handle) {
    CloseHandle(handle);
}

// Set a protected DACL at creation, before stage bytes can be written. The current
// process user is explicit, including when an elevated token defaults to a group owner.
static BOOL private_stage_security(SECURITY_DESCRIPTOR *security, user_acl *acl, user_sid *owner) {
    HANDLE token;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) {
        return FALSE;
    }

    DWORD bytes = 0;
    GetTokenInformation(token, TokenUser, NULL, 0, &bytes);
    TOKEN_USER *user = bytes ? LocalAlloc(LMEM_FIXED, bytes) : NULL;
    BOOL ok = user && GetTokenInformation(token, TokenUser, user, bytes, &bytes) &&
              CopySid(sizeof(owner->bytes), owner->bytes, user->User.Sid) &&
              InitializeAcl(&acl->alignment, sizeof(acl->bytes), ACL_REVISION) &&
              AddAccessAllowedAce(&acl->alignment, ACL_REVISION, FILE_ALL_ACCESS, user->User.Sid) &&
              InitializeSecurityDescriptor(security, SECURITY_DESCRIPTOR_REVISION) &&
              SetSecurityDescriptorOwner(security, owner->bytes, FALSE) &&
              SetSecurityDescriptorDacl(security, TRUE, &acl->alignment, FALSE) &&
              SetSecurityDescriptorControl(security, SE_DACL_PROTECTED, SE_DACL_PROTECTED);
    if (user) {
        LocalFree(user);
    }
    CloseHandle(token);
    return ok;
}

static BOOL valid_leaf(const uint16_t *name, uint16_t length) {
    if (length == 0 || length > 255 || name[length - 1] == '.' || name[length - 1] == ' ') {
        return FALSE;
    }
    for (uint16_t i = 0; i < length; ++i) {
        if (name[i] < 32 || name[i] == ':' || name[i] == '/' || name[i] == '\\') {
            return FALSE;
        }
    }
    return TRUE;
}

// Compare with the opened object's actual basename. A DOS short alias (including a custom
// alias without a tilde) must not bypass the Swift reserved-name or destination checks.
static int32_t compare_opened_name(HANDLE handle, const uint16_t *name, uint16_t length, int32_t *exact) {
    WCHAR local[512];
    WCHAR *path = local;
    DWORD capacity = sizeof(local) / sizeof(local[0]);
    DWORD flags = FILE_NAME_NORMALIZED | VOLUME_NAME_NT;
    DWORD count = GetFinalPathNameByHandleW(handle, path, capacity, flags);
    if (count >= capacity) {
        capacity = count;
        path = LocalAlloc(LMEM_FIXED, (SIZE_T)capacity * sizeof(WCHAR));
        if (!path) {
            return BEEPBAR_NTFS_IO;
        }
        count = GetFinalPathNameByHandleW(handle, path, capacity, flags);
    }

    int32_t status = BEEPBAR_NTFS_IO;
    if (count > 0 && count < capacity) {
        const WCHAR *leaf = wcsrchr(path, L'\\');
        if (leaf) {
            int32_t actual_length = (int32_t)(path + count - (leaf + 1));
            int folded = CompareStringOrdinal(leaf + 1, actual_length, (LPCWSTR)name, length, TRUE);
            if (folded == CSTR_EQUAL) {
                *exact = CompareStringOrdinal(leaf + 1, actual_length, (LPCWSTR)name, length, FALSE) == CSTR_EQUAL;
                status = BEEPBAR_NTFS_OK;
            } else if (folded != 0) {
                status = BEEPBAR_NTFS_ALIAS;
            }
        }
    }
    if (path != local) {
        LocalFree(path);
    }
    return status;
}

int32_t beepbar_ntfs_open_child(void *parent, const uint16_t *name, uint16_t length,
                               int32_t mode,
                               void **child, beepbar_ntfs_identity *identity) {
    *child = NULL;
    if (!valid_leaf(name, length)) {
        return BEEPBAR_NTFS_IO;
    }

    HMODULE ntdll = GetModuleHandleW(L"ntdll.dll");
    if (!ntdll) {
        return BEEPBAR_NTFS_IO;
    }
    create_file_fn create_file = (create_file_fn)GetProcAddress(ntdll, "NtCreateFile");
    if (!create_file) {
        return BEEPBAR_NTFS_IO;
    }
    UNICODE_STRING leaf = { (USHORT)(length * sizeof(WCHAR)), (USHORT)(length * sizeof(WCHAR)),
                            (PWSTR)name };
    OBJECT_ATTRIBUTES attributes = { sizeof(attributes), parent, &leaf,
                                     nt_case_insensitive | nt_dont_reparse, NULL, NULL };
    IO_STATUS_BLOCK result;
    HANDLE entry = NULL;
    // Metadata-only access does not participate in share accounting. FILE_TRAVERSE
    // pins retained ancestors against rename while still allowing other readers/writers.
    ACCESS_MASK access = FILE_READ_ATTRIBUTES | SYNCHRONIZE;
    ULONG options = nt_synchronous_nonalert | nt_open_reparse_point;
    ULONG sharing = FILE_SHARE_READ | FILE_SHARE_WRITE;
    ULONG disposition = nt_open;
    SECURITY_DESCRIPTOR security;
    user_acl acl;
    user_sid owner;
    if (mode == BEEPBAR_NTFS_DIRECTORY || mode == BEEPBAR_NTFS_ENSURE_DIRECTORY ||
        mode == BEEPBAR_NTFS_LIST_DIRECTORY) {
        access |= FILE_TRAVERSE;
        options |= nt_directory_file;
        if (mode == BEEPBAR_NTFS_LIST_DIRECTORY) {
            access |= FILE_LIST_DIRECTORY;
        }
        if (mode == BEEPBAR_NTFS_ENSURE_DIRECTORY) {
            disposition = nt_open_if;
            options |= nt_write_through;
        }
    } else if (mode == BEEPBAR_NTFS_READ_CONTENTS) {
        // A writable open or mapping must be rejected before hashing, so a snapshot
        // never describes a blend of different versions of the same file.
        access |= FILE_READ_DATA;
        options |= nt_non_directory_file;
        sharing = FILE_SHARE_READ;
    } else if (mode == BEEPBAR_NTFS_CREATE_STAGE || mode == BEEPBAR_NTFS_UPDATE_STAGE) {
        access |= FILE_READ_DATA | FILE_GENERIC_WRITE;
        options |= nt_non_directory_file;
        sharing = FILE_SHARE_READ;
        if (mode == BEEPBAR_NTFS_CREATE_STAGE) {
            if (!private_stage_security(&security, &acl, &owner)) {
                return BEEPBAR_NTFS_IO;
            }
            access |= DELETE;
            attributes.SecurityDescriptor = &security;
            disposition = nt_create;
        }
    } else if (mode == BEEPBAR_NTFS_MOVE_FILE || mode == BEEPBAR_NTFS_MOVE_DIRECTORY) {
        access |= FILE_GENERIC_WRITE | DELETE;
        options |= nt_write_through;
        if (mode == BEEPBAR_NTFS_MOVE_DIRECTORY) {
            access |= FILE_TRAVERSE;
            options |= nt_directory_file;
        } else {
            access |= FILE_READ_DATA;
            options |= nt_non_directory_file;
        }
        sharing = FILE_SHARE_READ;
    } else if (mode == BEEPBAR_NTFS_DELETE_STAGE) {
        access |= DELETE | FILE_READ_DATA;
        options |= nt_non_directory_file;
        sharing = FILE_SHARE_READ;
    }
    // Explorer does not hide dot-folders, so the private `.beepbar` folder (staging and
    // conflict copies) is kept hidden, as macOS sets UF_HIDDEN on it at every open. A folder
    // created by an earlier build is hidden on its next open (see below).
    ULONG file_attributes = FILE_ATTRIBUTE_NORMAL;
    BOOL hide = mode == BEEPBAR_NTFS_ENSURE_DIRECTORY &&
        CompareStringOrdinal((LPCWSTR)name, length, L".beepbar", -1, TRUE) == CSTR_EQUAL;
    if (hide) {
        file_attributes = FILE_ATTRIBUTE_HIDDEN;
        access |= FILE_WRITE_ATTRIBUTES;
    }
    NTSTATUS status = create_file(&entry, access, &attributes, &result, NULL,
                                  file_attributes, sharing, disposition, options, NULL, 0);
    if ((uint32_t)status == 0xc000000f || (uint32_t)status == 0xc0000034 ||
        (uint32_t)status == 0xc000003a) {
        return BEEPBAR_NTFS_MISSING;
    }
    if ((uint32_t)status == 0xc000050b) {
        return BEEPBAR_NTFS_REPARSE;
    }
    if ((uint32_t)status == 0xc0000103) {
        return BEEPBAR_NTFS_NOT_DIRECTORY;
    }
    if ((uint32_t)status == 0xc0000043) {
        return BEEPBAR_NTFS_BUSY;
    }
    if ((uint32_t)status == 0xc00000ba) {
        return BEEPBAR_NTFS_IS_DIRECTORY;
    }
    // A file deleted while another program still holds it open stays delete-pending until
    // that handle closes. It is as unavailable as a locked file, not an I/O failure.
    if ((uint32_t)status == 0xc0000056) {
        return BEEPBAR_NTFS_BUSY;
    }
    if (status < 0) {
        return BEEPBAR_NTFS_IO;
    }

    int32_t inspected = identity_of(entry, identity);
    if (inspected != BEEPBAR_NTFS_OK) {
        // A stage this call just created would otherwise stay behind in staging with nobody
        // knowing its identity. CREATE_STAGE holds DELETE, so remove it before closing.
        if (mode == BEEPBAR_NTFS_CREATE_STAGE && result.Information == nt_result_created) {
            FILE_DISPOSITION_INFO remove = { TRUE };
            SetFileInformationByHandle(entry, FileDispositionInfo, &remove, sizeof(remove));
        }
        CloseHandle(entry);
        return inspected;
    }
    identity->created = result.Information == nt_result_created;
    identity->exact_spelling = 1;
    if (!identity->created) {
        int32_t spelling = compare_opened_name(entry, name, length, &identity->exact_spelling);
        if (spelling != BEEPBAR_NTFS_OK) {
            CloseHandle(entry);
            return spelling;
        }
        FILE_BASIC_INFO basic;
        if (hide && identity->exact_spelling &&
            GetFileInformationByHandleEx(entry, FileBasicInfo, &basic, sizeof(basic)) &&
            !(basic.FileAttributes & FILE_ATTRIBUTE_HIDDEN)) {
            // Best effort, like fchflags on macOS: zero times leave them unchanged.
            FILE_BASIC_INFO update = {0};
            update.FileAttributes = (basic.FileAttributes & ~FILE_ATTRIBUTE_DIRECTORY) | FILE_ATTRIBUTE_HIDDEN;
            SetFileInformationByHandle(entry, FileBasicInfo, &update, sizeof(update));
        }
    }
    *child = entry;
    return BEEPBAR_NTFS_OK;
}

int32_t beepbar_ntfs_read(void *handle, void *buffer, uint32_t capacity) {
    DWORD count = 0;
    if (!ReadFile(handle, buffer, capacity, &count, NULL)) {
        return GetLastError() == ERROR_HANDLE_EOF ? 0 : -1;
    }
    return (int32_t)count;
}

int32_t beepbar_ntfs_append(void *handle, const void *buffer, uint32_t capacity) {
    LARGE_INTEGER zero = {0};
    DWORD count = 0;
    if (!SetFilePointerEx(handle, zero, NULL, FILE_END) ||
        !WriteFile(handle, buffer, capacity, &count, NULL)) {
        return -1;
    }
    return (int32_t)count;
}

int32_t beepbar_ntfs_flush(void *handle) {
    return FlushFileBuffers(handle) ? 0 : -1;
}

int32_t beepbar_ntfs_delete(void *handle) {
    FILE_DISPOSITION_INFO info = { TRUE };
    return SetFileInformationByHandle(handle, FileDispositionInfo, &info, sizeof(info)) ? 0 : -1;
}

int32_t beepbar_ntfs_download_descriptor(void *handle) {
    HANDLE process = GetCurrentProcess();
    HANDLE copy;
    if (!DuplicateHandle(process, handle, process, &copy, 0, FALSE, DUPLICATE_SAME_ACCESS)) {
        return -1;
    }
    int fd = _open_osfhandle((intptr_t)copy, _O_BINARY);
    if (fd < 0) {
        CloseHandle(copy);
    }
    return fd;
}

int64_t beepbar_ntfs_size(void *handle) {
    LARGE_INTEGER size;
    return GetFileSizeEx(handle, &size) ? size.QuadPart : -1;
}

int32_t beepbar_ntfs_rename_new(void *source, void *parent, const uint16_t *name, uint16_t length) {
    if (!valid_leaf(name, length)) {
        return BEEPBAR_NTFS_IO;
    }
    HMODULE ntdll = GetModuleHandleW(L"ntdll.dll");
    set_information_fn set_information = ntdll ?
        (set_information_fn)GetProcAddress(ntdll, "NtSetInformationFile") : NULL;
    if (!set_information) {
        return BEEPBAR_NTFS_IO;
    }

    union {
        FILE_RENAME_INFO info;
        BYTE bytes[offsetof(FILE_RENAME_INFO, FileName) + 255 * sizeof(WCHAR)];
    } rename = {0};
    rename.info.RootDirectory = parent;
    rename.info.FileNameLength = length * sizeof(WCHAR);
    memcpy(rename.bytes + offsetof(FILE_RENAME_INFO, FileName), name, rename.info.FileNameLength);
    IO_STATUS_BLOCK result;
    size_t information_size = offsetof(FILE_RENAME_INFO, FileName) + rename.info.FileNameLength;
    if (information_size < sizeof(rename.info)) {
        information_size = sizeof(rename.info);
    }
    NTSTATUS status = set_information(source, &result, &rename, (ULONG)information_size,
                                       nt_rename_information);
    if ((uint32_t)status == 0xc0000035) {
        return BEEPBAR_NTFS_OCCUPIED;
    }
    return status < 0 ? BEEPBAR_NTFS_IO : BEEPBAR_NTFS_OK;
}

struct beepbar_ntfs_cursor {
    union {
        FILE_ID_BOTH_DIR_INFO alignment;
        BYTE bytes[65536];
    } buffer;
    FILE_ID_BOTH_DIR_INFO *next;
    BOOL started;
};

beepbar_ntfs_cursor *beepbar_ntfs_cursor_create(void) {
    return LocalAlloc(LMEM_FIXED | LMEM_ZEROINIT, sizeof(beepbar_ntfs_cursor));
}

void beepbar_ntfs_cursor_destroy(beepbar_ntfs_cursor *cursor) {
    LocalFree(cursor);
}

int32_t beepbar_ntfs_next_entry(beepbar_ntfs_cursor *cursor, void *directory, int32_t files_only,
                               const uint16_t **name, uint16_t *length, uint64_t *id) {
    for (;;) {
        if (!cursor->next) {
            // A directory handle keeps its enumeration position. Pinned handles (the root in
            // particular) are listed more than once, so a new cursor always restarts the scan.
            FILE_INFO_BY_HANDLE_CLASS kind = cursor->started ? FileIdBothDirectoryInfo
                                                             : FileIdBothDirectoryRestartInfo;
            cursor->started = TRUE;
            if (!GetFileInformationByHandleEx(directory, kind,
                                               cursor->buffer.bytes, sizeof(cursor->buffer.bytes))) {
                return GetLastError() == ERROR_NO_MORE_FILES ? BEEPBAR_NTFS_MISSING : BEEPBAR_NTFS_IO;
            }
            cursor->next = &cursor->buffer.alignment;
        }
        FILE_ID_BOTH_DIR_INFO *entry = cursor->next;
        cursor->next = entry->NextEntryOffset ?
            (FILE_ID_BOTH_DIR_INFO *)((BYTE *)entry + entry->NextEntryOffset) : NULL;

        if (files_only && (entry->FileAttributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT))) {
            continue;
        }
        if (!entry->FileNameLength || entry->FileNameLength > 255 * sizeof(WCHAR) ||
            entry->FileNameLength % sizeof(WCHAR)) {
            return BEEPBAR_NTFS_IO;
        }
        *name = (const uint16_t *)entry->FileName;
        *length = (uint16_t)(entry->FileNameLength / sizeof(WCHAR));
        *id = (uint64_t)entry->FileId.QuadPart;
        return BEEPBAR_NTFS_OK;
    }
}
