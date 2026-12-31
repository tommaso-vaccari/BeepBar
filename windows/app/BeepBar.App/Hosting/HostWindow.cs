using System.ComponentModel;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;

namespace BeepBar.App;

/// <summary>
/// A hidden top-level window that lives as long as the process and receives what Windows sends to windows only.
/// Not a message-only window: those get no broadcasts, no end of session and no TaskbarCreated (#470).
/// </summary>
internal sealed unsafe partial class HostWindow : IDisposable
{
    private const uint WmClose = 0x0010, WmEndSession = 0x0016, WmPowerBroadcast = 0x0218, WmTimeChange = 0x001E, WmSessionChange = 0x02B1, WmSettingChange = 0x001A, WmSysColorChange = 0x0015;
    private const nuint ResumeAutomatic = 0x0012; // PBT_APMRESUMEAUTOMATIC: every resume, with or without the user
    private const nuint SessionLock = 7, SessionUnlock = 8; // WTS_SESSION_LOCK, WTS_SESSION_UNLOCK
    // WTS_CONSOLE_CONNECT (1) to WTS_REMOTE_DISCONNECT (4): odd connects, even disconnects (fast user switch, remote desktop).
    private const nuint FirstConnection = 1, LastConnection = 4;
    private bool _locked, _away;
    private const nuint SetHighContrast = 0x0043; // SPI_SETHIGHCONTRAST
    private const string ClassName = "BeepBar.Host";
    private static HostWindow? s_instance; // one per process, like the engine

    private nint _handle;
    private nint _suspendRegistration;

    public nint Handle => _handle;
    /// <summary>The session or the Restart Manager ends the process: everything must be done when the handler returns.</summary>
    public event Action? SessionEnding;
    /// <summary>Another program asks BeepBar to quit (for example taskkill without /F).</summary>
    public event Action? CloseRequested;
    public event Action? Resumed;
    /// <summary>The clock was set, by the user or from the network.</summary>
    public event Action? ClockChanged;
    /// <summary>Nobody can see the screen (true): it is locked, or the session is disconnected.</summary>
    public event Action<bool>? Locked;
    /// <summary>A contrast theme came, changed or went (#850). AccessibilitySettings has an event for it, but only for apps with a CoreWindow.</summary>
    public event Action? ColoursChanged;

    public HostWindow()
    {
        nint module = GetModuleHandle(null);
        fixed (char* name = ClassName)
        {
            var windowClass = new WindowClass { Size = (uint)sizeof(WindowClass), Procedure = &WindowProcedure, Module = module, Name = name };
            if (RegisterClass(ref windowClass) == 0) throw new Win32Exception();
        }
        s_instance = this;
        _handle = CreateWindow(0, ClassName, "BeepBar", 0x80000000 /* WS_POPUP, never shown */, 0, 0, 0, 0, 0, 0, module, 0);
        if (_handle == 0) throw new Win32Exception();
        // Needed on PCs with Modern Standby, which do not broadcast suspend and resume.
        _suspendRegistration = RegisterSuspendResumeNotification(_handle, 0);
        _ = WTSRegisterSessionNotification(_handle, 0 /* NOTIFY_FOR_THIS_SESSION */); // refused: the time then ticks unseen
    }

    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvStdcall)])]
    private static nint WindowProcedure(nint window, uint message, nuint wParam, nint lParam)
    {
        if (s_instance is { } host)
        {
            switch (message)
            {
                case WmEndSession when wParam != 0: host.SessionEnding?.Invoke(); return 0;
                case WmClose: host.CloseRequested?.Invoke(); return 0;
                case WmPowerBroadcast when wParam == ResumeAutomatic: host.Resumed?.Invoke(); return 1;
                case WmTimeChange: host.ClockChanged?.Invoke(); break;
                case WmSessionChange when wParam is SessionLock or SessionUnlock or (>= FirstConnection and <= LastConnection):
                    if (wParam is SessionLock or SessionUnlock) host._locked = wParam == SessionLock;
                    else host._away = wParam % 2 == 0;
                    host.Locked?.Invoke(host._locked || host._away);
                    break;
                case WmSettingChange when wParam == SetHighContrast:
                case WmSysColorChange: host.ColoursChanged?.Invoke(); break;
            }
        }
        return DefWindowProc(window, message, wParam, lParam);
    }

    public void Dispose()
    {
        if (_handle == 0) return;
        if (_suspendRegistration != 0) UnregisterSuspendResumeNotification(_suspendRegistration);
        _ = WTSUnRegisterSessionNotification(_handle);
        s_instance = null;
        DestroyWindow(_handle);
        _handle = _suspendRegistration = 0;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct WindowClass
    {
        public uint Size, Style;
        public delegate* unmanaged[Stdcall]<nint, uint, nuint, nint, nint> Procedure;
        public int ClassExtra, WindowExtra;
        public nint Module, Icon, Cursor, Background;
        public char* MenuName;
        public char* Name;
        public nint SmallIcon;
    }

    [LibraryImport("kernel32.dll", EntryPoint = "GetModuleHandleW", StringMarshalling = StringMarshalling.Utf16)]
    private static partial nint GetModuleHandle(string? name);
    [LibraryImport("user32.dll", EntryPoint = "RegisterClassExW", SetLastError = true)]
    private static partial ushort RegisterClass(ref WindowClass windowClass);
    [LibraryImport("user32.dll", EntryPoint = "CreateWindowExW", SetLastError = true, StringMarshalling = StringMarshalling.Utf16)]
    private static partial nint CreateWindow(uint extendedStyle, string className, string title, uint style, int x, int y, int width, int height, nint parent, nint menu, nint module, nint parameter);
    [LibraryImport("user32.dll", EntryPoint = "DefWindowProcW")]
    private static partial nint DefWindowProc(nint window, uint message, nuint wParam, nint lParam);
    [LibraryImport("user32.dll")]
    private static partial int DestroyWindow(nint window);
    [LibraryImport("user32.dll")]
    private static partial nint RegisterSuspendResumeNotification(nint recipient, uint flags);
    [LibraryImport("user32.dll")]
    private static partial int UnregisterSuspendResumeNotification(nint registration);
    [LibraryImport("wtsapi32.dll")]
    private static partial int WTSRegisterSessionNotification(nint window, uint flags);
    [LibraryImport("wtsapi32.dll")]
    private static partial int WTSUnRegisterSessionNotification(nint window);
}
