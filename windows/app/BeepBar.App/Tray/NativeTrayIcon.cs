using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using Windows.Graphics;

namespace BeepBar.App;

/// <summary>
/// The notification area icon, on a window of the calling UI thread, where its callbacks also arrive. It comes back
/// after an Explorer restart and follows the taskbar's theme and scale; Windows is called only when the picture or the tooltip changes.
/// </summary>
internal sealed unsafe partial class NativeTrayIcon(nint window, string name, Action onToggle, Action onMenu, TrayIconFrame frame = default) : IDisposable
{
    private const uint IconId = 1;
    private const uint CallbackMessage = 0x8000 + 37;
    private const uint Add = 0, Modify = 1, Delete = 2, SetVersion = 4;
    private const uint MouseMove = 0x0200;
    private const uint SettingChange = 0x001a, DisplayChange = 0x007e, DpiChanged = 0x02e0;
    private const uint NotifyMessage = 1, NotifyIcon = 2, NotifyTip = 4, ShowTip = 0x80;
    private const uint NotifyVersion = 4;
    private const uint Select = 0x400, KeySelect = 0x401, ContextMenu = 0x007b, LeftButtonDown = 0x0201, LeftButtonUp = 0x0202, LeftButtonDoubleClick = 0x0203, RightButtonUp = 0x0205;
    private const uint Restore = 0x0112, Close = 0x0010, SetFocus = 3;
    private readonly uint taskbarCreated = RegisterWindowMessage("TaskbarCreated");
    private readonly Action toggle = onToggle;
    private readonly Action menu = onMenu;
    private GCHandle instance;
    private bool version4;
    private TrayIconFrame frame = frame == default ? new(BeepBar.Core.Interop.Contract.TrayIcon.Idle) : frame;
    private string tooltip = name;
    private bool lightTaskbar;
    private int size;
    private (TrayIconFrame Frame, bool Light, int Size) shownIcon;
    private string? shownTip;

    internal bool IsRegistered { get; private set; }

    /// <summary>Windows did not take the icon or a change to it: call <see cref="Listen"/> again later.</summary>
    internal Action? Lost { get; init; }

    /// <summary>The left button went down on the icon.</summary>
    internal Action? Press { get; init; }

    /// <summary>Enter or Space on the icon; without a handler it is a click.</summary>
    internal Action? Key { get; init; }

    /// <summary>The pointer is on the icon. Raised for every move.</summary>
    internal Action? Hover { get; init; }

    internal bool Attach()
    {
        Listen();
        if (IsRegistered) return true;
        Dispose();
        return false;
    }

    /// <summary>Like <see cref="Attach"/>, but keeps waiting for a taskbar that is not there yet, as at sign-in. True when it shows all.</summary>
    internal bool Listen()
    {
        if (!instance.IsAllocated)
        {
            instance = GCHandle.Alloc(this);
            if (SetWindowSubclass(window, &WindowProc, IconId, (nuint)(nint)GCHandle.ToIntPtr(instance)) == 0) { instance.Free(); return false; }
        }
        if (IsRegistered && Refresh()) return true;
        Register(); // also when a change was refused: the taskbar may have lost the icon
        return IsRegistered;
    }

    internal void Show(TrayIconFrame icon, string tip)
    {
        frame = icon;
        tooltip = tip;
        if (!Refresh()) Lost?.Invoke();
    }

    /// <summary>Sends only what changed: a percentage in the tooltip does not draw the icon again. False when Windows did not take it.</summary>
    private bool Refresh()
    {
        if (!IsRegistered) return true; // Register sends everything
        var data = CreateData();
        if (shownIcon != Picture && !DrawIcon(ref data)) return false;
        if (shownTip != tooltip) SetTip(ref data);
        if (data.Flags == 0) return true;
        data.Flags |= ShowTip; // version 4 hides the tooltip of a change without it
        bool taken = ShellNotify(Modify, ref data) != 0;
        if (data.Icon != 0) DestroyIcon(data.Icon);
        if (taken) (shownIcon, shownTip) = (Picture, tooltip);
        return taken;
    }

    private (TrayIconFrame Frame, bool Light, int Size) Picture => (frame.At(size), lightTaskbar, size);

    private void ReadTaskbar()
    {
        lightTaskbar = !Equals(Microsoft.Win32.Registry.GetValue(
            @"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize",
            "SystemUsesLightTheme", 1), 0);
        uint dpi = GetDpiForWindow(FindWindow("Shell_TrayWnd", null));
        // SM_CXSMICON at the taskbar's scale: drawn for it, never one the Shell has to resize.
        size = GetSystemMetricsForDpi(49, dpi == 0 ? GetDpiForSystem() : dpi);
    }

