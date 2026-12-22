using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using Windows.Graphics;

namespace BeepBar.App;

/// <summary>
/// The notification area icon, on a window of the calling UI thread, where its callbacks also arrive. It comes back
/// after an Explorer restart and follows the taskbar's theme and scale; Windows is called only when the file or size changes.
/// </summary>
internal sealed unsafe partial class NativeTrayIcon(nint window, string name, Action onToggle, Action onMenu, string iconName) : IDisposable
{
    private const uint IconId = 1;
    private const uint CallbackMessage = 0x8000 + 37;
    private const uint Add = 0, Modify = 1, Delete = 2, SetVersion = 4;
    private const uint MouseMove = 0x0200;
    private const uint SettingChange = 0x001a, DisplayChange = 0x007e, DpiChanged = 0x02e0;
    private const uint NotifyMessage = 1, NotifyIcon = 2, NotifyTip = 4, ShowTip = 0x80;
    private const uint NotifyVersion = 4;
    private const uint Select = 0x400, KeySelect = 0x401, ContextMenu = 0x007b, LeftButtonUp = 0x0202, RightButtonUp = 0x0205;
    private const uint Restore = 0x0112, Close = 0x0010, SetFocus = 3;
    private readonly uint taskbarCreated = RegisterWindowMessage("TaskbarCreated");
    private readonly Action toggle = onToggle;
    private readonly Action menu = onMenu;
    private GCHandle instance;
    private bool version4;
    private string iconName = iconName;
    private string tooltip = name;
    private (string Path, int Size, string Tip) shown;

    internal bool IsRegistered { get; private set; }

    /// <summary>A new taskbar did not take the icon at once.</summary>
    internal Action? Lost { get; init; }

    /// <summary>The pointer is on the icon. Raised for every move.</summary>
    internal Action? Hover { get; init; }

    internal bool Attach()
    {
        if (Listen() && IsRegistered) return true;
        Dispose();
        return false;
    }

    /// <summary>Like <see cref="Attach"/>, but keeps waiting for a taskbar that is not there yet, as at sign-in.</summary>
    internal bool Listen()
    {
        if (!instance.IsAllocated)
        {
            instance = GCHandle.Alloc(this);
            if (SetWindowSubclass(window, &WindowProc, IconId, (nuint)(nint)GCHandle.ToIntPtr(instance)) == 0) { instance.Free(); return false; }
        }
        Register();
        return true;
    }

    internal void Show(string icon, string tip)
    {
        iconName = icon;
        tooltip = tip;
        Refresh();
    }

    private void Refresh()
    {
        if (!IsRegistered || shown == Wanted()) return;
        var data = CreateData();
        if (!Load(ref data)) return;
        try { ShellNotify(Modify, ref data); }
        finally { DestroyIcon(data.Icon); }
    }

    private (string Path, int Size, string Tip) Wanted()
    {
        bool lightTaskbar = !Equals(Microsoft.Win32.Registry.GetValue(
            @"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize",
            "SystemUsesLightTheme", 1), 0);
        string file = $"{iconName}.{(lightTaskbar ? "light" : "dark")}.ico";
        uint dpi = GetDpiForWindow(FindWindow("Shell_TrayWnd", null));
        // SM_CXSMICON at the taskbar's scale: the exact 16, 20, 24 or 32 px image, never one the Shell has to resize.
        int size = GetSystemMetricsForDpi(49, dpi == 0 ? GetDpiForSystem() : dpi);
        return (Path.Combine(AppContext.BaseDirectory, "Assets", "Tray", "Icons", file), size, tooltip);
    }

    private bool Load(ref NotifyIconData data)
    {
        var wanted = Wanted();
        data.Flags = NotifyMessage | NotifyIcon | NotifyTip | ShowTip;
        data.Callback = CallbackMessage;
        data.Icon = LoadImage(0, wanted.Path, 1, wanted.Size, wanted.Size, 0x10); // IMAGE_ICON, LR_LOADFROMFILE
        if (data.Icon == 0) return false;
        fixed (char* tip = data.Tip) wanted.Tip.AsSpan(0, Math.Min(wanted.Tip.Length, 127)).CopyTo(new Span<char>(tip, 128));
        shown = wanted;
        return true;
    }

