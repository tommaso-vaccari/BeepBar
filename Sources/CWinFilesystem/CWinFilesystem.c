#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <winternl.h>
#include <wchar.h>
#include "CWinFilesystem.h"

typedef NTSTATUS (NTAPI *open_file_fn)(PHANDLE, ACCESS_MASK, POBJECT_ATTRIBUTES,
                                      PIO_STATUS_BLOCK, ULONG, ULONG);

enum {
    nt_directory_file = 0x1,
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
    HANDLE root = CreateFileW((LPCWSTR)path, FILE_READ_ATTRIBUTES | FILE_TRAVERSE,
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

int32_t beepbar_ntfs_open_child(void *parent, const uint16_t *name, uint16_t length,
                               int32_t mode,
                               void **child, beepbar_ntfs_identity *identity) {
    *child = NULL;
    if (length == 0 || length > 255 || name[length - 1] == '.' || name[length - 1] == ' ') {
        return BEEPBAR_NTFS_IO;
    }
    for (uint16_t i = 0; i < length; ++i) {
        if (name[i] < 32 || name[i] == ':' || name[i] == '/' || name[i] == '\\') {
            return BEEPBAR_NTFS_IO;
        }
    }

    HMODULE ntdll = GetModuleHandleW(L"ntdll.dll");
    if (!ntdll) {
        return BEEPBAR_NTFS_IO;
    }
    open_file_fn open_file = (open_file_fn)GetProcAddress(ntdll, "NtOpenFile");
    if (!open_file) {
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
    if (mode == BEEPBAR_NTFS_DIRECTORY) {
        access |= FILE_TRAVERSE;
        options |= nt_directory_file;
    } else if (mode == BEEPBAR_NTFS_READ_CONTENTS) {
        // A writable open or mapping must be rejected before hashing, so a snapshot
        // never describes a blend of different versions of the same file.
        access |= FILE_READ_DATA;
        options |= nt_non_directory_file;
        sharing = FILE_SHARE_READ;
    }
    NTSTATUS status = open_file(&entry, access, &attributes, &result, sharing, options);
    if ((uint32_t)status == 0xc0000034 || (uint32_t)status == 0xc000003a) {
        return BEEPBAR_NTFS_MISSING;
    }
    if ((uint32_t)status == 0xc000050b) {
        return BEEPBAR_NTFS_REPARSE;
    }
    if (status < 0) {
        return BEEPBAR_NTFS_IO;
    }

    int32_t inspected = identity_of(entry, identity);
    if (inspected != BEEPBAR_NTFS_OK) {
        CloseHandle(entry);
        return inspected;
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
