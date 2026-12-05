#define UNICODE
#define _UNICODE
#include <windows.h>
#include <shellapi.h>
#include <psapi.h>
#include <stdio.h>
#include <wchar.h>
#include "BeepbarHeadless.h"

#define TRAY_MESSAGE (WM_APP + 1)
#define QUIT_COMMAND 1

static beepbar_sync_t handle;
static NOTIFYICONDATAW icon;
static UINT taskbar_created;
static int self_test;
static int tray_present;
static int failed;
static ULONGLONG start_time, start_cpu;

static const wchar_t *translated(const wchar_t *it, const wchar_t *en) {
    return PRIMARYLANGID(GetUserDefaultUILanguage()) == LANG_ITALIAN ? it : en;
}

static int cpu_time(ULONGLONG *result) {
    FILETIME creation, exit_time, kernel, user;
    ULARGE_INTEGER k, u;
    if (!GetProcessTimes(GetCurrentProcess(), &creation, &exit_time, &kernel, &user)) return 0;
    k.LowPart = kernel.dwLowDateTime; k.HighPart = kernel.dwHighDateTime;
    u.LowPart = user.dwLowDateTime; u.HighPart = user.dwHighDateTime;
    *result = k.QuadPart + u.QuadPart;
    return 1;
}

static int add_icon(void) {
    return Shell_NotifyIconW(NIM_ADD, &icon) != FALSE;
}

static LRESULT CALLBACK window_proc(HWND window, UINT message, WPARAM wparam, LPARAM lparam) {
    if (message == taskbar_created && taskbar_created != 0) {
        tray_present = add_icon();
        return 0;
    }
    switch (message) {
    case TRAY_MESSAGE:
        if (lparam == WM_RBUTTONUP || lparam == WM_LBUTTONUP) {
            POINT point;
            if (!GetCursorPos(&point)) return 0;
            HMENU menu = CreatePopupMenu();
            if (!menu) return 0;
            int32_t state = beepbar_sync_state(handle);
            AppendMenuW(menu, MF_STRING | MF_GRAYED, 0,
                        state == BEEPBAR_IDLE ? translated(L"Stato: inattivo", L"State: idle") :
                                               translated(L"Stato: sconosciuto", L"State: unknown"));
            AppendMenuW(menu, MF_STRING, QUIT_COMMAND, translated(L"Esci", L"Quit"));
            SetForegroundWindow(window);
            TrackPopupMenu(menu, TPM_RIGHTBUTTON, point.x, point.y, 0, window, NULL);
            DestroyMenu(menu);
            PostMessageW(window, WM_NULL, 0, 0);
        }
        return 0;
    case WM_COMMAND:
        if (LOWORD(wparam) == QUIT_COMMAND) DestroyWindow(window);
        return 0;
    case WM_TIMER:
        if (self_test && wparam == 1) {
            PROCESS_MEMORY_COUNTERS memory = { .cb = sizeof(memory) };
            ULONGLONG cpu = 0;
            if (beepbar_sync_state(handle) != BEEPBAR_IDLE || !cpu_time(&cpu) ||
                !GetProcessMemoryInfo(GetCurrentProcess(), &memory, sizeof(memory))) failed = 1;
            printf("idle_ms=%llu cpu_ms=%llu working_set_bytes=%llu tray_added=%d\n",
                   (unsigned long long)(GetTickCount64() - start_time),
                   (unsigned long long)(cpu >= start_cpu ? (cpu - start_cpu) / 10000 : 0),
                   (unsigned long long)memory.WorkingSetSize, tray_present);
            KillTimer(window, 1);
            PostMessageW(window, WM_COMMAND, QUIT_COMMAND, 0);
        }
        return 0;
    case WM_DESTROY:
        if (tray_present) Shell_NotifyIconW(NIM_DELETE, &icon);
        beepbar_sync_destroy(handle);
        handle = NULL;
        PostQuitMessage(failed);
        return 0;
    }
    return DefWindowProcW(window, message, wparam, lparam);
}

int wmain(int argc, wchar_t **argv) {
    self_test = argc == 2 && wcscmp(argv[1], L"--self-test") == 0;
    if (argc > 1 && !self_test) return 2;
    handle = beepbar_sync_create("C:\\beepbar-preview-root", "C:\\beepbar-preview.sqlite", "fixture", 1, "fixture");
    if (!handle || beepbar_sync_state(handle) != BEEPBAR_IDLE) {
        if (handle) beepbar_sync_destroy(handle);
        return 1;
    }
    HINSTANCE instance = GetModuleHandleW(NULL);
    WNDCLASSW cls = {0};
    cls.lpfnWndProc = window_proc;
    cls.hInstance = instance;
    cls.lpszClassName = L"BeepbarTraySpike";
    if (!RegisterClassW(&cls)) { beepbar_sync_destroy(handle); return 1; }
    HWND window = CreateWindowW(cls.lpszClassName, L"Beepbar", 0, 0, 0, 0, 0, NULL, NULL, instance, NULL);
    if (!window) { beepbar_sync_destroy(handle); return 1; }
    icon.cbSize = sizeof(icon);
    icon.hWnd = window;
    icon.uID = 1;
    icon.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
    icon.uCallbackMessage = TRAY_MESSAGE;
    icon.hIcon = LoadIconW(NULL, IDI_APPLICATION);
    wcscpy_s(icon.szTip, sizeof(icon.szTip) / sizeof(icon.szTip[0]),
             translated(L"Anteprima BeepBar", L"BeepBar preview"));
    taskbar_created = RegisterWindowMessageW(L"TaskbarCreated");
    tray_present = add_icon();
    if (!tray_present && !self_test) { DestroyWindow(window); return 1; }
    if (self_test) {
        start_time = GetTickCount64();
        if (!cpu_time(&start_cpu) || !SetTimer(window, 1, 5000, NULL)) { DestroyWindow(window); return 1; }
    }
    MSG msg;
    int result;
    while ((result = GetMessageW(&msg, NULL, 0, 0)) > 0) {
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }
    if (result < 0) { DestroyWindow(window); return 1; }
    return (int)msg.wParam;
}