    private void Register()
    {
        var data = CreateData();
        if (!Load(ref data)) return;
        try
        {
            // A slow Explorer can answer "failed" to an icon it did add.
            IsRegistered = ShellNotify(Add, ref data) != 0 || ShellNotify(Modify, ref data) != 0;
        }
        finally { DestroyIcon(data.Icon); }
        data.Version = NotifyVersion;
        version4 = IsRegistered && ShellNotify(SetVersion, ref data) != 0;
    }

    internal PointInt32 Anchor()
    {
        if (TryGetBounds(out RectInt32 bounds))
            return new PointInt32(bounds.X + bounds.Width / 2, bounds.Y + bounds.Height / 2);
        GetCursorPos(out Point cursor);
        return new PointInt32(cursor.X, cursor.Y);
    }

    internal bool TryGetBounds(out RectInt32 bounds)
    {
        var identifier = new NotifyIconIdentifier { Size = (uint)sizeof(NotifyIconIdentifier), Window = window, Id = IconId };
        if (ShellNotifyIconGetRect(ref identifier, out Rectangle rect) == 0 && rect.Right > rect.Left && rect.Bottom > rect.Top)
        {
            bounds = new RectInt32(rect.Left, rect.Top, rect.Right - rect.Left, rect.Bottom - rect.Top);
            return true;
        }
        bounds = default;
        return false;
    }

    internal bool CursorIsOverIcon()
    {
        return TryGetBounds(out RectInt32 bounds) && GetCursorPos(out Point cursor) != 0
            && cursor.X >= bounds.X && cursor.X < bounds.X + bounds.Width
            && cursor.Y >= bounds.Y && cursor.Y < bounds.Y + bounds.Height;
    }

    internal uint ShowMenu(string open, string sync, string quit, bool canSync)
    {
        nint popup = CreatePopupMenu();
        if (popup == 0) return 0;
        try
        {
            AppendMenu(popup, 0, 1, open);
            AppendMenu(popup, canSync ? 0u : 0x1u, 2, sync);
            AppendMenu(popup, 0x800, 0, null);
            AppendMenu(popup, 0, 3, quit);
            PointInt32 anchor = Anchor();
            SetForegroundWindow(window);
            uint result = TrackPopupMenuEx(popup, 0x102, anchor.X, anchor.Y, window, 0);
            PostMessage(window, 0, 0, 0); // Let Explorer dismiss the native menu on an outside click.
            if (result == 0) ReturnFocus();
            return result;
        }
        finally { DestroyMenu(popup); }
    }

    internal void ReturnFocus()
    {
        var data = CreateData();
        ShellNotify(SetFocus, ref data);
    }

    internal void RequestClose() => PostMessage(window, Close, 0, 0);

    internal void RestoreWindow() => PostMessage(window, Restore, 0xf120, 0); // WM_SYSCOMMAND, SC_RESTORE

    public void Dispose()
    {
        if (IsRegistered)
        {
            var data = CreateData();
            ShellNotify(Delete, ref data);
            IsRegistered = false;
        }
        if (!instance.IsAllocated) return;
        RemoveWindowSubclass(window, &WindowProc, IconId);
        instance.Free();
    }

