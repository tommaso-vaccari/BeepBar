// BeepBarUpdate.exe <pid> <msi> <background 0|1>  (#475)
// Waits for BeepBar to end, runs the MSI and starts the installed BeepBar again, also when the MSI failed.
// A separate process because nothing inside the MSI or the app can do it: see Package.wxs.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <shlobj.h>
#include <stdio.h>
#include <stdlib.h>
#include <wchar.h>

// An app that has not ended by now is stuck: installing over it would leave files for a reboot.
#define EXIT_WAIT_MS 60000

// The MSI must be in the folder this copy runs from: the one WinSparkle created, verified the download in, and will delete.
static int next_to_me(const wchar_t *msi) {
    wchar_t self[MAX_PATH], full[MAX_PATH];
    DWORD s = GetModuleFileNameW(NULL, self, MAX_PATH), f = GetFullPathNameW(msi, MAX_PATH, full, NULL);
    if (s == 0 || s >= MAX_PATH || f == 0 || f >= MAX_PATH) return 0;
    wchar_t *a = wcsrchr(self, L'\\'), *b = wcsrchr(full, L'\\');
    if (!a || !b || a - self != b - full || _wcsnicmp(self, full, a - self) != 0) return 0;
    size_t length = wcslen(full);
    return length > 4 && _wcsicmp(full + length - 4, L".msi") == 0;
}

static int run(const wchar_t *program, wchar_t *command, HANDLE *process) {
    STARTUPINFOW startup = { sizeof startup };
    PROCESS_INFORMATION info;
    if (!CreateProcessW(program, command, NULL, NULL, FALSE, 0, NULL, NULL, &startup, &info)) return 0;
    CloseHandle(info.hThread);
    *process = info.hProcess;
    return 1;
}

int wmain(int argc, wchar_t **argv) {
    if (argc != 4 || !next_to_me(argv[2])) return 2;

    DWORD pid = wcstoul(argv[1], NULL, 10);
    HANDLE app = OpenProcess(SYNCHRONIZE, FALSE, pid);
    if (app) {
        DWORD wait = WaitForSingleObject(app, EXIT_WAIT_MS);
        CloseHandle(app);
        if (wait != WAIT_OBJECT_0) return 3; // still running: nothing to install over, nothing to restart
    } else if (GetLastError() != ERROR_INVALID_PARAMETER) {
        return 3; // it exists and cannot be watched
    }

    PWSTR local = NULL;
    wchar_t system[MAX_PATH], exe[MAX_PATH], log[MAX_PATH], msiexec[MAX_PATH], command[4 * MAX_PATH];
    if (FAILED(SHGetKnownFolderPath(&FOLDERID_LocalAppData, 0, NULL, &local))) return 4;
    // msiexec fails when the folder of its log is missing.
    if (swprintf_s(log, MAX_PATH, L"%ls\\BeepBar", local) > 0) CreateDirectoryW(log, NULL);
    if (swprintf_s(log, MAX_PATH, L"%ls\\BeepBar\\Logs", local) > 0) CreateDirectoryW(log, NULL);
    // The only program this starts besides msiexec: Package.wxs installs there.
    int fits = swprintf_s(exe, MAX_PATH, L"%ls\\Programs\\BeepBar\\BeepBar.exe", local) > 0
        && swprintf_s(log, MAX_PATH, L"%ls\\BeepBar\\Logs\\update-install.log", local) > 0;
    CoTaskMemFree(local);
    UINT n = GetSystemDirectoryW(system, MAX_PATH);
    if (!fits || n == 0 || n >= MAX_PATH || swprintf_s(msiexec, MAX_PATH, L"%ls\\msiexec.exe", system) < 0) return 4;

    // Held until msiexec ends, so the verified file cannot be replaced or removed in between.
    HANDLE held = CreateFileW(argv[2], GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING, 0, NULL);
    DWORD result = ERROR_INSTALL_FAILURE;
    HANDLE installer;
    if (held != INVALID_HANDLE_VALUE
        && swprintf_s(command, 4 * MAX_PATH, L"\"%ls\" /i \"%ls\" /passive /norestart /l* \"%ls\"", msiexec, argv[2], log) > 0
        && run(msiexec, command, &installer)) {
        WaitForSingleObject(installer, INFINITE);
        GetExitCodeProcess(installer, &result);
        CloseHandle(installer);
    }
    if (held != INVALID_HANDLE_VALUE) CloseHandle(held);

    int installed = result == ERROR_SUCCESS || result == ERROR_SUCCESS_REBOOT_REQUIRED || result == ERROR_SUCCESS_REBOOT_INITIATED;
    HANDLE restarted;
    if (swprintf_s(command, 4 * MAX_PATH, L"\"%ls\"%ls%ls", exe,
                   argv[3][0] == L'1' ? L" --background" : L"", installed ? L"" : L" --update-failed") < 0
        || !run(exe, command, &restarted)) return 5;
    CloseHandle(restarted);
    return installed ? 0 : 1;
}
