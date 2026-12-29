namespace BeepBar.App;

/// <summary>Physical pixels in virtual screen coordinates.</summary>
internal readonly record struct PixelRect(int X, int Y, int Width, int Height)
{
    public int Right => X + Width;
    public int Bottom => Y + Height;
    public int CenterX => X + Width / 2;
    public int CenterY => Y + Height / 2;
}

internal enum TaskbarEdge { Bottom, Top, Left, Right }

/// <summary>Where the tray panel opens: next to the taskbar, centred on the icon, always inside the work area.</summary>
internal static class FlyoutPlacement
{
    private const int Gap = 8;

    /// <param name="width">DIPs, like <paramref name="height"/>.</param>
    /// <param name="scale">Scale of the monitor that shows the icon.</param>
    /// <param name="edge">The side the taskbar is on, as Windows says: the work area also leaves out the bars of other apps.</param>
    public static (PixelRect Bounds, TaskbarEdge Edge) Place(PixelRect icon, PixelRect work, PixelRect monitor, double width, double height, double scale,
        TaskbarEdge edge = TaskbarEdge.Bottom)
    {
        int gap = (int)Math.Round(Gap * scale);
        int w = Math.Min((int)Math.Round(width * scale), work.Width - 2 * gap);
        int h = Math.Min((int)Math.Ceiling(height * scale), work.Height - 2 * gap);
        bool isDocked = IsDocked(work, monitor, edge);
        int x = edge switch { TaskbarEdge.Left => work.X, TaskbarEdge.Right => work.Right, _ => icon.CenterX - w / 2 };
        int y = edge switch
        {
            // Not next to the icon: one in the overflow area goes when the panel takes the focus, and would leave it in mid-air.
            TaskbarEdge.Bottom when isDocked => work.Bottom,
            TaskbarEdge.Top when isDocked => work.Y,
            // A taskbar that hides itself is over the work area: keep off the icon.
            TaskbarEdge.Bottom => icon.Y - gap - h,
            TaskbarEdge.Top => icon.Bottom + gap,
            _ => icon.CenterY - h / 2,
        };
        return (new PixelRect(Math.Clamp(x, work.X + gap, work.Right - gap - w), Math.Clamp(y, work.Y + gap, work.Bottom - gap - h), w, h), edge);
    }

    /// <summary>Whether the icon is behind the arrow next to the clock. False for a taskbar that hides itself: it is over the work area too.</summary>
    public static bool IsInOverflow(PixelRect icon, PixelRect work, PixelRect monitor, TaskbarEdge edge) => IsDocked(work, monitor, edge)
        && icon.CenterX >= work.X && icon.CenterX < work.Right && icon.CenterY >= work.Y && icon.CenterY < work.Bottom;

    /// <summary>False for a taskbar that hides itself: it takes no space from the work area.</summary>
    private static bool IsDocked(PixelRect work, PixelRect monitor, TaskbarEdge edge) => edge switch
    {
        TaskbarEdge.Bottom => work.Bottom < monitor.Bottom,
        TaskbarEdge.Top => work.Y > monitor.Y,
        TaskbarEdge.Left => work.X > monitor.X,
        _ => work.Right < monitor.Right,
    };
}