    private bool DrawIcon(ref NotifyIconData data)
    {
        byte[] resource = TrayIconDrawing.Resource(frame.At(size), size, lightTaskbar);
        data.Icon = CreateIcon(resource, (uint)resource.Length, 1, 0x00030000, size, size, 0);
        if (data.Icon != 0) data.Flags |= NotifyIcon;
        return data.Icon != 0;
    }

    private void SetTip(ref NotifyIconData data)
    {
        data.Flags |= NotifyTip | ShowTip;
        fixed (char* tip = data.Tip) tooltip.AsSpan(0, Math.Min(tooltip.Length, 127)).CopyTo(new Span<char>(tip, 128));
    }

    private void Register()
    {
        IsRegistered = false;
        ReadTaskbar();
        var data = CreateData();
        if (!DrawIcon(ref data)) return;
        SetTip(ref data);
        data.Flags |= NotifyMessage;
        data.Callback = CallbackMessage;
        try
        {
            // A slow Explorer can answer "failed" to an icon it did add.
            IsRegistered = ShellNotify(Add, ref data) != 0 || ShellNotify(Modify, ref data) != 0;
            if (IsRegistered) (shownIcon, shownTip) = (Picture, tooltip);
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

    /// <summary>The side of the screen the taskbar is on, also while it hides itself. Not from a XAML event: see TrayHost.Place.</summary>
    internal static TaskbarEdge Edge()
    {
        var data = new AppBarData { Size = (uint)sizeof(AppBarData) };
        return AppBarMessage(5, ref data) == 0 ? TaskbarEdge.Bottom // ABM_GETTASKBARPOS
            : data.Edge switch { 0 => TaskbarEdge.Left, 1 => TaskbarEdge.Top, 2 => TaskbarEdge.Right, _ => TaskbarEdge.Bottom };
    }

    internal bool CursorIsOverIcon()
    {
        return TryGetBounds(out RectInt32 bounds) && GetCursorPos(out Point cursor) != 0
            && cursor.X >= bounds.X && cursor.X < bounds.X + bounds.Width
            && cursor.Y >= bounds.Y && cursor.Y < bounds.Y + bounds.Height;
    }

    /// <param name="notice">What needs the user, on top of the menu.</param>
    /// <param name="keep">Offers to keep the icon in sight, for one in the overflow area.</param>
    internal uint ShowMenu(string open, string sync, string quit, bool canSync, string? notice = null, string? keep = null)
    {
        nint popup = CreatePopupMenu();
        if (popup == 0) return 0;
        try
        {
            if (notice is not null)
            {
                AppendMenu(popup, 0, 4, notice);
                AppendMenu(popup, 0x800, 0, null);
            }
            AppendMenu(popup, 0, 1, open);
            AppendMenu(popup, canSync ? 0u : 0x1u, 2, sync);
            if (keep is not null) AppendMenu(popup, 0, 5, keep);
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
            if (message is SettingChange or DisplayChange or DpiChanged)
            {
                icon.ReadTaskbar();
                if (!icon.Refresh()) icon.Lost?.Invoke();
            }
            if (message == CallbackMessage)
            {
                uint action = icon.version4 ? (ushort)lParam : (uint)lParam;
                if (action == MouseMove) icon.Hover?.Invoke();
                if (action is LeftButtonDown or LeftButtonDoubleClick) icon.Press?.Invoke();
                if (action == KeySelect && icon.Key is not null) icon.Key();
                else if (action is Select or KeySelect || (!icon.version4 && action == LeftButtonUp)) icon.toggle();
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
    private struct AppBarData
    {
        public uint Size;
        public nint Window;
        public uint Callback, Edge;
        public Rectangle Bounds;
        public nint Parameter;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Rectangle { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)]
    private struct Point { public int X, Y; }

    [LibraryImport("shell32.dll", EntryPoint = "Shell_NotifyIconW")]
    private static partial int ShellNotify(uint message, ref NotifyIconData data);
    [LibraryImport("shell32.dll", EntryPoint = "Shell_NotifyIconGetRect")]
    private static partial int ShellNotifyIconGetRect(ref NotifyIconIdentifier identifier, out Rectangle rectangle);
    [LibraryImport("shell32.dll", EntryPoint = "SHAppBarMessage")]
    private static partial nuint AppBarMessage(uint message, ref AppBarData data);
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
    [LibraryImport("user32.dll", EntryPoint = "CreateIconFromResourceEx")]
    private static partial nint CreateIcon(byte[] resource, uint length, int isIcon, uint version, int width, int height, uint flags);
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
