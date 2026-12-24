#define WIN32_LEAN_AND_MEAN
#define COBJMACROS
#include <stdlib.h>
#include <windows.h>
#include <shellapi.h>
#include <shobjidl.h>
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
    nt_open_reparse_point = 0x00200000,
    nt_open_no_recall = 0x00400000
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

int32_t beepbar_ntfs_handle_identity(void *handle, beepbar_ntfs_identity *identity) {
    return identity_of((HANDLE)handle, identity);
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

typedef HRESULT (WINAPI *sync_root_info_fn)(HANDLE, int, PVOID, DWORD, PDWORD);

int32_t beepbar_root_support(const uint16_t *path) {
    HANDLE folder = CreateFileW((LPCWSTR)path, FILE_READ_ATTRIBUTES, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                                NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, NULL);
    if (folder == INVALID_HANDLE_VALUE) {
        return BEEPBAR_ROOT_UNKNOWN;
    }
    int32_t support = BEEPBAR_ROOT_UNKNOWN;
    WCHAR filesystem[16];
    if (GetVolumeInformationByHandleW(folder, NULL, 0, NULL, NULL, NULL, filesystem, 16)) {
        support = wcscmp(filesystem, L"NTFS") == 0 ? BEEPBAR_ROOT_SUPPORTED : BEEPBAR_ROOT_NOT_NTFS;
    }
    // The cloud files API is loaded only here: the process has no other use for it.
    HMODULE cloud = support == BEEPBAR_ROOT_SUPPORTED ? LoadLibraryExW(L"cldapi.dll", NULL, LOAD_LIBRARY_SEARCH_SYSTEM32) : NULL;
    if (cloud) {
        sync_root_info_fn info = (sync_root_info_fn)(void *)GetProcAddress(cloud, "CfGetSyncRootInfoByHandle");
        LONGLONG file_id; // CF_SYNC_ROOT_BASIC_INFO
        DWORD length = 0;
        // Any error counts as "not cloud": a folder is refused only when that is certain.
        if (info && SUCCEEDED(info(folder, 0 /* CF_SYNC_ROOT_INFO_BASIC */, &file_id, sizeof(file_id), &length))) {
            support = BEEPBAR_ROOT_CLOUD;
        }
        FreeLibrary(cloud);
    }
    CloseHandle(folder);
    return support;
}

void beepbar_ntfs_close(void *handle) {
    CloseHandle(handle);
}

// Set a protected DACL at creation, before stage bytes can be written. The current
// process user is explicit, including when an elevated token defaults to a group owner.
// A private folder passes its single entry on: files other code creates in it (SQLite's
// journal next to a private database) are user-only too, as SQLite gives them the database's
// mode on POSIX.
static BOOL private_security(SECURITY_DESCRIPTOR *security, user_acl *acl, user_sid *owner, BOOL inherit) {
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
              AddAccessAllowedAceEx(&acl->alignment, ACL_REVISION,
                                    inherit ? OBJECT_INHERIT_ACE | CONTAINER_INHERIT_ACE : 0,
                                    FILE_ALL_ACCESS, user->User.Sid) &&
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

static BOOL private_stage_security(SECURITY_DESCRIPTOR *security, user_acl *acl, user_sid *owner) {
    return private_security(security, acl, owner, FALSE);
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
        // FILE_WRITE_ATTRIBUTES lets the delete ignore the read-only attribute (see
        // beepbar_ntfs_delete). It takes no part in sharing.
        access |= DELETE | FILE_READ_DATA | FILE_WRITE_ATTRIBUTES;
        options |= nt_non_directory_file;
        sharing = FILE_SHARE_READ;
    } else if (mode == BEEPBAR_NTFS_TRASH_SOURCE) {
        // Writers stay excluded while the verified bytes travel to the Recycle Bin, whose
        // own rename needs delete sharing. This handle then follows the file there.
        access |= FILE_READ_DATA;
        options |= nt_non_directory_file;
        sharing = FILE_SHARE_READ | FILE_SHARE_DELETE;
    } else if (mode == BEEPBAR_NTFS_DELETE_DIRECTORY) {
        access |= DELETE;
        options |= nt_directory_file;
        sharing = FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE;
    } else if (mode == BEEPBAR_NTFS_PROBE_READ) {
        // Opening for read checks the DACL like a later open by the user's app would. No
        // byte is read, and no-recall keeps an evicted OneDrive file evicted.
        access |= FILE_READ_DATA;
        options |= nt_open_no_recall;
        sharing = FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE;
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
    if ((uint32_t)status == 0xc0000022 &&
        (mode == BEEPBAR_NTFS_MOVE_FILE || mode == BEEPBAR_NTFS_DELETE_STAGE)) {
        // A read-only file refuses write access, yet NTFS renames and deletes it, as POSIX
        // renames and unlinks a 0444 file. Nothing here writes a user file's bytes: write access
        // only lets the handle be flushed (a rename is then flushed through its folder, see
        // beepbar_ntfs_flush_directory) or the read-only attribute be ignored. Sharing is
        // unchanged, so writers stay excluded either way.
        access &= ~(FILE_GENERIC_WRITE & ~SYNCHRONIZE);
        access |= FILE_READ_DATA | DELETE | SYNCHRONIZE;
        status = create_file(&entry, access, &attributes, &result, NULL,
                             file_attributes, sharing, disposition, options, NULL, 0);
    }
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
    // Sharing violation or byte-range lock conflict: another program holds the file
    // (Office, an antivirus scan, a sync client). Recoverable; nothing was changed.
    if ((uint32_t)status == 0xc0000043 || (uint32_t)status == 0xc0000054) {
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
    if ((uint32_t)status == 0xc0000022) {
        return BEEPBAR_NTFS_DENIED;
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
    if (getenv("BB_NOFILEFLUSH")) return 0;
    return FlushFileBuffers(handle) ? 0 : -1;
}

#ifndef FILE_DISPOSITION_FLAG_IGNORE_READONLY_ATTRIBUTE
#define FILE_DISPOSITION_FLAG_IGNORE_READONLY_ATTRIBUTE 0x00000010
#endif

int32_t beepbar_ntfs_delete(void *handle) {
    // A read-only file is deleted as POSIX unlinks a 0444 one: the attribute guards against
    // writes, and every caller has verified the bytes it deletes. Windows before 10 1809 (or a
    // handle without FILE_WRITE_ATTRIBUTES) refuses the flag; the plain delete then applies.
    FILE_DISPOSITION_INFO_EX ex = { FILE_DISPOSITION_FLAG_DELETE | FILE_DISPOSITION_FLAG_IGNORE_READONLY_ATTRIBUTE };
    if (SetFileInformationByHandle(handle, FileDispositionInfoEx, &ex, sizeof(ex))) {
        return 0;
    }
    FILE_DISPOSITION_INFO info = { TRUE };
    return SetFileInformationByHandle(handle, FileDispositionInfo, &info, sizeof(info)) ? 0 : -1;
}

int32_t beepbar_ntfs_flush_directory(void *directory) {
    if (getenv("BB_NOFILEFLUSH")) return 0;
    // Reopens the pinned folder itself (empty name relative to its handle) with the one right
    // a flush needs. Flushing it commits NTFS's log, and with it a rename into this folder made
    // by a handle that could not be flushed (a read-only file).
    HMODULE ntdll = GetModuleHandleW(L"ntdll.dll");
    create_file_fn create_file = ntdll ? (create_file_fn)GetProcAddress(ntdll, "NtCreateFile") : NULL;
    if (!create_file) {
        return -1;
    }
    UNICODE_STRING empty = { 0, 0, NULL };
    OBJECT_ATTRIBUTES attributes = { sizeof(attributes), directory, &empty, 0, NULL, NULL };
    IO_STATUS_BLOCK result;
    HANDLE writable = NULL;
    NTSTATUS status = create_file(&writable, FILE_ADD_FILE | SYNCHRONIZE, &attributes, &result, NULL,
                                  FILE_ATTRIBUTE_NORMAL, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                                  nt_open, nt_directory_file | nt_synchronous_nonalert | nt_open_reparse_point,
                                  NULL, 0);
    if (status < 0) {
        return -1;
    }
    BOOL flushed = FlushFileBuffers(writable);
    CloseHandle(writable);
    return flushed ? 0 : -1;
}

int32_t beepbar_ntfs_delete_now(void *handle) {
    FILE_DISPOSITION_INFO_EX info = { FILE_DISPOSITION_FLAG_DELETE | FILE_DISPOSITION_FLAG_POSIX_SEMANTICS };
    return SetFileInformationByHandle(handle, FileDispositionInfoEx, &info, sizeof(info)) ? 0 : -1;
}

int32_t beepbar_ntfs_is_linked(void *handle) {
    FILE_STANDARD_INFO info;
    if (!GetFileInformationByHandleEx(handle, FileStandardInfo, &info, sizeof(info))) {
        return 0;
    }
    return info.NumberOfLinks > 0 && !info.DeletePending;
}

uint32_t beepbar_ntfs_final_path(void *handle, uint16_t *buffer, uint32_t capacity) {
    DWORD count = GetFinalPathNameByHandleW(handle, (LPWSTR)buffer, capacity,
                                            FILE_NAME_NORMALIZED | VOLUME_NAME_DOS);
    if (count == 0 || count >= capacity) {
        return count;
    }
    // The shell parses ordinary Win32 paths. Keep the extended form only when it is needed.
    const WCHAR *path = (const WCHAR *)buffer;
    DWORD skip = 0;
    if (wcsncmp(path, L"\\\\?\\UNC\\", 8) == 0) {
        skip = 6;
        buffer[6] = '\\';
    } else if (wcsncmp(path, L"\\\\?\\", 4) == 0 && count > 6 && path[5] == L':') {
        skip = 4;
    }
    if (skip && count - skip < MAX_PATH) {
        memmove(buffer, buffer + skip, (count - skip + 1) * sizeof(WCHAR));
        count -= skip;
    } else if (skip == 6) {
        buffer[6] = 'C';
    }
    return count;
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

int32_t beepbar_ntfs_times(void *handle, int64_t *modified, int64_t *changed) {
    FILE_BASIC_INFO info;
    if (!GetFileInformationByHandleEx(handle, FileBasicInfo, &info, sizeof info)) {
        return BEEPBAR_NTFS_IO;
    }
    /* Windows counts 100 ns intervals from 1601. */
    const int64_t epoch = 116444736000000000LL;
    const int64_t reach = INT64_MAX / 100; /* 1677 to 2262: nanoseconds hold no more */
    const int64_t written = info.LastWriteTime.QuadPart, touched = info.ChangeTime.QuadPart;
    /* Zero means that the volume does not keep that time. */
    if (written <= 0 || touched <= 0 || written < epoch - reach || touched < epoch - reach ||
        written > epoch + reach || touched > epoch + reach) {
        return BEEPBAR_NTFS_IO;
    }
    *modified = (written - epoch) * 100;
    *changed = (touched - epoch) * 100;
    return 0;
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

/* Recycle Bin. The shell deletes permanently, without asking under FOF_NOCONFIRMATION, an
   item it cannot recycle: a volume without a Recycle Bin, one that is switched off, or a file
   larger than the bin's quota. The progress sink sees that decision before the deletion and
   aborts it, so the only outcomes are "in the Recycle Bin" or "left where it was". */

typedef struct {
    IFileOperationProgressSink iface;
    LONG references;
    BOOL refused;
} recycle_sink;

static recycle_sink *sink_of(IFileOperationProgressSink *iface) {
    return (recycle_sink *)iface;
}

static HRESULT STDMETHODCALLTYPE sink_query(IFileOperationProgressSink *self, REFIID riid, void **out) {
    if (IsEqualIID(riid, &IID_IUnknown) || IsEqualIID(riid, &IID_IFileOperationProgressSink)) {
        *out = self;
        self->lpVtbl->AddRef(self);
        return S_OK;
    }
    *out = NULL;
    return E_NOINTERFACE;
}

static ULONG STDMETHODCALLTYPE sink_add_ref(IFileOperationProgressSink *self) {
    return (ULONG)InterlockedIncrement(&sink_of(self)->references);
}

/* The sink lives on the worker's stack and outlives the operation; nothing is freed here. */
static ULONG STDMETHODCALLTYPE sink_release(IFileOperationProgressSink *self) {
    return (ULONG)InterlockedDecrement(&sink_of(self)->references);
}

static HRESULT STDMETHODCALLTYPE sink_start(IFileOperationProgressSink *self) { return S_OK; }
static HRESULT STDMETHODCALLTYPE sink_finish(IFileOperationProgressSink *self, HRESULT result) { return S_OK; }
static HRESULT STDMETHODCALLTYPE sink_pre_rename(IFileOperationProgressSink *self, DWORD flags,
                                                 IShellItem *item, LPCWSTR name) { return S_OK; }
static HRESULT STDMETHODCALLTYPE sink_post_rename(IFileOperationProgressSink *self, DWORD flags,
                                                  IShellItem *item, LPCWSTR name, HRESULT result,
                                                  IShellItem *created) { return S_OK; }
static HRESULT STDMETHODCALLTYPE sink_pre_move(IFileOperationProgressSink *self, DWORD flags,
                                               IShellItem *item, IShellItem *folder, LPCWSTR name) { return S_OK; }
static HRESULT STDMETHODCALLTYPE sink_post_move(IFileOperationProgressSink *self, DWORD flags,
                                                IShellItem *item, IShellItem *folder, LPCWSTR name,
                                                HRESULT result, IShellItem *created) { return S_OK; }

static HRESULT STDMETHODCALLTYPE sink_pre_delete(IFileOperationProgressSink *self, DWORD flags,
                                                 IShellItem *item) {
    if (!(flags & TSF_DELETE_RECYCLE_IF_POSSIBLE)) {
        sink_of(self)->refused = TRUE;
        return E_ABORT;
    }
    return S_OK;
}

/* The caller proves the outcome on its own handle to the file. */
static HRESULT STDMETHODCALLTYPE sink_post_delete(IFileOperationProgressSink *self, DWORD flags,
                                                  IShellItem *item, HRESULT result, IShellItem *created) {
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE sink_pre_new(IFileOperationProgressSink *self, DWORD flags,
                                              IShellItem *folder, LPCWSTR name) { return S_OK; }
static HRESULT STDMETHODCALLTYPE sink_post_new(IFileOperationProgressSink *self, DWORD flags,
                                               IShellItem *folder, LPCWSTR name, LPCWSTR template_name,
                                               DWORD attributes, HRESULT result, IShellItem *created) { return S_OK; }
static HRESULT STDMETHODCALLTYPE sink_progress(IFileOperationProgressSink *self, UINT total, UINT done) { return S_OK; }
static HRESULT STDMETHODCALLTYPE sink_timer(IFileOperationProgressSink *self) { return S_OK; }

static IFileOperationProgressSinkVtbl recycle_sink_vtable = {
    sink_query, sink_add_ref, sink_release, sink_start, sink_finish,
    sink_pre_rename, sink_post_rename, sink_pre_move, sink_post_move,
    sink_pre_move, sink_post_move, sink_pre_delete, sink_post_delete,
    sink_pre_new, sink_post_new, sink_progress, sink_timer, sink_timer, sink_timer
};

typedef struct {
    const uint16_t *path;
    int32_t result;
} recycle_request;

static DWORD WINAPI recycle_worker(void *context) {
    recycle_request *request = context;
    request->result = BEEPBAR_RECYCLE_FAILED;
    HRESULT initialized = CoInitializeEx(NULL, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
    if (FAILED(initialized)) {
        return 0;
    }

    recycle_sink sink = { { &recycle_sink_vtable }, 1, FALSE };
    IFileOperation *operation = NULL;
    IShellItem *item = NULL;
    DWORD cookie = 0;
    BOOL advised = FALSE;
    BOOL aborted = FALSE;
    HRESULT hr = CoCreateInstance(&CLSID_FileOperation, NULL, CLSCTX_ALL, &IID_IFileOperation,
                                  (void **)&operation);
    if (SUCCEEDED(hr)) {
        hr = IFileOperation_SetOperationFlags(operation, FOF_ALLOWUNDO | FOF_NO_UI |
                                              FOFX_RECYCLEONDELETE | FOFX_EARLYFAILURE);
    }
    if (SUCCEEDED(hr)) {
        hr = IFileOperation_Advise(operation, &sink.iface, &cookie);
        advised = SUCCEEDED(hr);
    }
    if (SUCCEEDED(hr)) {
        hr = SHCreateItemFromParsingName((PCWSTR)request->path, NULL, &IID_IShellItem, (void **)&item);
    }
    if (SUCCEEDED(hr)) {
        hr = IFileOperation_DeleteItem(operation, item, NULL);
    }
    if (SUCCEEDED(hr)) {
        hr = IFileOperation_PerformOperations(operation);
    }
    if (operation && FAILED(IFileOperation_GetAnyOperationsAborted(operation, &aborted))) {
        aborted = TRUE;
    }
    if (sink.refused) {
        request->result = BEEPBAR_RECYCLE_REFUSED;
    } else if (SUCCEEDED(hr) && !aborted) {
        request->result = BEEPBAR_RECYCLE_OK;
    }

    if (item) {
        IShellItem_Release(item);
    }
    if (advised) {
        IFileOperation_Unadvise(operation, cookie);
    }
    if (operation) {
        IFileOperation_Release(operation);
    }
    CoUninitialize();
    return 0;
}

/* IFileOperation needs a single-threaded apartment. A dedicated thread owns it, so the caller's
   thread (a Swift concurrency worker) never changes apartment or pumps shell messages. */
int32_t beepbar_recycle(const uint16_t *path) {
    recycle_request request = { path, BEEPBAR_RECYCLE_FAILED };
    HANDLE thread = CreateThread(NULL, 0, recycle_worker, &request, 0, NULL);
    if (!thread) {
        return BEEPBAR_RECYCLE_FAILED;
    }
    WaitForSingleObject(thread, INFINITE);
    CloseHandle(thread);
    return request.result;
}

/* Private files ------------------------------------------------------------------------- */

static int32_t private_status(DWORD error) {
    return error == ERROR_FILE_EXISTS || error == ERROR_ALREADY_EXISTS ? BEEPBAR_NTFS_OCCUPIED : BEEPBAR_NTFS_IO;
}

int32_t beepbar_private_create_file(const uint16_t *path, void **handle) {
    *handle = NULL;
    SECURITY_DESCRIPTOR security;
    user_acl acl;
    user_sid owner;
    if (!private_stage_security(&security, &acl, &owner)) {
        return BEEPBAR_NTFS_IO;
    }
    SECURITY_ATTRIBUTES attributes = { sizeof(attributes), &security, FALSE };
    // CREATE_NEW never opens an existing name, and a reparse point at the name counts as one.
    HANDLE file = CreateFileW((LPCWSTR)path, GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ, &attributes,
                              CREATE_NEW, FILE_ATTRIBUTE_NORMAL | FILE_FLAG_OPEN_REPARSE_POINT, NULL);
    if (file == INVALID_HANDLE_VALUE) {
        return private_status(GetLastError());
    }
    *handle = file;
    return BEEPBAR_NTFS_OK;
}

int32_t beepbar_private_create_directory(const uint16_t *path) {
    SECURITY_DESCRIPTOR security;
    user_acl acl;
    user_sid owner;
    if (!private_security(&security, &acl, &owner, TRUE)) {
        return BEEPBAR_NTFS_IO;
    }
    SECURITY_ATTRIBUTES attributes = { sizeof(attributes), &security, FALSE };
    return CreateDirectoryW((LPCWSTR)path, &attributes) ? BEEPBAR_NTFS_OK : private_status(GetLastError());
}

int32_t beepbar_private_replace(const uint16_t *source, const uint16_t *destination) {
    return MoveFileExW((LPCWSTR)source, (LPCWSTR)destination,
                       MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) ? BEEPBAR_NTFS_OK : BEEPBAR_NTFS_IO;
}

int32_t beepbar_private_is_user_only(const uint16_t *path) {
    HANDLE file = CreateFileW((LPCWSTR)path, READ_CONTROL, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                              NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, NULL);
    if (file == INVALID_HANDLE_VALUE) {
        return 0;
    }
    DWORD needed = 0;
    GetKernelObjectSecurity(file, DACL_SECURITY_INFORMATION, NULL, 0, &needed);
    PSECURITY_DESCRIPTOR descriptor = needed ? LocalAlloc(LMEM_FIXED, needed) : NULL;
    SECURITY_DESCRIPTOR_CONTROL control = 0;
    DWORD revision = 0;
    BOOL present = FALSE, defaulted = FALSE;
    PACL dacl = NULL;
    int32_t result = 0;
    if (descriptor && GetKernelObjectSecurity(file, DACL_SECURITY_INFORMATION, descriptor, needed, &needed) &&
        GetSecurityDescriptorControl(descriptor, &control, &revision) &&
        GetSecurityDescriptorDacl(descriptor, &present, &dacl, &defaulted) &&
        present && dacl && dacl->AceCount == 1) {
        ACCESS_ALLOWED_ACE *ace = NULL;
        user_acl expected_acl;
        user_sid expected;
        SECURITY_DESCRIPTOR unused;
        if (GetAce(dacl, 0, (void **)&ace) && ace->Header.AceType == ACCESS_ALLOWED_ACE_TYPE &&
            !(ace->Header.AceFlags & INHERIT_ONLY_ACE) && ace->Mask == FILE_ALL_ACCESS &&
            private_stage_security(&unused, &expected_acl, &expected) &&
            EqualSid((PSID)&ace->SidStart, (PSID)expected.bytes)) {
            result = 1;
        }
    }
    if (descriptor) {
        LocalFree(descriptor);
    }
    CloseHandle(file);
    return result;
}

/* Mark of the web ----------------------------------------------------------------------- */

int32_t beepbar_mark_downloaded(const uint16_t *path) {
    static const WCHAR suffix[] = L":Zone.Identifier";
    static const char zone[] = "[ZoneTransfer]\r\nZoneId=3\r\n";
    size_t length = wcslen((LPCWSTR)path);
    WCHAR *stream = LocalAlloc(LMEM_FIXED, length * sizeof(WCHAR) + sizeof(suffix));
    if (!stream) {
        return BEEPBAR_NTFS_IO;
    }
    memcpy(stream, path, length * sizeof(WCHAR));
    memcpy(stream + length, suffix, sizeof(suffix));
    HANDLE file = CreateFileW(stream, GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                              NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    LocalFree(stream);
    if (file == INVALID_HANDLE_VALUE) {
        return BEEPBAR_NTFS_IO;
    }
    DWORD written = 0;
    BOOL ok = WriteFile(file, zone, sizeof(zone) - 1, &written, NULL) && written == sizeof(zone) - 1;
    CloseHandle(file);
    return ok ? BEEPBAR_NTFS_OK : BEEPBAR_NTFS_IO;
}