    private NotifyIconData CreateData() => new() { Size = (uint)sizeof(NotifyIconData), Window = window, Id = IconId };

    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvStdcall)])]
    private static nint WindowProc(nint hwnd, uint message, nuint wParam, nint lParam, nuint id, nuint reference)
    {
        var icon = (NativeTrayIcon)GCHandle.FromIntPtr((nint)reference).Target!;
        try
        {
            if (message == icon.taskbarCreated && icon.taskbarCreated != 0)
            {
                icon.Register();
                if (!icon.IsRegistered) icon.Lost?.Invoke();
            }
            if (message is SettingChange or DisplayChange or DpiChanged) icon.Refresh();
            if (message == CallbackMessage)
            {
                uint action = icon.version4 ? (ushort)lParam : (uint)lParam;
                if (action == MouseMove) icon.Hover?.Invoke();
                if (action is Select or KeySelect || (!icon.version4 && action == LeftButtonUp)) icon.toggle();
                if (action == ContextMenu || (!icon.version4 && action == RightButtonUp)) icon.menu();
                return 0;
            }
        }
        catch (Exception exception) { System.Diagnostics.Debug.WriteLine(exception); }
        return DefSubclassProc(hwnd, message, wParam, lParam);
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct NotifyIconData
    {
        public uint Size;
        public nint Window;
        public uint Id, Flags, Callback;
        public nint Icon;
        public fixed char Tip[128];
        public uint State, StateMask;
        public fixed char Info[256];
        public uint Version;
        public fixed char InfoTitle[64];
        public uint InfoFlags;
        public Guid GuidItem;
        public nint BalloonIcon;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct NotifyIconIdentifier
    {
        public uint Size;
        public nint Window;
        public uint Id;
        public Guid GuidItem;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Rectangle { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)]
    private struct Point { public int X, Y; }

    [LibraryImport("shell32.dll", EntryPoint = "Shell_NotifyIconW")]
    private static partial int ShellNotify(uint message, ref NotifyIconData data);
    [LibraryImport("shell32.dll", EntryPoint = "Shell_NotifyIconGetRect")]
    private static partial int ShellNotifyIconGetRect(ref NotifyIconIdentifier identifier, out Rectangle rectangle);
    [LibraryImport("comctl32.dll")]
    private static partial int SetWindowSubclass(nint hwnd, delegate* unmanaged[Stdcall]<nint, uint, nuint, nint, nuint, nuint, nint> callback, nuint id, nuint reference);
    [LibraryImport("comctl32.dll")]
    private static partial int RemoveWindowSubclass(nint hwnd, delegate* unmanaged[Stdcall]<nint, uint, nuint, nint, nuint, nuint, nint> callback, nuint id);
    [LibraryImport("comctl32.dll")]
    private static partial nint DefSubclassProc(nint hwnd, uint message, nuint wParam, nint lParam);
    [LibraryImport("user32.dll", EntryPoint = "FindWindowW", StringMarshalling = StringMarshalling.Utf16)]
    private static partial nint FindWindow(string className, string? title);
    [LibraryImport("user32.dll")]
    private static partial uint GetDpiForWindow(nint hwnd);
    [LibraryImport("user32.dll")]
    private static partial uint GetDpiForSystem();
    [LibraryImport("user32.dll")]
    private static partial int GetSystemMetricsForDpi(int index, uint dpi);
    [LibraryImport("user32.dll", EntryPoint = "RegisterWindowMessageW", StringMarshalling = StringMarshalling.Utf16)]
    private static partial uint RegisterWindowMessage(string name);
    [LibraryImport("user32.dll", EntryPoint = "LoadImageW", StringMarshalling = StringMarshalling.Utf16)]
    private static partial nint LoadImage(nint instance, string name, uint type, int width, int height, uint flags);
    [LibraryImport("user32.dll")]
    private static partial int DestroyIcon(nint icon);
    [LibraryImport("user32.dll")]
    private static partial int GetCursorPos(out Point point);
    [LibraryImport("user32.dll")]
    private static partial nint CreatePopupMenu();
    [LibraryImport("user32.dll", EntryPoint = "AppendMenuW", StringMarshalling = StringMarshalling.Utf16)]
    private static partial int AppendMenu(nint menu, uint flags, nuint id, string? text);
    [LibraryImport("user32.dll")]
    private static partial uint TrackPopupMenuEx(nint menu, uint flags, int x, int y, nint hwnd, nint parameters);
    [LibraryImport("user32.dll")]
    private static partial int DestroyMenu(nint menu);
    [LibraryImport("user32.dll")]
    private static partial int SetForegroundWindow(nint hwnd);
    [LibraryImport("user32.dll", EntryPoint = "PostMessageW")]
    private static partial int PostMessage(nint hwnd, uint message, nuint wParam, nint lParam);
}
